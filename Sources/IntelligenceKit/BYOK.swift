import Foundation
import PortavozCore

/// Token-limit field accepted by an OpenAI-compatible `/chat/completions` endpoint.
public enum OpenAICompatibleTokenLimitField: String, Codable, Equatable, Sendable {
    case maxTokens = "max_tokens"
    case maxCompletionTokens = "max_completion_tokens"
}

/// Request-parameter dialect remembered per `(endpoint, model)`. Standard chat
/// endpoints accept `max_tokens` and `temperature`; reasoning models reject one
/// or both and require `max_completion_tokens` with default temperature.
public struct OpenAICompatibleRequestVariant: Equatable, Sendable {
    public let tokenLimitField: OpenAICompatibleTokenLimitField
    public let omitsTemperature: Bool

    public static let standard = Self(tokenLimitField: .maxTokens, omitsTemperature: false)
    public static let reasoningCompatible = Self(
        tokenLimitField: .maxCompletionTokens, omitsTemperature: true)

    public init(tokenLimitField: OpenAICompatibleTokenLimitField, omitsTemperature: Bool) {
        self.tokenLimitField = tokenLimitField
        self.omitsTemperature = omitsTemperature
    }
}

/// Process-scoped cache of what completed `/chat/completions` requests proved, keyed by
/// normalized endpoint and model. The dialect and the larger cap are separate facts.
public final class OpenAICompatibleRequestVariantCache: @unchecked Sendable {
    public static let shared = OpenAICompatibleRequestVariantCache()

    private let lock = NSLock()
    private var learned: [String: Learned] = [:]
    private let now: @Sendable () -> ContinuousClock.Instant

    private struct Learned {
        var dialect = OpenAICompatibleRequestVariant.standard
        var acceptsLargerCap = false
        var strikes = 0
        var lastStrike: ContinuousClock.Instant?
    }

    public init(now: @escaping @Sendable () -> ContinuousClock.Instant = { .now }) {
        self.now = now
    }

    public func variant(for endpoint: URL, model: String) -> OpenAICompatibleRequestVariant {
        let key = Self.cacheKey(endpoint: endpoint, model: model)
        lock.lock()
        defer { lock.unlock() }
        return learned[key]?.dialect ?? .standard
    }

    public func remember(_ variant: OpenAICompatibleRequestVariant, for endpoint: URL, model: String) {
        let key = Self.cacheKey(endpoint: endpoint, model: model)
        lock.lock()
        defer { lock.unlock() }
        learned[key, default: Learned()].dialect = variant
    }

    /// Three failures in a row pause the larger cap for ten minutes; after that one more
    /// failure pauses it again.
    func largerCap(for endpoint: URL, model: String) -> (accepted: Bool, paused: Bool) {
        let key = Self.cacheKey(endpoint: endpoint, model: model)
        lock.lock()
        defer { lock.unlock() }
        guard let known = learned[key] else { return (false, false) }
        let resting = known.lastStrike.map { now() < $0 + .seconds(600) } ?? false
        return (known.acceptsLargerCap, known.strikes >= 3 && resting)
    }

    /// `completed` proves the server accepts the larger cap. `failed` means that request ran
    /// out of tokens or time.
    func recordLargerCap(completed: Bool, failed: Bool, for endpoint: URL, model: String) {
        let key = Self.cacheKey(endpoint: endpoint, model: model)
        lock.lock()
        defer { lock.unlock() }
        var known = learned[key, default: Learned()]
        known.acceptsLargerCap = known.acceptsLargerCap || completed
        known.strikes = failed ? known.strikes + 1 : 0
        known.lastStrike = failed ? now() : nil
        learned[key] = known
    }

    public func reset() {
        lock.lock()
        defer { lock.unlock() }
        learned.removeAll()
    }

    private static func cacheKey(endpoint: URL, model: String) -> String {
        let normalizedString: String
        if var normalized = URLComponents(url: endpoint, resolvingAgainstBaseURL: false) {
            let lowerScheme = normalized.scheme?.lowercased()
            let lowerHost = normalized.host?.lowercased()
            normalized.scheme = lowerScheme
            normalized.host = lowerHost
            normalizedString = normalized.string ?? endpoint.absoluteString
        } else {
            normalizedString = endpoint.absoluteString
        }
        let base = normalizedString
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        return "\(base)|\(BYOKSettings.normalizedModel(model) ?? "")"
    }
}

/// Pure OpenAI-compatible `/chat/completions` and `/models` request/response codec
/// shared by gateway-backed capability clients. It deliberately owns no transport.
public enum OpenAICompatibleChatCodec {
    // MARK: - Request/response shapes (static + pure for tests)

    // Firma interna estable que refleja el cuerpo de chat/completions.
    // swiftlint:disable:next function_parameter_count
    static func urlRequest(
        endpoint: URL, model: String, apiKey: String,
        system: String, user: String,
        temperature: Double?, maxTokens: Int?,
        tokenLimitField: OpenAICompatibleTokenLimitField = .maxTokens,
        timeoutInterval: TimeInterval = 180
    ) throws -> URLRequest {
        var body: [String: Any] = [
            "model": model,
            "messages": [
                ["role": "system", "content": system],
                ["role": "user", "content": user]
            ]
        ]
        if let temperature { body["temperature"] = temperature }
        if let maxTokens { body[tokenLimitField.rawValue] = maxTokens }

        var urlRequest = URLRequest(url: endpoint.appendingPathComponent("chat/completions"))
        urlRequest.httpMethod = "POST"
        urlRequest.timeoutInterval = max(5, timeoutInterval)
        urlRequest.httpShouldHandleCookies = false
        urlRequest.cachePolicy = .reloadIgnoringLocalCacheData
        urlRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
        urlRequest.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        urlRequest.httpBody = try JSONSerialization.data(withJSONObject: body)
        return urlRequest
    }

    /// Builds a read-only `GET /models` request for provider model discovery.
    public static func modelsRequest(
        endpoint: URL,
        apiKey: String?,
        timeoutInterval: TimeInterval = 15
    ) -> URLRequest {
        var urlRequest = URLRequest(url: endpoint.appendingPathComponent("models"))
        urlRequest.httpMethod = "GET"
        urlRequest.timeoutInterval = max(5, timeoutInterval)
        urlRequest.httpShouldHandleCookies = false
        urlRequest.cachePolicy = .reloadIgnoringLocalCacheData
        urlRequest.setValue("application/json", forHTTPHeaderField: "Accept")
        if let apiKey = apiKey?.trimmingCharacters(in: .whitespacesAndNewlines), !apiKey.isEmpty {
            urlRequest.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        }
        return urlRequest
    }

    private struct ModelsListResponse: Decodable {
        let data: [ModelEntry]
    }
    private struct ModelEntry: Decodable {
        let id: String
    }

    /// Parses OpenAI-compatible `GET /models` output into sorted, unique model IDs.
    public static func parseModelIDs(_ data: Data) throws -> [String] {
        guard let decoded = try? JSONDecoder().decode(ModelsListResponse.self, from: data) else {
            throw IntelligenceError.providerFailed("response is not a model list")
        }
        var seen = Set<String>()
        var ids: [String] = []
        for entry in decoded.data {
            let trimmed = entry.id.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, seen.insert(trimmed).inserted else { continue }
            ids.append(trimmed)
        }
        return ids.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    /// Detects an HTTP 400 complaining that `max_tokens` or `temperature` is
    /// unsupported and returns the reasoning-compatible retry variant at most once.
    /// Excludes token-budget range/context errors ("too large", "at most") so
    /// standard models never resend transcripts or poison the variant cache.
    static func unsupportedParameterRetryVariant(
        statusCode: Int,
        data: Data,
        current: OpenAICompatibleRequestVariant
    ) -> OpenAICompatibleRequestVariant? {
        guard statusCode == 400, !current.isReasoningCompatible else { return nil }
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        let error = object["error"] as? [String: Any]
        let param = (error?["param"] as? String)?.lowercased()
        let code = (error?["code"] as? String)?.lowercased()
        let message = ((error?["message"] as? String) ?? (object["error"] as? String) ?? "")
            .lowercased()

        // Range or context-window rejections are not unsupported-parameter errors.
        if ["too large", "at most", "context length", "context window", "exceeds the context"]
            .contains(where: { message.contains($0) }) {
            return nil
        }

        let isUnsupportedCode = code == "unsupported_parameter" || code == "unsupported_value"
        let hasUnsupportedLanguage = message.contains("unsupported")
            || message.contains("not supported")
            || message.contains("does not support")
            || message.contains("unrecognized")
            || message.contains("only the default")
            || message.contains("max_completion_tokens")

        let mentionsMaxTokens = param == "max_tokens" || message.contains("max_tokens")
        let mentionsTemperature = param == "temperature" || message.contains("temperature")

        guard mentionsMaxTokens || mentionsTemperature,
              isUnsupportedCode || hasUnsupportedLanguage
        else {
            return nil
        }
        return .reasoningCompatible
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

    /// True for a 2xx chat completion, even one without an answer: the server took the request.
    static func isCompletion(_ response: DataEgressResponse) -> Bool {
        guard (200..<300).contains(response.statusCode) else { return false }
        return (try? JSONDecoder().decode(ChatResponse.self, from: response.data))?.choices.isEmpty == false
    }

    /// True when a completion used all its tokens before any visible answer.
    static func ranOutOfTokens(_ response: DataEgressResponse) -> Bool {
        do {
            _ = try answerContent(data: response.data, statusCode: response.statusCode)
            return false
        } catch {
            return error as? IntelligenceError == .reasoningBudgetExhausted
        }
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
        // Thinking models can spend the whole token budget before answering, and some
        // providers hide that reasoning, so a blank answer at the cap is enough evidence.
        if stoppedAtTokenLimit(data) { throw IntelligenceError.reasoningBudgetExhausted }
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
            // Only the provider's identifier-shaped error fields: free text may echo the prompt.
            let summary = providerErrorSummary(data).map { ", \($0)" } ?? ""
            throw IntelligenceError.providerFailed("HTTP \(statusCode) (\(data.count) bytes\(summary))")
        }
        return try parseContent(data)
    }

    /// Content-free identifier summary (`code` or `type`, plus optional `param`)
    /// from an OpenAI-style error body, safe for receipts and UI.
    public static func providerErrorSummary(_ data: Data) -> String? {
        guard
            let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let error = object["error"] as? [String: Any]
        else { return nil }
        let code = providerErrorCode(data)
        let param = Self.safeErrorIdentifier(error["param"] as? String)
        switch (code, param) {
        case (let code?, let param?):
            return "\(code): \(param)"
        case (let code?, nil):
            return code
        case (nil, let param?):
            return param
        case (nil, nil):
            return nil
        }
    }

    /// `error.code` or `error.type` from an OpenAI-style error body, when it
    /// is a short identifier such as `model_not_found`.
    static func providerErrorCode(_ data: Data) -> String? {
        guard
            let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let error = object["error"] as? [String: Any]
        else { return nil }
        for key in ["code", "type"] {
            if let value = Self.safeErrorIdentifier(error[key] as? String) {
                return value
            }
        }
        return nil
    }

    private static func safeErrorIdentifier(_ raw: String?) -> String? {
        guard let value = raw,
              (1...64).contains(value.count),
              value.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "_-.".contains($0)) })
        else { return nil }
        return value
    }

    /// Free-text answer without the model's reasoning. Throws when reasoning
    /// never finished, so callers fall back instead of showing it.
    static func answerContent(data: Data, statusCode: Int) throws -> String {
        let content = try responseContent(data: data, statusCode: statusCode)
        let answer = ReasoningEnvelope.visibleText(content)
        if answer?.isEmpty != false, stoppedAtTokenLimit(data) {
            throw IntelligenceError.reasoningBudgetExhausted
        }
        guard let answer else {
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
    private let variantCache: OpenAICompatibleRequestVariantCache

    public init(
        endpoint: URL,
        model: String,
        apiKey: String,
        gateway: any DataEgressGateway,
        consentSource: DataEgressConsentSource = .explicitSummaryProvider,
        requestTimeout: TimeInterval = OpenAICompatibleSummaryClient.defaultRequestTimeout,
        variantCache: OpenAICompatibleRequestVariantCache = .shared
    ) {
        self.endpoint = endpoint
        self.model = model
        self.apiKey = apiKey
        self.gateway = gateway
        self.consentSource = consentSource
        self.requestTimeout = max(5, requestTimeout)
        self.variantCache = variantCache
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
        let initialVariant = variantCache.variant(for: endpoint, model: model)
        let metadata = DataEgressRequest(
            operation: .summaryGeneration,
            destination: destination,
            dataClassification: .meetingSummaryMaterial,
            meetingID: meetingID,
            consentSource: consentSource,
            providerDisclosure: DataEgressProviderDisclosure(
                providerID: providerLabel,
                modelID: model))
        var networkRequest = try OpenAICompatibleChatCodec.urlRequest(
            endpoint: endpoint,
            model: model,
            apiKey: apiKey,
            system: system,
            user: user,
            temperature: initialVariant.omitsTemperature ? nil : 0.1,
            maxTokens: maxTokens,
            tokenLimitField: initialVariant.tokenLimitField,
            timeoutInterval: requestTimeout)
        var response = try await gateway.perform(networkRequest, metadata: metadata)
        if let retryVariant = OpenAICompatibleChatCodec.unsupportedParameterRetryVariant(
            statusCode: response.statusCode,
            data: response.data,
            current: initialVariant
        ) {
            networkRequest = try OpenAICompatibleChatCodec.urlRequest(
                endpoint: endpoint,
                model: model,
                apiKey: apiKey,
                system: system,
                user: user,
                temperature: retryVariant.omitsTemperature ? nil : 0.1,
                maxTokens: maxTokens,
                tokenLimitField: retryVariant.tokenLimitField,
                timeoutInterval: requestTimeout)
            response = try await gateway.perform(networkRequest, metadata: metadata)
            if OpenAICompatibleChatCodec.isCompletion(response) {
                // Without a token field, the retry proved only that temperature must be omitted.
                let known = variantCache.variant(for: endpoint, model: model)
                let proven = OpenAICompatibleRequestVariant(
                    tokenLimitField: maxTokens == nil ? known.tokenLimitField : retryVariant.tokenLimitField,
                    omitsTemperature: retryVariant.omitsTemperature)
                variantCache.remember(proven, for: endpoint, model: model)
            }
        }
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
    private let variantCache: OpenAICompatibleRequestVariantCache
    private var isCurrent: @Sendable () async -> Bool = { true }
    private var reasoningBudgetExhaustedHandler: (@Sendable () async -> Void)?

    public init(
        endpoint: URL,
        model: String,
        apiKey: String,
        gateway: any DataEgressGateway,
        requestTimeout: TimeInterval = CompanionBYOKClient.defaultRequestTimeout,
        variantCache: OpenAICompatibleRequestVariantCache = .shared
    ) {
        self.endpoint = endpoint
        self.model = model
        self.apiKey = apiKey
        self.gateway = gateway
        self.requestTimeout = max(5, requestTimeout)
        self.variantCache = variantCache
    }

    /// True when both clients would send a question to the same place with the same key.
    public func sharesConfiguration(with other: CompanionBYOKClient) -> Bool {
        endpoint == other.endpoint && model == other.model && apiKey == other.apiKey
    }

    /// `isCurrent` says whether the user still allows this endpoint, model and key. It is
    /// asked before a question is sent again, a result is remembered or `reasoningBudgetExhausted` runs.
    public func observing(
        isCurrent: @escaping @Sendable () async -> Bool = { true },
        reasoningBudgetExhausted: @escaping @Sendable () async -> Void
    ) -> CompanionBYOKClient {
        var copy = self
        copy.isCurrent = isCurrent
        copy.reasoningBudgetExhaustedHandler = reasoningBudgetExhausted
        return copy
    }

    public var providerLabel: String { endpoint.host ?? "BYOK" }

    var destination: DataEgressDestination {
        DataEgressDestination(url: endpoint.appendingPathComponent("chat/completions"))
    }

    func completeCompanionQuestion(
        system: String,
        user: String,
        maxTokens: Int = CompanionBYOKClient.standardAnswerMaxTokens,
        context: CompanionDataEgressContext
    ) async throws -> String {
        let question = CompanionBYOKQuestion(
            system: system,
            user: user,
            maxTokens: maxTokens,
            deadline: .now + .seconds(requestTimeout),
            metadata: DataEgressRequest(
                operation: .companionKnowledgeAnswer,
                destination: destination,
                dataClassification: .meetingQuestionOnly,
                meetingID: context.meetingID,
                consentSource: context.consentSource,
                providerDisclosure: DataEgressProviderDisclosure(
                    providerID: providerLabel,
                    modelID: model)))
        var dialect = variantCache.variant(for: endpoint, model: model)
        let known = variantCache.largerCap(for: endpoint, model: model)
        var larger = known.accepted && !known.paused
        var mayTryLarger = !larger && !known.paused
        var response = try await send(question, dialect: dialect, largerCap: larger)
        if let retry = OpenAICompatibleChatCodec.unsupportedParameterRetryVariant(
            statusCode: response.statusCode,
            data: response.data,
            current: dialect
        ), await isCurrent() {
            // Learn one thing at a time: the new dialect starts with the standard cap.
            (dialect, larger, mayTryLarger) = (retry, false, !known.paused)
            response = try await send(question, dialect: dialect, largerCap: false)
        } else if larger, Self.refusesCap(response.statusCode), await isCurrent() {
            larger = false
            response = try await send(question, dialect: dialect, largerCap: false)
        }
        // With less than half the limit left, the larger request would mostly time out.
        if mayTryLarger, OpenAICompatibleChatCodec.ranOutOfTokens(response),
           question.deadline - .now >= .seconds(requestTimeout / 2), await isCurrent() {
            larger = true
            response = try await send(question, dialect: dialect, largerCap: true)
        }
        do {
            return try OpenAICompatibleChatCodec.answerContent(
                data: response.data,
                statusCode: response.statusCode)
        } catch IntelligenceError.reasoningBudgetExhausted {
            if larger, await isCurrent() { await reasoningBudgetExhaustedHandler?() }
            throw IntelligenceError.reasoningBudgetExhausted
        }
    }

    /// Sends one request and is the only place that learns from it. Only a completion proves
    /// the dialect or the cap; a timeout counts against the larger cap. Anything else is ignored,
    /// and so is a result that arrives after the endpoint, model or key changed.
    private func send(
        _ question: CompanionBYOKQuestion,
        dialect: OpenAICompatibleRequestVariant,
        largerCap: Bool
    ) async throws -> DataEgressResponse {
        do {
            let response = try await perform(question, dialect: dialect, largerCap: largerCap)
            if OpenAICompatibleChatCodec.isCompletion(response), await isCurrent() {
                variantCache.remember(dialect, for: endpoint, model: model)
                if largerCap {
                    variantCache.recordLargerCap(
                        completed: true,
                        failed: OpenAICompatibleChatCodec.ranOutOfTokens(response),
                        for: endpoint,
                        model: model)
                }
            }
            return response
        } catch let error as URLError where error.code == .timedOut && largerCap {
            if await isCurrent() {
                variantCache.recordLargerCap(completed: false, failed: true, for: endpoint, model: model)
            }
            throw error
        }
    }

    /// The limit is raced here because `URLRequest` only times out idle connections, and some
    /// providers send blank lines while thinking.
    private func perform(
        _ question: CompanionBYOKQuestion,
        dialect: OpenAICompatibleRequestVariant,
        largerCap: Bool
    ) async throws -> DataEgressResponse {
        guard question.deadline > .now else { throw URLError(.timedOut) }
        let request = try OpenAICompatibleChatCodec.urlRequest(
            endpoint: endpoint,
            model: model,
            apiKey: apiKey,
            system: question.system,
            user: question.user,
            temperature: dialect.omitsTemperature ? nil : 0.3,
            maxTokens: largerCap
                ? max(question.maxTokens, Self.reasoningAnswerMaxTokens)
                : question.maxTokens,
            tokenLimitField: dialect.tokenLimitField,
            timeoutInterval: requestTimeout)
        return try await withThrowingTaskGroup(of: DataEgressResponse.self) { group in
            defer { group.cancelAll() }
            group.addTask { try await gateway.perform(request, metadata: question.metadata) }
            group.addTask {
                try await Task.sleep(until: question.deadline, clock: .continuous)
                throw URLError(.timedOut)
            }
            guard let response = try await group.next() else { throw URLError(.timedOut) }
            return response
        }
    }
}

/// Where the BYOK choice lives. Endpoint and model are plain preferences;
/// the API key is ONLY in the Keychain. Reading yields a ready client or
/// nil — callers never see half-configured state.
public enum BYOKSettings {
    public static let endpointKey = "byokEndpoint"
    public static let modelKey = "byokModel"
    public static let companionEnabledKey = "companionBYOKEnabled"
    /// Lowercased host for which the stored Keychain `.byokAPIKey` was saved,
    /// preventing accidental credential reuse against a newly typed endpoint.
    public static let apiKeyEndpointHostKey = "byokAPIKeyEndpointHost"

    /// Canonical trimmed model identifier shared across Settings, CLI, and clients.
    public static func normalizedModel(_ raw: String?) -> String? {
        let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed?.isEmpty == false ? trimmed : nil
    }

    /// Trimmed model identifier saved in app preferences, or nil when unset.
    public static func savedModel(in defaults: UserDefaults = .standard) -> String? {
        normalizedModel(defaults.string(forKey: modelKey))
    }

    /// Reads the saved model across the macOS app preference domains when
    /// invoked from an external executable such as `portavoz-cli`.
    public static func savedModelAcrossAppDomains(
        suiteNames: [String] = ["app.portavoz.mac", "app.portavoz.mac.dev"]
    ) -> String? {
        for suite in suiteNames {
            if let defaults = UserDefaults(suiteName: suite),
               let model = savedModel(in: defaults) {
                return model
            }
        }
        return savedModel(in: .standard)
    }

    /// Set once a key saved before host tracking has been bound to its endpoint's host.
    public static let apiKeyHostMigratedKey = "byokAPIKeyEndpointHostMigrated"

    /// Whether the stored Keychain API key may be attached to `endpoint`: an exact
    /// normalized match against the key's saved host, or, with no saved host, only
    /// an endpoint on this Mac.
    public static func canAttachStoredKey(
        to endpoint: URL,
        savedKeyHost: String?
    ) -> Bool {
        guard let targetHost = endpoint.host?.lowercased() else { return false }
        guard let allowedHost = savedKeyHost?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !allowedHost.isEmpty
        else { return DataEgressDestination.scope(forHost: targetHost) == .localDevice }
        return targetHost == allowedHost
    }

    /// Once per install, binds a key saved before host tracking to the endpoint saved
    /// beside it, so later endpoint edits fail closed like any other key.
    public static func migrateStoredKeyHostIfNeeded(in defaults: UserDefaults, hasStoredKey: Bool) {
        guard hasStoredKey, !defaults.bool(forKey: apiKeyHostMigratedKey) else { return }
        defaults.set(true, forKey: apiKeyHostMigratedKey)
        guard defaults.string(forKey: apiKeyEndpointHostKey) == nil,
              // A saved URL with credentials is unusable, but its host still owns the key.
              let host = secureURL(from: defaults.string(forKey: endpointKey) ?? "")?.host?.lowercased()
        else { return }
        defaults.set(host, forKey: apiKeyEndpointHostKey)
    }

    /// A usable HTTPS URL (or loopback HTTP URL) with a host, or nil. Remote
    /// endpoints require HTTPS so credentials and requests are not sent in plaintext.
    /// Credentials inside the URL are refused: the API key belongs in the Keychain.
    public static func endpointURL(from raw: String) -> URL? {
        guard let url = secureURL(from: raw), url.user == nil, url.password == nil else { return nil }
        return url
    }

    private static func secureURL(from raw: String) -> URL? {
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
        guard isEnabled, let apiKey, !apiKey.isEmpty,
              let model = normalizedModel(model),
              let endpoint = endpointURL(from: endpoint)
        else { return nil }
        return CompanionBYOKClient(
            endpoint: endpoint,
            model: model,
            apiKey: apiKey,
            gateway: gateway)
    }
}
