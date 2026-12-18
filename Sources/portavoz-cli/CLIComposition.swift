import ApplicationKit
import DiarizationKit
import Foundation
import IntegrationsKit
import IntelligenceKit
import PlatformKit
import PortavozCore
import StorageKit

/// The sole construction surface for product-facing CLI commands. Commands
/// receive application workflows and retain only parsing and terminal output.
struct CLIComposition {
    let platform: CLIPlatformDependencies
    private let store: MeetingStore
    let library: QueryMeetingLibrary
    let ask: AskMeetings
    let activeMeetingWindow: ReadActiveMeetingSnapshot

    static func open(
        dbPath: String?,
        platform: CLIPlatformDependencies,
        readOnly: Bool = false
    ) throws -> Self {
        let store: MeetingStore
        if dbPath == ":memory:" {
            store = try MeetingStore.inMemory()
        } else {
            let mode: MeetingStore.OpenMode = readOnly ? .readOnly : .readWrite()
            let databaseURL = dbPath.map { URL(fileURLWithPath: $0) } ?? MeetingStore.defaultDatabaseURL
            store = try MeetingStore(databaseURL: databaseURL, mode: mode)
            if !readOnly, MeetingStore.isDefaultDatabase(databaseURL) {
                store.enableExternalChangePosting()
            }
        }
        let semanticRuntime = CLISemanticEmbeddingRuntime()
        return Self(
            platform: platform,
            store: store,
            library: .local(store: store),
            ask: .local(
                store: store,
                semanticRuntime: semanticRuntime),
            activeMeetingWindow: .local(store: store))
    }
}

/// The CLI is a separate process and has no macOS app resource governor. It
/// still shares one Apple embedding model across every Ask operation in that
/// process instead of constructing a model per query.
actor CLISemanticEmbeddingRuntime:
    SemanticEmbeddingRuntimeClient {
    private var embedder: SentenceEmbedder?

    var hasAvailableAssets: Bool {
        get async {
            guard let embedder = try? model() else { return false }
            return await embedder.hasAvailableAssets
        }
    }

    func semanticEmbeddingProfile() async -> SemanticEmbeddingProfile? {
        guard let embedder = try? model() else { return nil }
        return await embedder.semanticEmbeddingProfile()
    }

    func prepare(allowAssetDownload: Bool) async throws {
        let embedder = try model()
        try await embedder.prepare(
            allowAssetDownload: allowAssetDownload)
    }

    func withPreparedEmbedding<Result: Sendable>(
        allowAssetDownload: Bool,
        operation: @Sendable (
            _ embedder: any SemanticTextEmbedding
        ) async throws -> Result
    ) async throws -> Result {
        let embedder = try model()
        try await embedder.prepare(
            allowAssetDownload: allowAssetDownload)
        return try await operation(embedder)
    }

    private func model() throws -> SentenceEmbedder {
        if let embedder { return embedder }
        let embedder = try SentenceEmbedder()
        self.embedder = embedder
        return embedder
    }
}

/// Process-wide concrete platform/security dependencies for CLI product
/// commands. Benchmark harnesses intentionally retain isolated construction.
struct CLIPlatformDependencies {
    let secretStorage: KeychainSecretStore
    let secrets: ManageSecrets
    let voiceprintStore: VoiceprintStore
    let voiceGallery: VoiceGallery
    var defaultClusteringThreshold: Float {
        PyannoteDiarizer.defaultClusteringThreshold
    }

    init() {
        let secretStorage = KeychainSecretStore()
        self.secretStorage = secretStorage
        secrets = ManageSecrets(storage: secretStorage)
        voiceprintStore = VoiceprintStore(secrets: secretStorage)
        voiceGallery = VoiceGallery(secrets: secretStorage)
    }

    /// Keychain is authoritative when it contains a non-empty value. A
    /// temporary Keychain failure or an absent value may still use the
    /// command's explicit environment-variable fallback.
    func credential(
        for identifier: SecretIdentifier,
        environmentVariable: String
    ) async -> String? {
        if let stored = try? await secrets.value(for: identifier),
           !stored.isEmpty {
            return stored
        }
        guard let fallback = ProcessInfo.processInfo.environment[environmentVariable],
              !fallback.isEmpty
        else { return nil }
        return fallback
    }

    func transcribeAudio(modelsDirectory: String?) -> TranscribeAudioFile {
        TranscribeAudioFile(
            files: CLIFileAdapter(),
            processor: CLIAudioTranscriptionProcessor(
                modelsDirectory: modelsDirectory))
    }

    func diarizeAudio(modelsDirectory: String?) -> DiarizeAudioFile {
        DiarizeAudioFile(
            files: CLIFileAdapter(),
            processor: CLIAudioDiarizationProcessor(
                modelsDirectory: modelsDirectory,
                voiceprintStore: voiceprintStore))
    }

    func summarizeAudio(
        modelsDirectory: String?,
        provider configuration: CLISummaryProviderConfiguration,
        store: MeetingStore?
    ) throws -> SummarizeAudioFile {
        let provider: any SummaryProvider
        switch configuration {
        case .byok(let endpoint, let model, let apiKey):
            // Standalone-file summaries have no library meeting to own a
            // durable receipt; the terminal recorder is the honest ledger for
            // that context and keeps the gateway's recorder requirement typed.
            let recorder: any DataEgressEventRecorder =
                store ?? TerminalDataEgressReceiptRecorder()
            provider = OpenAICompatibleSummaryProvider(
                endpoint: endpoint,
                model: model,
                apiKey: apiKey,
                gateway: URLSessionDataEgressGateway(receiptRecorder: recorder))
        case .onDevice:
            #if canImport(FoundationModels)
            guard #available(macOS 26.0, *) else {
                throw CLISummaryProviderConfigurationError.requiresMacOS26
            }
            if let reason = FoundationModelSummaryProvider.unavailabilityReason() {
                throw CLISummaryProviderConfigurationError.unavailable(reason)
            }
            provider = FoundationModelSummaryProvider()
            #else
            throw CLISummaryProviderConfigurationError.requiresMacOS26
            #endif
        }
        return SummarizeAudioFile(
            files: CLIFileAdapter(),
            processor: CLIAudioSummaryProcessor(
                modelsDirectory: modelsDirectory,
                voiceprintStore: voiceprintStore,
                provider: provider),
            store: store)
    }

    func voiceIdentity(modelsDirectory: String?) -> ManageLocalVoiceIdentity {
        ManageLocalVoiceIdentity(
            files: CLIFileAdapter(),
            identities: CLILocalVoiceIdentityStore(store: voiceprintStore),
            extractor: CLILocalVoiceIdentityExtractor(
                modelsDirectory: modelsDirectory))
    }

    func localModels(modelsDirectory: String?) -> ManageLocalModels {
        ManageLocalModels(models: CLILocalModelLifecycleManager(
            modelsDirectory: modelsDirectory))
    }
}

enum CLISummaryProviderConfiguration: Sendable {
    case onDevice
    case byok(endpoint: URL, model: String, apiKey: String)

    /// Same rule as Settings: remote endpoints require HTTPS.
    static func byokEndpoint(from raw: String) -> URL? {
        BYOKSettings.endpointURL(from: raw)
    }

    static func savedBYOKModel() -> String? {
        BYOKSettings.savedModelAcrossAppDomains()
    }
}

enum CLISummaryProviderConfigurationError: Error, LocalizedError {
    case requiresMacOS26
    case unavailable(String)

    var errorDescription: String? {
        switch self {
        case .requiresMacOS26:
            "on-device summaries need macOS 26+; use --byok as an explicit fallback"
        case .unavailable(let reason):
            reason
        }
    }
}

extension CLIComposition {
    func summarizeAudio(
        modelsDirectory: String?,
        provider configuration: CLISummaryProviderConfiguration
    ) throws -> SummarizeAudioFile {
        try platform.summarizeAudio(
            modelsDirectory: modelsDirectory,
            provider: configuration,
            store: store)
    }

    func exportMeetingDocument(
        publishGist: Bool = false,
        isPublic: Bool = false
    ) -> ExportMeetingDocument {
        let publisher: (any MeetingDocumentPublishing)? = publishGist
            ? CLIGistDocumentPublisher(
                secrets: platform.secrets,
                gateway: URLSessionDataEgressGateway(receiptRecorder: store),
                isPublic: isPublic)
            : nil
        return ExportMeetingDocument(
            library: library,
            documents: CLIMeetingDocumentRenderer(),
            files: CLIFileAdapter(),
            publisher: publisher)
    }

    func publishMeetingActionItems(
        destination: CLIIssueDestination
    ) -> PublishMeetingActionItems {
        let gateway = URLSessionDataEgressGateway(receiptRecorder: store)
        return PublishMeetingActionItems(
            library: library,
            publisher: CLIMeetingActionItemPublisher(
                destination: destination,
                secrets: platform.secrets,
                gateway: gateway))
    }

    func refineMeeting(
        modelsDirectory: String?,
        language: String?,
        vocabulary: [String],
        clusteringThreshold: Float
    ) -> RefineMeetingUseCases {
        RefineMeetingUseCases(
            audioFiles: CLIRefineAudioFiles(),
            preferences: CLIRefineMeetingPreferences(snapshot: .init(
                transcriptLanguage: TranscriptLanguagePolicy(
                    persistedValue: language ?? "auto"),
                vocabulary: vocabulary)),
            processor: CLIRefineMeetingProcessor(
                modelsDirectory: modelsDirectory,
                clusteringThreshold: clusteringThreshold,
                voiceprintStore: platform.voiceprintStore),
            store: store,
            reader: store,
            companion: CLIDisabledRefineCompanion())
    }
}

enum CLIIssueDestination: Sendable {
    case github(repository: String)
    case linear(teamID: String)
}
