import Foundation
import IntelligenceKit
import PortavozCore

/// Refuses a loopback request whose model runs on Ollama's servers, before a
/// receipt could record it as local. The lookup carries no meeting material.
struct LoopbackModelGuard {
    let session: URLSession

    /// Long enough for a Mac that is busy with a model; the list itself is instant.
    private static let timeout: TimeInterval = 10

    func verify(_ metadata: DataEgressRequest) async throws {
        guard metadata.destination.scope == .localDevice,
              let model = metadata.providerDisclosure.modelID
        else { return }
        guard let local = try await localModels(among: [model], behind: metadata.destination.url) else {
            throw DataEgressGatewayError.unverifiedLocalModel(model)
        }
        if local.isEmpty { throw DataEgressGatewayError.cloudModel(model) }
    }

    /// `models` without the ones that run on Ollama's servers, or `nil` when the
    /// server's answer does not settle it. Throws when the server does not answer.
    func localModels(among models: [String], behind endpoint: URL) async throws -> [String]? {
        guard let url = Self.tagsURL(for: endpoint) else { return nil }
        var request = URLRequest(url: url)
        request.timeoutInterval = Self.timeout
        request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData

        let answer: (data: Data, response: URLResponse)
        do {
            answer = try await BYOKModelDiscovery.fetchBoundedData(
                request: request,
                session: session,
                maximumBytes: BYOKModelDiscovery.maximumResponseBytes)
        } catch {
            try Task.checkCancellation()
            throw error
        }

        let candidates = models.filter { !OllamaModelLocality.isCloudName($0) }
        // Other local servers (LM Studio, llama.cpp, MLX) have no cloud models and
        // say that they lack the list. On Ollama's own port it has to be there.
        let withoutList = url.port == OllamaService.baseURL.port ? nil : candidates
        switch (answer.response as? HTTPURLResponse)?.statusCode {
        case 200?:
            if let local = OllamaModelLocality.localModels(among: candidates, inTags: answer.data) {
                return local
            }
            // LM Studio answers 200 with an error object. A list that cannot be read is not that.
            guard let json = try? JSONSerialization.jsonObject(with: answer.data) as? [String: Any],
                  json["models"] == nil
            else { return nil }
            return withoutList
        case (400..<500)?, 501?:
            return withoutList
        default:
            return nil
        }
    }

    private static func tagsURL(for url: URL) -> URL? {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        components.path = "/api/tags"
        components.query = nil
        components.fragment = nil
        return components.url
    }
}
