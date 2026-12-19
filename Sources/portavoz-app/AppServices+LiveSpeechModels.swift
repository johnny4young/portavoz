import Foundation
import PortavozCore
import TranscriptionKit
import PortavozFeatureKit

extension AppServices {
    /// Explicit readiness for workflows that truly need both models.
    func loadEnginesIfNeeded() async throws {
        // Warm-up is idle work too; without a deadline it stays resident forever.
        defer { scheduleRecordingEnginesRelease() }
        let liveSpeech = try await acquireLiveSpeechRuntime()
        defer { _ = finishLiveSpeechRuntime(liveSpeech) }
        let diarization = try await acquireDiarizationRuntime()
        defer { _ = finishDiarizationRuntime(diarization) }
        modelsState = .ready
    }

    struct LiveSpeechRuntimeLoad {
        let generation: UUID
        let ticket: ResourceModelLoadTicket
        let task: Task<ParakeetEngine, Error>
    }

    struct LiveSpeechRuntimeLease: Sendable {
        let engine: ParakeetEngine
        fileprivate let residency: ResourceModelUseLease
    }

    /// Borrows the process-wide first-pass speech runtime. Callers retain the
    /// returned lease for their complete live or batch operation and finish it
    /// on every outcome.
    func acquireLiveSpeechRuntime(
        workloadClass: ResourceWorkloadClass = .liveInteractive
    ) async throws -> LiveSpeechRuntimeLease {
        // A caller cancelled before admission must not begin a process-owned
        // model load that can continue downloading after the session is gone.
        try Task.checkCancellation()
        modelIdleReleaseScheduler.cancel(.recording)
        if let runtime = try residentLiveSpeechRuntime() {
            return try checkedLiveSpeechRuntime(runtime)
        }
        if let active = liveSpeechRuntimeLoad {
            let runtime = try await finishLiveSpeechRuntimeLoad(active)
            return try checkedLiveSpeechRuntime(runtime)
        }
        let runtime = try await finishLiveSpeechRuntimeLoad(
            beginLiveSpeechRuntimeLoad(workloadClass: workloadClass))
        return try checkedLiveSpeechRuntime(runtime)
    }

    private func beginLiveSpeechRuntimeLoad(
        workloadClass: ResourceWorkloadClass
    ) throws -> LiveSpeechRuntimeLoad {
        modelsState = .downloading(L10n.text("Preparing models…"))
        guard let ticket = modelResidencyLedger.beginLoad(.liveSpeech) else {
            throw LiveSpeechRuntimeError.inconsistentResidency
        }
        let telemetry = workloadTelemetry
        let store = modelStore
        let generation = UUID()
        let task = Task { @MainActor [weak self] in
            try await telemetry.measure(ResourceWorkloadDescriptor(
                workloadClass: workloadClass,
                kind: .liveTranscription,
                operation: .load)
            ) {
                try await ParakeetEngine.loadRecommended(store: store) { progress in
                    let percent = Int(progress.fraction * 100)
                    Task { @MainActor in
                        self?.reportLiveSpeechLoadProgress(generation: generation, percent: percent)
                    }
                }
            }
        }
        let load = LiveSpeechRuntimeLoad(
            generation: generation,
            ticket: ticket,
            task: task)
        liveSpeechRuntimeLoad = load
        return load
    }

    /// A progress hop can land after its load settled; it must not put a
    /// ready or failed state back to "Downloading…".
    func reportLiveSpeechLoadProgress(generation: UUID, percent: Int) {
        guard liveSpeechRuntimeLoad?.generation == generation else { return }
        modelsState = .downloading(
            L10n.format("Downloading transcription model… %d%%", percent))
    }

    /// Claims a hot runtime without starting model preparation. Recording
    /// preparation uses this synchronous path so capture can remain audio-first.
    func acquireResidentLiveSpeechRuntime() throws -> LiveSpeechRuntimeLease? {
        modelIdleReleaseScheduler.cancel(.recording)
        guard let runtime = try residentLiveSpeechRuntime() else { return nil }
        return try checkedLiveSpeechRuntime(runtime)
    }

    @discardableResult
    func finishLiveSpeechRuntime(_ runtime: LiveSpeechRuntimeLease) -> Bool {
        modelResidencyLedger.finishUse(runtime.residency)
    }

    func liveTranscriptionRuntime(
        _ runtime: LiveSpeechRuntimeLease
    ) -> LiveTranscriptionRuntime {
        let engine = benchLiveWorkObserver.map(runtime.engine.observingLiveWork) ?? runtime.engine
        return LiveTranscriptionRuntime(
            engine: engine, lane: .parakeet
        ) { [weak self] in
            guard let self else { return }
            _ = self.finishLiveSpeechRuntime(runtime)
            self.scheduleRecordingEnginesRelease()
        }
    }

    /// Live consumers borrow a transcription engine and its release together.
    /// Batch/maintenance clients keep the concrete Parakeet lease; recording
    /// does not need to know which model owns a live engine.
    func acquireLiveTranscriptionRuntime() async throws -> LiveTranscriptionRuntime {
        if LiveSpeechSelection.meeting(defaults: defaults) == .appleSpeech {
            #if canImport(Speech)
            guard #available(macOS 26.0, *) else {
                throw TranscriptionError.engineUnavailable(
                    "Apple Speech requires macOS Tahoe or later")
            }
            let engine = try await SpeechAnalyzerLiveEngine.acquireInstalled(
                language: MeetingLanguagePreferences.transcript(defaults: defaults).languageHint)
            return LiveTranscriptionRuntime(engine: engine, lane: .appleSpeech) {}
            #else
            throw TranscriptionError.engineUnavailable(
                "Apple Speech requires macOS Tahoe or later")
            #endif
        }
        return liveTranscriptionRuntime(try await acquireLiveSpeechRuntime())
    }

    /// Capture must not await a model load before writing audio. A missing hot
    /// engine is attached later through the same live lease boundary.
    func acquireResidentLiveTranscriptionRuntime() throws -> LiveTranscriptionRuntime? {
        // Apple readiness is asynchronous. Capture starts audio-first and the
        // verified loader hot-attaches; early audio gets durable recovery.
        if LiveSpeechSelection.meeting(defaults: defaults) == .appleSpeech { return nil }
        return try acquireResidentLiveSpeechRuntime().map(liveTranscriptionRuntime)
    }

    /// Drops only idle model weights; verified assets remain installed.
    @discardableResult
    func releaseLiveSpeechRuntime() -> Bool {
        guard liveSpeechRuntimeLoad == nil else { return false }
        guard transcriber != nil else {
            return modelResidencyLedger.record(for: .liveSpeech).status == .unloaded
        }
        guard let ticket = modelResidencyLedger.beginRelease(.liveSpeech) else {
            return false
        }
        let retainedRuntime = transcriber
        let span = workloadTelemetry.begin(ResourceWorkloadDescriptor(
            workloadClass: .maintenance,
            kind: .liveTranscription,
            operation: .release))
        transcriber = nil
        workloadTelemetry.finish(span, outcome: .completed)
        guard modelResidencyLedger.finishRelease(ticket) else {
            transcriber = retainedRuntime
            _ = modelResidencyLedger.cancelRelease(ticket)
            return false
        }
        settleModelsState()
        return true
    }

    private func finishLiveSpeechRuntimeLoad(
        _ load: LiveSpeechRuntimeLoad
    ) async throws -> LiveSpeechRuntimeLease {
        do {
            let engine = try await load.task.value
            guard liveSpeechRuntimeLoad?.generation == load.generation else {
                guard let runtime = try residentLiveSpeechRuntime() else {
                    throw CancellationError()
                }
                return runtime
            }
            guard modelResidencyLedger.finishLoad(
                load.ticket,
                measuredFootprintBytes: nil)
            else {
                liveSpeechRuntimeLoad = nil
                _ = modelResidencyLedger.failLoad(load.ticket)
                throw LiveSpeechRuntimeError.inconsistentResidency
            }
            liveSpeechRuntimeLoad = nil
            transcriber = engine
            settleModelsState()
            guard let runtime = try residentLiveSpeechRuntime() else {
                _ = releaseLiveSpeechRuntime()
                throw LiveSpeechRuntimeError.inconsistentResidency
            }
            return runtime
        } catch {
            if liveSpeechRuntimeLoad?.generation == load.generation {
                liveSpeechRuntimeLoad = nil
                _ = modelResidencyLedger.failLoad(load.ticket)
                modelsState = .failed(error.localizedDescription)
            }
            throw error
        }
    }

    private func residentLiveSpeechRuntime() throws -> LiveSpeechRuntimeLease? {
        guard let transcriber else { return nil }
        guard let residency = modelResidencyLedger.beginUse(.liveSpeech) else {
            throw LiveSpeechRuntimeError.inconsistentResidency
        }
        return LiveSpeechRuntimeLease(
            engine: transcriber,
            residency: residency)
    }

    private func checkedLiveSpeechRuntime(
        _ runtime: LiveSpeechRuntimeLease
    ) throws -> LiveSpeechRuntimeLease {
        do {
            try Task.checkCancellation()
            return runtime
        } catch {
            _ = finishLiveSpeechRuntime(runtime)
            scheduleRecordingEnginesRelease()
            throw error
        }
    }
}

private enum LiveSpeechRuntimeError: Error {
    case inconsistentResidency
}
