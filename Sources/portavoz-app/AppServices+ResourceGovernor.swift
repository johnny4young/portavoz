import ApplicationKit
import Foundation
import ModelStoreKit
import PortavozCore

enum AppResourceGovernorAdmissionError: Error, Equatable, LocalizedError, PostCaptureDeferrableError {
    case activeCaptureModelConflict
    case hostPressureDeferred

    /// The end of the recording resumes a capture conflict; pressure has no
    /// such event, and the pause keeps a load that causes it from looping.
    var postCaptureRetryDelay: TimeInterval? {
        switch self {
        case .activeCaptureModelConflict: nil
        case .hostPressureDeferred: 60
        }
    }

    var errorDescription: String? {
        switch self {
        case .activeCaptureModelConflict:
            L10n.text(
                "Finish the recording before starting another large on-device AI task.")
        case .hostPressureDeferred:
            L10n.text(
                "This Mac is low on memory or too hot for this model. Try again in a few minutes.")
        }
    }
}

final class AppResourceCaptureState: @unchecked Sendable {
    private let lock = NSLock()
    private var state = ResourceCaptureState.inactive

    var current: ResourceCaptureState {
        lock.lock()
        defer { lock.unlock() }
        return state
    }

    func update(_ state: ResourceCaptureState) {
        lock.lock()
        self.state = state
        lock.unlock()
    }
}

enum AppResourceGovernorMaintenanceGate {
    static func make(
        captureState: AppResourceCaptureState
    ) -> DurableMaintenanceGate {
        DurableMaintenanceGate { descriptor, phase in
            disposition(
                for: descriptor,
                phase: phase,
                captureState: captureState.current)
        }
    }

    static func disposition(
        for descriptor: ResourceWorkloadDescriptor,
        phase: ResourceGovernorEvaluationPhase,
        captureState: ResourceCaptureState
    ) -> DurableMaintenanceDisposition {
        let decision = ResourceGovernorPolicy().evaluate(
            request: ResourceGovernorRequest(
                descriptor: descriptor,
                phase: phase),
            snapshot: ResourceGovernorSnapshot(
                capture: ResourceCaptureSnapshot(
                    state: captureState,
                    sourceHealth: .healthy),
                memoryTier: .unknown,
                diskState: .unknown,
                memoryPressure: .nominal,
                thermalState: .nominal,
                residentModels: [],
                hasForegroundAction: false,
                durableBacklog: .present,
                powerSource: .unknown,
                isLowPowerModeEnabled: false))

        switch decision.disposition {
        case .admitNow, .admitWithReducedConcurrency:
            return .proceed
        case .defer, .pauseAfterCheckpoint, .reject:
            return .pause
        }
    }
}

extension AppServices {
    /// Starts the narrow first application adapter for the pure governor:
    /// pressure-driven release of idle resident models. UI automation and
    /// isolated resource benchmarks stay deterministic and install no host
    /// observer.
    func startResourcePressureMonitoring() {
        guard resourcePressureMonitor == nil,
              !ProcessInfo.processInfo.arguments.contains("-use-temp-store")
        else { return }

        let monitor = AppResourcePressureMonitor { [weak self] pressure in
            guard pressure.requestsIdleModelRelease else { return }
            Task { @MainActor [weak self] in
                await self?.reconcileModelPressure(pressure)
            }
        }
        resourcePressureMonitor = monitor
        let captureState = resourceCaptureState
        modelResidencyLedger.installIdleObserver { [weak self, weak monitor, captureState] family in
            let pressure = monitor?.current ?? .nominal
            guard pressure.requestsIdleModelRelease
                    || captureState.current != .inactive
            else { return }
            Task { @MainActor [weak self] in
                await self?.reconcileModelPressure(pressure)
                if family == .languageIntelligence { self?.audioImports.resumeHeldImports() }
            }
        }
    }

    func recordingPhaseDidChange(_ phase: RecordingPhase) {
        if phase == .recording {
            let recording = recording
            menuBarClock.follow { [weak recording] in recording?.startedAt }
        } else {
            menuBarClock.follow(nil)
        }
        resourceCaptureState.update(phase.resourceCaptureState)
        captureOwnershipDidChange()
    }

    private func captureOwnershipDidChange() {
        guard resourceCaptureState.current != .inactive else {
            audioImports.resumeHeldImports()
            kickPostCaptureProcessing()
            semanticIndexingSupervisor.kick()
            memoryGraphProjectionSupervisor.kick()
            Task { await standingPreMeetingBriefs.kick() }
            meetingSync.maintenanceMayResume()
            libraryMarkdownBackup.maintenanceMayResume()
            legacyDictation.purgeExpiredInBackground()
            audioStorageMaintenance.maintenanceMayResume()
            return
        }
        Task { await standingPreMeetingBriefs.suspendForCapture() }
        audioStorageMaintenance.suspendForCapture()
        let pressure = resourcePressureMonitor?.current ?? .nominal
        Task { @MainActor [weak self] in
            await self?.reconcileModelPressure(pressure)
        }
    }

    /// `heedsHostPressure` belongs to work that runs again later; any other
    /// caller would lose what it was doing. A resident model asks to `.execute`:
    /// nothing loads, so the pair rule for a second load does not apply.
    func admitModelRuntimeLoad(
        _ family: ResourceModelFamily,
        operation: ResourceWorkloadOperation = .load,
        workloadClass: ResourceWorkloadClass = .userInitiated,
        requestedFootprintBytes: UInt64? = nil,
        heedsHostPressure: Bool = false
    ) async throws {
        _ = try await reconcileModelRuntimeLoadAdmission(
            family,
            operation: operation,
            workloadClass: workloadClass,
            requestedFootprintBytes: requestedFootprintBytes,
            heedsHostPressure: heedsHostPressure,
            reservesLoad: false)
    }

    /// Content-free admission for the optional live-summary refinement, whose
    /// deterministic checkpoint is already on screen. Enforces the live capture
    /// MLX footprint cap and real host pressure.
    func admitLiveLanguageInference(for model: ModelDescriptor?) async -> Bool {
        let pressure = resourcePressureMonitor?.current ?? .nominal
        let decision = ResourceGovernorPolicy().evaluate(
            request: ResourceGovernorRequest(
                descriptor: ResourceWorkloadDescriptor(
                    workloadClass: .liveInteractive,
                    kind: .languageInference,
                    operation: .execute),
                phase: .admission,
                requestedFootprintBytes: model.map { UInt64($0.totalSizeBytes) }),
            snapshot: ResourceGovernorSnapshot(
                capture: ResourceCaptureSnapshot(
                    state: resourceCaptureState.current,
                    sourceHealth: .healthy),
                memoryTier: .unknown,
                diskState: .unknown,
                memoryPressure: pressure.memory,
                thermalState: pressure.thermal,
                residentModels: modelResidencyLedger.residentModels,
                hasForegroundAction: false,
                durableBacklog: .empty,
                powerSource: .unknown,
                isLowPowerModeEnabled: ProcessInfo.processInfo.isLowPowerModeEnabled))
        await releaseIdleModels(decision.evictIdleModels)
        switch decision.disposition {
        case .admitNow:
            return true
        case .admitWithReducedConcurrency, .defer, .pauseAfterCheckpoint,
            .reject:
            return false
        }
    }

    func beginAdmittedModelRuntimeLoad(
        _ family: ResourceModelFamily,
        workloadClass: ResourceWorkloadClass = .userInitiated,
        requestedFootprintBytes: UInt64? = nil,
        heedsHostPressure: Bool = false
    ) async throws -> ResourceModelLoadTicket? {
        try await reconcileModelRuntimeLoadAdmission(
            family,
            operation: .load,
            workloadClass: workloadClass,
            requestedFootprintBytes: requestedFootprintBytes,
            heedsHostPressure: heedsHostPressure,
            reservesLoad: true)
    }

    private func reconcileModelRuntimeLoadAdmission(
        _ family: ResourceModelFamily,
        operation: ResourceWorkloadOperation,
        workloadClass: ResourceWorkloadClass,
        requestedFootprintBytes: UInt64?,
        heedsHostPressure: Bool,
        reservesLoad: Bool
    ) async throws -> ResourceModelLoadTicket? {
        let pressure = heedsHostPressure ? resourcePressureMonitor?.current ?? .nominal : .nominal
        var decision = AppResourceGovernorModelLoadPlan.decision(
            target: family,
            operation: operation,
            workloadClass: workloadClass,
            requestedFootprintBytes: requestedFootprintBytes,
            captureState: resourceCaptureState.current,
            pressure: pressure,
            residencyRecords: modelResidencyLedger.records)
        await releaseIdleModels(decision.evictIdleModels)
        decision = AppResourceGovernorModelLoadPlan.decision(
            target: family,
            operation: operation,
            workloadClass: workloadClass,
            requestedFootprintBytes: requestedFootprintBytes,
            captureState: resourceCaptureState.current,
            pressure: pressure,
            residencyRecords: modelResidencyLedger.records)
        if let admissionError = AppResourceGovernorModelLoadPlan.blockingError(
            decision: decision,
            target: family) {
            throw admissionError
        }
        // Keep the final decision and ledger transition in one MainActor turn.
        // Returning to the caller first would let two cross-family tasks both
        // observe an empty pair before either reserved its loading generation.
        return reservesLoad
            ? modelResidencyLedger.beginLoad(family)
            : nil
    }

    @discardableResult
    func reconcileModelPressure(
        _ pressure: AppResourcePressureSnapshot
    ) async -> [ResourceModelFamily] {
        let requested = AppResourceGovernorReleasePlan.families(
            pressure: pressure,
            captureState: resourceCaptureState.current,
            residentModels: modelResidencyLedger.residentModels)
        if pressure.requestsIdleModelRelease || resourceCaptureState.current != .inactive {
            store.releaseSemanticSearchCache()
        }
        var released: [ResourceModelFamily] = []
        for family in requested where await releaseIdleModel(family) {
            released.append(family)
        }
        return released
    }

    private func releaseIdleModels(
        _ families: [ResourceModelFamily]
    ) async {
        for family in families {
            _ = await releaseIdleModel(family)
        }
    }

    @discardableResult
    func releaseIdleModel(
        _ family: ResourceModelFamily
    ) async -> Bool {
        if family == .semanticEmbedding {
            store.releaseSemanticSearchCache()
        }
        return switch family {
        case .liveSpeech:
            releaseLiveSpeechRuntime()
        case .qualitySpeech:
            releaseWhisper()
        case .speakerDiarization:
            releaseDiarizationRuntime()
        case .languageIntelligence:
            await releaseMLXRuntime()
        case .semanticEmbedding:
            await semanticEmbeddingRuntime.release()
        }
    }
}

enum AppResourceGovernorModelLoadPlan {
    static func decision(
        target: ResourceModelFamily,
        operation: ResourceWorkloadOperation = .load,
        workloadClass: ResourceWorkloadClass = .userInitiated,
        requestedFootprintBytes: UInt64? = nil,
        captureState: ResourceCaptureState,
        pressure: AppResourcePressureSnapshot = .nominal,
        residencyRecords: [ResourceModelResidencyRecord]
    ) -> ResourceGovernorDecision {
        // Only critical pressure holds a load back, and only a language one: a
        // transcription refused here would fail its import for good.
        let pressure = target == .languageIntelligence && pressure.isCritical ? pressure : .nominal
        let request = ResourceGovernorRequest(
            descriptor: ResourceWorkloadDescriptor(
                workloadClass: workloadClass,
                kind: workloadKind(for: target),
                operation: operation),
            phase: .admission,
            requestedFootprintBytes: requestedFootprintBytes)
        let snapshot = ResourceGovernorSnapshot(
            capture: ResourceCaptureSnapshot(
                state: captureState,
                sourceHealth: .healthy),
            memoryTier: .unknown,
            diskState: .unknown,
            memoryPressure: pressure.memory,
            thermalState: pressure.thermal,
            residentModels: governorOccupancy(
                from: residencyRecords),
            hasForegroundAction: workloadClass == .userInitiated,
            durableBacklog: .empty,
            powerSource: .unknown,
            isLowPowerModeEnabled: false)
        return ResourceGovernorPolicy().evaluate(
            request: request,
            snapshot: snapshot)
    }

    static func blocks(
        decision: ResourceGovernorDecision,
        target: ResourceModelFamily
    ) -> Bool {
        blockingError(decision: decision, target: target) != nil
    }

    static func blockingError(
        decision: ResourceGovernorDecision,
        target: ResourceModelFamily
    ) -> AppResourceGovernorAdmissionError? {
        switch decision.disposition {
        case .defer(let condition):
            switch condition {
            case .hostRecovers:
                return .hostPressureDeferred
            case .captureStops, .storageAvailable, .externalPower, .lowPowerModeDisabled:
                return .activeCaptureModelConflict
            }
        case .reject(let recovery):
            return recovery == .waitForSystemToRecover
                ? .hostPressureDeferred
                : .activeCaptureModelConflict
        case .pauseAfterCheckpoint:
            return .hostPressureDeferred
        case .admitNow, .admitWithReducedConcurrency:
            break
        }
        guard let peer = peer(for: target) else { return nil }
        return decision.evictIdleModels.contains(peer)
            ? .activeCaptureModelConflict
            : nil
    }

    private static func workloadKind(
        for family: ResourceModelFamily
    ) -> ResourceWorkloadKind {
        switch family {
        case .qualitySpeech:
            .qualityTranscription
        case .languageIntelligence:
            .languageInference
        case .liveSpeech:
            .liveTranscription
        case .speakerDiarization:
            .speakerDiarization
        case .semanticEmbedding:
            .searchIndex
        }
    }

    private static func peer(
        for family: ResourceModelFamily
    ) -> ResourceModelFamily? {
        switch family {
        case .qualitySpeech:
            .languageIntelligence
        case .languageIntelligence:
            .qualitySpeech
        case .liveSpeech, .speakerDiarization, .semanticEmbedding:
            nil
        }
    }

    /// A runtime that is still loading already consumes the pair's admission
    /// slot even though it is not publishable or releasable yet. Project it as
    /// non-idle occupancy only for the governor decision; the concrete release
    /// path continues to accept resident idle families exclusively.
    private static func governorOccupancy(
        from records: [ResourceModelResidencyRecord]
    ) -> [ResourceResidentModel] {
        records.compactMap { record in
            guard record.status != .unloaded else { return nil }
            return ResourceResidentModel(
                family: record.family,
                measuredFootprintBytes: record.measuredFootprintBytes,
                isIdle: record.status != .loading
                    && record.activeUseCount == 0)
        }
    }
}

enum AppResourceGovernorReleasePlan {
    static func families(
        pressure: AppResourcePressureSnapshot,
        captureState: ResourceCaptureState,
        residentModels: [ResourceResidentModel]
    ) -> [ResourceModelFamily] {
        let request = ResourceGovernorRequest(
            descriptor: ResourceWorkloadDescriptor(
                workloadClass: .maintenance,
                kind: .uiProjection,
                operation: .release),
            phase: .admission)
        let snapshot = ResourceGovernorSnapshot(
            capture: ResourceCaptureSnapshot(
                state: captureState,
                sourceHealth: .healthy),
            memoryTier: .unknown,
            diskState: .unknown,
            memoryPressure: pressure.memory,
            thermalState: pressure.thermal,
            residentModels: residentModels,
            hasForegroundAction: false,
            durableBacklog: .empty,
            powerSource: .unknown,
            isLowPowerModeEnabled: false)
        return ResourceGovernorPolicy().evaluate(
            request: request,
            snapshot: snapshot
        ).evictIdleModels
    }
}

private extension RecordingPhase {
    var resourceCaptureState: ResourceCaptureState {
        switch self {
        case .idle, .done, .failed:
            .inactive
        case .preparing:
            .starting
        case .recording:
            .active
        case .processing:
            .stopping
        }
    }
}
