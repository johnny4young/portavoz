import Foundation
import IntelligenceKit
import PortavozCore

/// Refuses a loopback request whose model runs on Ollama's servers, before a
/// receipt could record it as local. The lookup carries no meeting material, only
/// the key that the request itself sends to the same server.
struct LoopbackModelGuard {
    let session: URLSession

    /// Long enough for a Mac that is busy with a model; the list itself is instant.
    private static let timeout: TimeInterval = 10

    private enum ModelList {
        case ollama(Data)
        /// The server says that it has no such list.
        case missing
        case unreadable
    }

    func verify(_ chatRequest: URLRequest, metadata: DataEgressRequest) async throws {
        guard metadata.destination.scope == .localDevice,
              let model = metadata.providerDisclosure.modelID
        else { return }
        switch try await modelList(behind: chatRequest) {
        case .missing:
            return
        case .ollama(let list):
            for name in [model, OllamaModelLocality.withoutLocalSuffix(model)].compactMap({ $0 }) {
                if OllamaModelLocality.isListedAsRemote(name, inTags: list) == true {
                    throw DataEgressGatewayError.cloudModel(model)
                }
                if OllamaModelLocality.isListed(name, inTags: list) { return }
            }
            // Ollama also resolves names that its list does not show, such as a digest.
            if try await offers(model, behind: chatRequest) { return }
            throw DataEgressGatewayError.unverifiedLocalModel(model)
        case .unreadable:
            throw DataEgressGatewayError.unverifiedLocalModel(model)
        }
    }

    /// `models` without the ones that run on Ollama's servers, or `nil` when the
    /// server's answer does not settle it. Throws when the server does not answer.
    func localModels(among models: [String], behind apiRequest: URLRequest) async throws -> [String]? {
        let candidates = models.filter { !OllamaModelLocality.isCloudName($0) }
        return switch try await modelList(behind: apiRequest) {
        case .missing: candidates
        case .ollama(let list): OllamaModelLocality.localModels(among: candidates, inTags: list)
        case .unreadable: nil
        }
    }

    private func modelList(behind apiRequest: URLRequest) async throws -> ModelList {
        guard let url = apiRequest.url, let prefix = Self.pathPrefix(of: url),
              let listURL = Self.url(url, path: prefix + "/api/tags"),
              let rootURL = Self.url(url, path: "/api/tags")
        else { return .unreadable }
        let list = try await readModelList(at: listURL, for: apiRequest)
        guard case .missing = list else { return list }
        // A proxy may put only `/v1` under a path, so the root has to lack the list too.
        if !prefix.isEmpty {
            let rootList = try await readModelList(at: rootURL, for: apiRequest, mayBeWebsite: true)
            guard case .missing = rootList else { return rootList }
        }
        // LM Studio, llama.cpp and MLX have no cloud models, but this is Ollama's own port.
        return url.port == OllamaService.baseURL.port ? .unreadable : .missing
    }

    /// `mayBeWebsite`: a page or a redirect is what a dashboard at the root of a proxy answers.
    private func readModelList(
        at url: URL,
        for apiRequest: URLRequest,
        mayBeWebsite: Bool = false
    ) async throws -> ModelList {
        let answer = try await get(url, for: apiRequest)
        switch answer.statusCode {
        case 200?:
            if OllamaModelLocality.localModels(among: [], inTags: answer.data) != nil { return .ollama(answer.data) }
            if mayBeWebsite, answer.data.first(where: { !" \t\r\n".utf8.contains($0) }) == UInt8(ascii: "<") {
                return .missing
            }
            // LM Studio answers 200 with an error object. A list that cannot be read is not that.
            let json = try? JSONSerialization.jsonObject(with: answer.data) as? [String: Any]
            return json.map { $0["models"] == nil } == true ? .missing : .unreadable
        case 404?, 405?, 501?:
            return .missing
        case (300..<400)? where mayBeWebsite:
            return .missing
        default:
            return .unreadable
        }
    }

    /// Whether the server offers exactly this model by itself. KoboldCpp's router
    /// has models there that its Ollama list lacks; Ollama builds both from one list.
    private func offers(_ model: String, behind chatRequest: URLRequest) async throws -> Bool {
        guard let url = chatRequest.url?.deletingLastPathComponent().deletingLastPathComponent() else { return false }
        let answer = try await get(url.appendingPathComponent("models"), for: chatRequest)
        guard answer.statusCode == 200 else { return false }
        return (try? OpenAICompatibleChatCodec.parseModelIDs(answer.data))?.contains(model) == true
    }

    private func get(_ url: URL, for apiRequest: URLRequest) async throws -> (data: Data, statusCode: Int?) {
        var request = URLRequest(url: url)
        request.setValue(
            apiRequest.value(forHTTPHeaderField: "Authorization"), forHTTPHeaderField: "Authorization")
        request.timeoutInterval = Self.timeout
        request.httpShouldHandleCookies = false
        request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        do {
            let (data, response) = try await BYOKModelDiscovery.fetchBoundedData(
                request: request,
                session: session,
                maximumBytes: BYOKModelDiscovery.maximumResponseBytes)
            return (data, (response as? HTTPURLResponse)?.statusCode)
        } catch {
            try Task.checkCancellation()
            throw error
        }
    }

    /// What comes before `/v1`. Ollama serves its list next to it.
    private static func pathPrefix(of url: URL) -> String? {
        URLComponents(url: url, resolvingAgainstBaseURL: false)?.percentEncodedPath
            .replacing(#/(/v1)?(/chat/completions|/models)?/*$/#, with: "")
    }

    private static func url(_ url: URL, path: String) -> URL? {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        components.percentEncodedPath = path
        components.query = nil
        components.fragment = nil
        return components.url
    }
}
