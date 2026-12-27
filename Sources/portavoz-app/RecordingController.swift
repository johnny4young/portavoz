// Recording lifecycle mutations remain private to this type and its same-file
// extensions. Splitting the remainder solely for a line-count rule would expose
// capture state across files and weaken those invariants.
// swiftlint:disable file_length

import ApplicationKit
import DiarizationKit
import Foundation
import IntegrationsKit
import IntelligenceKit
import Observation
import PortavozCore
import StorageKit
import SwiftUI
import TranscriptionKit

/// Drives one recording end to end: capture (mic + system tap) → live
/// captions → on stop, diarization + attribution + persistence + summary.
/// The whole meeting pipeline, in the order the Kits were built.
@MainActor
@Observable
final class RecordingController {
    private(set) var phase: RecordingPhase = .idle {
        didSet {
            processActivity.update(for: phase)
            if phase != .recording {
                AppCallEndedNotification.withdraw()
                captureFacts.stopFollowing()
                tappedApps.stopFollowing()
            }
            services?.recordingPhaseDidChange(phase)
        }
    }
    @ObservationIgnored private let processActivity = RecordingProcessActivity()
    private(set) var failureContext: RecordingFailureContext?
    private(set) var captions: [TranscriptSegment] = [] {
        didSet {
            liveVoices.requestRefresh()
            captureFacts.sample(captions)
        }
    }
    /// Apple Speech revisions are presentation only until finalized. They
    /// cannot feed summaries, translation, assistance, or Stop persistence.
    private(set) var speechVolatileByChannel: [AudioChannel: TranscriptSegment] = [:]
    private(set) var startedAt = Date()
    /// Rolling on-device summary, refreshed from evidence at a ≥40 s cadence.
    private(set) var liveSummary: String?
    /// On-demand "catch me up" recap of the last few minutes (pull, never
    /// pushed). Distinct from the rolling summary: it answers "what did I
    /// just miss", not "what is this meeting about". Owns its own state.
    let catchUp = RecordingCatchUpModel()

    /// Pre-meeting objectives with live check-off. The checklist
    /// is durably acknowledged; only the automatic pass on the summary cycle is
    /// Apuntador work and respects that opt-in.
    let objectives = RecordingObjectivesModel()

    /// On-demand next-question suggestion: sibling of catch-up,
    /// with the still-pending objectives riding along so a suggestion can
    /// steer back to what the meeting set out to do.
    let nextQuestion = RecordingNextQuestionModel()

    /// Explicit interview mode: deterministic current-question detection and
    /// pull-only answers grounded in exact earlier live-caption evidence.
    let interviewAssist = RecordingInterviewAssistModel()
    /// Live voices, turns and note/question ticks, refreshed when their inputs
    /// change and on microphone speech flips (never per level sample).
    let liveVoices = RecordingLiveVoicesModel()
    /// The footer's input, call-safe capture and language.
    let captureFacts = RecordingCaptureFactsModel()
    /// Explicit per-recording proactive help. Its deterministic cards are
    /// source-closed, inert, throttled, and independently pausable.
    let proactiveAssist = RecordingProactiveAssistModel()
    let liveSignals: RecordingProactiveSignalModel
    /// The user's notes during the meeting (D28): intent for the summary.
    /// Notes enter summary input only after their canonical rows commit.
    private(set) var contextItems: [ContextItem] = [] {
        didSet { liveVoices.requestRefresh() }
    }
    /// Editor input outlives view reconstruction but is not submitted context.
    var drafts = RecordingDrafts()
    /// Selected assist tab outlives browsing away to another meeting during capture.
    var selectedAssistTab: RecordingAssistTab = .companion
    let inputPersistence = RecordingInputPersistence()
    private var pendingInputStop: (capture: StopRecordingCapture, voiceprint: Voiceprint?)?
    var hasPendingInputStop: Bool { pendingInputStop != nil }
    var recordingInputWriter: PersistRecordingInput? { services?.recordingInputWriter }
    /// Companion answer cards (D26), newest last. Opt-in per recording.
    private(set) var companionCards: [CompanionCard] = [] {
        didSet { liveVoices.requestRefresh() }
    }
    private var companionArtifactsByCardID: [UUID: CompanionGenerationArtifact] = [:]
    private var companionTerminalRuns: [GenerationRun] = []
    let liveTranslationWakeHub = LiveTranslationWakeHub()
    @ObservationIgnored private let defaults: UserDefaults
    var companionEnabled: Bool {
        didSet {
            if companionEnabled, !oldValue, !admitsPro(.liveApuntador) {
                companionEnabled = false
                return
            }
            defaults.set(companionEnabled, forKey: "companionEnabled")
            // The toggle is available during a recording. Enabling it while a
            // remote row is already open must start that row's silence clock;
            // disabling it must cancel any pending speculative detection.
            if !companionEnabled {
                cancelCompanionGeneration()
                liveSignals.dismiss()
            }
            armTurnEndpointDeadline()
        }
    }
    /// Live caption translations by segment id (M6, Translation framework).
    var translations: [UUID: String] = [:]
    /// Exact source revision that produced each visible translation. The last
    /// caption keeps a stable ID while it grows, so ID-only bookkeeping would
    /// strand a stale partial translation until another speaker started.
    var translatedSourceTexts: [UUID: String] = [:]
    /// BCP-47 target for live translation; nil = off. Changing it clears the
    /// download-gate flags so the new pair is re-checked from scratch.
    var translationTarget: String? {
        didSet {
            guard translationTarget != oldValue else { return }
            if oldValue == nil, !admitsPro(.liveTranslation) {
                translationTarget = nil
                return
            }
            translations.removeAll()
            translatedSourceTexts.removeAll()
            unsupportedTranslationRowIDs.removeAll()
            hasUnsupportedTranslationRows = false
            translationSource = nil
            translationDownloadApproved = false
            translationState = translationTarget == nil ? .off
                : (liveTranscriptState == .available ? .ready : .waitingForTranscript)
            liveTranslationWakeHub.signal()
        }
    }
    /// The selected translation pair isn't installed yet — set by the live
    /// translation loop when it declines to auto-trigger Apple's download
    /// sheet mid-meeting. Drives the dismissable "download to translate" banner.
    var translationState = LiveTranslationState.off
    /// Explicit source lane currently owned by Apple Translation. A concrete
    /// source prevents the framework from presenting its repeated
    /// auto-detection sheet for short or mixed-language turns.
    var translationSource: String?
    /// Closed rows whose explicit pair is unsupported remain in their spoken
    /// language but count as handled so they cannot starve later lanes.
    var unsupportedTranslationRowIDs: Set<UUID> = []
    var hasUnsupportedTranslationRows = false
    var liveTranslationHandledIDs: Set<UUID> {
        Set(translations.keys).union(unsupportedTranslationRowIDs)
    }
    /// The user tapped "Download" on that banner: only then does the loop
    /// call `prepareTranslation()` (the deliberate, expected download sheet)
    /// so the assets are fetched without ever interrupting the meeting on its own.
    var translationDownloadApproved = false {
        didSet {
            guard translationDownloadApproved != oldValue else { return }
            liveTranslationWakeHub.signal()
        }
    }

    /// Live mic input level (0…1, smoothed peak) for the on-screen meter, and
    /// a "your voice is coming in low/far" flag — once enough VOICED audio
    /// shows the level is weak (the far-field built-in mic), not just silence.
    /// Field finding jul 2026: the built-in mic captured the user at ≤ -45 dBFS.
    private(set) var micLevel: Float = 0
    private(set) var micLevelLow = false

    /// Whether YOUR mic is muted FOR PORTAVOZ (not the system input) — the
    /// meeting app keeps its own mic; Portavoz records silence on your channel.
    private(set) var micMuted = false

    /// RMS of the system (incoming) channel, smoothed. Stays near zero when
    /// the other participants' audio isn't being captured (field bug jul 2026:
    /// AirPods output switch left the system tap silent → only the mic).
    private var hasSystemLevelSamples = false
    /// Sustained near-silence on the system channel — likely a call whose
    /// incoming audio isn't reaching the tap (or an in-person meeting, which
    /// the dismissable banner lets you wave off).
    private(set) var systemAudioMissing = false
    private(set) var suggestsGlobalCapture = false
    /// Repeated full-scale incoming chunks indicate a hard-limited signal that
    /// can lower live-ASR accuracy. This is presentation evidence only: capture
    /// stays raw and no sample is attenuated or rewritten.
    private(set) var systemAudioClipping = false
    /// The remote side went quiet after being heard; asking, then stopping.
    private(set) var callEnd: CallEndDetector.State = .listening
    @ObservationIgnored private let tappedApps = RecordingTappedAppsModel()
    /// Non-empty when this recording taps meeting apps by process (Bluetooth
    /// output) instead of the global device output — the AirPods-HFP workaround.
    /// Names the apps being captured for the on-screen note.
    var tappedMeetingApps: [String] { tappedApps.apps }
    /// Audio capture is already active, but this meeting started before the
    /// verified live model was ready. Stop will recover the complete transcript
    /// from finalized audio through the durable worker.
    private(set) var liveTranscriptState = LiveTranscriptState.idle
    private(set) var systemCaptureHealth = RecordingSystemCaptureHealth.healthy
    private(set) var microphoneCaptureHealth = RecordingSystemCaptureHealth.healthy
    private(set) var diskFullDetected = false
    /// Pro features left on that this recording's start turned off; the recording says so once.
    var proFeaturesTurnedOffAtStart: [ProFeature] = []
    var lowDiskSpaceMinutes: Int?
    var microphoneCaptureFailed: Bool {
        microphoneCaptureHealth == .failed
    }
    var captureHealthGeneration = UUID()
    private var systemRecoveryNoticeTask: Task<Void, Never>?
    private var microphoneRecoveryNoticeTask: Task<Void, Never>?
    var diskSpaceMonitorTask: Task<Void, Never>?

    /// Live speaker hints (field ask jul 2026: two remote voices back to back
    /// merged into one "Them" row). A DEDICATED diarizer instance — the
    /// SpeakerManager is per session (spec 03), so the batch pass at stop
    /// stays uncontaminated — consumes the system channel in 10 s windows;
    /// as turns arrive, closed rows get split per voice and labeled S1/S2
    /// (or "Me" through the voiceprint). Best-effort: if the models fail to
    /// load, captions simply stay "Them" as before.
    private(set) var liveSpeakerLabels: [UUID: String] = [:] {
        didSet { liveVoices.requestRefresh() }
    }
    /// A new turn can name the open row even when no closed row changes.
    private var liveTurns: [SpeakerTurn] = [] {
        didSet { liveVoices.requestRefresh() }
    }
    private var liveDiarizerTask: Task<Void, Never>?
    private var liveDiarizerFeed: AsyncStream<AudioChunk>.Continuation?
    private var liveDiarizerStream: AsyncStream<AudioChunk>?
    private var levelRelay: RecordingLevelRelay?
    /// One active Apuntador generation plus one latest pending candidate.
    /// Internal so the detection extension owns submission and cancellation.
    var companionWorkCoordinator: LiveCompanionWorkCoordinator?

    private let coalescer = CaptionCoalescer()
    private var session: (any StartRecordingSession)?
    /// One signal-driven rolling-summary worker with one pending refresh.
    private var liveSummaryWorkCoordinator: LiveSummaryWorkCoordinator?
    /// Identity cursor rather than an array offset: live diarization can split
    /// one closed row into several stable rows. An offset can then skip a new
    /// piece or replay unrelated content, while IDs admit exactly unseen rows.
    private(set) var summarizedCaptionIDs: Set<UUID> = []
    /// Always-available extractive authority for the rolling summary. Optional
    /// local models can refine its Markdown but never own this source cursor.
    private(set) var liveSummaryCheckpoint: DeterministicLiveSummaryCheckpoint?
    private(set) var liveSummaryIsExtractive = false
    private(set) var liveSummaryRefinedExtractCount = 0
    /// Every destructive invalidation advances this fence (reset, echo removal,
    /// summarized row mutation, or note deletion). Ordinary forward speech does
    /// not bump it so in-flight model refinements can publish cleanly.
    private(set) var liveSummarySourceRevision = 0
    private(set) var meetingID = MeetingID()
    /// Every live Pro feature asks here, whichever control turned it on.
    @ObservationIgnored weak var proAccess: (any ProAccessGate)?
    // Internal (not private) so the companion-detection extension file
    // can read it; still write-protected by convention.
    private(set) weak var services: AppServices?
    fileprivate var audioRelative = ""

    /// Durable aggregate created before capture starts. It remains the source
    /// of lifecycle truth while the existing controller is incrementally
    /// strangled behind ApplicationKit use cases (Band 1 before Band 2).
    private var recordingShell: Meeting?
    /// Asset reservations written with the shell. Playback still reads the
    /// legacy meeting directory; later Band 1 slices finalize this metadata.
    private var reservedAssets: [AudioAsset] = []
    // Open-row tracking and the D138 endpointer state are driven from the
    // companion-detection extension file, so they stay internal rather than
    // private.
    /// id of the newest caption row — when it changes, the PREVIOUS row
    /// just closed and becomes a companion candidate.
    var lastOpenRowID: UUID?
    /// D138: the silence deadline that treats the open remote row as a
    /// finished turn, and the receipt of the last speculative detection.
    var turnEndpointTask: Task<Void, Never>?
    var speculativeTurnMark: SpeculativeTurnMark?
    @ObservationIgnored var liveWindowSync = RecordingLiveWindowSyncState()

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        liveSignals = RecordingProactiveSignalModel(defaults: defaults)
        companionEnabled = defaults.bool(forKey: "companionEnabled")
        liveVoices.connect { [weak self] in self?.liveVoiceSource() }
    }

    /// Returns the shared session to `.idle` once a finished recording has
    /// been handed off to its detail view. The controller is a singleton, so
    /// without this the next "New recording" leaves it stuck in
    /// `.done(previousID)`: `start()` bails on its `phase == .idle` guard and
    /// the recording view immediately re-routes to the previous meeting. Also
    /// drops EVERY piece of transient live state so a new recording never
    /// flashes the last one's captions, live summary, or Companion cards
    /// before `start()` gets to reset them.
    func readyForNextSession() {
        guard case .done = phase else { return }
        phase = .idle
        captions = []
        translations = [:]
        translatedSourceTexts = [:]
        unsupportedTranslationRowIDs = []
        hasUnsupportedTranslationRows = false
        resetLiveSummaryState(advanceRevision: true)
        companionCards = []
        companionArtifactsByCardID = [:]
        companionTerminalRuns = []
        proactiveAssist.reset()
        liveSignals.reset()
        liveVoices.reset()
        contextItems = []
        drafts = RecordingDrafts()
        selectedAssistTab = .companion
        cancelLiveSummaryWork()
        cancelCompanionGeneration()
        lastOpenRowID = nil
        turnEndpointTask?.cancel()
        turnEndpointTask = nil
        stopDiskSpaceMonitoring()
        speculativeTurnMark = nil
        recordingShell = nil
        reservedAssets = []
        failureContext = nil
        cancelLiveWindowSync(clearingStore: false)
    }

    /// Enters the application-owned recording-start workflow. Concrete audio
    /// sources and live transcription feeds stay behind its private runtime;
    /// this controller receives only callbacks and a typed active session.
    func start(services: AppServices, event: UpcomingEvent? = nil) async {
        // The root mover raises this MainActor-owned admission fence before
        // its first await and holds it through commit/rollback. There is no
        // suspension between this check and publishing `.preparing` below,
        // which the mover's activity gate rejects in the opposite ordering.
        guard !services.audioImports.storageMoveActive else { return }
        // A finished session must never block a hotkey/menu-bar start while
        // its previous detail remains open.
        if case .done = phase { phase = .idle }
        guard canStart(services: services) else { return }

        resetForRecordingStart()
        liveSignals.eventEndDate = event?.endDate
        self.services = services
        phase = .preparing
        let (diarizerStream, diarizerFeed) = AsyncStream.makeStream(
            of: AudioChunk.self,
            bufferingPolicy: .bufferingNewest(
                BoundedLiveAudioFeeds.defaultCapacity(for: .system)))
        let levelRelay = RecordingLevelRelay { [weak self] snapshot in
            self?.applyRecordingLevels(snapshot)
        }
        self.levelRelay = levelRelay
        let callbacks = StartRecordingLiveCallbacks(
            caption: { [weak self] segment in
                await self?.receiveLiveCaption(segment)
            },
            chunk: { chunk in
                if chunk.channel == .system {
                    diarizerFeed.yield(chunk)
                }
            },
            level: { levelRelay.submit($0) },
            health: captureHealthCallback(),
            liveTranscription: { [weak self] event in
                Task { @MainActor in self?.receiveLiveTranscription(event) }
            })
        let result = await services.startRecording.execute(StartRecordingRequest(
            event: event,
            callbacks: callbacks))
        applyStartRecordingResult(
            result,
            diarizerStream: diarizerStream,
            diarizerFeed: diarizerFeed,
            services: services)
    }

    private func resetForRecordingStart() {
        cancelLiveSummaryWork()
        catchUp.dismiss()
        nextQuestion.dismiss()
        interviewAssist.reset()
        proactiveAssist.reset()
        liveSignals.reset()
        objectives.reset()
        liveVoices.reset()
        liveDiarizerFeed?.finish()
        liveDiarizerTask?.cancel()
        levelRelay?.cancel()
        levelRelay = nil
        updateCallEnd(.listening)
        liveDiarizerFeed = nil
        liveDiarizerStream = nil
        liveDiarizerTask = nil
        session = nil
        recordingShell = nil
        reservedAssets = []
        captions = []
        speechVolatileByChannel = [:]
        translations = [:]
        translatedSourceTexts = [:]
        unsupportedTranslationRowIDs = []
        hasUnsupportedTranslationRows = false
        resetLiveSummaryState(advanceRevision: false)
        summarizedCaptionIDs = []
        companionCards = []
        companionArtifactsByCardID = [:]
        companionTerminalRuns = []
        contextItems = []
        drafts = RecordingDrafts()
        selectedAssistTab = .companion
        cancelCompanionGeneration()
        lastOpenRowID = nil
        turnEndpointTask?.cancel()
        turnEndpointTask = nil
        speculativeTurnMark = nil
        resetCaptureHealthAndDiskSpace()
        liveTurns = []
        liveSpeakerLabels = [:]
        tappedApps.clear()
        liveTranscriptState = .idle
        translationSource = nil
        translationDownloadApproved = false
        translationState = translationTarget == nil ? .off : .waitingForTranscript
        micMuted = false
        failureContext = nil
    }

    private func applyStartRecordingResult(
        _ result: StartRecordingResult,
        diarizerStream: AsyncStream<AudioChunk>,
        diarizerFeed: AsyncStream<AudioChunk>.Continuation,
        services: AppServices
    ) {
        switch result {
        case .started(let commit):
            let reservation = commit.reservation
            meetingID = reservation.meeting.id
            audioRelative = reservation.meeting.audioDirectory ?? ""
            startedAt = reservation.meeting.startedAt
            recordingShell = reservation.meeting
            reservedAssets = reservation.assets
            tappedApps.apply(commit.tappedMeetingApps, session: commit.session)
            captureFacts.apply(
                microphone: commit.microphone, language: commit.transcriptLanguage, session: commit.session)
            session = commit.session
            services.requestSearchReconciliation()
            liveDiarizerFeed = diarizerFeed
            liveDiarizerStream = diarizerStream
            if liveTranscriptState == .idle {
                liveTranscriptState = commit.liveTranscriptionAvailable
                    ? .available : .preparing
            }
            if liveTranscriptState == .available {
                startLiveDiarizationIfReady()
            } else if liveTranscriptState == .failed {
                liveDiarizerFeed?.finish()
            }
            phase = .recording
            enforceProFeaturesForNewMeeting()
            if !services.usesTemporaryMeetingStore {
                startDiskSpaceMonitoring(
                    directory: services.audioRoot,
                    channelCount: reservation.assets.count)
            }
            activateCompanionDetectionAfterRecordingStart()
            startRollingSummaryIfAvailable()
            scheduleLiveWindowSyncIfNeeded(immediate: true)
        case .preparationFailed(let failure):
            diarizerFeed.finish()
            levelRelay?.cancel()
            self.levelRelay = nil
            presentStartFailure(failure)
        case .captureFailed(let failure, let reservation, let invalidations):
            diarizerFeed.finish()
            levelRelay?.cancel()
            self.levelRelay = nil
            recordingShell = reservation?.meeting
            reservedAssets = reservation?.assets ?? []
            if invalidations > 0 { services.requestSearchReconciliation() }
            presentStartFailure(failure)
        }
    }

    private func resetLiveSummaryState(advanceRevision: Bool) {
        liveSummary = nil
        liveSummaryIsExtractive = false
        liveSummaryRefinedExtractCount = 0
        liveSummaryCheckpoint = nil
        if advanceRevision {
            liveSummarySourceRevision &+= 1
        } else {
            liveSummarySourceRevision = 0
        }
    }

    private func startRollingSummaryIfAvailable() {
        // The deterministic checkpoint works on every supported macOS
        // version. Optional local models refine it but never gate capture.
        requestLiveSummaryRefresh()
    }

    /// Loads a session-dedicated diarizer and consumes system-channel audio in
    /// 10 s windows. Inference runs on the diarizer's own actor (~14 MB models,
    /// milliseconds per window — never competes with Parakeet's live lane); the
    /// loop body only mutates state on the MainActor. On load failure the feed
    /// is finished so a meeting's worth of chunks never buffers for nothing.
    private func startLiveDiarization(
        consuming stream: AsyncStream<AudioChunk>,
        session: any StartRecordingSession
    ) {
        liveDiarizerTask = Task { [weak self] in
            guard let self else { return }
            let voiceprint = await session.voiceprint()
            guard
                let services = self.services,
                let runtime = try? await services.acquireDiarizationRuntime(
                    workloadClass: .liveInteractive)
            else {
                self.liveDiarizerFeed?.finish()
                return
            }
            defer {
                _ = services.finishDiarizationRuntime(runtime)
                services.scheduleRecordingEnginesRelease()
            }
            let diarizer = services.makeDiarizer(
                from: runtime,
                voiceprint: voiceprint)
            do {
                for try await turn in diarizer.diarize(stream) {
                    self.receiveLiveSpeakerTurn(turn)
                }
            } catch {
                // Live hints are best-effort; the batch pass at stop is the truth.
            }
        }
    }

    // MARK: - Companion (D26)

    /// Card state stays private to this file; the detection extension hands
    /// its outcome here.
    func recordCompanionOutcome(
        _ result: CompanionGenerationResult,
        sourceMeetingID: MeetingID
    ) {
        guard phase == .recording, meetingID == sourceMeetingID else { return }
        switch result {
        case .artifact(let artifact):
            switch CompanionCardAdmission.decision(
                existing: companionCards,
                candidate: artifact.card
            ) {
            case .append:
                companionCards.append(artifact.card)
                companionArtifactsByCardID[artifact.card.id] = artifact
            case .replace(let index):
                let replacedID = companionCards[index].id
                companionCards[index] = artifact.card
                companionArtifactsByCardID[replacedID] = nil
                companionArtifactsByCardID[artifact.card.id] = artifact
            case .reject:
                break
            }
        case .terminal(let run):
            companionTerminalRuns.append(run)
        case .noAttempt, .noArtifact, .unavailable:
            break
        }
    }
}

extension RecordingController {
    /// Marks the displayed live summary dirty after a destructive edit (echo
    /// removal, summarized-row change, or deleted note) so the next cleaned
    /// checkpoint or refinement can replace stale content without freezing.
    func invalidateLiveSummarySource() {
        liveSummarySourceRevision &+= 1
        liveSummaryIsExtractive = true
        liveSummaryRefinedExtractCount = 0
        liveSummaryCheckpoint = nil
        summarizedCaptionIDs.removeAll()
        if phase == .recording {
            requestLiveSummaryRefresh()
        }
    }

    func requestLiveSummaryRefresh() {
        // Do not bump `liveSummarySourceRevision` on ordinary forward speech:
        // that revision fences destructive invalidations (echo removal, reset,
        // note deletion) so in-flight model refinements can still land while
        // the meeting continues speaking.
        liveSummaryCoordinator().request()
    }

    func cancelLiveSummaryWork() {
        liveSummaryWorkCoordinator?.cancel()
    }

    private var isFailed: Bool {
        if case .failed = phase { return true }
        return false
    }

    private func presentStartFailure(_ failure: StartRecordingFailure) {
        let message: String
        let recovery: RecordingFailureRecovery
        // Catalog keys stay intact so extraction and lookup remain exact.
        // swiftlint:disable line_length
        switch failure {
        case .preparationUnavailable:
            message = L10n.text(
                "Portavoz could not prepare the recording devices. Check permissions and try again.")
            recovery = .retry
        case .reservationUnavailable:
            message = L10n.text(
                "Portavoz could not create a safe local recording. Try again; no audio was started.")
            recovery = .retry
        case .captureUnavailable:
            message = L10n.text(
                "Audio capture could not start. Check microphone and system audio permissions, then try again.")
            recovery = .retry
        case .captureRecoveryPreserved:
            message = L10n.text(
                "Audio capture could not start, but any partial audio was preserved in the Library.")
            recovery = .library
        case .captureRecoveryFailed:
            message = L10n.text(
                "Audio capture could not start and Portavoz could not verify its local recovery state. Open support diagnostics before quitting.")
            recovery = .supportDiagnostics
        }
        // swiftlint:enable line_length
        presentFailure(
            message,
            code: failure.code,
            category: failure.category,
            recovery: recovery)
    }
}

extension RecordingController {
    func receiveLiveCaption(_ segment: TranscriptSegment) {
        meetingID = segment.meetingID
        // Digital silence on a system tap can make a model invent speech.
        if segment.channel == .system, systemAudioMissing {
            speechVolatileByChannel.removeValue(forKey: .system)
            return
        }
        if segment.liveUpdateMode == .tokenPreview, segment.text.isEmpty {
            speechVolatileByChannel.removeValue(forKey: segment.channel)
            return
        }
        if segment.liveUpdateMode == .tokenDelta || segment.liveUpdateMode == .tokenContinuation,
           speechVolatileByChannel[segment.channel]?.liveUpdateMode == .tokenPreview {
            speechVolatileByChannel.removeValue(forKey: segment.channel)
        }
        // Barely used/far-field mic channels produce stray low-confidence text.
        // Committed tokens that continue an open row are speech, not isolated junk.
        let continuesRow = segment.liveUpdateMode == .tokenContinuation
            || (segment.liveUpdateMode == .tokenDelta && coalescer.extendsOpenRow(segment, in: captions))
        if segment.channel == .microphone, !continuesRow,
            TranscriptNoiseFilter.isLikelyNoise(
                text: segment.text,
                confidence: segment.confidence,
                allowsTokenFragments: segment.liveUpdateMode == .tokenDelta
                    || segment.liveUpdateMode == .tokenContinuation
                    || segment.liveUpdateMode == .tokenPreview) {
            speechVolatileByChannel.removeValue(forKey: .microphone)
            return
        }
        if segment.liveUpdateMode == .tokenPreview {
            speechVolatileByChannel[segment.channel] = segment
            return
        }
        if segment.liveUpdateMode == .rangeRevision,
           !RecordingSpeechPreview.admit(segment, into: &speechVolatileByChannel) {
            return
        }
        let previousCount = captions.count
        let previousTailID = captions.last?.id
        let earliestInvalidated = coalescer.apply(segment, to: &captions)
        reconcileLiveConsumersAfterCaptionUpdate(
            earliestInvalidated: earliestInvalidated,
            previousCount: previousCount,
            previousTailID: previousTailID)
        interviewAssist.observe(captions: captions)
        services?.liveAssistUITestFixture?.receiveCaption(in: self)
        services?.liveAssistUITestFixture?.receiveLiveVoice(in: self)
        detectClosedRow()
        armTurnEndpointDeadline()
        liveTranslationWakeHub.signal()
        scheduleLiveWindowSyncIfNeeded()
    }

    /// Keeps live translation, rolling summary, and live speaker labels aligned
    /// when microphone-echo replacement removes the tail row or reopens and
    /// extends the preceding remote row (D545).
    private func reconcileLiveConsumersAfterCaptionUpdate(
        earliestInvalidated: Int?,
        previousCount: Int,
        previousTailID: UUID?
    ) {
        var removedEchoTail = false
        if let previousTailID, captions.last?.id != previousTailID,
           !captions.contains(where: { $0.id == previousTailID }) {
            removedEchoTail = true
            translations.removeValue(forKey: previousTailID)
            translatedSourceTexts.removeValue(forKey: previousTailID)
            unsupportedTranslationRowIDs.remove(previousTailID)
            summarizedCaptionIDs.remove(previousTailID)
            liveSpeakerLabels.removeValue(forKey: previousTailID)
        }
        guard let earliestInvalidated,
              earliestInvalidated < previousCount,
              captions.indices.contains(earliestInvalidated)
        else {
            if removedEchoTail {
                invalidateLiveSummarySource()
            }
            return
        }
        let mutatedID = captions[earliestInvalidated].id
        unsupportedTranslationRowIDs.remove(mutatedID)
        let wasSummarized = summarizedCaptionIDs.remove(mutatedID) != nil
        if removedEchoTail || wasSummarized {
            invalidateLiveSummarySource()
        }
    }

    var translationNeedsDownload: Bool { translationState == .needsDownload }
    var liveTranscriptDeferred: Bool { liveTranscriptState == .preparing }

    /// Closes the platform session before crossing the durable application
    /// boundary. This controller only maps typed results into presentation.
    func stop(services: AppServices) async {
        guard phase == .recording, let session else { return }
        speechVolatileByChannel = [:]
        levelRelay?.cancel()
        levelRelay = nil
        updateCallEnd(.listening)
        catchUp.dismiss()
        nextQuestion.dismiss()
        interviewAssist.reset()
        proactiveAssist.reset()
        // Stop re-attributes the whole meeting; live voices end here.
        liveVoices.reset()
        cancelLiveSummaryWork()
        cancelCompanionGeneration()
        turnEndpointTask?.cancel()
        turnEndpointTask = nil
        stopDiskSpaceMonitoring()
        cancelLiveWindowSync(clearingStore: true)
        phase = .processing(L10n.text("Closing the recording…"))

        let capture = await session.stop()
        micMuted = false
        // Live hints end here — the durable workflow re-attributes everything.
        liveDiarizerFeed?.finish()
        (liveDiarizerFeed, liveDiarizerStream) = (nil, nil)
        liveDiarizerTask?.cancel()
        liveDiarizerTask = nil
        self.session = nil

        var voiceprint: Voiceprint?
        if !capture.publishedFiles.isEmpty, !captions.isEmpty {
            voiceprint = await session.voiceprint()
            phase = .processing(L10n.text("Saving…"))
        }

        await session.cancelVoiceprintRead()
        pendingInputStop = (capture, voiceprint)
        await completePendingInputStop(services: services)
    }

    func retryRecordingInput() async {
        inputPersistence.retry()
        guard let services else { return }
        await completePendingInputStop(services: services)
    }

    func discardRecordingInput() async {
        inputPersistence.discardFailedChange()
        guard let services else { return }
        await completePendingInputStop(services: services)
    }

    private func completePendingInputStop(services: AppServices) async {
        await inputPersistence.drain()
        guard let pending = pendingInputStop else { return }
        guard !inputPersistence.hasFailure else {
            phase = .failed(L10n.text("Your recording has stopped. Save or discard the unsaved change to continue."))
            return
        }
        pendingInputStop = nil
        phase = .processing(L10n.text("Saving…"))
        let result = await services.stopRecording.execute(StopRecordingRequest(
            recordingShell: recordingShell,
            reservedAssets: reservedAssets,
            captions: captions,
            contextItems: contextItems
                + objectives.contextItems(meetingID: meetingID),
            companionCards: companionCards,
            companionArtifacts: companionCards.compactMap {
                companionArtifactsByCardID[$0.id]
            },
            companionTerminalRuns: companionTerminalRuns,
            capture: pending.capture,
            voiceprint: pending.voiceprint,
            vocabularyCorrections: LearnedVocabularyStore.load(),
            glossaryEntries: LearnedVocabularyStore.loadGlossaryEntries()))
        applyStopRecordingResult(result, services: services)
    }

    private func applyStopRecordingResult(
        _ result: StopRecordingResult,
        services: AppServices
    ) {
        switch result {
        case .completed(let commit):
            adoptStopRecordingCommit(commit, services: services)
            // UI handoff never waits for derived diarization or summary work.
            phase = .done(commit.meeting.id)
        case .audioRecoveryPreserved(let commit), .failedCapturePreserved(let commit):
            adoptStopRecordingCommit(commit, services: services)
            presentCaptureRecoveryFailure(commit)
        case .transcriptEmpty(let commit):
            adoptStopRecordingCommit(commit, services: services)
            presentFailure(
                L10n.text(
                    // One-line user-visible recovery guidance.
                    // swiftlint:disable:next line_length
                    "The audio was saved, but no transcript was produced. Open the meeting from the library to play or export it."),
                code: "transcription.empty",
                category: .recoverable,
                recovery: .library)
        case .noAudioCaptured:
            recordingShell = nil
            reservedAssets = []
            services.requestSearchReconciliation()
            presentFailure(
                L10n.text(
                    "No audio was captured. Check Portavoz microphone and system audio recording permissions."),
                code: "recording.stop.no-audio",
                category: .recoverable,
                recovery: .retry)
        case .localStateUnavailable(let failure):
            presentFailure(
                L10n.text(
                    // Catalog key stays intact so extraction and lookup remain exact.
                    // swiftlint:disable:next line_length
                    "The recording could not be saved because its local state was unavailable. Open support diagnostics before quitting."),
                code: failure.code,
                category: failure.category,
                recovery: .supportDiagnostics)
        case .processingFailed(let failure, let fallback):
            if let fallback {
                adoptStopRecordingCommit(fallback, services: services)
            }
            presentStopFailure(failure, fallbackPreserved: fallback != nil)
        }
    }

    private func presentStopFailure(
        _ failure: StopRecordingFailure,
        fallbackPreserved: Bool
    ) {
        let message: String
        let recovery: RecordingFailureRecovery
        // Catalog keys stay intact so extraction and lookup remain exact.
        // swiftlint:disable line_length
        switch failure {
        case .processingInputInvalid:
            message = L10n.text(
                "The audio was saved, but follow-up processing could not be scheduled. Open the meeting in the Library to recover it.")
            recovery = .library
        case .snapshotPersistenceFailed where fallbackPreserved:
            message = L10n.text(
                "The audio was preserved, but Portavoz could not finish saving its transcript. Open the meeting in the Library to recover it.")
            recovery = .library
        case .snapshotPersistenceFailed:
            message = L10n.text(
                "Portavoz could not finish saving the recording. Keep the app open and export support diagnostics.")
            recovery = .supportDiagnostics
        case .recoveryPersistenceFailed:
            message = L10n.text(
                "Portavoz found partial audio but could not save its recovery state. Keep the app open and export support diagnostics.")
            recovery = .supportDiagnostics
        case .cleanupFailed:
            message = L10n.text(
                "Portavoz could not safely reconcile an empty recording. Export support diagnostics before trying again.")
            recovery = .supportDiagnostics
        case .localStateUnavailable:
            message = L10n.text(
                "The recording could not be saved because its local state was unavailable. Open support diagnostics before quitting.")
            recovery = .supportDiagnostics
        }
        // swiftlint:enable line_length
        presentFailure(
            message,
            code: failure.code,
            category: failure.category,
            recovery: recovery)
    }

    private func presentFailure(
        _ message: String,
        code: String,
        category: FailureCategory,
        recovery: RecordingFailureRecovery
    ) {
        failureContext = RecordingFailureContext(
            code: code,
            category: category,
            recovery: recovery)
        phase = .failed(message)
    }

    private func adoptStopRecordingCommit(
        _ commit: StopRecordingCommit,
        services: AppServices
    ) {
        recordingShell = commit.meeting
        reservedAssets = commit.assets
        services.requestSearchReconciliation()
    }

}

// Callback health is a cohesive presentation concern and stays outside the
// already-large capture/persistence controller body.
extension RecordingController {
    func applyRecordingLevels(_ snapshot: RecordingLevelSnapshot) {
        if let level = snapshot.microphoneLevel {
            micLevel = level
        }
        let microphone = snapshot.microphonePresentation(muted: micMuted)
        liveVoices.setYouSpeaking(microphone.isSpeaking)
        if micLevelLow != microphone.isLow {
            micLevelLow = microphone.isLow
        }
        hasSystemLevelSamples = snapshot.hasSystemSamples
        if systemAudioMissing != snapshot.systemAudioIsMissing {
            systemAudioMissing = snapshot.systemAudioIsMissing
            if systemAudioMissing {
                speechVolatileByChannel.removeValue(forKey: .system)
            }
        }
        if suggestsGlobalCapture != snapshot.suggestsGlobalCapture {
            suggestsGlobalCapture = snapshot.suggestsGlobalCapture
        }
        if systemAudioClipping != snapshot.systemAudioIsClipping {
            systemAudioClipping = snapshot.systemAudioIsClipping
        }
        updateCallEnd(snapshot.callEnd)
        if liveTranscriptState == .available {
            startLiveDiarizationIfReady()
        }
    }
}

private extension RecordingController {
    func receiveLiveTranscription(_ event: StartRecordingLiveTranscriptionEvent) {
        switch event {
        case .preparing:
            liveTranscriptState = .preparing
            if translationTarget != nil { translationState = .waitingForTranscript }
        case .available:
            liveTranscriptState = .available
            if translationTarget != nil, translationState == .waitingForTranscript {
                translationState = .ready
            }
            startLiveDiarizationIfReady()
        case .failed:
            liveTranscriptState = .failed
            speechVolatileByChannel = [:]
            if translationTarget != nil { translationState = .waitingForTranscript }
            liveDiarizerFeed?.finish()
        }
    }

    func startLiveDiarizationIfReady() {
        guard phase == .recording,
              hasSystemLevelSamples,
              liveDiarizerTask == nil,
              let stream = liveDiarizerStream,
              let session
        else { return }
        liveDiarizerStream = nil
        startLiveDiarization(consuming: stream, session: session)
    }

    private func presentCaptureRecoveryFailure(_ commit: StopRecordingCommit) {
        let noAudio = commit.meeting.lastProcessingError == "capture.no-audio"
        let message = noAudio
            ? L10n.text("Capture failed before audio could be saved. The failure record remains in your library.")
            : L10n.text("The audio could not be finalized, but its recovery file was preserved.")
        presentFailure(message,
                       code: noAudio ? "capture.no-audio" : "capture.publication.failed",
                       category: .critical, recovery: .library)
    }

    private func captureHealthCallback() -> @Sendable (RecordingCaptureHealthEvent) -> Void {
        let generation = captureHealthGeneration
        return { [weak self] event in
            Task { @MainActor in
                guard self?.captureHealthGeneration == generation else { return }
                self?.receiveCaptureHealth(event)
            }
        }
    }
}

extension RecordingController {
    func receiveCaptureHealth(_ event: RecordingCaptureHealthEvent) {
        switch event.channel {
        case .microphone:
            if case .streamFailed = event { liveVoices.setYouSpeaking(false) }
            if case .diskFull = event { liveVoices.setYouSpeaking(false) }
            applyCaptureHealth(
                event,
                to: &microphoneCaptureHealth,
                clearTask: &microphoneRecoveryNoticeTask
            ) { [weak self] in
                guard self?.microphoneCaptureHealth == .recovered else { return }
                self?.microphoneCaptureHealth = .healthy
            }
        case .system:
            applyCaptureHealth(
                event,
                to: &systemCaptureHealth,
                clearTask: &systemRecoveryNoticeTask
            ) { [weak self] in
                guard self?.systemCaptureHealth == .recovered else { return }
                self?.systemCaptureHealth = .healthy
            }
        case .room:
            return
        }
    }

    private func applyCaptureHealth(
        _ event: RecordingCaptureHealthEvent,
        to health: inout RecordingSystemCaptureHealth,
        clearTask: inout Task<Void, Never>?,
        clearRecovered: @escaping @MainActor () -> Void
    ) {
        // A retired channel cannot revive; only a disk-full cause may refine a generic failure.
        if health == .diskFull { return }
        if health == .failed {
            if case .diskFull = event {
                health = .diskFull
                diskFullDetected = true
            }
            return
        }
        clearTask?.cancel()
        switch event {
        case .stalled(_, let secondsWithoutFrames):
            health = .stalled(secondsWithoutFrames: secondsWithoutFrames)
        case .neverStarted:
            // Observational diagnostic only: keep live HUD state unchanged.
            break
        case .recoveryRequested(_, let attempt, let secondsWithoutFrames):
            health = .recovering(
                attempt: attempt,
                secondsWithoutFrames: secondsWithoutFrames)
        case .recovered:
            health = .recovered
            clearTask = Task { @MainActor in
                try? await Task.sleep(for: .seconds(5))
                guard !Task.isCancelled else { return }
                clearRecovered()
            }
        case .streamFailed:
            health = .failed
        case .diskFull:
            health = .diskFull
            diskFullDetected = true
        }
    }
}

// The rolling-summary pipeline is a cohesive concern and lives outside the
// already-large capture/persistence controller body.
private extension RecordingController {
    func liveSummaryCoordinator() -> LiveSummaryWorkCoordinator {
        if let liveSummaryWorkCoordinator {
            return liveSummaryWorkCoordinator
        }
        let interval = services?.liveAssistUITestFixture?.summaryInterval ?? .seconds(40)
        let coordinator = LiveSummaryWorkCoordinator(
            interval: interval,
            operation: { [weak self] in
                await self?.runLiveSummaryCycle() ?? false
            })
        liveSummaryWorkCoordinator = coordinator
        return coordinator
    }

    func runLiveSummaryCycle() async -> Bool {
        let hasBacklog = await refreshLiveSummary()
        guard !Task.isCancelled, phase == .recording else { return false }

        // Objective check-off shares the bounded cycle but stays
        // Apuntador-gated — it is a model judgment about the conversation,
        // exactly what the opt-in covers.
        if companionEnabled {
            let objectiveRevision = objectives.revision
            let changes = await objectives.automaticChanges(
                captions: captions,
                elapsed: Date().timeIntervalSince(startedAt))
            if !Task.isCancelled, phase == .recording {
                persistAutomaticObjectives(changes, expectedRevision: objectiveRevision)
            }
        }
        observeProactiveAssist()
        return !Task.isCancelled && phase == .recording && hasBacklog
    }

    func refreshLiveSummary() async -> Bool {
        // The newest row is still growing (coalescer); note only CLOSED rows,
        // and only a bounded oldest-first batch. Remaining IDs stay eligible.
        guard !Task.isCancelled, phase == .recording else { return false }
        let sourceMeetingID = meetingID
        let sourceRevision = liveSummarySourceRevision
        let closedCount = max(captions.count - 1, 0)
        let window = LiveSummaryWindowPolicy.unsummarizedClosedRows(
            captions,
            summarizedIDs: summarizedCaptionIDs)
        guard closedCount >= 3 else { return false }

        // Attribution runs at stop; live labels are structural: channel.
        let me = Speaker(meetingID: sourceMeetingID, label: "Me", isMe: true)
        let them = Speaker(meetingID: sourceMeetingID, label: "Them")
        let labeled = liveSummaryCandidateRows(
            window: window,
            microphoneSpeaker: me,
            systemSpeaker: them)
        let language = liveSummaryLanguage(for: labeled)
        guard let checkpoint = DeterministicLiveSummary.advance(
            checkpoint: liveSummaryCheckpoint,
            segments: labeled,
            speakers: [me, them],
            contextItems: contextItems,
            targetLanguage: language)
        else { return false }

        publishLiveSummaryCheckpoint(checkpoint, window: window)
        do {
            try await refineLiveSummaryCheckpoint(
                checkpoint: checkpoint,
                meetingID: sourceMeetingID,
                speakers: [me, them],
                targetLanguage: language,
                sourceRevision: sourceRevision)
        } catch {
            return false
        }
        return LiveSummaryWindowPolicy.hasUnsummarizedClosedRows(
            captions,
            summarizedIDs: summarizedCaptionIDs)
    }

    func liveSummaryCandidateRows(
        window: [TranscriptSegment],
        microphoneSpeaker: Speaker,
        systemSpeaker: Speaker
    ) -> [TranscriptSegment] {
        let retainedIDs = Set(liveSummaryCheckpoint?.extracts.map(\.id) ?? [])
        let retainedRows = captions.dropLast().suffix(120).filter {
            retainedIDs.contains($0.id)
        }
        var rowsByID: [UUID: TranscriptSegment] = [:]
        for row in Array(retainedRows) + window {
            rowsByID[row.id] = row
        }
        return rowsByID.values.sorted { lhs, rhs in
            if lhs.startTime != rhs.startTime { return lhs.startTime < rhs.startTime }
            return lhs.id.uuidString < rhs.id.uuidString
        }.map { segment in
            var copy = segment
            copy.speakerID = segment.channel == .microphone
                ? microphoneSpeaker.id
                : systemSpeaker.id
            return copy
        }
    }

    func liveSummaryLanguage(for rows: [TranscriptSegment]) -> String {
        let spokenLanguage = SpokenLanguageDetector.homogeneousLanguage(in: rows)
        return spokenLanguage.map {
            MeetingLanguagePreferences.resolvedSummaryLanguage(
                spokenLanguage: $0).identifier
        } ?? liveSummaryCheckpoint?.targetLanguage
            ?? MeetingLanguagePreferences.resolvedSummaryLanguage(
                spokenLanguage: nil).identifier
    }

    func refineLiveSummaryCheckpoint(
        checkpoint: DeterministicLiveSummaryCheckpoint,
        meetingID sourceMeetingID: MeetingID,
        speakers: [Speaker],
        targetLanguage: String,
        sourceRevision: Int
    ) async throws(CancellationError) {
        do {
            let refined = try await services?.refineLiveSummary(
                checkpoint: checkpoint,
                meetingID: sourceMeetingID,
                speakers: speakers,
                targetLanguage: targetLanguage,
                glossary: vocabulary,
                contextItems: contextItems)
            guard isCurrentLiveSummaryCycle(sourceMeetingID),
                sourceRevision == liveSummarySourceRevision,
                let refined
            else { return }
            _ = applyLiveSummaryRefinement(
                refined,
                extractCount: checkpoint.extracts.count,
                sourceRevision: sourceRevision)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            // The checkpoint already advanced. A local-provider outage never
            // recreates a timer or makes live summary unavailable.
        }
    }

    func isCurrentLiveSummaryCycle(_ sourceMeetingID: MeetingID) -> Bool {
        !Task.isCancelled
            && phase == .recording
            && meetingID == sourceMeetingID
    }
}

extension RecordingController {
    func publishLiveSummaryCheckpoint(
        _ checkpoint: DeterministicLiveSummaryCheckpoint,
        window: [TranscriptSegment]
    ) {
        // Publish the checkpoint and cursor atomically before optional model
        // suspension. Provider outages retain useful output without replay.
        liveSummaryCheckpoint = checkpoint
        summarizedCaptionIDs.formUnion(window.map(\.id))
        let refinementLagging = checkpoint.extracts.count >= liveSummaryRefinedExtractCount + 3
        let canPublishExtractive = liveSummary == nil || liveSummaryIsExtractive || refinementLagging
        let extractiveAllowed = !liveSummaryIsExtractive
            || LiveSummaryPolicy.shouldReplace(current: liveSummary, candidate: checkpoint.markdown)
        if canPublishExtractive, extractiveAllowed {
            liveSummary = checkpoint.markdown
            liveSummaryIsExtractive = true
        }
    }

    @discardableResult
    func applyLiveSummaryRefinement(
        _ candidate: String,
        extractCount: Int,
        sourceRevision: Int
    ) -> Bool {
        guard sourceRevision == liveSummarySourceRevision,
            LiveSummaryPolicy.shouldPublishRefinement(
                current: liveSummary,
                candidate: candidate,
                replacesExtractive: liveSummaryIsExtractive)
        else { return false }
        liveSummary = candidate
        liveSummaryIsExtractive = false
        liveSummaryRefinedExtractCount = extractCount
        return true
    }
}

// MARK: - Live user actions during a recording

extension RecordingController {
    /// Mute/unmute your mic for Portavoz only. Takes effect on the next buffer.
    func setMicMuted(_ value: Bool) {
        micMuted = value
        if value {
            // Silence is chosen now; don't wait for the next level snapshot.
            liveVoices.setYouSpeaking(false)
            micLevelLow = false
        }
        guard let session else { return }
        session.setMicrophoneMuted(value)
    }

    /// Switches an active per-app system tap to global capture, still without
    /// chat apps outside a call, and keeps recording.
    func switchSystemCaptureToGlobal() {
        guard let activeSession = session, !tappedMeetingApps.isEmpty else { return }
        tappedApps.clear()
        systemAudioMissing = false
        levelRelay?.resetSystemAudioMissing()
        Task {
            await activeSession.switchSystemCaptureToGlobal()
        }
    }

    func dismissCompanionCard(_ id: UUID) {
        companionCards.removeAll { $0.id == id }
        companionArtifactsByCardID[id] = nil
    }

    /// Adds a typed note anchored to `timestamp` (or the current moment).
    func addContextNote(
        _ text: String,
        kind: ContextItem.Kind = .note,
        at timestamp: TimeInterval? = nil,
        expectedDraft: String? = nil
    ) {
        let content = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !content.isEmpty, phase == .recording, let writer = recordingInputWriter else { return }
        if let parsed = LiveNoteMarker.parse(content), parsed.body.isEmpty { return }
        let anchor = max(0, timestamp ?? Date().timeIntervalSince(startedAt))
        let item = ContextItem(meetingID: meetingID, kind: kind, content: content, timestamp: anchor)
        let matchDraft = expectedDraft ?? content
        inputPersistence.enqueue(text: content) { [weak self] in
            try await writer.execute(meetingID: item.meetingID, items: [item])
            guard let self else { return }
            self.contextItems.append(item)
            if self.drafts.note.trimmingCharacters(in: .whitespacesAndNewlines) == matchDraft {
                self.drafts.note = ""
            }
            self.requestLiveSummaryRefresh()
        }
    }

    func removeContextItem(_ id: UUID) {
        guard phase == .recording, let writer = recordingInputWriter else { return }
        let sourceMeetingID = meetingID
        // Fence before awaiting persistence so an in-flight refinement cannot
        // publish a summary containing the note being deleted.
        liveSummarySourceRevision &+= 1
        liveSummaryIsExtractive = true
        liveSummaryRefinedExtractCount = 0
        inputPersistence.enqueue { [weak self] in
            try await writer.execute(meetingID: sourceMeetingID, removing: [id])
            guard let self, self.meetingID == sourceMeetingID, self.phase == .recording else {
                return
            }
            self.contextItems.removeAll { $0.id == id }
            self.invalidateLiveSummarySource()
        }
    }

}

extension RecordingController {
    /// The `Audio/` subdirectory a live capture still holds open, if any.
    /// A storage move must leave it in place: the cross-volume path copies and
    /// then unlinks the source, which would truncate the open writers.
    var reservedAudioDirectoryNames: Set<String> {
        switch phase {
        case .preparing, .recording, .processing:
            let name = URL(fileURLWithPath: audioRelative).lastPathComponent
            return name.isEmpty ? [] : [name]
        case .idle, .done, .failed:
            return []
        }
    }
}

/// Whether a live relabel pass actually changed what the reader sees.
enum LiveSpeakerHints {
    static func changed(
        from current: (captions: [TranscriptSegment], labels: [UUID: String]),
        to updated: (captions: [TranscriptSegment], labels: [UUID: String])
    ) -> Bool {
        if updated.labels != current.labels { return true }
        guard updated.captions.count == current.captions.count else { return true }
        // `speakerID` is deliberately absent. `SpeakerAttributor.attribute`
        // builds its speaker table per call and `Speaker.init` defaults its id
        // to a fresh UUID, so every pass returns the same rows carrying new
        // ids. Comparing them could only ever report a change that did not
        // happen, which made this guard suppress nothing. What the reader
        // actually sees is the label, and `labels` above carries that.
        return !zip(updated.captions, current.captions).allSatisfy { new, old in
            new.id == old.id
                && new.text == old.text
                && new.startTime == old.startTime
                && new.endTime == old.endTime
        }
    }
}

extension RecordingController {
    func receiveLiveSpeakerTurn(_ turn: SpeakerTurn) {
        liveTurns.append(turn)
        applyLiveSpeakerHints()
    }

    /// Disposable-store fixtures only: a scripted call that is already minutes in.
    func backdateStartForUITestFixture(elapsed: TimeInterval) {
        startedAt = Date().addingTimeInterval(-elapsed)
    }

    /// Re-labels (and splits, when a closed row spans two voices) the closed
    /// caption rows against everything the live diarizer has seen so far.
    func applyLiveSpeakerHints() {
        guard phase == .recording, !liveTurns.isEmpty else { return }
        let result = LiveSpeakerLabeler.relabel(
            captions: captions, turns: liveTurns, meetingID: meetingID)
        // A turn that changes nothing must not republish the whole observable
        // caption array: that re-projects the transcript view and wakes the
        // summary and translation relays for a result identical to the one
        // already on screen.
        guard LiveSpeakerHints.changed(
            from: (captions, liveSpeakerLabels),
            to: (result.captions, result.labels))
        else { return }
        captions = result.captions
        liveSpeakerLabels = result.labels
        requestLiveSummaryRefresh()
        liveTranslationWakeHub.signal()
        scheduleLiveWindowSyncIfNeeded()
    }
}

extension RecordingController {
    /// The meeting being recorded, as its page will name it.
    var title: String? {
        (recordingShell?.title).map(MeetingRowTitle.page)
    }

    func liveVoiceSource() -> LiveVoiceSource? {
        guard phase == .recording else { return nil }
        return LiveVoiceSource(
            captions: captions,
            labels: liveSpeakerLabels,
            latestTurn: liveTurns.last,
            now: max(0, Date().timeIntervalSince(startedAt)),
            notes: contextItems,
            questions: companionCards)
    }
}

extension RecordingController {
    /// The user says the call is still on; ask again only after the remote
    /// side is heard and then goes quiet again.
    func keepRecordingAfterCallEnded() {
        levelRelay?.keepRecording()
        updateCallEnd(.listening)
    }

    fileprivate func updateCallEnd(_ next: CallEndDetector.State) {
        guard callEnd != next else { return }
        let wasAsking = if case .asking = callEnd { true } else { false }
        callEnd = next
        switch next {
        case .asking(let secondsUntilStop):
            if !wasAsking, phase == .recording { AppCallEndedNotification.post(
                secondsUntilStop: secondsUntilStop, sessionID: meetingID.rawValue) }
        case .listening:
            if wasAsking { AppCallEndedNotification.withdraw() }
        case .stopping:
            AppCallEndedNotification.withdraw()
            guard phase == .recording, let services else { return }
            Task { await stop(services: services) }
        }
    }

    fileprivate func resetCaptureHealthAndDiskSpace() {
        stopDiskSpaceMonitoring()
        micLevel = 0
        micLevelLow = false
        hasSystemLevelSamples = false
        systemAudioMissing = false
        suggestsGlobalCapture = false
        systemAudioClipping = false
        systemCaptureHealth = .healthy
        microphoneCaptureHealth = .healthy
        diskFullDetected = false
        lowDiskSpaceMinutes = nil
        captureHealthGeneration = UUID()
        systemRecoveryNoticeTask?.cancel()
        systemRecoveryNoticeTask = nil
        microphoneRecoveryNoticeTask?.cancel()
        microphoneRecoveryNoticeTask = nil
    }
}
