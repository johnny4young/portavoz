import Foundation
@testable import IntegrationsKit
@testable import IntelligenceKit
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

        // Nothing listens on port 1, so the isolated session fails to connect.
        let endpoint = try XCTUnwrap(URL(string: "http://localhost:1/v1"))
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
