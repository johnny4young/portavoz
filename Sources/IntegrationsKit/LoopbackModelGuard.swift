import Foundation
import IntelligenceKit
import PortavozCore

/// Process-scoped memory of loopback `(scheme, effectivePort)` endpoints that
/// answered valid Ollama `/api/tags` JSON, so custom-port Ollama instances fail
/// closed if `/api/tags` later times out or breaks.
final class LoopbackOllamaRegistry: @unchecked Sendable {
    static let shared = LoopbackOllamaRegistry()

    private struct EndpointKey: Hashable {
        let scheme: String
        let port: Int
    }

    private let lock = NSLock()
    private var endpoints: Set<EndpointKey> = []

    init() {}

    func contains(endpoint: URL) -> Bool {
        guard let key = Self.key(for: endpoint) else { return false }
        return lock.withLock { endpoints.contains(key) }
    }

    func remember(endpoint: URL) {
        guard let key = Self.key(for: endpoint) else { return }
        lock.withLock { _ = endpoints.insert(key) }
    }

    func forget(endpoint: URL) {
        guard let key = Self.key(for: endpoint) else { return }
        lock.withLock { _ = endpoints.remove(key) }
    }

    func reset() {
        lock.withLock { endpoints.removeAll() }
    }

    private static func key(for endpoint: URL) -> EndpointKey? {
        guard DataEgressDestination(url: endpoint).scope == .localDevice,
              let scheme = endpoint.scheme?.lowercased(),
              scheme == "http" || scheme == "https"
        else { return nil }
        let port = endpoint.port ?? (scheme == "https" ? 443 : 80)
        return EndpointKey(scheme: scheme, port: port)
    }
}

/// Refuses a loopback request whose model runs on Ollama's servers, before a
/// receipt could record it as local. The lookup carries no meeting material.
struct LoopbackModelGuard {
    typealias TagsFetcher = @Sendable (
        URL, URLSession, TimeInterval, Int
    ) async throws -> (data: Data, statusCode: Int)

    let session: URLSession
    let knownOllamaEndpoints: LoopbackOllamaRegistry
    let maximumTagsBytes: Int
    let fetchTags: TagsFetcher

    /// Long enough for a Mac that is busy with a model; the list itself is instant.
    private static let timeout: TimeInterval = 10

    init(
        session: URLSession,
        knownOllamaEndpoints: LoopbackOllamaRegistry = .shared,
        maximumTagsBytes: Int = BYOKModelDiscovery.maximumResponseBytes,
        fetchTags: @escaping TagsFetcher = LoopbackModelGuard.fetchBoundedTagsData
    ) {
        self.session = session
        self.knownOllamaEndpoints = knownOllamaEndpoints
        self.maximumTagsBytes = maximumTagsBytes
        self.fetchTags = fetchTags
    }

    func verify(_ metadata: DataEgressRequest) async throws {
        guard metadata.destination.scope == .localDevice,
              let model = metadata.providerDisclosure.modelID,
              let url = Self.tagsURL(for: metadata.destination.url)
        else { return }

        // On Ollama's default port or a custom port already seen serving Ollama,
        // the list must answer. Re-check known ports after await so concurrent
        // detection still enforces fail-closed behavior.
        let isCustomPort = BYOKSettings.isCustomLocalPort(url)
        let listing: (data: Data, statusCode: Int)
        do {
            listing = try await fetchTags(url, session, Self.timeout, maximumTagsBytes)
        } catch {
            try handleFetchError(error, model: model, url: url, isCustomPort: isCustomPort)
            return
        }

        guard listing.statusCode == 200 else {
            if (300...399).contains(listing.statusCode)
                || mustAnswer(url: url, isCustomPort: isCustomPort) {
                throw DataEgressGatewayError.unverifiedLocalModel(model)
            }
            return
        }

        switch OllamaModelLocality.isListedAsRemote(model, inTags: listing.data) {
        case true?:
            knownOllamaEndpoints.remember(endpoint: url)
            throw DataEgressGatewayError.cloudModel(model)
        case false?:
            knownOllamaEndpoints.remember(endpoint: url)
            return
        case nil:
            if mustAnswer(url: url, isCustomPort: isCustomPort) {
                throw DataEgressGatewayError.unverifiedLocalModel(model)
            }
        }
    }

    private func mustAnswer(url: URL, isCustomPort: Bool) -> Bool {
        !isCustomPort || knownOllamaEndpoints.contains(endpoint: url)
    }

    private func handleFetchError(
        _ error: any Error,
        model: String,
        url: URL,
        isCustomPort: Bool
    ) throws {
        if error is CancellationError {
            throw error
        }
        try Task.checkCancellation()
        if let urlError = error as? URLError, urlError.code == .cancelled {
            throw urlError
        }
        switch error {
        case DataEgressGatewayError.responseTooLarge, DataEgressGatewayError.nonHTTPResponse:
            throw DataEgressGatewayError.unverifiedLocalModel(model)
        case let urlError as URLError where urlError.code == .timedOut:
            if !isCustomPort { throw urlError }
            if knownOllamaEndpoints.contains(endpoint: url) {
                throw DataEgressGatewayError.unverifiedLocalModel(model)
            }
        default:
            if mustAnswer(url: url, isCustomPort: isCustomPort) { throw error }
        }
    }

    static func tagsURL(for url: URL) -> URL? {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        components.user = nil
        components.password = nil
        components.path = "/api/tags"
        components.query = nil
        components.fragment = nil
        return components.url
    }

    static func fetchBoundedTagsData(
        from tagsURL: URL,
        session: URLSession,
        timeoutInterval: TimeInterval,
        maximumBytes: Int
    ) async throws -> (data: Data, statusCode: Int) {
        var request = URLRequest(url: tagsURL)
        request.timeoutInterval = timeoutInterval
        request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        let (bytes, response) = try await session.bytes(
            for: request,
            delegate: DataEgressRedirectBlocker())
        guard let http = response as? HTTPURLResponse else {
            throw DataEgressGatewayError.nonHTTPResponse
        }
        guard http.statusCode == 200 else {
            return (Data(), http.statusCode)
        }
        if http.expectedContentLength > Int64(maximumBytes) {
            throw DataEgressGatewayError.responseTooLarge(
                actualBytes: Int(clamping: http.expectedContentLength),
                maximumBytes: maximumBytes)
        }
        var data = Data()
        if http.expectedContentLength > 0 {
            data.reserveCapacity(min(Int(clamping: http.expectedContentLength), maximumBytes))
        }
        for try await byte in bytes {
            guard data.count < maximumBytes else {
                throw DataEgressGatewayError.responseTooLarge(
                    actualBytes: maximumBytes + 1,
                    maximumBytes: maximumBytes)
            }
            data.append(byte)
        }
        return (data, http.statusCode)
    }
}
