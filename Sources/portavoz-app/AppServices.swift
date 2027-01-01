import ApplicationKit
import DiarizationKit
import Foundation
import IntegrationsKit
import IntelligenceKit
import ModelStoreKit
import Observation
import PlatformKit
import PortavozCore
import StorageKit
import SwiftUI
import TranscriptionKit

/// A citation seek is scoped to one meeting and carries identity so repeated
/// requests for the same timestamp still publish an observable change.
struct MeetingSeekRequest: Equatable {
    let id = UUID()
    let meetingID: MeetingID
    let timestamp: TimeInterval
}

enum AppInitialModelReadinessPolicy {
    static func schedulesRefresh(arguments: [String]) -> Bool {
        !BenchMode.runsIsolatedBenchmark(arguments: arguments)
    }
}

/// Deterministic XCUITest-only failure injected after a disposable SQLite
/// authority has been materialized. Production launches can never select it.
private struct AppSimulatedDatabaseOpenFailure: Error {}

/// Composition root: the database, the ML engines (loaded once, shared by
/// every recording), and cross-view invalidation. Lives on the main actor;
/// the engines themselves do their work off it.
@MainActor
@Observable
final class AppServices {
    @ObservationIgnored let defaults: UserDefaults
    enum ModelsState: Equatable {
        case unknown
        case downloading(String)
        case ready
        case failed(String)
    }

    /// `~/Library/Application Support/Portavoz`
    static var supportRoot: URL {
        let base =
            FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(
                "Library/Application Support")
        return base.appendingPathComponent("Portavoz", isDirectory: true)
    }

    /// Meeting audio lives under here; the database only ever stores the
    /// path relative to it (D4). The user can point it elsewhere in
    /// Settings → Recordings; reads should go through
    /// `recordingsLocation.resolve(_:)` for the old-root fallback.
    @ObservationIgnored let recordingsLocation: RecordingsLocation
    var audioRoot: URL { recordingsLocation.currentRoot() }

    let store: MeetingStore
    /// One process-owned permission/reconciliation model schedules only
    /// confirmed due commitments and coalesces mutation bursts without a
    /// polling timer.
    let commitmentReminders: CommitmentReminderModel
    /// One process-wide verified model store and lifecycle. Disposable
    /// automation receives its own empty root and never inspects host models.
    @ObservationIgnored let modelStore: ModelStore
    @ObservationIgnored let modelLifecycle: VerifiedModelLifecycle
    /// One process-owned, content-free view of heavyweight runtime lifecycle.
    /// Capability owners submit complete family transitions one adapter at a
    /// time; all five heavyweight families now use this exact owner.
    @ObservationIgnored let modelResidencyLedger =
        AppModelResidencyLedger()
    /// Content-free workload spans are installed once at the composition root.
    @ObservationIgnored let workloadTelemetry: ResourceWorkloadTelemetry
    /// The narrow platform bridge for pressure-driven idle model release.
    @ObservationIgnored var resourcePressureMonitor: AppResourcePressureMonitor?
    /// Observes cross-process CLI database writes (Darwin notification + data_version).
    @ObservationIgnored var externalDatabaseChangeMonitor: ExternalDatabaseChangeMonitor?
    @ObservationIgnored var externalDatabaseForegroundObserver: AnyObject?
    /// Content-free recording phase readable from non-MainActor residency
    /// callbacks without reaching into the observable controller.
    @ObservationIgnored let resourceCaptureState: AppResourceCaptureState
    @ObservationIgnored let microphonePermissions: MicrophonePermissionClient
    /// Shared async credential workflow for Settings and publishing surfaces.
    @ObservationIgnored let secrets: ManageSecrets
    /// Process-owned Portavoz Pro licensing and 5-meeting taste coordinator.
    let proEntitlement: ProEntitlementModel
    /// Encrypted biometric stores share the same device-only Keychain adapter.
    @ObservationIgnored let voiceprintStore: VoiceprintStore
    @ObservationIgnored let voiceGallery: VoiceGallery
    /// One process-wide decision prevents competing welcome sheets when macOS
    /// restores more than one main window.
    let firstRun: FirstRunModel
    /// One process-wide truthful receipt is shared by every Settings window.
    let localDataLedger: LocalDataLedgerModel
    /// One process-wide owner for the dictation rows a 1.x library kept.
    let legacyDictation: LegacyDictationModel
    /// Device-local search query history manager and shared Settings owner.
    @ObservationIgnored let searchQueryHistory: ManageSearchQueryHistory
    let searchHistorySettings: SearchHistorySettingsModel
    /// Process-scoped, so a failed removal at launch still shows when Settings opens.
    let databaseBackups: DatabaseBackupsModel
    /// One content-free projection receives typed events from the five
    /// existing background owners. It never polls or schedules work itself.
    let backgroundWork: BackgroundWorkCenterModel
    /// One Ask application workflow feeds every macOS Ask presentation model.
    @ObservationIgnored let askClient: AppAskModelClient
    /// Pull-based live interview answers reuse the exact selected Ask engine
    /// but keep their bounded recording evidence outside library retrieval.
    @ObservationIgnored let assistInterviewQuestion: AssistInterviewQuestion
    /// Ask and Library share one governed Apple contextual-embedding runtime.
    @ObservationIgnored let semanticEmbeddingRuntime:
        AppSemanticEmbeddingRuntime
    /// One process-scoped Settings owner for the only product action allowed
    /// to request Apple's OS-managed semantic assets.
    @ObservationIgnored lazy var semanticSearchPreparation =
        SemanticSearchPreparationModel(
            client: AppSemanticSearchPreparationClient(services: self))
    @ObservationIgnored lazy var appleSpeechPreparation =
        AppleSpeechPreparationModel(client: appleSpeechPreparationClient)
    /// Owner-tokenized playback leases prevent batch or background audio work
    /// from mutating files held open by a prepared Meeting Detail session.
    @ObservationIgnored let audioPlaybackLeases = MeetingAudioPlaybackLeaseRegistry()
    /// Shared mutual exclusion between folder relocation and batch/background audio work.
    @ObservationIgnored let recordingStorageMutex = RecordingStorageOperationMutex()
    /// Process-scoped owner for Settings › Recordings footprint, relocation, and batch compression.
    @ObservationIgnored lazy var audioStorage =
        AudioStorageSettingsModel(client: AppAudioStorageSettingsClient(services: self))
    /// Coalesced background maintenance for global audio retention and auto-compression.
    @ObservationIgnored lazy var audioStorageMaintenance = makeAudioStorageMaintenanceModel()
    /// Single-flight drain for deferred audio removals and blocked expired purges.
    @ObservationIgnored lazy var pendingAudioRemovalCoordinator = makePendingAudioRemovalCoordinator()
    /// Bumped whenever the coordinator completes a drain/purge pass so open
    /// Library windows refresh their Trash waiting-for-drive indicator.
    var trashDriveStatusRevision = 0
    @ObservationIgnored let appleSpeechPreparationClient: any AppleSpeechPreparationClient
    /// Background maintenance owns product corpus writes and coalesces them
    /// through one semantic-index flight.
    @ObservationIgnored let semanticIndexingCoordinator:
        SemanticCorpusIndexingCoordinator
    /// Signal-driven process owner resumes durable semantic backfill without
    /// polling SQLite or making a SwiftUI view responsible for maintenance.
    @ObservationIgnored let semanticIndexingSupervisor:
        SemanticCorpusIndexingSupervisor
    /// Signal-driven owner for the disposable typed meeting-memory graph.
    /// It shares durable maintenance semantics but never borrows a model.
    @ObservationIgnored let memoryGraphProjectionSupervisor:
        MeetingMemoryGraphProjectionSupervisor
    /// One process-shared Library lane augments exact search without
    /// downloading assets as a side effect of typing.
    @ObservationIgnored let librarySemanticSearch: LocalLibrarySemanticSearch
    /// Upcoming-meeting preparation shares Ask retrieval and returns only
    /// storage-independent ApplicationKit values.
    @ObservationIgnored let meetingBriefUseCase: PrepareMeetingBrief
    @ObservationIgnored let meetingBriefLinesUseCase: LoadMeetingBriefLines
    /// One no-prompt calendar boundary supplies opaque event references to
    /// Library, reminders, and the resident brief proposal.
    @ObservationIgnored let upcomingEventSource: AppUpcomingEventSource
    /// Signal-driven, capture-deferred owner for the one bounded standing
    /// local-draft action. It never requests calendar permission or polls.
    @ObservationIgnored let standingPreMeetingBriefs:
        StandingPreMeetingBriefSupervisor
    /// One process-owned Reminders boundary. Disposable automation always
    /// receives an in-memory fake and can never reach host TCC or EventKit.
    @ObservationIgnored let reminderDraftPlatform:
        any AppReminderDraftPlatform
    /// Process-owned local-draft handoff for the menu-bar brief Skill.
    @ObservationIgnored let meetingBriefSkillDelivery:
        AppMeetingBriefSkillDelivery
    /// One process-owned recap delivery boundary keeps a failed skill attempt
    /// retryable under the same adapter and durable proposal claim.
    @ObservationIgnored let recapSkillDelivery: any RecapDraftDelivering
    /// The only email effect is a review-first system-composer handoff. UI
    /// automation receives an inert recorder and cannot open the host client.
    @ObservationIgnored let emailRecapDraftDelivery:
        any EmailRecapDraftDelivering
    /// Retained only as a composition decision. Disposable automation must
    /// never resolve a real GitHub credential or transport.
    @ObservationIgnored let usesTemporaryMeetingStore: Bool
    @ObservationIgnored let liveAssistUITestFixture: LiveAssistUITestFixture?
    /// Whole-library export state outlives Settings windows so closing a pane
    /// cannot cancel publication or start a competing backup.
    let libraryMarkdownBackup: LibraryMarkdownBackupModel
    /// Opt-in background Markdown vault sync for Obsidian / Logseq folders.
    let markdownVaultAutoSync: MarkdownVaultAutoSyncModel
    /// Opt-in local MCP live recording window policy and caption mirror.
    @ObservationIgnored let mcpLiveWindow: ManageMCPLiveWindow
    let mcpLiveWindowModel: MCPLiveWindowModel
    /// Process-scoped opt-in CloudKit policy and wakeup owner. The XCUITest
    /// composition is an explicit in-memory fake and production construction
    /// remains CKContainer-free until prior consent or Enable.
    let meetingSync: MeetingSyncModel
    var dataEgressGateway: URLSessionDataEgressGateway {
        URLSessionDataEgressGateway(receiptRecorder: store)
    }
    var showBYOKReasoningBudgetNotice = false
    var modelsState: ModelsState = .unknown
    var transcriber: ParakeetEngine?
    @ObservationIgnored var benchLiveWorkObserver: (@Sendable (ParakeetLiveWorkSample) -> Void)?
    @ObservationIgnored var liveSpeechRuntimeLoad: LiveSpeechRuntimeLoad?
    var diarizationRuntime: PyannoteDiarizationRuntime?
    @ObservationIgnored var diarizationRuntimeLoad: DiarizationRuntimeLoad?
    @ObservationIgnored let modelMemoryPreferences: AppModelMemoryPreferences
    @ObservationIgnored let modelIdleReleaseScheduler: AppModelIdleReleaseScheduler
    var whisper: QualitySpeechEngine?
    var whisperVariantID: String?
    @ObservationIgnored var whisperRuntimeLoad: WhisperRuntimeLoad?
    var whisperPreparationState: WhisperPreparationState = .idle
    @ObservationIgnored var whisperPreparedModel: PreparedQualitySpeechModel?
    @ObservationIgnored var whisperPreparation: WhisperPreparation?
    @ObservationIgnored var whisperBackgroundPreparation: Task<Void, Never>?
    @ObservationIgnored var whisperProgressObservers: [UUID: WhisperPreparationObserver] = [:]
    /// Picker, selection and pausable downloads outlive any Settings window.
    @ObservationIgnored lazy var mlxModels = makeMLXModelLibrary()
    @ObservationIgnored let enablesMLXDownloadUITestFixture: Bool
    /// IntelligenceKit owns container mechanics; composition owns the one
    /// process runtime and every residency transition around it.
    @ObservationIgnored let mlxSummaryRuntime = MLXSummaryRuntime()
    @ObservationIgnored var mlxRuntimeLoad: MLXRuntimeLoad?
    @ObservationIgnored var mlxRuntimeRelease: Task<Bool, Never>?
    /// Matches a directory to its installed model; tests hold it to order an acquisition.
    @ObservationIgnored var mlxDescriptorLookup: @MainActor (String, ModelStore) async -> ModelDescriptor? = {
        await AppServices.installedMLXDescriptor(directoryKey: $0, in: $1)
    }
    /// How long a request waits for another model's last inference to finish.
    @ObservationIgnored var mlxHandoverTimeout: Duration = .seconds(60)
    @ObservationIgnored var mlxModelLease: ModelStore.ModelLease?
    var mlxRuntimeDirectoryKey: String?

    /// Process-scoped, coalescing reconciliation for the protected local
    /// Spotlight index. It is deliberately not owned by a SwiftUI window.
    @ObservationIgnored let spotlightIndexer: SpotlightIndexer
    /// Navigation requested from OUTSIDE the window hierarchy (the
    /// pre-meeting banner): ContentView observes it, applies it to its
    /// route, and clears it.
    var pendingRoute: Route?
    /// One-shot flag consumed by RecordingView to enter compact HUD mode
    /// immediately (used by ActiveCallNudge's Mini-panel button and MenuBar).
    var pendingRecordingStartInHUD = false
    /// A feature can open the native Settings scene at the exact recovery
    /// pane. Settings consumes this one-shot route whether its window is new
    /// or already open.
    var pendingSettingsCategory: SettingsCategory?
    /// Quality re-passes keyed by meeting — they outlive the detail view,
    /// so navigating away never loses a draft (field bug, Jul 10).
    let refines = RefineService()
    /// One serial utility lane for file transcription. Live streams bypass it
    /// by design, so a new recording always wins ANE scheduling (D7).
    let transcriptionScheduler: TranscriptionScheduler
    /// Process-scoped ownership of the durable post-capture worker and its
    /// single scheduled retry wake. The supervisor deduplicates launch and
    /// producer kicks without polling SQLite.
    let postCaptureProcessing: PostCaptureProcessingSupervisor
    @ObservationIgnored lazy var audioImports = AudioImportQueueModel(client: self)
    @ObservationIgnored lazy var audioImportUITestFixture = AudioImportUITestFixture.makeIfRequested()
    /// THE recording session (one at a time by design): shared so the
    /// recording view, the HUD and the menu bar all observe the same one,
    /// and navigating away can never orphan a live session.
    let recording: RecordingController
    /// The status item's elapsed time while recording.
    @ObservationIgnored let menuBarClock = MenuBarElapsedClock()
    /// ⌘K palette (design system 6a-1): floats over any view; state and owned
    /// tasks live here so it works safely with the library window closed.
    let palette: CommandPaletteController
    /// Floating record prompts; app-scoped so they keep working with the
    /// library window closed.
    @ObservationIgnored let meetingReminder = MeetingReminderController()
    @ObservationIgnored let activeCallNudge = ActiveCallNudgeController()
    /// One-shot, meeting-scoped seek acknowledged only after its destination
    /// player applies it.
    /// Existing details observe it too, so navigating to the already-open
    /// meeting cannot strand the request waiting for a route reconstruction.
    var pendingMeetingSeek: MeetingSeekRequest?
    /// The meeting that just finished recording — the detail view shows the
    /// post-meeting mirror (6a-2) once for it, if the setting is on and it
    /// qualifies. One-shot: consumed on show.
    var justRecorded: MeetingID?

    func requestMeetingSeek(for citation: AskCitation) {
        requestMeetingSeek(
            meetingID: citation.meetingID,
            timestamp: citation.timestamp)
    }

    func requestMeetingSeek(
        meetingID: MeetingID,
        timestamp: TimeInterval
    ) {
        pendingMeetingSeek = MeetingSeekRequest(
            meetingID: meetingID,
            timestamp: timestamp)
    }

    /// The user's average talk-share over their recent meetings (excluding
    /// one) — the mirror compares "% you spoke" against this. Nil when there
    /// isn't enough history. Reads the stored voice strips.
    func averageMyShare(excluding meetingID: MeetingID, recent: Int = 10) async -> Double? {
        // One more than `recent` so excluding this meeting still leaves a full
        // window; the store already orders newest first.
        guard let meetings = try? await store.meetings(limit: recent + 1) else { return nil }
        // A recording's strip is rebuilt on every segment, so reading it here would only churn.
        let recentIDs = meetings
            .filter { $0.id != meetingID && $0.lifecycleState != .recording }
            .prefix(recent).map(\.id)
        guard !recentIDs.isEmpty,
            let strips = try? await store.voiceColumns(for: Array(recentIDs))
        else { return nil }
        let shares = strips.values.compactMap { strip -> Double? in
            let total = strip.voices.reduce(0) { $0 + $1.talkSeconds }
            guard total > 0, let me = strip.voices.first(where: \.isMe) else { return nil }
            return me.talkSeconds / total
        }
        guard !shares.isEmpty else { return nil }
        return shares.reduce(0, +) / Double(shares.count)
    }

    init( // swiftlint:disable:this function_body_length
        arguments: [String] = ProcessInfo.processInfo.arguments,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        storagePolicy: AppStorageIsolationPolicy? = nil,
        preopenedStore: MeetingStore? = nil,
        defaults: UserDefaults = .standard,
        modelMemoryPreferences: AppModelMemoryPreferences? = nil,
        modelIdleReleaseScheduler: AppModelIdleReleaseScheduler = .init()
    ) throws {
        self.defaults = defaults
        let storagePolicy = Self.prepareStoragePolicy(
            arguments: arguments,
            environment: environment,
            override: storagePolicy,
            defaults: defaults)
        showBYOKReasoningBudgetNotice = BYOKSettings.shouldShowReasoningBudgetNotice(in: defaults)
        self.modelMemoryPreferences = modelMemoryPreferences ?? AppModelMemoryPreferences(defaults: defaults)
        self.modelIdleReleaseScheduler = modelIdleReleaseScheduler
        recording = RecordingController(defaults: defaults)
        let usesTemporaryStore = storagePolicy.usesTemporaryMeetingStore
        usesTemporaryMeetingStore = usesTemporaryStore
        recordingsLocation = storagePolicy.recordingsLocation
        liveAssistUITestFixture = LiveAssistUITestFixture(
            arguments: arguments, usesTemporaryStore: usesTemporaryStore)
        enablesMLXDownloadUITestFixture = usesTemporaryStore
            && arguments.contains(MLXModelLibraryClient.uiTestFixtureArgument)
        let resourceCaptureState = AppResourceCaptureState()
        self.resourceCaptureState = resourceCaptureState
        appleSpeechPreparationClient = AppleSpeechUITestFixture.make(
            arguments: arguments, usesTemporaryStore: usesTemporaryStore)
            ?? AppAppleSpeechPreparationClient(captureState: resourceCaptureState)
        // Open the authority before constructing process runtimes or installing
        // global telemetry. A failed retry therefore leaves no half-composed
        // service graph, model task, sensitive store, or background owner.
        store = try Self.makeMeetingStore(
            storagePolicy: storagePolicy,
            preopenedStore: preopenedStore)
        legacyDictation = Self.makeLegacyDictationModel(
            store: store, defaults: defaults, arguments: arguments, usesTemporaryStore: usesTemporaryStore)
        let searchQueryHistory = ManageSearchQueryHistory.local(store: store)
        self.searchQueryHistory = searchQueryHistory
        searchHistorySettings = SearchHistorySettingsModel(manager: searchQueryHistory)
        databaseBackups = DatabaseBackupsModel(store: store)
        let backgroundWork = BackgroundWorkCenterModel()
        self.backgroundWork = backgroundWork
        postCaptureProcessing = PostCaptureProcessingSupervisor(
            backgroundWork: backgroundWork)
        let workloadTelemetry = AppResourceWorkloadTelemetry.shared.telemetry
        self.workloadTelemetry = workloadTelemetry
        transcriptionScheduler = Self.makeTranscriptionScheduler(telemetry: workloadTelemetry)
        (modelStore, modelLifecycle) = Self.makeModelServices(
            usesTemporaryStore: storagePolicy.usesTemporaryModelStore)
        semanticEmbeddingRuntime = Self.makeSemanticEmbeddingRuntime(
            arguments: arguments, usesTemporaryStore: usesTemporaryStore,
            residency: modelResidencyLedger, telemetry: workloadTelemetry)
        let sensitiveStorage = Self.makeSensitiveStorage(usesTemporaryStore: storagePolicy.usesTemporarySensitiveStore)
        microphonePermissions = MicrophonePermissionClient()
        secrets = ManageSecrets(storage: sensitiveStorage.secrets)
        proEntitlement = ProEntitlementModel.live(
            secrets: sensitiveStorage.secrets,
            defaults: defaults,
            usesTemporaryStore: usesTemporaryMeetingStore, libraryCreatedAt: { storagePolicy.libraryCreatedAt })
        voiceprintStore = sensitiveStorage.voiceprintStore
        voiceGallery = sensitiveStorage.voiceGallery
        commitmentReminders = Self.makeCommitmentReminderModel(
            store: store, usesTemporaryStore: usesTemporaryMeetingStore)
        let selectedAskAnswering = AppSelectedAskMeetingAnswering()
        assistInterviewQuestion = Self.makeInterviewAssist(
            arguments: arguments, selectedAnswering: selectedAskAnswering)
        let semanticSearch = Self.makeSemanticSearchComposition(
            store: store, usesTemporaryStore: usesTemporaryMeetingStore, semanticRuntime: semanticEmbeddingRuntime,
            selectedAnswering: selectedAskAnswering, telemetry: workloadTelemetry,
            backgroundWork: AppBackgroundWorkComposition(
                model: backgroundWork,
                captureState: resourceCaptureState,
                enablesFixture: arguments.contains("-enable-background-work-fixture")))
        semanticIndexingCoordinator = semanticSearch.coordinator
        semanticIndexingSupervisor = semanticSearch.background
        memoryGraphProjectionSupervisor = semanticSearch.memoryGraphBackground
        librarySemanticSearch = semanticSearch.library
        let askUseCase = semanticSearch.ask
        firstRun = Self.makeFirstRunModel(store: store)
        localDataLedger = Self.makeLocalDataLedgerModel(
            store: store, recordingsLocation: recordingsLocation,
            usesTemporaryStore: usesTemporaryStore,
            voiceGallery: voiceGallery, voiceprintStore: voiceprintStore)
        askClient = Self.makeAskModelClient(composition: semanticSearch, store: store)
        recapSkillDelivery = Self.makeRecapSkillDelivery(arguments: arguments, usesTemporaryStore: usesTemporaryStore)
        emailRecapDraftDelivery = Self.makeEmailRecapDraftDelivery(usesTemporaryStore: usesTemporaryStore)
        let upcomingEventSource = AppUpcomingEventSource(
            arguments: arguments,
            usesTemporaryStore: usesTemporaryStore)
        self.upcomingEventSource = upcomingEventSource
        reminderDraftPlatform = Self.makeReminderDraftPlatform(usesTemporaryStore: usesTemporaryStore)
        meetingBriefSkillDelivery = AppMeetingBriefSkillDelivery()
        let meetingBriefSynthesizer: any MeetingBriefSynthesizing =
            usesTemporaryStore
                ? UITestMeetingBriefSynthesizer()
                : AppOnDeviceMeetingBriefSynthesizer()
        let meetingBriefLibrary = AppMeetingBriefLibraryReader(store: store)
        let meetingBriefUseCase = PrepareMeetingBrief(
            ask: askUseCase,
            library: meetingBriefLibrary,
            synthesizer: meetingBriefSynthesizer,
            sources: meetingBriefLibrary)
        self.meetingBriefUseCase = meetingBriefUseCase
        meetingBriefLinesUseCase = LoadMeetingBriefLines(
            lines: meetingBriefLibrary, sources: meetingBriefLibrary)
        let standingBriefPreparer: any StandingPreMeetingBriefPreparing =
            usesTemporaryStore
                && arguments.contains("-simulate-standing-brief-failure-once")
                ? UITestFailOnceStandingBriefPreparer(base: meetingBriefUseCase)
                : meetingBriefUseCase
        standingPreMeetingBriefs = StandingPreMeetingBriefSupervisor(
            store: store,
            preparer: standingBriefPreparer,
            events: upcomingEventSource,
            captureState: resourceCaptureState)
        palette = CommandPaletteController(model: CommandPaletteModel(
            client: askClient,
            proAccess: proEntitlement,
            historyClient: AppCommandPaletteHistoryClient(manager: searchQueryHistory)))
        meetingSync = Self.makeMeetingSyncModel(
            store: store, usesTemporaryStore: usesTemporaryStore,
            telemetry: workloadTelemetry, captureState: resourceCaptureState)
        libraryMarkdownBackup = Self.makeLibraryMarkdownBackupModel(
            store: store, captureState: resourceCaptureState, usesTemporaryStore: usesTemporaryStore)
        markdownVaultAutoSync = MarkdownVaultAutoSyncModel(
            store: store,
            usesTemporaryStore: usesTemporaryStore)
        let mcpLiveWindow = ManageMCPLiveWindow.local(store: store)
        self.mcpLiveWindow = mcpLiveWindow
        let recordingController = recording
        mcpLiveWindowModel = MCPLiveWindowModel(manage: mcpLiveWindow) { enabled in
            recordingController.setMCPLiveWindowEnabled(enabled)
        }
        spotlightIndexer = SpotlightIndexer(
            store: store,
            enabled: !usesTemporaryStore && SpotlightIndexer.indexingAvailable,
            indexingLevel: { SpotlightIndexingPreference.current() },
            telemetry: workloadTelemetry,
            statusChanged: { [weak backgroundWork] status, retryAt in
                await backgroundWork?.receiveSpotlight(
                    status,
                    retryAt: retryAt)
            })
        installSelectedAskResolver(on: selectedAskAnswering)
        startLaunchRefreshes()
        scheduleInitialReadinessRefresh(arguments: arguments)
        startProEntitlement()
    }

    private static func makeTranscriptionScheduler(
        telemetry: ResourceWorkloadTelemetry
    ) -> TranscriptionScheduler {
        IntelligenceScheduler.installSharedTelemetry(telemetry)
        return TranscriptionScheduler(telemetry: telemetry)
    }

    private func scheduleInitialReadinessRefresh(arguments: [String]) {
        guard AppInitialModelReadinessPolicy.schedulesRefresh(
            arguments: arguments) else { return }
        Task { @MainActor [weak self] in await self?.refreshMLXReadiness() }
    }

    private static func makeLocalDataLedgerModel(
        store: MeetingStore,
        recordingsLocation: RecordingsLocation,
        usesTemporaryStore: Bool,
        voiceGallery: VoiceGallery,
        voiceprintStore: VoiceprintStore
    ) -> LocalDataLedgerModel {
        LocalDataLedgerModel(
            client: AppLocalDataLedgerModelClient(useCase: LoadLocalDataLedger(
                meetings: AppLocalMeetingCounter(store: store),
                audio: AppLocalAudioUsageMeter(location: recordingsLocation),
                voices: AppLocalVoiceCounter(
                    usesTemporaryStore: usesTemporaryStore,
                    voiceGallery: voiceGallery,
                    voiceprintStore: voiceprintStore))))
    }

    private static func makeSensitiveStorage(
        usesTemporaryStore: Bool
    ) -> (
        secrets: any SecretStoring,
        voiceprintStore: VoiceprintStore,
        voiceGallery: VoiceGallery
    ) {
        let secrets: any SecretStoring
        let directory: URL
        if usesTemporaryStore {
            secrets = VolatileSecretStore()
            directory = FileManager.default.temporaryDirectory.appendingPathComponent(
                "portavoz-automation-sensitive-\(UUID().uuidString)",
                isDirectory: true)
        } else {
            secrets = KeychainSecretStore()
            directory = VoiceprintStore.defaultDirectory
        }
        return (
            secrets,
            VoiceprintStore(secrets: secrets, directory: directory),
            VoiceGallery(secrets: secrets, directory: directory))
    }

    nonisolated static func openMeetingStoreOffMainActor(
        storagePolicy: AppStorageIsolationPolicy
    ) async throws -> MeetingStore {
        try await Task.detached(priority: .userInitiated) {
            try makeMeetingStore(storagePolicy: storagePolicy, preopenedStore: nil)
        }.value
    }

    nonisolated private static func makeMeetingStore(
        storagePolicy: AppStorageIsolationPolicy,
        preopenedStore: MeetingStore? = nil
    ) throws -> MeetingStore {
        if let preopenedStore {
            return preopenedStore
        }
        if storagePolicy.usesTemporaryMeetingStore
            && ProcessInfo.processInfo.arguments.contains("-simulate-database-newer-schema") {
            _ = try MeetingStore(databaseURL: storagePolicy.meetingStoreURL)
            throw MeetingStoreOpenError.schemaNewerThanApp
        }
        if storagePolicy.simulatesDatabaseOpenFailure {
            // XCUITest-only: materialize a valid disposable source so the
            // recovery-copy journey exercises SQLite read-only backup, then
            // fail before any production service is composed.
            _ = try MeetingStore(databaseURL: storagePolicy.meetingStoreURL)
            throw AppSimulatedDatabaseOpenFailure()
        }
        return try MeetingStore(databaseURL: storagePolicy.meetingStoreURL)
    }

    /// Searchable mutations wake both local search projections. Each process
    /// owner coalesces bursts; semantic maintenance remains storage-resumable
    /// and does not poll while no signal is pending.
    func requestSearchReconciliation() {
        let indexer = spotlightIndexer
        Task { await indexer.requestReindex() }
        guard resourceCaptureState.current == .inactive else {
            backgroundWork.markWaitingForRecording(.semanticIndex)
            backgroundWork.markWaitingForRecording(.memoryGraph)
            return
        }
        semanticIndexingSupervisor.kick()
        requestMemoryGraphReconciliation()
    }

    /// Topology-only mutations wake no text index. Durable graph triggers keep
    /// the cursor safe during capture; capture-stop reconciliation runs it.
    func requestMemoryGraphReconciliation() {
        guard resourceCaptureState.current == .inactive else {
            backgroundWork.markWaitingForRecording(.memoryGraph)
            return
        }
        memoryGraphProjectionSupervisor.kick()
    }

}

extension AppServices {
    // MARK: - Summary engine (D25/M12)

    var summaryEngine: SummaryEngine {
        if let stored = UserDefaults.standard.string(forKey: "summaryEngine"),
            let engine = SummaryEngine(rawValue: stored) {
            return engine
        }
        return foundationModelsCapability.defaultSummaryEngine
    }

    /// The Ollama model chosen in Settings, or nil if none is configured.
    var ollamaModel: String? {
        let model = (UserDefaults.standard.string(forKey: "ollamaModel") ?? "")
            .trimmingCharacters(in: .whitespaces)
        return model.isEmpty ? nil : model
    }

    var foundationModelsCapability: FoundationModelsCapability {
        .current()
    }

    /// Whether the Apple on-device summary engine can run here. Used to only
    /// offer it as a per-meeting override when it would actually work.
    var appleSummaryAvailable: Bool {
        foundationModelsCapability.isAvailable
    }

    /// Live Apuntador admission is bundled and runs without Apple Intelligence.
    /// Foundation Models is an optional refinement/answer lane.
    var companionAvailable: Bool {
        BundledLiveQuestionDetector.resourceIsLoadable
    }

    /// Whether Apuntador can draft answers, not only show questions: Apple
    /// Intelligence, a configured local Ollama/live-eligible MLX engine, or a
    /// BYOK provider that would actually build a client. Pure availability check
    /// with no governor eviction side effects.
    func companionAnswersAvailable() async -> Bool {
        if appleSummaryAvailable { return true }
        // The disposable UI-test store never reaches the Keychain or host
        // runtimes, keeping journeys deterministic and prompt-free.
        if usesTemporaryMeetingStore { return false }
        switch summaryEngine {
        case .appleOnDevice:
            break
        case .ollama:
            if let ollamaModel, await OllamaService.canRunLocally(ollamaModel) { return true }
        case .mlx:
            if await installedLiveMLXSummaryModel() != nil { return true }
        }
        return await companionBYOKClient() != nil
    }

    static func makeModelStore(usesTemporaryStore: Bool) -> ModelStore {
        let identifier = Bundle.main.bundleIdentifier ?? "app.portavoz.mac.unbundled"
        let consumer = ModelStore.Consumer(
            identifier: identifier,
            displayName: identifier.hasSuffix(".dev") ? "Portavoz Dev" : "Portavoz")
        guard usesTemporaryStore else { return .userLibrary(consumer: consumer) }
        return ModelStore(rootDirectory: temporaryModelRoot, consumer: consumer)
    }

    static let temporaryModelRoot = FileManager.default.temporaryDirectory.appendingPathComponent(
        "portavoz-uitest-models-\(UUID().uuidString)",
        isDirectory: true)
}

private extension AppServices {
    static func makeModelServices(
        usesTemporaryStore: Bool
    ) -> (ModelStore, VerifiedModelLifecycle) {
        let store = makeModelStore(usesTemporaryStore: usesTemporaryStore)
        return (store, VerifiedModelLifecycle(store: store))
    }
}
