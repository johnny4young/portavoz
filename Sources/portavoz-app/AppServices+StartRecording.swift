import ApplicationKit
import AudioCaptureKit
import DiarizationKit
import Foundation
import ModelStoreKit
import PortavozCore
import TranscriptionKit

extension AppServices {
    /// Recording-start workflow composed from platform preferences, capture
    /// runtime, filesystem evidence, and the durable MeetingStore adapter.
    var startRecording: StartRecording {
        let runtime: any StartRecordingRuntime
        if BenchSyntheticCapturePolicy.requested(
            arguments: ProcessInfo.processInfo.arguments
        ) {
            runtime = BenchSyntheticStartRecordingRuntime(
                services: self,
                audioRoot: audioRoot,
                durationSeconds: (try? BenchRecordingResourcePolicy.duration(
                    arguments: ProcessInfo.processInfo.arguments)) ?? 0)
        } else if ProcessInfo.processInfo.arguments.contains("-use-temp-store"),
                  ProcessInfo.processInfo.arguments.contains("-simulate-capture-prefix-failure") {
            runtime = UITestCaptureFailureRuntime(audioRoot: audioRoot)
        } else if fixtureRequested("-simulate-clean-capture") {
            runtime = UITestCleanCaptureRuntime(audioRoot: audioRoot)
        } else if isRecordingFailureFixture {
            runtime = UITestStartRecordingFailureRuntime()
        } else if isSystemCaptureStallFixture {
            runtime = UITestSystemCaptureStallRuntime()
        } else if fixtureRequested("-simulate-disk-full") {
            runtime = UITestDiskFullRuntime()
        } else if isSystemAudioClippingFixture {
            runtime = UITestSystemAudioClippingRuntime()
        } else if fixtureRequested("-simulate-per-app-silence") {
            runtime = UITestPerAppSilenceRuntime()
        } else if fixtureRequested("-simulate-call-ended") {
            runtime = UITestCallEndedRuntime(
                exhaustsCountdown: fixtureRequested("-simulate-call-ended-timeout"))
        } else if isInterviewAssistFixture {
            runtime = UITestInterviewAssistRuntime()
        } else if fixtureRequested("-simulate-live-voices") {
            runtime = UITestLiveVoicesRuntime()
        } else if isLiveTranscriptBrowsingFixture {
            runtime = UITestLiveTranscriptBrowsingRuntime()
        } else if isLiveTranscriptionAttachFixture {
            runtime = UITestLiveTranscriptionAttachRuntime()
        } else {
            runtime = AppStartRecordingRuntime(
                services: self,
                audioRoot: audioRoot)
        }
        return StartRecording(
            preferences: AppStartRecordingPreferences(),
            audioFiles: AppRecordingAudioFiles(location: recordingsLocation),
            store: store,
            runtime: runtime,
            telemetry: workloadTelemetry)
    }

    /// Fixtures exist only for the disposable test store; a stray flag on a
    /// real library never changes recording behavior.
    private func fixtureRequested(_ flag: String) -> Bool {
        let arguments = ProcessInfo.processInfo.arguments
        return arguments.contains("-use-temp-store") && arguments.contains(flag)
    }

    private var isRecordingFailureFixture: Bool {
        fixtureRequested("-simulate-recording-start-failure")
    }

    private var isSystemCaptureStallFixture: Bool {
        fixtureRequested("-simulate-system-capture-stall")
    }

    private var isSystemAudioClippingFixture: Bool {
        fixtureRequested("-simulate-system-audio-clipping")
    }

    private var isLiveTranscriptionAttachFixture: Bool {
        fixtureRequested("-simulate-live-transcription-attach")
    }

    private var isLiveTranscriptBrowsingFixture: Bool {
        fixtureRequested("-simulate-live-transcript-browsing")
    }

    private var isInterviewAssistFixture: Bool {
        fixtureRequested("-simulate-interview-assist")
    }
}

private struct UITestStartRecordingFailureRuntime: StartRecordingRuntime {
    func prepare(
        preferences: StartRecordingPreferencesSnapshot
    ) async throws -> StartRecordingPreparedRuntime {
        throw StartRecordingRuntimeError.preparationUnavailable
    }

    func startCapture(
        _ request: StartRecordingCaptureRequest
    ) async throws -> any StartRecordingSession {
        throw StartRecordingRuntimeError.preparationUnavailable
    }

    func cancelPreparation() async {}
    func scheduleIdleRelease() async {}
}

private struct UITestDiskFullRuntime: StartRecordingRuntime {
    func prepare(
        preferences: StartRecordingPreferencesSnapshot
    ) async throws -> StartRecordingPreparedRuntime {
        StartRecordingPreparedRuntime(
            channels: [.microphone, .system],
            tappedMeetingApps: [],
            liveTranscriptionAvailable: true)
    }

    func startCapture(
        _ request: StartRecordingCaptureRequest
    ) async throws -> any StartRecordingSession {
        request.callbacks.health(.diskFull(channel: .microphone))
        return UITestSystemCaptureStallSession()
    }

    func cancelPreparation() async {}
    func scheduleIdleRelease() async {}
}

private struct UITestSystemCaptureStallRuntime: StartRecordingRuntime {
    func prepare(
        preferences: StartRecordingPreferencesSnapshot
    ) async throws -> StartRecordingPreparedRuntime {
        StartRecordingPreparedRuntime(
            channels: [.microphone, .system],
            tappedMeetingApps: ["Meet"],
            liveTranscriptionAvailable: true)
    }

    func startCapture(
        _ request: StartRecordingCaptureRequest
    ) async throws -> any StartRecordingSession {
        request.callbacks.health(.stalled(
            channel: .system,
            secondsWithoutFrames: 130))
        request.callbacks.health(.recoveryRequested(
            channel: .system,
            attempt: 1,
            secondsWithoutFrames: 130))
        return UITestSystemCaptureStallSession()
    }

    func cancelPreparation() async {}
    func scheduleIdleRelease() async {}
}

actor UITestSystemCaptureStallSession: StartRecordingSession {
    private let tappedAppsAfterJoin: [String]?

    init(tappedAppsAfterJoin: [String]? = nil) { self.tappedAppsAfterJoin = tappedAppsAfterJoin }

    func stop() async -> StopRecordingCapture {
        StopRecordingCapture(publishedFiles: [:])
    }

    func voiceprint() async -> Voiceprint? { nil }
    func cancelVoiceprintRead() async {}
    nonisolated func setMicrophoneMuted(_ value: Bool) {}
    nonisolated func setTappedMeetingAppsHandler(_ handler: @escaping @Sendable ([String]) -> Void) {
        if let tappedAppsAfterJoin { handler(tappedAppsAfterJoin) }
    }
}

private struct UITestPerAppSilenceRuntime: StartRecordingRuntime {
    func prepare(
        preferences: StartRecordingPreferencesSnapshot
    ) async throws -> StartRecordingPreparedRuntime {
        StartRecordingPreparedRuntime(
            channels: [.microphone, .system],
            tappedMeetingApps: ["Zoom"],
            liveTranscriptionAvailable: true)
    }

    func startCapture(
        _ request: StartRecordingCaptureRequest
    ) async throws -> any StartRecordingSession {
        for index in 0..<510 {
            let timestamp = Double(index) * 0.02
            if index.isMultiple(of: 25) {
                request.callbacks.level(PersistedAudioLevel(
                    channel: .microphone, peak: 0.35, rms: 0.2,
                    timestamp: timestamp, duration: 0.02))
            }
            request.callbacks.level(PersistedAudioLevel(
                channel: .system, peak: 0.0, rms: 0.0,
                timestamp: timestamp, duration: 0.02))
        }
        return UITestSystemCaptureStallSession(tappedAppsAfterJoin: ["Zoom", "Vivaldi"])
    }

    func cancelPreparation() async {}
    func scheduleIdleRelease() async {}
}

private struct UITestSystemAudioClippingRuntime: StartRecordingRuntime {
    func prepare(
        preferences: StartRecordingPreferencesSnapshot
    ) async throws -> StartRecordingPreparedRuntime {
        StartRecordingPreparedRuntime(
            channels: [.microphone, .system],
            tappedMeetingApps: ["Meet"],
            liveTranscriptionAvailable: true)
    }

    func startCapture(
        _ request: StartRecordingCaptureRequest
    ) async throws -> any StartRecordingSession {
        let observationCount = Int(
            SustainedCeilingDetector.minimumObservedDuration / 0.01)
        for index in 0..<observationCount {
            request.callbacks.level(PersistedAudioLevel(
                channel: .system,
                peak: 1,
                rms: 0.4,
                timestamp: TimeInterval(index) / 100,
                duration: 0.01))
        }
        return UITestSystemCaptureStallSession()
    }

    func cancelPreparation() async {}
    func scheduleIdleRelease() async {}
}

/// Thirty seconds of remote speech, then enough quiet to ask whether the call
/// ended, or to run out the countdown.
private struct UITestCallEndedRuntime: StartRecordingRuntime {
    let exhaustsCountdown: Bool

    func prepare(
        preferences: StartRecordingPreferencesSnapshot
    ) async throws -> StartRecordingPreparedRuntime {
        StartRecordingPreparedRuntime(
            channels: [.microphone, .system],
            tappedMeetingApps: ["Meet"],
            liveTranscriptionAvailable: true)
    }

    func startCapture(
        _ request: StartRecordingCaptureRequest
    ) async throws -> any StartRecordingSession {
        let level = request.callbacks.level
        let quiet = CallEndDetector.askAfterQuiet
            + (exhaustsCountdown ? CallEndDetector.stopAfterAsking : 30)
        Task {
            // Let the recording screen settle before the call goes quiet.
            try? await Task.sleep(for: .seconds(1))
            level(PersistedAudioLevel(channel: .system, peak: 0.4, rms: 0.1, timestamp: 0, duration: 30))
            level(PersistedAudioLevel(channel: .system, peak: 0, rms: 0, timestamp: 30, duration: quiet))
        }
        return UITestSystemCaptureStallSession()
    }

    func cancelPreparation() async {}
    func scheduleIdleRelease() async {}
}

private struct UITestLiveTranscriptionAttachRuntime: StartRecordingRuntime {
    func prepare(
        preferences: StartRecordingPreferencesSnapshot
    ) async throws -> StartRecordingPreparedRuntime {
        StartRecordingPreparedRuntime(
            channels: [.microphone, .system],
            tappedMeetingApps: ["Meet"],
            liveTranscriptionAvailable: false)
    }

    func startCapture(
        _ request: StartRecordingCaptureRequest
    ) async throws -> any StartRecordingSession {
        request.callbacks.liveTranscription(.preparing)
        UITestRuntimeSignal.mark(
            environmentKey: "PORTAVOZ_UI_TEST_ATTACH_PREPARING_PATH")
        Task {
            do {
                try await UITestRuntimeSignal.wait(
                    forEnvironmentKey: "PORTAVOZ_UI_TEST_ATTACH_CONTINUE_PATH")
            } catch {
                return
            }
            request.callbacks.liveTranscription(.available)
            await request.callbacks.caption(TranscriptSegment(
                meetingID: request.meetingID,
                channel: .system,
                text: "Live captions are available now.",
                language: "en",
                startTime: 0,
                endTime: 2,
                isFinal: true))
        }
        return UITestSystemCaptureStallSession()
    }

    func cancelPreparation() async {}
    func scheduleIdleRelease() async {}
}

private struct UITestLiveTranscriptBrowsingRuntime: StartRecordingRuntime {
    func prepare(
        preferences: StartRecordingPreferencesSnapshot
    ) async throws -> StartRecordingPreparedRuntime {
        StartRecordingPreparedRuntime(
            channels: [.microphone, .system],
            tappedMeetingApps: ["Meet"],
            liveTranscriptionAvailable: true)
    }

    func startCapture(
        _ request: StartRecordingCaptureRequest
    ) async throws -> any StartRecordingSession {
        request.callbacks.liveTranscription(.available)
        Task {
            do {
                try await Task.sleep(for: .milliseconds(100))
                if ProcessInfo.processInfo.arguments.contains("-simulate-owned-token-preview") {
                    try await emitOwnedTokenPreview(request: request)
                    return
                }
                for index in 1...18 {
                    try await emit(index, request: request)
                }
                UITestRuntimeSignal.mark(
                    environmentKey: "PORTAVOZ_UI_TEST_LIVE_FRONTIER_PATH")
                // XCUITest owns this boundary: the first 18 rows remain a
                // stable reader frontier until the test has scrolled away.
                try await UITestRuntimeSignal.wait(
                    forEnvironmentKey: "PORTAVOZ_UI_TEST_LIVE_RESUME_PATH")
                for index in 19...24 {
                    try await emit(index, request: request)
                }
                UITestRuntimeSignal.mark(
                    environmentKey: "PORTAVOZ_UI_TEST_LIVE_COMPLETE_PATH")
            } catch {
                return
            }
        }
        return UITestSystemCaptureStallSession()
    }

    func cancelPreparation() async {}
    func scheduleIdleRelease() async {}

    private func emitOwnedTokenPreview(request: StartRecordingCaptureRequest) async throws {
        func segment(
            _ text: String, mode: LiveTranscriptUpdateMode, start: TimeInterval,
            end: TimeInterval, final: Bool
        ) -> TranscriptSegment {
            TranscriptSegment(
                meetingID: request.meetingID, channel: .microphone, text: text,
                language: "es", startTime: start, endTime: end,
                confidence: 1, isFinal: final, liveUpdateMode: mode)
        }
        await request.callbacks.caption(segment(
            "Estamos", mode: .tokenDelta, start: 0, end: 0.2, final: true))
        await request.callbacks.caption(segment(
            " anal", mode: .tokenPreview, start: 0.2, end: 0.4, final: false))
        UITestRuntimeSignal.mark(environmentKey: "PORTAVOZ_UI_TEST_LIVE_FRONTIER_PATH")
        try await UITestRuntimeSignal.wait(forEnvironmentKey: "PORTAVOZ_UI_TEST_LIVE_RESUME_PATH")
        await request.callbacks.caption(segment(
            "analizando ahora.", mode: .tokenDelta, start: 0.2, end: 0.8, final: true))
        await request.callbacks.caption(segment(
            "", mode: .tokenPreview, start: 0.8, end: 0.8, final: false))
        UITestRuntimeSignal.mark(environmentKey: "PORTAVOZ_UI_TEST_LIVE_COMPLETE_PATH")
    }

    private func emit(
        _ index: Int,
        request: StartRecordingCaptureRequest
    ) async throws {
        let proactive = ProcessInfo.processInfo.arguments.contains(
            "-simulate-proactive-assist")
        let simulateLiveApuntador = ProcessInfo.processInfo.arguments.contains(
            "-simulate-live-apuntador")
        let start = TimeInterval(index * (proactive ? 20 : 2))
        let isRemote = index.isMultiple(of: 2)
        let text: String
        if simulateLiveApuntador, index == 2 {
            text = Locale.current.language.languageCode?.identifier == "es"
                ? "¿Puedes explicar por qué el despliegue pasó al viernes?"
                : "Could you explain why the rollout moved to Friday?"
        } else if ProcessInfo.processInfo.arguments.contains("-seed-showcase") {
            text = PublicShowcaseFixture.liveTranscriptLines[index - 1]
        } else {
            text = isRemote
                ? String(
                    format: "History row %02d remains readable during live updates.",
                    index)
                : String(
                    format: "My local update %02d stays distinct while I browse earlier captions.",
                    index)
        }
        let language = if ProcessInfo.processInfo.arguments.contains("-seed-showcase") {
            "es"
        } else if simulateLiveApuntador, index == 2 {
            Locale.current.language.languageCode?.identifier ?? "en"
        } else {
            "en"
        }
        await request.callbacks.caption(TranscriptSegment(
            meetingID: request.meetingID,
            channel: isRemote ? .system : .microphone,
            text: text,
            language: language,
            startTime: start,
            endTime: start + (proactive ? 5 : 1),
            isFinal: true))
        try await Task.sleep(for: .milliseconds(20))
    }
}

private struct UITestInterviewAssistRuntime: StartRecordingRuntime {
    func prepare(
        preferences: StartRecordingPreferencesSnapshot
    ) async throws -> StartRecordingPreparedRuntime {
        StartRecordingPreparedRuntime(
            channels: [.microphone, .system],
            tappedMeetingApps: ["Meet"],
            liveTranscriptionAvailable: true)
    }

    func startCapture(
        _ request: StartRecordingCaptureRequest
    ) async throws -> any StartRecordingSession {
        request.callbacks.liveTranscription(.available)
        Task {
            do {
                try await Task.sleep(for: .milliseconds(350))
                let spanish = Locale.current.language.languageCode?.identifier == "es"
                let rows: [(AudioChannel, String, TimeInterval)] = spanish
                    ? [
                        (.microphone,
                         "Camila: Avisaría a la responsable de base de datos "
                            + "en cinco minutos y congelaría escrituras antes "
                            + "de reconstruir réplicas.",
                         44),
                        (.microphone,
                         "Camila: No desactivaría alertas ni esperaría treinta minutos antes de avisar.",
                         71),
                        (.system,
                         "¿Qué haría Camila primero durante el incidente?",
                         90)
                    ]
                    : [
                        (.microphone,
                         "Jordan: I would page the database owner within five "
                            + "minutes and freeze writes before rebuilding replicas.",
                         41),
                        (.microphone,
                         "Jordan: I would not disable alerts or wait thirty minutes before paging the owner.",
                         67),
                        (.system,
                         "What would Jordan do first during the database incident?",
                         90)
                    ]
                for (channel, text, timestamp) in rows {
                    await request.callbacks.caption(TranscriptSegment(
                        meetingID: request.meetingID,
                        channel: channel,
                        text: text,
                        language: spanish ? "es" : "en",
                        startTime: timestamp,
                        endTime: timestamp + 2,
                        isFinal: true))
                    try await Task.sleep(for: .milliseconds(80))
                }
            } catch {
                return
            }
        }
        return UITestSystemCaptureStallSession()
    }

    func cancelPreparation() async {}
    func scheduleIdleRelease() async {}
}

/// File-backed handshakes keep disposable UI fixtures deterministic even when
/// a hosted runner needs several seconds to snapshot the accessibility tree.
/// Production recording never sets these environment keys, so its scheduler
/// and timing remain untouched.
private enum UITestRuntimeSignal {
    /// An exhausted handshake throws so the fixture stops emitting instead of
    /// resuming on a timer — a silent fallback would reintroduce the exact
    /// race this handshake removes, just 30 seconds later.
    struct HandshakeTimedOut: Error {}

    static func mark(environmentKey: String) {
        guard let path = ProcessInfo.processInfo.environment[environmentKey] else {
            return
        }
        FileManager.default.createFile(atPath: path, contents: Data())
    }

    static func wait(
        forEnvironmentKey environmentKey: String,
        attempts: Int = 600
    ) async throws {
        guard let path = ProcessInfo.processInfo.environment[environmentKey] else {
            return
        }
        for _ in 0..<attempts {
            try Task.checkCancellation()
            if FileManager.default.fileExists(atPath: path) {
                return
            }
            try await Task.sleep(for: .milliseconds(50))
        }
        throw HandshakeTimedOut()
    }
}

@MainActor
private struct AppStartRecordingPreferences: StartRecordingPreferences {
    func startRecordingPreferences() async -> StartRecordingPreferencesSnapshot {
        let defaults = UserDefaults.standard
        let preferredInput = MicrophoneInputSelection.preferredIdentifier(defaults: defaults)
        let mode: StartRecordingCaptureMode
        switch defaults.string(forKey: "captureMode") {
        case "app": mode = .meetingApps
        case "system": mode = .system
        default: mode = .automatic
        }
        return StartRecordingPreferencesSnapshot(
            titleTemplate: defaults.string(forKey: "titleTemplate")
                ?? TitleTemplate.defaultTemplate,
            titleLocaleIdentifier: Locale.current.identifier,
            transcriptLanguage: MeetingLanguagePreferences.transcript(),
            vocabulary: LearnedVocabularyStore.mergedVocabulary(defaults: defaults),
            preferredInputDeviceID: preferredInput,
            captureMode: mode)
    }
}

@MainActor
private final class AppStartRecordingRuntime: StartRecordingRuntime {
    private struct Prepared {
        let microphone: MicrophoneSource
        let warmup: Task<Void, Never>
        let sources: [any AudioCaptureSource]
        let liveTap: MeetingAppDetector.LiveTapSelection?
        let liveTranscriptionRuntime: LiveTranscriptionRuntime?
    }

    private weak var services: AppServices?
    private let audioRoot: URL
    private var prepared: Prepared?

    init(services: AppServices, audioRoot: URL) {
        self.services = services
        self.audioRoot = audioRoot
    }

    func prepare(
        preferences: StartRecordingPreferencesSnapshot
    ) async throws -> StartRecordingPreparedRuntime {
        guard let services else { throw StartRecordingRuntimeError.preparationUnavailable }
        guard await services.authorizeMicrophoneForRecording() else {
            throw StartRecordingRuntimeError.preparationUnavailable
        }
        let microphoneID = MicrophoneInputSelection.resolve(
            preferences.preferredInputDeviceID).deviceIdentifier
        let liveTranscriptionRuntime = try services.acquireResidentLiveTranscriptionRuntime()
        let microphone = MicrophoneSource(
            deviceIdentifier: microphoneID,
            // A meeting recorder must be observational. Enabling AVAudioEngine
            // voice processing also changes the output node and can duck the
            // call or contend with the meeting app's own microphone processing.
            voiceProcessing: false)
        let warmup = Task { await microphone.warmUp() }

        var sources: [any AudioCaptureSource] = [microphone]
        var tappedMeetingApps: [String] = []
        let system = await makeSystemTapSource(mode: preferences.captureMode)
        sources.append(system.source)
        tappedMeetingApps = system.appNames
        prepared = Prepared(
            microphone: microphone,
            warmup: warmup,
            sources: sources,
            liveTap: system.live,
            liveTranscriptionRuntime: liveTranscriptionRuntime)
        return StartRecordingPreparedRuntime(
            channels: sources.map(\.channel),
            tappedMeetingApps: tappedMeetingApps,
            liveTranscriptionAvailable: liveTranscriptionRuntime != nil,
            microphone: StartRecordingMicrophone(isCallSafe: microphone.isCallSafe))
    }

    func startCapture(
        _ request: StartRecordingCaptureRequest
    ) async throws -> any StartRecordingSession {
        guard let prepared else {
            throw StartRecordingRuntimeError.preparationUnavailable
        }
        guard let services else {
            throw StartRecordingRuntimeError.preparationUnavailable
        }
        self.prepared = nil
        let voiceprintStore = services.voiceprintStore
        let active = AppStartRecordingSession(
            outputDirectory: audioRoot.appendingPathComponent(request.audioDirectory),
            microphone: prepared.microphone,
            sources: prepared.sources,
            liveTap: prepared.liveTap,
            liveTranscriptionRuntime: prepared.liveTranscriptionRuntime,
            transcriberLoader: { @MainActor [weak services] in
                guard let services else {
                    throw StartRecordingRuntimeError.preparationUnavailable
                }
                return try await services.acquireLiveTranscriptionRuntime()
            },
            telemetry: services.workloadTelemetry,
            voiceprintTask: Task.detached(priority: .utility) {
                try? voiceprintStore.load()
            })
        do {
            // Warm-up owns the same AVAudioEngine and restart queue as
            // capture. Do not install a tap while it may still be preparing
            // the graph on another task.
            await prepared.warmup.value
            try await active.start(request)
            return active
        } catch {
            await active.abortFailedStart()
            throw error
        }
    }

    func cancelPreparation() async {
        guard let prepared else { return }
        self.prepared = nil
        prepared.liveTranscriptionRuntime?.finish()
        prepared.warmup.cancel()
        await prepared.microphone.stop()
    }

    func scheduleIdleRelease() async {
        services?.scheduleRecordingEnginesRelease()
    }

    private func makeSystemTapSource(
        mode: StartRecordingCaptureMode
    ) async -> (source: ProcessTapSource, live: MeetingAppDetector.LiveTapSelection?, appNames: [String]) {
        let useAppTap: Bool
        switch mode {
        case .meetingApps: useAppTap = true
        case .system: useAppTap = false
        case .automatic: useAppTap = AudioDeviceCatalog.defaultOutputIsBluetooth()
        }
        guard useAppTap else { return (ProcessTapSource(processIDs: []), nil, []) }
        let selection = await MeetingAppDetector.currentTapSelection()
        let tap = MeetingAppDetector.tapSource(for: selection)
        return (tap.source, tap.live, selection.appNames)
    }
}

private actor AppStartRecordingSession: StartRecordingSession {
    typealias TranscriberLoader = LiveTranscriptionAttacher.Loader

    private let recordingSession: RecordingSession
    private let microphone: MicrophoneSource
    private let sources: [any AudioCaptureSource]
    private let liveTap: MeetingAppDetector.LiveTapSelection?
    private var initialLiveTranscriptionRuntime: LiveTranscriptionRuntime?
    private let transcriberLoader: TranscriberLoader
    private let telemetry: ResourceWorkloadTelemetry
    private let voiceprintTask: Task<Voiceprint?, Never>
    private var liveAttacher: LiveTranscriptionAttacher?
    private var stoppedCapture: StopRecordingCapture?

    init(
        outputDirectory: URL,
        microphone: MicrophoneSource,
        sources: [any AudioCaptureSource],
        liveTap: MeetingAppDetector.LiveTapSelection?,
        liveTranscriptionRuntime: LiveTranscriptionRuntime?,
        transcriberLoader: @escaping TranscriberLoader,
        telemetry: ResourceWorkloadTelemetry,
        voiceprintTask: Task<Voiceprint?, Never>
    ) {
        recordingSession = RecordingSession(outputDirectory: outputDirectory)
        self.microphone = microphone
        self.sources = sources
        self.liveTap = liveTap
        initialLiveTranscriptionRuntime = liveTranscriptionRuntime
        self.transcriberLoader = transcriberLoader
        self.telemetry = telemetry
        self.voiceprintTask = voiceprintTask
    }

    func start(_ request: StartRecordingCaptureRequest) async throws {
        let initialRuntime = initialLiveTranscriptionRuntime
        initialLiveTranscriptionRuntime = nil
        let attacher = LiveTranscriptionAttacher(
            channels: sources.map(\.channel),
            hints: TranscriptionHints(
                language: request.languageHint,
                vocabulary: request.vocabulary,
                meetingID: request.meetingID),
            callbacks: request.callbacks,
            initialRuntime: initialRuntime,
            telemetry: telemetry)
        liveAttacher = attacher
        let liveFeeds = attacher.feeds
        let chunk = request.callbacks.chunk
        let level = request.callbacks.level
        do {
            try await recordingSession.start(sources: sources) { audio in
                liveFeeds.yield(audio)
                chunk(audio)
            } onLevel: { sample in
                level(sample)
            } onHealthEvent: { event in
                request.callbacks.health(event)
            }
            await attacher.recordingDidStart(loader: transcriberLoader)
        } catch {
            _ = await finishLiveStreams()
            throw error
        }
    }

    func stop() async -> StopRecordingCapture {
        if let stoppedCapture { return stoppedCapture }
        let summary = await recordingSession.stop()
        let transcriptRequiresRecovery = await finishLiveStreams()
        let capture = StopRecordingCapture(
            summary,
            transcriptRequiresRecovery: transcriptRequiresRecovery)
        stoppedCapture = capture
        return capture
    }

    func voiceprint() async -> Voiceprint? {
        await voiceprintTask.value
    }

    func cancelVoiceprintRead() async {
        voiceprintTask.cancel()
    }

    nonisolated func setMicrophoneNameHandler(_ handler: @escaping @Sendable (String?) -> Void) {
        microphone.setDeviceNameHandler(handler)
    }

    nonisolated func setTappedMeetingAppsHandler(_ handler: @escaping @Sendable ([String]) -> Void) {
        liveTap?.setHandler(handler)
    }

    nonisolated func setMicrophoneMuted(_ value: Bool) {
        microphone.setMuted(value)
    }

    func switchSystemCaptureToGlobal() async {
        // Decided now, not at Start: a chat app may have joined a call since.
        let excluded = MeetingAppDetector.globalExclusions(
            for: await MeetingAppDetector.currentTapSelection(admitted: liveTap?.tappedBundleIDs ?? []))
        for case let tap as ProcessTapSource in sources {
            await tap.switchToGlobalCapture(excluding: excluded)
        }
    }

    func abortFailedStart() async {
        _ = await finishLiveStreams()
        voiceprintTask.cancel()
        await microphone.stop()
    }

    private func finishLiveStreams() async -> Bool {
        guard let liveAttacher else {
            let runtime = initialLiveTranscriptionRuntime
            initialLiveTranscriptionRuntime = nil
            await runtime?.finish()
            return runtime == nil
        }
        self.liveAttacher = nil
        return await liveAttacher.finish()
    }
}
