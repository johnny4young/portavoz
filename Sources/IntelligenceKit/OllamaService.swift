import Foundation
import PortavozCore

/// First-class local models via Ollama (D25/M12) — the answer to GAPS #7
/// ("a Mac without Apple Intelligence can't summarize locally"). Ollama
/// exposes an OpenAI-compatible `/v1/chat/completions` that needs no API
/// key, so summaries run 100% on-device against whatever model the user
/// pulled. Its cloud models share that address: they are marked `isRemote` here
/// and refused by the egress gateway (D737). This wraps detection + model
/// listing; the summary itself reuses `OpenAICompatibleSummaryProvider`.
public enum OllamaService {
    public static let baseURL = URL(string: "http://localhost:11434")!
    /// The OpenAI-compatible endpoint the summary provider talks to.
    public static var openAIEndpoint: URL { baseURL.appendingPathComponent("v1") }
    /// Conservative map-reduce chunk cap so chunk + system prompt + schema + notes
    /// fit safely inside Ollama's 4,096-token default `/v1/chat/completions`
    /// context window without silent server-side truncation.
    public static let defaultContextCharacterBudget = 8_000
    /// Local or thinking models over long transcripts routinely exceed URLRequest's 60 s default.
    public static let defaultRequestTimeout: TimeInterval = 300

    public struct Model: Sendable, Identifiable, Equatable {
        public let name: String
        public let parameterSize: String
        public let bytes: Int64
        /// Ollama runs this model on its own servers.
        public let isRemote: Bool
        public var id: String { name }

        public init(name: String, parameterSize: String, bytes: Int64, isRemote: Bool = false) {
            self.name = name
            self.parameterSize = parameterSize
            self.bytes = bytes
            self.isRemote = isRemote
        }
    }

    /// True when the Ollama server answers on localhost.
    public static func isRunning(session: URLSession = LoopbackURLSession.shared) async -> Bool {
        let request = makeRequest(path: "api/version", timeoutInterval: 2.5)
        guard
            let (_, response) = try? await session.data(for: request),
            let http = response as? HTTPURLResponse, http.statusCode == 200
        else { return false }
        return true
    }

    /// True when Ollama is up and `model` is not one that it runs on its servers.
    public static func canRunLocally(_ model: String, session: URLSession = LoopbackURLSession.shared) async -> Bool {
        guard !OllamaModelLocality.isCloudName(model), await isRunning(session: session) else { return false }
        let request = makeRequest(path: "api/tags", timeoutInterval: 3)
        guard let (data, _) = try? await session.data(for: request) else { return false }
        return OllamaModelLocality.isListedAsRemote(model, inTags: data) == false
    }

    /// The models Ollama lists, cloud ones included (empty when Ollama is down).
    public static func models(session: URLSession = LoopbackURLSession.shared) async -> [Model] {
        let request = makeRequest(path: "api/tags", timeoutInterval: 3)
        guard let (data, _) = try? await session.data(for: request) else { return [] }
        return parseModels(data)
    }

    private static func makeRequest(path: String, timeoutInterval: TimeInterval) -> URLRequest {
        var request = URLRequest(url: baseURL.appendingPathComponent(path))
        request.timeoutInterval = timeoutInterval
        request.httpShouldHandleCookies = false
        request.cachePolicy = .reloadIgnoringLocalCacheData
        return request
    }

    // DTOs de `/api/tags`, aplanados a nivel de tipo (nesting ≤ 1).
    private struct Tags: Decodable {
        let models: [Entry]
    }
    private struct Entry: Decodable {
        let name: String
        let size: Int64?
        let details: Details?
        let remoteHost: String?
        let remoteModel: String?
    }
    private struct Details: Decodable { let parameterSize: String? }

    /// Pure parse of `/api/tags` (static so it's unit-tested offline).
    static func parseModels(_ data: Data) -> [Model] {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        guard let tags = try? decoder.decode(Tags.self, from: data) else { return [] }
        return tags.models.map {
            Model(
                name: $0.name,
                parameterSize: $0.details?.parameterSize ?? "",
                bytes: $0.size ?? 0,
                isRemote: OllamaModelLocality.isRemote(
                    name: $0.name,
                    remoteHost: $0.remoteHost,
                    remoteModel: $0.remoteModel))
        }
    }

    /// A summary provider backed by a local Ollama model. No key: Ollama
    /// ignores the bearer. The gateway refuses a cloud model, so nothing leaves
    /// the machine (D8-clean).
    public static func summaryProvider(
        model: String,
        gateway: any DataEgressGateway,
        consentSource: DataEgressConsentSource = .explicitSummaryProvider,
        requestTimeout: TimeInterval = defaultRequestTimeout,
        contextCharacterBudget: Int? = defaultContextCharacterBudget
    ) -> OpenAICompatibleSummaryProvider {
        OpenAICompatibleSummaryProvider(
            endpoint: openAIEndpoint,
            model: model,
            apiKey: "ollama",
            gateway: gateway,
            consentSource: consentSource,
            requestTimeout: requestTimeout,
            contextCharacterBudget: contextCharacterBudget)
    }

    /// A grounded Ask provider pinned to the same fixed loopback service as
    /// summaries. Gateway policy rejects any forged remote destination.
    public static func askAnswerer(
        model: String,
        gateway: any DataEgressGateway
    ) -> OpenAICompatibleRAGAnswerer {
        OpenAICompatibleRAGAnswerer(
            endpoint: openAIEndpoint,
            model: model,
            apiKey: "ollama",
            gateway: gateway,
            consentSource: .summaryEngineSettings)
    }

    /// A local Apuntador answerer pinned to loopback Ollama (no cloud egress).
    public static func companionAnswerer(
        model: String,
        gateway: any DataEgressGateway
    ) -> OllamaCompanionAnswerer {
        OllamaCompanionAnswerer(model: model, gateway: gateway)
    }

    /// A local speaker-name proposer pinned to loopback Ollama (no cloud egress).
    public static func speakerNamer(
        model: String,
        gateway: any DataEgressGateway
    ) -> OpenAICompatibleSpeakerNamer {
        // Same cold-load allowance as summaries: the first call loads the model.
        OpenAICompatibleSpeakerNamer(
            endpoint: openAIEndpoint,
            model: model,
            apiKey: "ollama",
            gateway: gateway,
            consentSource: .summaryEngineSettings,
            requestTimeout: defaultRequestTimeout)
    }

    /// Stable identity used by both the summary material cache and durable
    /// operation fingerprints. It mirrors the provider's endpoint-host/model
    /// identity instead of inventing a second Ollama-specific key.
    public static func providerID(model: String) -> String {
        "\(openAIEndpoint.host ?? "localhost")/\(model)"
    }
}
