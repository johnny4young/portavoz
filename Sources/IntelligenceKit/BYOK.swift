import Foundation
import PortavozCore

/// Pure OpenAI-compatible `/chat/completions` request/response codec shared by
/// gateway-backed capability clients. It deliberately owns no transport.
enum OpenAICompatibleChatCodec {
    // MARK: - Request/response shapes (static + pure for tests)

    // Firma interna estable que refleja el cuerpo de chat/completions.
    // swiftlint:disable:next function_parameter_count
    static func urlRequest(
        endpoint: URL, model: String, apiKey: String,
        system: String, user: String,
        temperature: Double, maxTokens: Int?,
        timeoutInterval: TimeInterval = 180
    ) throws -> URLRequest {
        var body: [String: Any] = [
            "model": model,
            "temperature": temperature,
            "messages": [
                ["role": "system", "content": system],
                ["role": "user", "content": user]
            ]
        ]
        if let maxTokens { body["max_tokens"] = maxTokens }

        var urlRequest = URLRequest(url: endpoint.appendingPathComponent("chat/completions"))
        urlRequest.httpMethod = "POST"
        urlRequest.timeoutInterval = max(5, timeoutInterval)
        urlRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
        urlRequest.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        urlRequest.httpBody = try JSONSerialization.data(withJSONObject: body)
        return urlRequest
    }

    // DTOs de la respuesta chat/completions, aplanados a nivel de tipo
    // (nesting ≤ 1). El anidamiento Decodable no necesita reflejar el JSON.
    private struct ChatResponse: Decodable {
        let choices: [Choice]
    }
    private struct Choice: Decodable {
        let message: ChatCompletionMessage
    }
    private struct FinishReasonResponse: Decodable {
        let choices: [FinishReasonChoice]?
        /// Ollama's native field; its OpenAI-compatible layer reports `finish_reason`.
        let doneReason: String?
    }
    private struct FinishReasonChoice: Decodable {
        let finishReason: String?
    }

    /// True for an error body saying the prompt exceeded the model's context
    /// (OpenAI `context_length_exceeded`, or Ollama/llama.cpp wording). The
    /// message is only matched, never surfaced, since it can echo the prompt.
    static func exceedsContext(_ data: Data) -> Bool {
        guard
            let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return false }
        let error = object["error"] as? [String: Any]
        let identifiers = ["code", "type"].compactMap { error?[$0] as? String }
        if identifiers.contains("context_length_exceeded") { return true }
        let message = ((error?["message"] as? String) ?? (object["error"] as? String) ?? "").lowercased()
        return ["context length", "context window", "maximum context", "exceeds the context"]
            .contains { message.contains($0) }
    }

    /// True when the server stopped at the output-token cap.
    static func stoppedAtTokenLimit(_ data: Data) -> Bool {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        guard let response = try? decoder.decode(FinishReasonResponse.self, from: data) else {
            return false
        }
        let reasons = [response.choices?.first?.finishReason, response.doneReason]
        return reasons.contains("length")
    }

    static func parseContent(_ data: Data) throws -> String {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        guard
            let message = try? decoder.decode(ChatResponse.self, from: data)
                .choices.first?.message
        else {
            throw IntelligenceError.providerFailed("response is not a chat completion")
        }
        let answered = message.content.map { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        if answered == true, let content = message.content { return content }
        // Thinking models can spend the whole token budget before answering.
        if message.hasReasoning {
            throw IntelligenceError.providerFailed("the model returned only its reasoning, no answer")
        }
        guard let content = message.content else {
            throw IntelligenceError.providerFailed("response is not a chat completion")
        }
        return content
    }

    static func responseContent(data: Data, statusCode: Int) throws -> String {
        guard (200..<300).contains(statusCode) else {
            // Only the provider's identifier-shaped error code: free text may echo the prompt.
            let code = providerErrorCode(data).map { ", \($0)" } ?? ""
            throw IntelligenceError.providerFailed("HTTP \(statusCode) (\(data.count) bytes\(code))")
        }
        return try parseContent(data)
    }

    /// `error.code` or `error.type` from an OpenAI-style error body, when it
    /// is a short identifier such as `model_not_found`.
    static func providerErrorCode(_ data: Data) -> String? {
        guard
            let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let error = object["error"] as? [String: Any]
        else { return nil }
        for key in ["code", "type"] {
            guard let value = error[key] as? String,
                  (1...64).contains(value.count),
                  value.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "_-.".contains($0)) })
            else { continue }
            return value
        }
        return nil
    }

    /// Free-text answer without the model's reasoning. Throws when reasoning
    /// never finished, so callers fall back instead of showing it.
    static func answerContent(data: Data, statusCode: Int) throws -> String {
        let content = try responseContent(data: data, statusCode: statusCode)
        guard let answer = ReasoningEnvelope.visibleText(content) else {
            throw IntelligenceError.providerFailed("the model's reasoning never finished, so it returned no answer")
        }
        return answer
    }
}

private struct ChatCompletionMessage: Decodable {
    let content: String?
    let hasReasoning: Bool

    private enum CodingKeys: String, CodingKey { case content, reasoning, reasoningContent }

    // Providers shape the reasoning field differently; any non-empty value counts.
    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        content = try container.decodeIfPresent(String.self, forKey: .content)
        hasReasoning = [CodingKeys.reasoning, .reasoningContent].contains { key in
            (try? container.decodeNil(forKey: key)) == false
                && (try? container.decode(String.self, forKey: key))?.isEmpty != true
        }
    }
}

/// OpenAI-compatible summary adapter. It cannot perform transport without the
/// shared egress gateway, regardless of whether the endpoint is local Ollama
/// or a remote BYOK provider.
public struct OpenAICompatibleSummaryClient: Sendable {
    public static let defaultRequestTimeout: TimeInterval = 180

    public let endpoint: URL
    public let model: String
    public let requestTimeout: TimeInterval
    private let apiKey: String
    private let gateway: any DataEgressGateway
    private let consentSource: DataEgressConsentSource

    public init(
        endpoint: URL,
        model: String,
        apiKey: String,
        gateway: any DataEgressGateway,
        consentSource: DataEgressConsentSource = .explicitSummaryProvider,
        requestTimeout: TimeInterval = OpenAICompatibleSummaryClient.defaultRequestTimeout
    ) {
        self.endpoint = endpoint
        self.model = model
        self.apiKey = apiKey
        self.gateway = gateway
        self.consentSource = consentSource
        self.requestTimeout = max(5, requestTimeout)
    }

    public var providerLabel: String { endpoint.host ?? "BYOK" }
    var isLocalDeviceEndpoint: Bool {
        endpoint.host.map { DataEgressDestination.scope(forHost: $0) == .localDevice } ?? false
    }

    var destination: DataEgressDestination {
        DataEgressDestination(url: endpoint.appendingPathComponent("chat/completions"))
    }

    func completeSummary(
        system: String,
        user: String,
        meetingID: MeetingID,
        maxTokens: Int? = nil,
        reportsSummaryFailures: Bool = false
    ) async throws -> String {
        let networkRequest = try OpenAICompatibleChatCodec.urlRequest(
            endpoint: endpoint,
            model: model,
            apiKey: apiKey,
            system: system,
            user: user,
            temperature: 0.1,
            maxTokens: maxTokens,
            timeoutInterval: requestTimeout)
        let metadata = DataEgressRequest(
            operation: .summaryGeneration,
            destination: destination,
            dataClassification: .meetingSummaryMaterial,
            meetingID: meetingID,
            consentSource: consentSource,
            providerDisclosure: DataEgressProviderDisclosure(
                providerID: providerLabel,
                modelID: model))
        let response = try await gateway.perform(networkRequest, metadata: metadata)
        // Checked before parsing: a cap hit mid-reasoning has no answer to parse.
        if reportsSummaryFailures {
            if OpenAICompatibleChatCodec.stoppedAtTokenLimit(response.data) {
                throw SummaryGenerationError.truncated
            }
            if !(200..<300).contains(response.statusCode),
               OpenAICompatibleChatCodec.exceedsContext(response.data) {
                throw SummaryGenerationError.contextOverflow
            }
        }
        return try OpenAICompatibleChatCodec.responseContent(
            data: response.data,
            statusCode: response.statusCode)
    }
}

struct CompanionDataEgressContext: Sendable {
    let meetingID: MeetingID?
    let consentSource: DataEgressConsentSource
}

/// Companion's OpenAI-compatible adapter. Unlike the general summary client,
/// it cannot perform transport without the shared egress policy gateway.
public struct CompanionBYOKClient: Sendable {
    public static let defaultRequestTimeout: TimeInterval = 60

    public let endpoint: URL
    public let model: String
    public let requestTimeout: TimeInterval
    private let apiKey: String
    private let gateway: any DataEgressGateway

    public init(
        endpoint: URL,
        model: String,
        apiKey: String,
        gateway: any DataEgressGateway,
        requestTimeout: TimeInterval = CompanionBYOKClient.defaultRequestTimeout
    ) {
        self.endpoint = endpoint
        self.model = model
        self.apiKey = apiKey
        self.gateway = gateway
        self.requestTimeout = max(5, requestTimeout)
    }

    public var providerLabel: String { endpoint.host ?? "BYOK" }

    var destination: DataEgressDestination {
        DataEgressDestination(url: endpoint.appendingPathComponent("chat/completions"))
    }

    func completeCompanionQuestion(
        system: String,
        user: String,
        maxTokens: Int,
        context: CompanionDataEgressContext
    ) async throws -> String {
        let networkRequest = try OpenAICompatibleChatCodec.urlRequest(
            endpoint: endpoint,
            model: model,
            apiKey: apiKey,
            system: system,
            user: user,
            temperature: 0.3,
            maxTokens: maxTokens,
            timeoutInterval: requestTimeout)
        let metadata = DataEgressRequest(
            operation: .companionKnowledgeAnswer,
            destination: destination,
            dataClassification: .meetingQuestionOnly,
            meetingID: context.meetingID,
            consentSource: context.consentSource,
            providerDisclosure: DataEgressProviderDisclosure(
                providerID: providerLabel,
                modelID: model))
        let response = try await gateway.perform(networkRequest, metadata: metadata)
        return try OpenAICompatibleChatCodec.answerContent(
            data: response.data,
            statusCode: response.statusCode)
    }
}

/// Where the BYOK choice lives. Endpoint and model are plain preferences;
/// the API key is ONLY in the Keychain. Reading yields a ready client or
/// nil — callers never see half-configured state.
public enum BYOKSettings {
    public static let endpointKey = "byokEndpoint"
    public static let modelKey = "byokModel"
    public static let companionEnabledKey = "companionBYOKEnabled"

    /// A usable HTTPS URL (or loopback HTTP URL) with a host, or nil. Remote
    /// endpoints require HTTPS so credentials and requests are not sent in plaintext.
    public static func endpointURL(from raw: String) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard
            let url = URL(string: trimmed),
            let scheme = url.scheme?.lowercased(),
            let host = url.host?.lowercased(),
            !host.isEmpty
        else { return nil }
        if scheme == "https" {
            return url
        }
        if scheme == "http", DataEgressDestination.scope(forHost: host) == .localDevice {
            return url
        }
        return nil
    }

    /// Assembles a client from raw pieces; nil when anything is missing.
    public static func client(
        endpoint: String,
        model: String,
        apiKey: String?,
        gateway: any DataEgressGateway,
        consentSource: DataEgressConsentSource = .explicitSummaryProvider
    ) -> OpenAICompatibleSummaryClient? {
        let trimmedModel = model.trimmingCharacters(in: .whitespaces)
        guard
            let apiKey, !apiKey.isEmpty, !trimmedModel.isEmpty,
            let url = endpointURL(from: endpoint)
        else { return nil }
        return OpenAICompatibleSummaryClient(
            endpoint: url,
            model: trimmedModel,
            apiKey: apiKey,
            gateway: gateway,
            consentSource: consentSource)
    }

    /// The companion's BYOK client — non-nil ONLY when the user configured
    /// endpoint+model+key AND flipped the companion opt-in (D26). Missing
    /// pieces degrade to on-device, never to an error.
    public static func companionClient(
        isEnabled: Bool,
        endpoint: String,
        model: String,
        apiKey: String?,
        gateway: any DataEgressGateway
    ) -> CompanionBYOKClient? {
        let model = model.trimmingCharacters(in: .whitespaces)
        guard isEnabled, let apiKey, !apiKey.isEmpty, !model.isEmpty,
              let endpoint = endpointURL(from: endpoint)
        else { return nil }
        return CompanionBYOKClient(
            endpoint: endpoint,
            model: model,
            apiKey: apiKey,
            gateway: gateway)
    }
}
