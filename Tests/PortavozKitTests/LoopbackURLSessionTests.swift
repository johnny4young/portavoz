import Foundation
@testable import IntelligenceKit
import XCTest

final class LoopbackURLSessionTests: XCTestCase {
    func testSharedSessionIsSingletonAndIsolatedFromProxyCacheCookiesAndCredentials() throws {
        XCTAssertTrue(LoopbackURLSession.shared === LoopbackURLSession.shared)

        let configuration = LoopbackURLSession.shared.configuration
        let proxy = try XCTUnwrap(configuration.connectionProxyDictionary)
        XCTAssertTrue(proxy.isEmpty)
        XCTAssertNil(configuration.urlCache)
        XCTAssertEqual(configuration.requestCachePolicy, .reloadIgnoringLocalCacheData)
        XCTAssertNil(configuration.httpCookieStorage)
        XCTAssertEqual(configuration.httpCookieAcceptPolicy, .never)
        XCTAssertFalse(configuration.httpShouldSetCookies)
        XCTAssertNil(configuration.urlCredentialStorage)
        XCTAssertFalse(configuration.waitsForConnectivity)
    }

    func testMakeConfigurationIsIsolatedFromProxyCacheCookiesAndCredentials() throws {
        let configuration = LoopbackURLSession.makeConfiguration()
        let proxy = try XCTUnwrap(configuration.connectionProxyDictionary)
        XCTAssertTrue(proxy.isEmpty)
        XCTAssertNil(configuration.urlCache)
        XCTAssertEqual(configuration.requestCachePolicy, .reloadIgnoringLocalCacheData)
        XCTAssertNil(configuration.httpCookieStorage)
        XCTAssertEqual(configuration.httpCookieAcceptPolicy, .never)
        XCTAssertFalse(configuration.httpShouldSetCookies)
        XCTAssertNil(configuration.urlCredentialStorage)
        XCTAssertFalse(configuration.waitsForConnectivity)
    }

    func testOpenAICompatibleChatCodecDisablesCookiesAndCache() throws {
        let endpoint = try XCTUnwrap(URL(string: "http://localhost:11434/v1"))
        let chatRequest = try OpenAICompatibleChatCodec.urlRequest(
            endpoint: endpoint,
            model: "qwen-local",
            apiKey: "ollama",
            system: "sys",
            user: "usr",
            temperature: 0,
            maxTokens: 64)
        XCTAssertFalse(chatRequest.httpShouldHandleCookies)
        XCTAssertEqual(chatRequest.cachePolicy, .reloadIgnoringLocalCacheData)

        let modelsRequest = OpenAICompatibleChatCodec.modelsRequest(
            endpoint: endpoint,
            apiKey: nil)
        XCTAssertFalse(modelsRequest.httpShouldHandleCookies)
        XCTAssertEqual(modelsRequest.cachePolicy, .reloadIgnoringLocalCacheData)
    }

    func testOllamaServiceProbesDisableCookiesAndCache() async throws {
        let session = makeDefaultFlagCapturingSession()
        defer {
            session.invalidateAndCancel()
            LoopbackRequestCapture.shared.reset()
        }

        LoopbackRequestCapture.shared.reset(responseData: Data(#"{"version":"0.6.0"}"#.utf8))
        let running = await OllamaService.isRunning(session: session)
        XCTAssertTrue(running)
        let versionRequests = LoopbackRequestCapture.shared.requests()
        XCTAssertEqual(versionRequests.map(\.url?.path), ["/api/version"])
        assertHardened(versionRequests)

        LoopbackRequestCapture.shared.reset(responseData: Data(#"{"models":[{"name":"qwen-local"}]}"#.utf8))
        let canRun = await OllamaService.canRunLocally("qwen-local", session: session)
        XCTAssertTrue(canRun)
        let canRunRequests = LoopbackRequestCapture.shared.requests()
        XCTAssertEqual(canRunRequests.map(\.url?.path), ["/api/version", "/api/tags"])
        assertHardened(canRunRequests)

        LoopbackRequestCapture.shared.reset(responseData: Data(#"{"models":[{"name":"qwen-local"}]}"#.utf8))
        let models = await OllamaService.models(session: session)
        XCTAssertEqual(models.map(\.name), ["qwen-local"])
        let modelRequests = LoopbackRequestCapture.shared.requests()
        XCTAssertEqual(modelRequests.map(\.url?.path), ["/api/tags"])
        assertHardened(modelRequests)
    }

    private func makeDefaultFlagCapturingSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        // Keep default request flags enabled so missing request-level flags are not masked.
        XCTAssertEqual(configuration.requestCachePolicy, .useProtocolCachePolicy)
        XCTAssertTrue(configuration.httpShouldSetCookies)
        configuration.protocolClasses = [LoopbackCaptureURLProtocol.self]
        return URLSession(configuration: configuration)
    }

    private func assertHardened(
        _ requests: [URLRequest],
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        XCTAssertFalse(requests.isEmpty, file: file, line: line)
        for request in requests {
            XCTAssertFalse(request.httpShouldHandleCookies, "\(request.url?.path ?? "")", file: file, line: line)
            XCTAssertEqual(
                request.cachePolicy,
                .reloadIgnoringLocalCacheData,
                "\(request.url?.path ?? "")",
                file: file,
                line: line)
        }
    }
}

private final class LoopbackRequestCapture: @unchecked Sendable {
    static let shared = LoopbackRequestCapture()

    private let lock = NSLock()
    private var captured: [URLRequest] = []
    private var responseData = Data()

    func reset(responseData: Data = Data()) {
        lock.withLock {
            captured = []
            self.responseData = responseData
        }
    }

    func record(_ request: URLRequest) -> Data {
        lock.withLock {
            captured.append(request)
            return responseData
        }
    }

    func requests() -> [URLRequest] {
        lock.withLock { captured }
    }
}

private final class LoopbackCaptureURLProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let data = LoopbackRequestCapture.shared.record(request)
        let response = HTTPURLResponse(
            url: request.url!,
            statusCode: 200,
            httpVersion: "HTTP/1.1",
            headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
