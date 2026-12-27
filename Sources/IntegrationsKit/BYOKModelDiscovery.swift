import Foundation
import IntelligenceKit
import PortavozCore

public enum BYOKModelDiscoveryError: Error, LocalizedError, Equatable {
    case invalidEndpoint
    case nonHTTPResponse
    case responseTooLarge
    case invalidPayload
    case httpStatus(Int, summary: String?)

    public var errorDescription: String? {
        switch self {
        case .invalidEndpoint:
            "Use https:// (or http:// only for localhost)."
        case .nonHTTPResponse:
            "The provider did not return an HTTP response."
        case .responseTooLarge:
            "The provider's model list exceeded the size limit."
        case .invalidPayload:
            "The provider did not return a readable model list."
        case .httpStatus(let code, let summary):
            if let summary {
                "The provider returned HTTP \(code) (\(summary))."
            } else {
                "The provider returned HTTP \(code)."
            }
        }
    }
}

/// Fetches available model identifiers via `GET /models` from a validated
/// OpenAI-compatible endpoint. Never sends meeting content, stops reading the
/// buffered byte stream past `maximumResponseBytes`, and blocks redirects so
/// credentials cannot leak to another host.
public enum BYOKModelDiscovery {
    public static let maximumResponseBytes = 2 * 1024 * 1024

    public static func listModels(
        endpoint: URL,
        apiKey: String?,
        session: URLSession? = nil,
        timeoutInterval: TimeInterval = 15,
        maximumResponseBytes: Int = Self.maximumResponseBytes
    ) async throws -> [String] {
        try await listModels(
            endpoint: endpoint,
            apiKey: apiKey,
            session: session,
            timeoutInterval: timeoutInterval,
            maximumResponseBytes: maximumResponseBytes,
            knownOllamaEndpoints: .shared)
    }

    static func listModels(
        endpoint: URL,
        apiKey: String?,
        session: URLSession? = nil,
        timeoutInterval: TimeInterval = 15,
        maximumResponseBytes: Int = Self.maximumResponseBytes,
        knownOllamaEndpoints: LoopbackOllamaRegistry
    ) async throws -> [String] {
        guard let validated = BYOKSettings.endpointURL(from: endpoint.absoluteString) else {
            throw BYOKModelDiscoveryError.invalidEndpoint
        }
        let request = OpenAICompatibleChatCodec.modelsRequest(
            endpoint: validated,
            apiKey: apiKey,
            timeoutInterval: timeoutInterval)
        let ownsSession = session == nil
        let effectiveSession: URLSession
        if let session {
            effectiveSession = session
        } else {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
            configuration.httpCookieAcceptPolicy = .never
            configuration.httpShouldSetCookies = false
            configuration.waitsForConnectivity = false
            configuration.timeoutIntervalForRequest = max(5, timeoutInterval)
            configuration.timeoutIntervalForResource = max(10, timeoutInterval + 5)
            effectiveSession = URLSession(configuration: configuration)
        }
        defer {
            if ownsSession {
                effectiveSession.invalidateAndCancel()
            }
        }
        let (data, response) = try await fetchBoundedData(
            request: request,
            session: effectiveSession,
            maximumBytes: maximumResponseBytes)
        guard let http = response as? HTTPURLResponse else {
            throw BYOKModelDiscoveryError.nonHTTPResponse
        }
        guard (200..<300).contains(http.statusCode) else {
            throw BYOKModelDiscoveryError.httpStatus(
                http.statusCode,
                summary: OpenAICompatibleChatCodec.providerErrorSummary(data))
        }
        let models: [String]
        do {
            models = try OpenAICompatibleChatCodec.parseModelIDs(data)
        } catch {
            throw BYOKModelDiscoveryError.invalidPayload
        }
        // A local Ollama also lists cloud models and renamed cloud aliases that the gateway refuses.
        guard DataEgressDestination(url: validated).scope == .localDevice else {
            return models
        }
        return try await filterLoopbackModels(
            models,
            endpoint: validated,
            session: effectiveSession,
            timeoutInterval: timeoutInterval,
            maximumResponseBytes: maximumResponseBytes,
            knownOllamaEndpoints: knownOllamaEndpoints)
    }

    private static func filterLoopbackModels(
        _ models: [String],
        endpoint: URL,
        session: URLSession,
        timeoutInterval: TimeInterval,
        maximumResponseBytes: Int,
        knownOllamaEndpoints: LoopbackOllamaRegistry
    ) async throws -> [String] {
        let candidates = models.filter { !OllamaModelLocality.isCloudName($0) }
        guard !candidates.isEmpty, let tagsURL = LoopbackModelGuard.tagsURL(for: endpoint) else {
            return candidates
        }
        do {
            let (tagsData, statusCode) = try await LoopbackModelGuard.fetchBoundedTagsData(
                from: tagsURL,
                session: session,
                timeoutInterval: min(timeoutInterval, 5),
                maximumBytes: maximumResponseBytes)
            if statusCode == 200 {
                if let local = OllamaModelLocality.filterLocalModels(candidates, inTags: tagsData) {
                    knownOllamaEndpoints.remember(endpoint: endpoint)
                    return local
                }
                knownOllamaEndpoints.forget(endpoint: endpoint)
                return candidates
            }
            if statusCode == 404 {
                knownOllamaEndpoints.forget(endpoint: endpoint)
            }
            return candidates
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as URLError where error.code == .cancelled {
            throw error
        } catch {
            try Task.checkCancellation()
            return candidates
        }
    }

    private static func fetchBoundedData(
        request: URLRequest,
        session: URLSession,
        maximumBytes: Int
    ) async throws -> (Data, URLResponse) {
        let delegate = RedirectBlockingDiscoveryDelegate()
        let (bytes, response) = try await session.bytes(for: request, delegate: delegate)
        if response.expectedContentLength > Int64(maximumBytes) {
            throw BYOKModelDiscoveryError.responseTooLarge
        }
        var data = Data()
        if response.expectedContentLength > 0 {
            data.reserveCapacity(min(Int(response.expectedContentLength), maximumBytes))
        }
        var iterator = bytes.makeAsyncIterator()
        while let byte = try await iterator.next() {
            if data.count >= maximumBytes {
                throw BYOKModelDiscoveryError.responseTooLarge
            }
            data.append(byte)
        }
        return (data, response)
    }
}

/// Blocks HTTP redirects so Bearer tokens are never forwarded to another host.
private final class RedirectBlockingDiscoveryDelegate: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest
    ) async -> URLRequest? {
        nil
    }
}
