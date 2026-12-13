import Foundation
import PortavozCore

/// On-device answer backend for Apuntador (Ollama or embedded MLX) when Apple
/// Intelligence is unavailable. Never routes to cloud endpoints.
public protocol LocalCompanionAnswering: Sendable {
    var providerID: String { get }
    var modelID: String { get }
    var sourceLabel: String { get }

    func answerKnowledge(
        _ question: String,
        instructions: String,
        meetingID: MeetingID?
    ) async throws -> String

    func answerContext(
        _ question: String,
        passages: [RAGPassage],
        meetingID: MeetingID?
    ) async throws -> String
}

/// One response cap for Apuntador knowledge answers on every local engine.
enum LocalCompanionResponseCap {
    static let knowledgeTokens = 260
}

/// Loopback-only Ollama adapter for Apuntador answers.
public struct OllamaCompanionAnswerer: LocalCompanionAnswering {
    public let providerID: String
    public let modelID: String
    public let sourceLabel = "Ollama"

    private let client: OpenAICompatibleRAGClient

    public init(
        model: String,
        gateway: any DataEgressGateway
    ) {
        self.providerID = OllamaService.providerID(model: model)
        self.modelID = model
        self.client = OpenAICompatibleRAGClient(
            endpoint: OllamaService.openAIEndpoint,
            model: model,
            apiKey: "ollama",
            gateway: gateway,
            consentSource: .summaryEngineSettings)
    }

    public func answerKnowledge(
        _ question: String,
        instructions: String,
        meetingID: MeetingID?
    ) async throws -> String {
        try await client.complete(
            system: instructions,
            user: question,
            meetingID: meetingID,
            dataClassification: .meetingAnswerMaterial,
            maximumResponseTokens: LocalCompanionResponseCap.knowledgeTokens)
    }

    public func answerContext(
        _ question: String,
        passages: [RAGPassage],
        meetingID: MeetingID?
    ) async throws -> String {
        let prompt = try RAGAnswerPrompt.make(question: question, passages: passages)
        return try await client.complete(
            system: prompt.system,
            user: prompt.user,
            meetingID: meetingID,
            dataClassification: .meetingAnswerMaterial,
            maximumResponseTokens: RAGAnswerPrompt.maximumResponseTokens)
    }
}

/// Embedded MLX adapter for Apuntador answers using the single process-owned
/// runtime client supplied by application composition.
public struct MLXCompanionAnswerer: LocalCompanionAnswering {
    public var providerID: String { MLXSummaryProvider.providerID(modelID: modelID) }
    public let modelID: String
    public let sourceLabel = "MLX"

    private let modelDirectory: URL
    private let priority: IntelligenceScheduler.Priority
    private let runtime: any MLXSummaryRuntimeClient
    private let ragAnswerer: MLXRAGAnswerer

    public init(
        modelDirectory: URL,
        modelID: String = MLXSummaryProvider.defaultModelID,
        priority: IntelligenceScheduler.Priority = .interactive,
        runtime: any MLXSummaryRuntimeClient
    ) {
        self.modelDirectory = modelDirectory
        self.modelID = modelID
        self.priority = priority
        self.runtime = runtime
        self.ragAnswerer = MLXRAGAnswerer(
            modelDirectory: modelDirectory,
            priority: priority,
            runtime: runtime)
    }

    public func answerKnowledge(
        _ question: String,
        instructions: String,
        meetingID _: MeetingID?
    ) async throws -> String {
        try await IntelligenceScheduler.mlx.run(priority) {
            try await runtime.respond(
                system: instructions,
                user: question,
                directory: modelDirectory,
                tuning: .freeText(maxTokens: LocalCompanionResponseCap.knowledgeTokens))
        }
    }

    public func answerContext(
        _ question: String,
        passages: [RAGPassage],
        meetingID _: MeetingID?
    ) async throws -> String {
        try await ragAnswerer.answer(question: question, passages: passages)
    }
}
