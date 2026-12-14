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
/// OpenAI-compatible endpoint. Never sends meeting content, reads bounded
/// chunks (never byte-by-byte), and blocks redirects so credentials cannot
/// leak to another host.
public enum BYOKModelDiscovery {
    private static let maximumResponseBytes = 2 * 1024 * 1024

    public static func listModels(
        endpoint: URL,
        apiKey: String?,
        session: URLSession? = nil,
        timeoutInterval: TimeInterval = 15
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
        do {
            return try OpenAICompatibleChatCodec.parseModelIDs(data)
        } catch {
            throw BYOKModelDiscoveryError.invalidPayload
        }
    }

    private static func fetchBoundedData(
        request: URLRequest,
        session: URLSession,
        maximumBytes: Int
    ) async throws -> (Data, URLResponse) {
        let delegate = BoundedDiscoveryTaskDelegate(maximumBytes: maximumBytes)
        let (data, response) = try await session.data(for: request, delegate: delegate)
        if delegate.exceededLimit || data.count > maximumBytes {
            throw BYOKModelDiscoveryError.responseTooLarge
        }
        return (data, response)
    }
}

/// Blocks redirects (preventing Bearer token leaks) and cancels transfers whose
/// declared content length exceeds the model-list byte budget.
private final class BoundedDiscoveryTaskDelegate: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let maximumBytes: Int
    private let lock = NSLock()
    private var receivedBytes = 0
    private var limitExceeded = false

    init(maximumBytes: Int) {
        self.maximumBytes = maximumBytes
    }

    var exceededLimit: Bool {
        lock.withLock { limitExceeded }
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest
    ) async -> URLRequest? {
        nil
    }

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        if response.expectedContentLength > Int64(maximumBytes) {
            lock.withLock { limitExceeded = true }
            completionHandler(.cancel)
            return
        }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        let overflow = lock.withLock { () -> Bool in
            receivedBytes += data.count
            if receivedBytes > maximumBytes {
                limitExceeded = true
                return true
            }
            return false
        }
        if overflow {
            dataTask.cancel()
        }
    }
}
