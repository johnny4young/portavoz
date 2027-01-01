import ApplicationKit
import Foundation
import IntegrationsKit
import IntelligenceKit
import ModelStoreKit
import OSLog
import PlatformKit
import PortavozCore
import StorageKit
import TranscriptionKit

private let summaryFailureLogger = Logger(
    subsystem: "app.portavoz.mac",
    category: "summary-generation")

extension AppServices {
    /// ApplicationKit commands composed from the real local adapters.
    var meetingLifecycle: MeetingLifecycleUseCases { .init(store: store, acquisition: audioImportFiles) }
    var audioImportFiles: LocalAudioImportFiles {
        .init(root: audioRoot, fallbackRoot: recordingsLocation.defaultRoot)
    }
    var meetingPurge: MeetingPurgeUseCases {
        let files = AppMeetingAudioFiles(location: recordingsLocation)
        return .init(
            store: store,
            audioFiles: files,
            acquisition: LocalAudioImportFiles(root: audioRoot, fallbackRoot: recordingsLocation.defaultRoot),
            availability: files)
    }

    func drainPendingAudioRemovals() async throws -> DrainPendingAudioRemovalsResult {
        let files = AppMeetingAudioFiles(location: recordingsLocation)
        return try await DrainPendingAudioRemovals(
            store: store,
            audioFiles: files,
            availability: files,
            storageMutex: recordingStorageMutex,
            acquisition: LocalAudioImportFiles(
                root: recordingsLocation.currentRoot(), fallbackRoot: recordingsLocation.defaultRoot)
        ).execute(())
    }

    func loadTrashDriveStatus(
        cutoff: Date = Date().addingTimeInterval(-30 * 86_400)
    ) async -> TrashDriveStatus {
        let availability = AppMeetingAudioFiles(location: recordingsLocation)
        return (try? await TrashDriveStatus.load(
            cutoff: cutoff,
            store: store,
            availability: availability)) ?? .clear
    }
    /// One resolver literal shared by every generation use case, so a new
    /// consumer inherits FM/Ollama/MLX/BYOK routing without duplication.
    var summaryProviderResolver: AppSummaryRegenerationProviderResolver {
        AppSummaryRegenerationProviderResolver(
            defaultEngine: summaryEngine,
            ollamaModel: ollamaModel,
            mlxModel: { [weak self] in await self?.installedMLXSummaryModel() },
            captureMLXModel: { [weak self] in await self?.captureMLXModel() },
            mlxProvider: { [weak self] model, priority in
                guard let self else {
                    return AppUnavailableSummaryProvider()
                }
                return self.makeMLXSummaryProvider(
                    modelDirectory: model.directory,
                    modelID: model.descriptor.id,
                    priority: priority)
            },
            foundationModelsCapability: foundationModelsCapability,
            gateway: dataEgressGateway)
    }

    var regenerateSummary: RegenerateSummary {
        RegenerateSummary(
            store: store,
            preferences: AppSummaryRegenerationPreferences(),
            providers: summaryProviderResolver,
            onFailure: Self.logSummaryFailure)
    }

    /// One content-free log line for every summary path; a cancellation is
    /// expected flow, so it never logs at error level.
    nonisolated static func logSummaryFailure(_ event: SummaryGenerationFailureEvent) {
        let provider = event.providerID
        let model = event.modelID
        let detail = event.detail.rawValue
        let category = event.category.rawValue
        let durationMs = event.durationMilliseconds
        let level: OSLogType = event.category.outcome == .cancelled ? .info : .error
        summaryFailureLogger.log(
            level: level,
            """
            summary failed provider=\(provider, privacy: .public) \
            model=\(model, privacy: .public) \
            detail=\(detail, privacy: .public) \
            category=\(category, privacy: .public) \
            durationMs=\(durationMs, privacy: .public)
            """)
    }

    var enhanceMeetingNotes: EnhanceMeetingNotes {
        EnhanceMeetingNotes(
            store: store,
            preferences: AppSummaryRegenerationPreferences(),
            providers: summaryProviderResolver,
            onFailure: Self.logSummaryFailure)
    }

    func startLaunchRefreshes() {
        Task { @MainActor [weak self] in await self?.mcpLiveWindowModel.refresh() }
        Task { @MainActor [weak self] in await self?.migrateBYOKKeyHostIfNeeded() }
    }

    /// Binds a stored key saved before host tracking to its endpoint, once per install.
    func migrateBYOKKeyHostIfNeeded() async {
        guard let hasStoredKey = try? await secrets.contains(.byokAPIKey) else { return }
        BYOKSettings.migrateStoredKeyHostIfNeeded(in: defaults, hasStoredKey: hasStoredKey)
    }

    /// Resolves the opt-in Companion client from app preferences plus the
    /// async secret workflow. IntelligenceKit receives only explicit values.
    /// The stored Keychain API key is attached only when the current endpoint's
    /// host matches the host for which the key was saved.
    func companionBYOKClient(
        gateway: (any DataEgressGateway)? = nil
    ) async -> CompanionBYOKClient? {
        let endpoint = defaults.string(forKey: BYOKSettings.endpointKey) ?? ""
        let endpointURL = BYOKSettings.endpointURL(from: endpoint)
        let savedKeyHost = defaults.string(forKey: BYOKSettings.apiKeyEndpointHostKey)
        let apiKey: String?
        if let endpointURL,
           BYOKSettings.canAttachStoredKey(to: endpointURL, savedKeyHost: savedKeyHost) {
            apiKey = try? await secrets.value(for: .byokAPIKey)
        } else {
            apiKey = nil
        }
        guard let client = BYOKSettings.companionClient(
            isEnabled: defaults.bool(forKey: BYOKSettings.companionEnabledKey),
            endpoint: endpoint,
            model: defaults.string(forKey: BYOKSettings.modelKey) ?? "",
            apiKey: apiKey,
            gateway: gateway ?? dataEgressGateway)
        else { return nil }
        return client.observing(
            isCurrent: { [weak self] in
                // Resolving again applies every consent rule: the switch, the key and its host.
                guard let current = await self?.companionBYOKClient() else { return false }
                return current.sharesConfiguration(with: client)
            },
            reasoningBudgetExhausted: { [weak self] in
                await self?.recordBYOKReasoningBudgetExhausted()
            })
    }

    /// Nil keeps a disposable run from writing to the user's real preferences.
    private var byokNoticeDefaults: UserDefaults? {
        usesTemporaryMeetingStore && defaults === UserDefaults.standard ? nil : defaults
    }

    func recordBYOKReasoningBudgetExhausted() {
        guard let byokNoticeDefaults else { return }
        BYOKSettings.recordReasoningBudgetExhausted(in: byokNoticeDefaults)
        showBYOKReasoningBudgetNotice = BYOKSettings.shouldShowReasoningBudgetNotice(in: byokNoticeDefaults)
    }

    func dismissBYOKReasoningBudgetNotice() {
        if let byokNoticeDefaults { BYOKSettings.dismissReasoningBudgetNotice(in: byokNoticeDefaults) }
        showBYOKReasoningBudgetNotice = false
    }

    func resetBYOKReasoningBudgetNotice() {
        if let byokNoticeDefaults { BYOKSettings.resetReasoningBudgetNotice(in: byokNoticeDefaults) }
        showBYOKReasoningBudgetNotice = false
    }

    /// Queries the provider's read-only `GET /models` catalog on explicit user
    /// demand. Disposable UI-test runs stay offline with a synthetic catalog.
    /// The stored Keychain API key is attached only when `endpoint`'s host
    /// matches the host for which the key was saved, preventing accidental
    /// credential leaks to a newly typed endpoint.
    func listBYOKModels(endpoint: URL, apiKeyOverride: String?) async throws -> [String] {
        if usesTemporaryMeetingStore {
            return ["chat-standard", "reasoning-preview"]
        }
        let apiKey: String?
        if let apiKeyOverride, !apiKeyOverride.isEmpty {
            apiKey = apiKeyOverride
        } else {
            let savedKeyHost = defaults.string(forKey: BYOKSettings.apiKeyEndpointHostKey)
            if BYOKSettings.canAttachStoredKey(to: endpoint, savedKeyHost: savedKeyHost) {
                apiKey = try await secrets.value(for: .byokAPIKey)
            } else {
                apiKey = nil
            }
        }
        return try await BYOKModelDiscovery.listModels(endpoint: endpoint, apiKey: apiKey)
    }

    /// Local Ollama or embedded MLX answerer for Apuntador when Apple
    /// Intelligence is unavailable. Never touches remote endpoints.
    func localCompanionAnswerer() async -> (any LocalCompanionAnswering)? {
        guard !usesTemporaryMeetingStore else { return nil }
        switch summaryEngine {
        case .appleOnDevice:
            return nil
        case .ollama:
            guard let ollamaModel, await OllamaService.canRunLocally(ollamaModel) else { return nil }
            return OllamaService.companionAnswerer(
                model: ollamaModel,
                gateway: dataEgressGateway)
        case .mlx:
            // Same model and admission as `companionAnswersAvailable()` promises:
            // the runtime alone judges a load, and moderate pressure passes.
            guard let model = await installedLiveMLXSummaryModel() else { return nil }
            return makeMLXCompanionAnswerer(
                modelDirectory: model.directory,
                modelID: model.descriptor.id,
                priority: .interactive,
                workloadClass: .liveInteractive)
        }
    }

    /// Bounded past-meeting FTS snippets to ground live Apuntador answers in
    /// prior decisions and discussions without mutating current-meeting evidence.
    func pastMeetingPassagesForCompanion(
        question: String,
        excluding meetingID: MeetingID
    ) async -> [RAGPassage] {
        guard !usesTemporaryMeetingStore else { return [] }
        let keywords = question
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { $0.count >= 4 }
            .prefix(8)
            .joined(separator: " ")
        guard !keywords.isEmpty else { return [] }
        let hits = (try? await store.search(keywords, limit: 6, requireAll: false)) ?? []
        var passages: [RAGPassage] = []
        passages.reserveCapacity(3)
        for hit in hits where hit.meetingID != meetingID {
            let clean = hit.text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            guard !clean.isEmpty else { continue }
            let bounded = clean.count > 260 ? String(clean.prefix(257)) + "..." : clean
            passages.append(RAGPassage(
                segmentID: hit.segmentID,
                meetingID: hit.meetingID,
                meetingTitle: hit.meetingTitle,
                timestamp: hit.startTime,
                text: bounded))
            if passages.count == 3 { break }
        }
        return passages
    }

    /// Refines the already-published deterministic rolling checkpoint with
    /// the explicitly selected local engine. Unavailable assets return nil;
    /// provider failures and cancellation remain errors so the controller can
    /// fence them without confusing them with a successful empty refinement.
    func refineLiveSummary(
        checkpoint: DeterministicLiveSummaryCheckpoint,
        meetingID: MeetingID,
        speakers: [Speaker],
        targetLanguage: String,
        glossary: [String],
        contextItems: [ContextItem]
    ) async throws -> String? {
        let arguments = ProcessInfo.processInfo.arguments
        if arguments.contains("-use-temp-store"),
            !arguments.contains("-allow-live-summary-provider") {
            return nil
        }
        let mlxModel = summaryEngine == .mlx ? await installedLiveMLXSummaryModel() : nil
        guard await admitLiveLanguageInference(for: mlxModel?.descriptor) else { return nil }

        let request = SummaryRequest(
            meetingID: meetingID,
            segments: checkpoint.segments,
            speakers: speakers,
            recipe: .general,
            targetLanguage: targetLanguage,
            glossary: glossary,
            glossaryEntries: LearnedVocabularyStore.loadGlossaryEntries(),
            contextItems: contextItems)
        let descriptor = ResourceWorkloadDescriptor(
            workloadClass: .liveInteractive,
            kind: .languageInference,
            operation: .execute)

        switch summaryEngine {
        case .appleOnDevice:
            guard foundationModelsCapability.isAvailable else { return nil }
            #if canImport(FoundationModels)
            guard #available(macOS 26.0, *) else { return nil }
            return try await withLiveSummaryRefinementTimeout(.seconds(12)) {
                try await self.workloadTelemetry.measure(descriptor) {
                    try await FoundationModelSummaryProvider().summarizeNotes(
                        checkpoint.material,
                        request: request,
                        priority: .background).markdown
                }
            }
            #else
            return nil
            #endif
        case .ollama:
            guard let ollamaModel else { return nil }
            let provider = OllamaService.summaryProvider(
                model: ollamaModel,
                gateway: dataEgressGateway,
                consentSource: .summaryEngineSettings)
            return try await withLiveSummaryRefinementTimeout(.seconds(12)) {
                try await self.workloadTelemetry.measure(descriptor) {
                    try await provider.summarize(request).markdown
                }
            }
        case .mlx:
            guard let model = mlxModel else { return nil }
            let provider = makeMLXSummaryProvider(
                modelDirectory: model.directory,
                modelID: model.descriptor.id,
                priority: .background,
                workloadClass: .liveInteractive)
            return try await withLiveSummaryRefinementTimeout(.seconds(12)) {
                try await self.workloadTelemetry.measure(descriptor) {
                    try await provider.summarize(request).markdown
                }
            }
        }
    }
}

struct LiveSummaryRefinementTimeoutError: Error {}

private enum LiveSummaryRefinementTimedResult<Value: Sendable>: Sendable {
    case value(Value)
    case timedOut
}

func withLiveSummaryRefinementTimeout<Value: Sendable>(
    _ duration: Duration,
    operation: @escaping @Sendable () async throws -> Value
) async throws -> Value {
    try await withThrowingTaskGroup(
        of: LiveSummaryRefinementTimedResult<Value>.self
    ) { group in
        group.addTask { .value(try await operation()) }
        group.addTask {
            try await Task.sleep(for: duration)
            return .timedOut
        }
        defer { group.cancelAll() }
        guard let first = try await group.next() else {
            throw CancellationError()
        }
        switch first {
        case .value(let value):
            return value
        case .timedOut:
            throw LiveSummaryRefinementTimeoutError()
        }
    }
}

/// Production filesystem adapter for permanent meeting-audio removal. It
/// covers the current and default roots, and refuses while a configured
/// custom root is unavailable so the tombstone stays in Recently deleted.
private struct AppMeetingAudioFiles: MeetingAudioFiles, RecordingRootAvailability {
    let location: RecordingsLocation

    func removeAudioDirectory(_ relativePath: String) throws {
        try location.removeAudioDirectory(relativePath)
    }

    func unavailableConfiguredRootPath() -> String? {
        location.unavailableConfiguredRoot()?.path
    }

    func hasReachableAudioDirectory(_ relativePath: String) -> Bool {
        location.hasReachableAudioDirectory(relativePath)
    }

    func validateAudioDirectoryRemoval(_ relativePath: String) throws {
        try location.validateAudioDirectoryRemoval(relativePath)
    }
}

private struct AppSummaryRegenerationPreferences: SummaryRegenerationPreferences {
    func glossary() -> [String] {
        LearnedVocabularyStore.mergedVocabulary()
    }

    func glossaryEntries() -> [GlossaryEntry] {
        LearnedVocabularyStore.loadGlossaryEntries()
    }
}

struct AppSummaryRegenerationProviderResolver: SummaryRegenerationProviderResolver {
    let defaultEngine: SummaryEngine
    let ollamaModel: String?
    var mlxModel: @Sendable () async -> AppMLXSummaryModel?
    /// The model answers use while a recording limits its size, else nil.
    var captureMLXModel: @Sendable () async -> AppMLXSummaryModel? = { nil }
    let mlxProvider: @MainActor @Sendable (
        _ model: AppMLXSummaryModel,
        _ priority: IntelligenceScheduler.Priority
    ) -> any SummaryProvider
    let foundationModelsCapability: FoundationModelsCapability
    let gateway: any DataEgressGateway

    /// For work that cannot wait for a recording to end: while one is active, it
    /// uses the model the recording allows.
    var yieldingToCapture: Self {
        var copy = self
        copy.mlxModel = { [captureMLXModel, mlxModel] in
            if let live = await captureMLXModel() { return live }
            return await mlxModel()
        }
        return copy
    }

    func resolve(
        override: SummaryEngine?
    ) async -> SummaryRegenerationProviderResolution {
        switch override ?? defaultEngine {
        case .ollama:
            guard let ollamaModel else {
                return .unavailable(.ollamaModelNotSelected)
            }
            return .available(
                AppDirectSummaryRegenerationProvider(
                    provider: OllamaService.summaryProvider(
                        model: ollamaModel,
                        gateway: gateway,
                        consentSource: .summaryEngineSettings),
                    providerID: OllamaService.providerID(model: ollamaModel),
                    modelID: ollamaModel,
                    modelRevision: nil))
        case .mlx:
            guard let model = await mlxModel() else {
                return .unavailable(.mlxModelNotDownloaded)
            }
            return .available(
                AppDirectSummaryRegenerationProvider(
                    provider: await mlxProvider(model, .interactive),
                    providerID: MLXSummaryProvider.providerID(modelID: model.descriptor.id),
                    modelID: model.descriptor.id,
                    modelRevision: model.descriptor.revision))
        case .appleOnDevice:
            break
        }

        switch foundationModelsCapability {
        case .requiresMacOS26:
            return .unavailable(.requiresMacOS26)
        case .unavailable(let reason):
            return .unavailable(.appleOnDevice(reason: reason))
        case .available:
            break
        }
        #if canImport(FoundationModels)
        guard #available(macOS 26.0, *) else {
            return .unavailable(.requiresMacOS26)
        }
        return .available(AppFoundationSummaryRegenerationProvider())
        #else
        return .unavailable(.requiresMacOS26)
        #endif
    }

    /// Samples the same explicit engine choice for manual Ask without
    /// borrowing summary output contracts or silently falling through to a
    /// different provider when the selected engine is unavailable.
    func resolveAsk(
        mlxProvider: @MainActor @Sendable (
            _ directory: URL,
            _ priority: IntelligenceScheduler.Priority
        ) -> any RAGTextAnswering
    ) async -> AppAskAnswerProviderResolution {
        switch defaultEngine {
        case .ollama:
            guard let ollamaModel else {
                return .unavailable(.ollamaModelNotSelected)
            }
            return .available(OllamaService.askAnswerer(
                model: ollamaModel,
                gateway: gateway))
        case .mlx:
            guard let model = await yieldingToCapture.mlxModel() else {
                return .unavailable(.mlxModelNotDownloaded)
            }
            return .available(await mlxProvider(model.directory, .interactive))
        case .appleOnDevice:
            break
        }

        switch foundationModelsCapability {
        case .requiresMacOS26:
            return .unavailable(.requiresMacOS26)
        case .unavailable(let reason):
            return .unavailable(.appleOnDevice(reason: reason))
        case .available:
            break
        }
        #if canImport(FoundationModels)
        guard #available(macOS 26.0, *) else {
            return .unavailable(.requiresMacOS26)
        }
        return .available(RAGAnswerer())
        #else
        return .unavailable(.requiresMacOS26)
        #endif
    }
}

private enum AppSummaryRegenerationProviderError: Error {
    case translationUnsupported
}

struct AppUnavailableSummaryProvider: SummaryProvider {
    func summarize(_ request: SummaryRequest) async throws -> SummaryDraft {
        throw CancellationError()
    }
}

private struct AppDirectSummaryRegenerationProvider: SummaryRegenerationProvider {
    let provider: any SummaryProvider
    let providerID: String
    let modelID: String
    let modelRevision: String?
    let reusePolicy = SummaryRegenerationReusePolicy.none
    let failurePresentation = SummaryRegenerationFailurePresentation.localModelNotice

    func summarize(_ request: SummaryRequest) async throws -> SummaryDraft {
        try await provider.summarize(request)
    }

    func translate(
        _ pivot: SummaryDraft,
        to targetLanguage: String,
        glossary: [String]
    ) async throws -> SummaryDraft {
        throw AppSummaryRegenerationProviderError.translationUnsupported
    }
}

#if canImport(FoundationModels)
@available(macOS 26.0, *)
private struct AppFoundationSummaryRegenerationProvider: SummaryRegenerationProvider {
    let providerID = FoundationModelSummaryProvider.providerID
    let modelID = "system-language-model"
    let modelRevision: String? = nil
    let reusePolicy = SummaryRegenerationReusePolicy.fingerprintCacheAndTranslationPivot
    let failurePresentation = SummaryRegenerationFailurePresentation.silent
    private let provider = FoundationModelSummaryProvider()

    func summarize(_ request: SummaryRequest) async throws -> SummaryDraft {
        try await provider.summarize(request)
    }

    func translate(
        _ pivot: SummaryDraft,
        to targetLanguage: String,
        glossary: [String]
    ) async throws -> SummaryDraft {
        try await provider.translate(
            pivot,
            to: targetLanguage,
            glossary: glossary)
    }
}
#endif
