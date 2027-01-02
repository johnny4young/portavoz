import Foundation
@testable import IntegrationsKit
@testable import IntelligenceKit
import Network
import PortavozCore
import XCTest

final class LoopbackURLSessionTests: XCTestCase {
    /// `URLProtocol.registerClass` reaches `URLSession.shared` and no session built
    /// from a configuration, so a captured request went through the shared session.
    func testLoopbackCallersDoNotUseTheSharedSessionByDefault() async throws {
        SharedSessionProbe.start()
        defer { SharedSessionProbe.stop() }

        _ = await OllamaService.isRunning()
        _ = await OllamaService.canRunLocally("qwen-local")
        _ = await OllamaService.models()
        XCTAssertEqual(SharedSessionProbe.paths(), [], "OllamaService")

        let server = try LoopbackServerStub()
        defer { server.stop() }
        let port = try await server.start()
        let endpoint = try XCTUnwrap(URL(string: "http://localhost:\(port)/v1"))
        let request = try chatRequest(endpoint)
        let metadata = DataEgressRequest(
            operation: .askAnswerGeneration,
            destination: DataEgressDestination(url: try XCTUnwrap(request.url)),
            dataClassification: .meetingAnswerMaterial,
            meetingID: nil,
            consentSource: .summaryEngineSettings,
            providerDisclosure: DataEgressProviderDisclosure(
                providerID: "localhost", modelID: "qwen-local"))
        _ = try? await URLSessionDataEgressGateway(receiptRecorder: NoReceipts())
            .perform(request, metadata: metadata)
        XCTAssertEqual(SharedSessionProbe.paths(), [], "egress gateway")
        XCTAssertEqual(
            server.requestLines(),
            ["GET /api/tags HTTP/1.1", "POST /v1/chat/completions HTTP/1.1"],
            "the lookup and the chat request both reach the server directly")

        _ = try await URLSession.shared.data(from: endpoint)
        XCTAssertEqual(SharedSessionProbe.paths(), ["/v1"], "the probe sees the shared session")
    }

    func testRemoteDestinationsKeepTheProxyCapableSession() {
        let gateway = URLSessionDataEgressGateway(receiptRecorder: NoReceipts())
        XCTAssertTrue(gateway.session(for: .remote) === URLSession.shared)
        XCTAssertNil(BYOKModelDiscovery.sessionConfiguration(for: .remote, timeoutInterval: 15)
            .connectionProxyDictionary)
    }

    func testLoopbackConfigurationsIgnoreTheSystemProxyAndKeepNoState() {
        for configuration in [
            LoopbackURLSession.shared.configuration,
            BYOKModelDiscovery.sessionConfiguration(for: .localDevice, timeoutInterval: 15)
        ] {
            XCTAssertEqual(configuration.connectionProxyDictionary?.isEmpty, true, "nil follows the system proxy")
            XCTAssertNil(configuration.urlCache)
            XCTAssertNil(configuration.httpCookieStorage)
            XCTAssertNil(configuration.urlCredentialStorage)
        }
    }

    func testWebPeerObserverRefusesAResponseThatCameFromThisMac() async throws {
        let server = try LoopbackServerStub()
        defer { server.stop() }
        let port = try await server.start()
        let url = try XCTUnwrap(URL(string: "http://localhost:\(port)/page"))
        let observer = AskWebPeerObserver()

        let (bytes, _) = try await LoopbackURLSession.shared.bytes(from: url, delegate: observer)
        for try await _ in bytes {}

        XCTAssertThrowsError(try observer.requirePublicPeers()) { error in
            XCTAssertEqual(error as? AskWebRetrievalError, .blockedURL)
        }
    }

    func testModelRequestsDisableCookiesAndCache() throws {
        let endpoint = try XCTUnwrap(URL(string: "http://localhost:11434/v1"))
        for request in [
            try chatRequest(endpoint),
            OpenAICompatibleChatCodec.modelsRequest(endpoint: endpoint, apiKey: nil),
            OllamaService.makeRequest(path: "api/tags", timeoutInterval: 3)
        ] {
            XCTAssertFalse(request.httpShouldHandleCookies, request.url?.path ?? "")
            XCTAssertEqual(request.cachePolicy, .reloadIgnoringLocalCacheData, request.url?.path ?? "")
        }
    }

    private func chatRequest(_ endpoint: URL) throws -> URLRequest {
        try OpenAICompatibleChatCodec.urlRequest(
            endpoint: endpoint, model: "qwen-local", apiKey: "ollama",
            system: "sys", user: "usr", temperature: 0, maxTokens: 64)
    }
}

private struct NoReceipts: DataEgressEventRecorder {
    func recordDataEgressEvent(_ event: DataEgressEvent) async throws {}
}

/// Answers 404 to everything. Without a model list on a port that is not Ollama's,
/// the gateway goes on to send the chat request.
private final class LoopbackServerStub: @unchecked Sendable {
    private let listener: NWListener
    private let queue = DispatchQueue(label: "loopback-server-stub")
    private let lock = NSLock()
    private var lines: [String] = []

    init() throws {
        let parameters = NWParameters.tcp
        parameters.requiredInterfaceType = .loopback
        listener = try NWListener(using: parameters)
    }

    func start() async throws -> UInt16 {
        listener.newConnectionHandler = { [self] connection in
            connection.start(queue: queue)
            answer(connection, received: Data())
        }
        return try await withCheckedThrowingContinuation { continuation in
            listener.stateUpdateHandler = { [listener] state in
                switch state {
                case .ready:
                    listener.stateUpdateHandler = nil
                    continuation.resume(returning: listener.port?.rawValue ?? 0)
                case .failed(let error), .waiting(let error):
                    listener.stateUpdateHandler = nil
                    continuation.resume(throwing: error)
                default: break
                }
            }
            listener.start(queue: queue)
        }
    }

    func stop() { listener.cancel() }

    func requestLines() -> [String] { lock.withLock { lines } }

    private func answer(_ connection: NWConnection, received: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [self] data, _, isComplete, error in
            let received = received + (data ?? Data())
            guard let end = received.range(of: Data("\r\n".utf8)) else {
                if isComplete || error != nil { return connection.cancel() }
                return answer(connection, received: received)
            }
            lock.withLock { lines.append(String(decoding: received[..<end.lowerBound], as: UTF8.self)) }
            let response = Data("HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n".utf8)
            connection.send(content: response, completion: .contentProcessed { _ in connection.cancel() })
        }
    }
}

private final class SharedSessionProbe: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var captured: [String] = []

    static func start() {
        lock.withLock { captured = [] }
        URLProtocol.registerClass(self)
    }

    static func stop() { URLProtocol.unregisterClass(self) }

    static func paths() -> [String] { lock.withLock { captured } }

    override class func canInit(with request: URLRequest) -> Bool { request.url?.host == "localhost" }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url,
              let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)
        else { return }
        Self.lock.withLock { Self.captured.append(url.path) }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(#"{"models":[{"name":"qwen-local"}]}"#.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
