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
        guard let validated = BYOKSettings.endpointURL(from: endpoint.absoluteString) else {
            throw BYOKModelDiscoveryError.invalidEndpoint
        }
        let request = OpenAICompatibleChatCodec.modelsRequest(
            endpoint: validated,
            apiKey: apiKey,
            timeoutInterval: timeoutInterval)
        let scope = DataEgressDestination(url: validated).scope
        let ownsSession = session == nil
        let effectiveSession: URLSession
        if let session {
            effectiveSession = session
        } else {
            let configuration = Self.sessionConfiguration(for: scope, timeoutInterval: timeoutInterval)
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
        guard let models = try? OpenAICompatibleChatCodec.parseModelIDs(data) else {
            throw BYOKModelDiscoveryError.invalidPayload
        }
        guard scope == .localDevice else { return models }
        // A local Ollama also lists the cloud models that the gateway refuses.
        guard let local = try await LoopbackModelGuard(session: effectiveSession)
            .localModels(among: models, behind: request)
        else { throw BYOKModelDiscoveryError.invalidPayload }
        return local
    }

    static func sessionConfiguration(
        for scope: DataEgressDestinationScope,
        timeoutInterval: TimeInterval
    ) -> URLSessionConfiguration {
        let configuration: URLSessionConfiguration
        switch scope {
        case .localDevice:
            configuration = LoopbackURLSession.makeConfiguration()
        case .remote:
            configuration = .ephemeral
            configuration.urlCache = nil
            configuration.httpCookieStorage = nil
            configuration.urlCredentialStorage = nil
            configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
            configuration.httpCookieAcceptPolicy = .never
            configuration.httpShouldSetCookies = false
            configuration.waitsForConnectivity = false
        }
        configuration.timeoutIntervalForRequest = max(5, timeoutInterval)
        configuration.timeoutIntervalForResource = max(10, timeoutInterval + 5)
        return configuration
    }

    static func fetchBoundedData(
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
