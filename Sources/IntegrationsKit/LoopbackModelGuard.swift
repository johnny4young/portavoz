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
              let model = metadata.providerDisclosure.modelID,
              let url = Self.tagsURL(for: metadata.destination.url)
        else { return }
        var request = URLRequest(url: url)
        request.timeoutInterval = Self.timeout
        request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData

        // On Ollama's own port the list has to answer. Any other local server
        // (LM Studio, llama.cpp) has no cloud models and may not have the list.
        let mustAnswer = url.port == OllamaService.baseURL.port
        let listing: (data: Data, response: URLResponse)
        do {
            listing = try await session.data(for: request, delegate: DataEgressRedirectBlocker())
        } catch {
            try Task.checkCancellation()
            guard mustAnswer else { return }
            throw error
        }
        let isRemote = (listing.response as? HTTPURLResponse)?.statusCode == 200
            ? OllamaModelLocality.isListedAsRemote(model, inTags: listing.data)
            : nil
        switch isRemote {
        case true?: throw DataEgressGatewayError.cloudModel(model)
        case false?: return
        case nil: if mustAnswer { throw DataEgressGatewayError.unverifiedLocalModel(model) }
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
