import Foundation
@testable import IntegrationsKit
@testable import IntelligenceKit
import PortavozCore
import XCTest

@testable import PortavozTestSupport

final class BYOKReasoningCodecTests: XCTestCase {
    func testRequestBodySupportsMaxCompletionTokensAndOptionalTemperature() throws {
        let standard = try OpenAICompatibleChatCodec.urlRequest(
            endpoint: URL(string: "https://api.example.com/v1")!,
            model: "chat-model", apiKey: "sk-1",
            system: "sys", user: "usr",
            temperature: 0.2, maxTokens: 512,
            tokenLimitField: .maxTokens)
        let standardBody = try XCTUnwrap(
            JSONSerialization.jsonObject(with: try XCTUnwrap(standard.httpBody)) as? [String: Any])
        XCTAssertEqual(standardBody["max_tokens"] as? Int, 512)
        XCTAssertNil(standardBody["max_completion_tokens"])
        XCTAssertEqual(standardBody["temperature"] as? Double, 0.2)

        let reasoning = try OpenAICompatibleChatCodec.urlRequest(
            endpoint: URL(string: "https://api.example.com/v1")!,
            model: "o-reasoning", apiKey: "sk-1",
            system: "sys", user: "usr",
            temperature: nil, maxTokens: 512,
            tokenLimitField: .maxCompletionTokens)
        let reasoningBody = try XCTUnwrap(
            JSONSerialization.jsonObject(with: try XCTUnwrap(reasoning.httpBody)) as? [String: Any])
        XCTAssertEqual(reasoningBody["max_completion_tokens"] as? Int, 512)
        XCTAssertNil(reasoningBody["max_tokens"])
        XCTAssertNil(reasoningBody["temperature"])
    }

    func testUnsupportedParameterClassifierRecognizesMaxTokensAndTemperatureOnlyOnce() {
        let maxTokens400 = Data(
            #"{"error":{"message":"Unsupported parameter: 'max_tokens' is not supported with this model. Use 'max_completion_tokens' instead.","type":"invalid_request_error","param":"max_tokens","code":"unsupported_parameter"}}"#
                .utf8)
        XCTAssertEqual(
            OpenAICompatibleChatCodec.unsupportedParameterRetryVariant(
                statusCode: 400, data: maxTokens400, current: .standard),
            .reasoningCompatible)
        XCTAssertNil(
            OpenAICompatibleChatCodec.unsupportedParameterRetryVariant(
                statusCode: 400, data: maxTokens400, current: .reasoningCompatible))
        XCTAssertNil(
            OpenAICompatibleChatCodec.unsupportedParameterRetryVariant(
                statusCode: 500, data: maxTokens400, current: .standard))

        let temp400 = Data(
            #"{"error":{"message":"Unsupported value: 'temperature' does not support 0.3 with this model. Only the default (1) value is supported.","param":"temperature","code":"unsupported_value"}}"#
                .utf8)
        XCTAssertEqual(
            OpenAICompatibleChatCodec.unsupportedParameterRetryVariant(
                statusCode: 400, data: temp400, current: .standard),
            .reasoningCompatible)

        let modelNotFound = Data(
            #"{"error":{"message":"The model does not exist","code":"model_not_found"}}"#.utf8)
        XCTAssertNil(
            OpenAICompatibleChatCodec.unsupportedParameterRetryVariant(
                statusCode: 400, data: modelNotFound, current: .standard))

        // Token-budget range error with param=max_tokens must NOT retry or poison cache.
        let maxTokensTooLarge = Data(
            #"{"error":{"message":"max_tokens is too large: 8192. This model supports at most 4096 completion tokens.","param":"max_tokens","code":"invalid_value"}}"#
                .utf8)
        XCTAssertNil(
            OpenAICompatibleChatCodec.unsupportedParameterRetryVariant(
                statusCode: 400, data: maxTokensTooLarge, current: .standard))
    }

    func testLegacyStoredKeyIsBoundOnceToItsSavedEndpointHost() {
        let defaults = makeIsolatedDefaults().defaults
        defaults.set("https://API.openai.com/v1", forKey: BYOKSettings.endpointKey)
        BYOKSettings.migrateStoredKeyHostIfNeeded(in: defaults, hasStoredKey: false)
        XCTAssertNil(defaults.string(forKey: BYOKSettings.apiKeyEndpointHostKey), "no key, nothing to bind")

        BYOKSettings.migrateStoredKeyHostIfNeeded(in: defaults, hasStoredKey: true)
        XCTAssertEqual(defaults.string(forKey: BYOKSettings.apiKeyEndpointHostKey), "api.openai.com")

        // Once done, a host removed later (a key saved beside an invalid endpoint) stays unbound.
        defaults.removeObject(forKey: BYOKSettings.apiKeyEndpointHostKey)
        BYOKSettings.migrateStoredKeyHostIfNeeded(in: defaults, hasStoredKey: true)
        XCTAssertNil(defaults.string(forKey: BYOKSettings.apiKeyEndpointHostKey))
    }

    func testLegacyKeySavedBesideAURLWithCredentialsWorksOnceTheURLIsClean() throws {
        let defaults = makeIsolatedDefaults().defaults
        defaults.set("https://user:secret@api.example.com/v1", forKey: BYOKSettings.endpointKey)

        BYOKSettings.migrateStoredKeyHostIfNeeded(in: defaults, hasStoredKey: true)

        let retyped = try XCTUnwrap(BYOKSettings.endpointURL(from: "https://api.example.com/v1"))
        XCTAssertTrue(BYOKSettings.canAttachStoredKey(
            to: retyped, savedKeyHost: defaults.string(forKey: BYOKSettings.apiKeyEndpointHostKey)))
    }

    func testStoredKeyHostMatchAndCacheKeyPathCaseSensitivity() throws {
        let openAI = URL(string: "https://api.openai.com/v1")!
        let other = URL(string: "https://evil.example.com/v1")!
        XCTAssertTrue(BYOKSettings.canAttachStoredKey(to: openAI, savedKeyHost: "API.OPENAI.COM"))
        XCTAssertFalse(BYOKSettings.canAttachStoredKey(to: other, savedKeyHost: "api.openai.com"))
        XCTAssertFalse(BYOKSettings.canAttachStoredKey(to: openAI, savedKeyHost: nil))
        XCTAssertTrue(
            BYOKSettings.canAttachStoredKey(to: URL(string: "http://localhost:11434/v1")!, savedKeyHost: nil),
            "an endpoint on this Mac needs no saved host")

        let cache = OpenAICompatibleRequestVariantCache()
        let lowerPath = URL(string: "https://api.example.com/TeamA/v1")!
        let differentCasePath = URL(string: "https://api.example.com/teama/v1")!
        cache.remember(.reasoningCompatible, for: lowerPath, model: "m1")
        XCTAssertEqual(cache.variant(for: lowerPath, model: "m1"), .reasoningCompatible)
        XCTAssertEqual(cache.variant(for: differentCasePath, model: "m1"), .standard)
    }

    func testProviderErrorSummaryIncludesIdentifierAndParamWithoutFreeText() {
        let payload = Data(
            #"{"error":{"message":"Secret prompt text should never leak","code":"unsupported_parameter","param":"max_tokens"}}"#
                .utf8)
        XCTAssertEqual(
            OpenAICompatibleChatCodec.providerErrorSummary(payload),
            "unsupported_parameter: max_tokens")
        XCTAssertThrowsError(try OpenAICompatibleChatCodec.responseContent(data: payload, statusCode: 400)) { error in
            let text = error.localizedDescription
            XCTAssertTrue(text.contains("unsupported_parameter: max_tokens"), text)
            XCTAssertFalse(text.contains("Secret prompt text"), text)
        }
    }

    func testCompanionClientRetriesOnceOnMaxTokens400AndCachesVariant() async throws {
        let cache = OpenAICompatibleRequestVariantCache()
        let recorder = ScriptedBYOKGateway(responses: [
            DataEgressResponse(
                data: Data(
                    #"{"error":{"code":"unsupported_parameter","param":"max_tokens","message":"Use max_completion_tokens"}}"#
                        .utf8),
                statusCode: 400),
            DataEgressResponse(
                data: Data(#"{"choices":[{"message":{"content":"Answer one."}}]}"#.utf8),
                statusCode: 200),
            DataEgressResponse(
                data: Data(#"{"choices":[{"message":{"content":"Answer two."}}]}"#.utf8),
                statusCode: 200),
        ])
        let endpoint = URL(string: "https://api.example.com/v1")!
        let client = CompanionBYOKClient(
            endpoint: endpoint,
            model: "reasoning-1",
            apiKey: "sk-test",
            gateway: recorder,
            variantCache: cache)
        let context = CompanionDataEgressContext(
            meetingID: MeetingID(),
            consentSource: .companionBYOKSettings)

        let first = try await client.completeCompanionQuestion(
            system: "sys", user: "q1", maxTokens: 400, context: context)
        XCTAssertEqual(first, "Answer one.")
        XCTAssertEqual(cache.variant(for: endpoint, model: "reasoning-1"), .reasoningCompatible)

        let second = try await client.completeCompanionQuestion(
            system: "sys", user: "q2", maxTokens: 400, context: context)
        XCTAssertEqual(second, "Answer two.")

        let bodies = try await recorder.recordedBodyData().map {
            try XCTUnwrap(JSONSerialization.jsonObject(with: $0) as? [String: Any])
        }
        XCTAssertEqual(bodies.count, 3)
        XCTAssertEqual(bodies[0]["max_tokens"] as? Int, 400)
        XCTAssertEqual(bodies[0]["temperature"] as? Double, 0.3)

        XCTAssertNil(bodies[1]["max_tokens"])
        XCTAssertEqual(bodies[1]["max_completion_tokens"] as? Int, 400)
        XCTAssertNil(bodies[1]["temperature"])

        // Cached variant avoids a second 400 round-trip.
        XCTAssertNil(bodies[2]["max_tokens"])
        XCTAssertEqual(bodies[2]["max_completion_tokens"] as? Int, 400)
        XCTAssertNil(bodies[2]["temperature"])
    }

    func testSummaryClientRetriesOnceOnTemperature400AndDoesNotLoopOnRepeated400() async throws {
        let cache = OpenAICompatibleRequestVariantCache()
        let errorPayload = Data(
            #"{"error":{"code":"unsupported_value","param":"temperature","message":"Only default temperature"}}"#
                .utf8)
        let recorder = ScriptedBYOKGateway(responses: [
            DataEgressResponse(data: errorPayload, statusCode: 400),
            DataEgressResponse(data: errorPayload, statusCode: 400),
        ])
        let client = OpenAICompatibleSummaryClient(
            endpoint: URL(string: "https://api.example.com/v1")!,
            model: "reasoning-2",
            apiKey: "sk-test",
            gateway: recorder,
            variantCache: cache)

        do {
            _ = try await client.completeSummary(
                system: "sys", user: "transcript", meetingID: MeetingID(), maxTokens: 800)
            XCTFail("expected error on repeated 400")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("unsupported_value: temperature"))
        }

        let bodies = try await recorder.recordedBodyData().map {
            try XCTUnwrap(JSONSerialization.jsonObject(with: $0) as? [String: Any])
        }
        XCTAssertEqual(bodies.count, 2)
        XCTAssertEqual(bodies[0]["max_tokens"] as? Int, 800)
        XCTAssertEqual(bodies[0]["temperature"] as? Double, 0.1)
        XCTAssertEqual(bodies[1]["max_completion_tokens"] as? Int, 800)
        XCTAssertNil(bodies[1]["temperature"])
        // A failed retry must never poison the cache for subsequent calls.
        XCTAssertEqual(
            cache.variant(for: URL(string: "https://api.example.com/v1")!, model: "reasoning-2"),
            .standard)
    }

    func testBYOKModelDiscoveryListsSortedModelsAndRejectsInsecureHTTP() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [BYOKMockURLProtocol.self]
        let session = URLSession(configuration: configuration)
        defer {
            BYOKMockURLProtocol.handler = nil
            session.invalidateAndCancel()
        }

        BYOKMockURLProtocol.handler = { request in
            XCTAssertEqual(request.url?.absoluteString, "https://api.example.com/v1/models")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer sk-list")
            let data = Data(#"{"data":[{"id":"z-model"},{"id":"a-model"},{"id":"a-model"},{"id":" "}]}"#.utf8)
            let response = HTTPURLResponse(
                url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (response, data)
        }

        let models = try await BYOKModelDiscovery.listModels(
            endpoint: URL(string: "https://api.example.com/v1")!,
            apiKey: "sk-list",
            session: session)
        XCTAssertEqual(models, ["a-model", "z-model"])

        do {
            _ = try await BYOKModelDiscovery.listModels(
                endpoint: URL(string: "http://api.example.com/v1")!,
                apiKey: "sk-list",
                session: session)
            XCTFail("expected insecure remote HTTP to be rejected")
        } catch let error as BYOKModelDiscoveryError {
            XCTAssertEqual(error, .invalidEndpoint)
        }
    }

    func testBYOKModelDiscoverySummarizesHTTPErrorsWithoutLeakingBody() async {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [BYOKMockURLProtocol.self]
        let session = URLSession(configuration: configuration)
        defer {
            BYOKMockURLProtocol.handler = nil
            session.invalidateAndCancel()
        }

        BYOKMockURLProtocol.handler = { request in
            let data = Data(#"{"error":{"code":"invalid_api_key","message":"Secret details"}}"#.utf8)
            let response = HTTPURLResponse(
                url: request.url!, statusCode: 401, httpVersion: nil, headerFields: nil)!
            return (response, data)
        }

        do {
            _ = try await BYOKModelDiscovery.listModels(
                endpoint: URL(string: "https://api.example.com/v1")!,
                apiKey: "bad",
                session: session)
            XCTFail("expected HTTP 401 failure")
        } catch let error as BYOKModelDiscoveryError {
            XCTAssertEqual(error, .httpStatus(401, summary: "invalid_api_key"))
            XCTAssertFalse(error.localizedDescription.contains("Secret details"))
        } catch {
            XCTFail("unexpected error: \(error)")
        }
    }

    func testBYOKModelDiscoveryThrowsResponseTooLargeOnOversizedStream() async {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [BYOKMockURLProtocol.self]
        let session = URLSession(configuration: configuration)
        defer {
            BYOKMockURLProtocol.handler = nil
            session.invalidateAndCancel()
        }

        BYOKMockURLProtocol.handler = { request in
            let oversized = Data(repeating: UInt8(ascii: "x"), count: 1_024)
            let response = HTTPURLResponse(
                url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (response, oversized)
        }

        do {
            _ = try await BYOKModelDiscovery.listModels(
                endpoint: URL(string: "https://api.example.com/v1")!,
                apiKey: nil,
                session: session,
                maximumResponseBytes: 128)
            XCTFail("expected oversized response failure")
        } catch let error as BYOKModelDiscoveryError {
            XCTAssertEqual(error, .responseTooLarge)
        } catch {
            XCTFail("unexpected error: \(error)")
        }
    }

    func testBYOKModelDiscoveryHidesRenamedOllamaCloudAliasesOnLoopback() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [BYOKMockURLProtocol.self]
        let session = URLSession(configuration: configuration)
        defer {
            BYOKMockURLProtocol.handler = nil
            session.invalidateAndCancel()
        }

        let recorder = DiscoveryRequestRecorder()
        BYOKMockURLProtocol.handler = { request in
            let path = request.url?.path ?? ""
            recorder.record(path: path, authorization: request.value(forHTTPHeaderField: "Authorization"))

            if path == "/api/tags" {
                let data = Data("""
                    {"models":[
                      {"name":"my-alias:latest","remote_host":"https://ollama.com:443","remote_model":"gpt-oss:120b"},
                      {"name":"llama3.2:latest"}
                    ]}
                    """.utf8)
                let response = HTTPURLResponse(
                    url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
                return (response, data)
            }
            let data = Data(#"{"data":[{"id":"my-alias"},{"id":"gemma4:cloud"},{"id":"llama3.2:latest"}]}"#.utf8)
            let response = HTTPURLResponse(
                url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (response, data)
        }

        let registry = LoopbackOllamaRegistry()
        let endpoint = URL(string: "http://127.0.0.1:11435/v1")!
        let models = try await BYOKModelDiscovery.listModels(
            endpoint: endpoint,
            apiKey: "sk-local-secret",
            session: session,
            knownOllamaEndpoints: registry)
        XCTAssertEqual(models, ["llama3.2:latest"])
        XCTAssertTrue(registry.contains(endpoint: endpoint))
        XCTAssertTrue(registry.contains(endpoint: URL(string: "http://localhost:11435/v1")!))
        let recorded = recorder.snapshot()
        XCTAssertEqual(recorded.paths, ["/v1/models", "/api/tags"])
        XCTAssertEqual(recorded.tagsAuthorizationHeaders, [nil])
    }

    func testBYOKModelDiscoveryAllowsNonOllamaLoopbackServersWhenTagsFailsOrReturns404() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [BYOKMockURLProtocol.self]
        let session = URLSession(configuration: configuration)
        defer {
            BYOKMockURLProtocol.handler = nil
            session.invalidateAndCancel()
        }

        let endpoint = URL(string: "http://127.0.0.1:1234/v1")!
        let cases: [(String, (URLRequest) throws -> (HTTPURLResponse, Data))] = [
            ("404", { request in
                (HTTPURLResponse(url: request.url!, statusCode: 404, httpVersion: nil, headerFields: nil)!, Data())
            }),
            ("non-ollama-json", { request in
                (
                    HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!,
                    Data(#"{"error":"not ollama"}"#.utf8)
                )
            }),
            ("timeout", { _ in
                throw URLError(.timedOut)
            }),
        ]

        for (label, tagsHandler) in cases {
            let registry = LoopbackOllamaRegistry()
            BYOKMockURLProtocol.handler = { request in
                if request.url?.path == "/api/tags" {
                    return try tagsHandler(request)
                }
                let data = Data(#"{"data":[{"id":"qwen-local"},{"id":"gemma4:cloud"}]}"#.utf8)
                let response = HTTPURLResponse(
                    url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
                return (response, data)
            }
            let models = try await BYOKModelDiscovery.listModels(
                endpoint: endpoint,
                apiKey: nil,
                session: session,
                knownOllamaEndpoints: registry)
            XCTAssertEqual(models, ["qwen-local"], label)
            XCTAssertFalse(registry.contains(endpoint: endpoint), label)
        }
    }

    func testBYOKModelDiscoveryForgetsRememberedPortOnlyOnDefinitiveNonOllamaResponse() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [BYOKMockURLProtocol.self]
        let session = URLSession(configuration: configuration)
        defer {
            BYOKMockURLProtocol.handler = nil
            session.invalidateAndCancel()
        }

        let endpoint = URL(string: "http://127.0.0.1:11435/v1")!
        let outcomes: [(String, Bool, [String], (URLRequest) throws -> (HTTPURLResponse, Data))] = [
            ("404 forgets", false, ["local-model"], { request in
                (HTTPURLResponse(url: request.url!, statusCode: 404, httpVersion: nil, headerFields: nil)!, Data())
            }),
            ("405 forgets", false, ["local-model"], { request in
                (HTTPURLResponse(url: request.url!, statusCode: 405, httpVersion: nil, headerFields: nil)!, Data())
            }),
            ("200 non-Ollama JSON forgets", false, ["local-model"], { request in
                (
                    HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!,
                    Data(#"{"status":"ok"}"#.utf8)
                )
            }),
            ("200 truncated JSON retains", true, [], { request in
                (
                    HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!,
                    Data(#"{"models":["#.utf8)
                )
            }),
            ("200 HTML retains", true, [], { request in
                (
                    HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!,
                    Data("<html>502 Bad Gateway</html>".utf8)
                )
            }),
            ("200 malformed Ollama payload retains", true, [], { request in
                (
                    HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!,
                    Data(#"{"models":[{"name":123}]}"#.utf8)
                )
            }),
            ("timeout retains", true, [], { _ in
                throw URLError(.timedOut)
            }),
            ("500 retains", true, [], { request in
                (HTTPURLResponse(url: request.url!, statusCode: 500, httpVersion: nil, headerFields: nil)!, Data())
            }),
        ]

        for (label, shouldStayRemembered, expectedModels, tagsHandler) in outcomes {
            let registry = LoopbackOllamaRegistry()
            registry.remember(endpoint: endpoint)
            BYOKMockURLProtocol.handler = { request in
                if request.url?.path == "/api/tags" {
                    return try tagsHandler(request)
                }
                let data = Data(#"{"data":[{"id":"local-model"}]}"#.utf8)
                let response = HTTPURLResponse(
                    url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
                return (response, data)
            }
            let models = try await BYOKModelDiscovery.listModels(
                endpoint: endpoint,
                apiKey: nil,
                session: session,
                knownOllamaEndpoints: registry)
            XCTAssertEqual(models, expectedModels, label)
            XCTAssertEqual(registry.contains(endpoint: endpoint), shouldStayRemembered, label)
        }
    }

    func testBYOKModelDiscoveryPropagatesCancellationDuringTagsLookup() async {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [BYOKMockURLProtocol.self]
        let session = URLSession(configuration: configuration)
        defer {
            BYOKMockURLProtocol.handler = nil
            session.invalidateAndCancel()
        }

        BYOKMockURLProtocol.handler = { request in
            if request.url?.path == "/api/tags" {
                throw URLError(.cancelled)
            }
            let data = Data(#"{"data":[{"id":"llama3.2:latest"}]}"#.utf8)
            let response = HTTPURLResponse(
                url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (response, data)
        }

        do {
            _ = try await BYOKModelDiscovery.listModels(
                endpoint: URL(string: "http://127.0.0.1:11434/v1")!,
                apiKey: nil,
                session: session,
                knownOllamaEndpoints: LoopbackOllamaRegistry())
            XCTFail("expected cancellation error to propagate")
        } catch is CancellationError {
            // Expected cancellation propagation.
        } catch let error as URLError where error.code == .cancelled {
            // Expected URLSession cancellation propagation.
        } catch {
            XCTFail("expected cancellation error, got \(error)")
        }
    }

    func testBYOKModelDiscoveryDoesNotQueryTagsForRemoteEndpoints() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [BYOKMockURLProtocol.self]
        let session = URLSession(configuration: configuration)
        defer {
            BYOKMockURLProtocol.handler = nil
            session.invalidateAndCancel()
        }

        let recorder = DiscoveryRequestRecorder()
        BYOKMockURLProtocol.handler = { request in
            recorder.record(
                path: request.url?.path ?? "",
                authorization: request.value(forHTTPHeaderField: "Authorization"))
            let data = Data(#"{"data":[{"id":"gemma4:cloud"},{"id":"gpt-4.1"}]}"#.utf8)
            let response = HTTPURLResponse(
                url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (response, data)
        }

        let models = try await BYOKModelDiscovery.listModels(
            endpoint: URL(string: "https://api.example.com/v1")!,
            apiKey: "sk-remote",
            session: session,
            knownOllamaEndpoints: LoopbackOllamaRegistry())
        XCTAssertEqual(models, ["gemma4:cloud", "gpt-4.1"])
        XCTAssertEqual(recorder.snapshot().paths, ["/v1/models"])
    }

    func testBYOKModelDiscoveryFailsClosedOnOversizedAndRedirectedTagsOnCustomLoopbackPort() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [BYOKMockURLProtocol.self]
        let session = URLSession(configuration: configuration)
        defer {
            BYOKMockURLProtocol.handler = nil
            session.invalidateAndCancel()
        }

        let registry = LoopbackOllamaRegistry()
        let endpoint = URL(string: "http://127.0.0.1:11435/v1")!
        BYOKMockURLProtocol.handler = { request in
            if request.url?.path == "/api/tags" {
                let oversized = Data(repeating: UInt8(ascii: "x"), count: 1_024)
                let response = HTTPURLResponse(
                    url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
                return (response, oversized)
            }
            let data = Data(#"{"data":[{"id":"my-renamed-alias"},{"id":"gemma4:cloud"}]}"#.utf8)
            let response = HTTPURLResponse(
                url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (response, data)
        }

        let oversizedModels = try await BYOKModelDiscovery.listModels(
            endpoint: endpoint,
            apiKey: nil,
            session: session,
            maximumResponseBytes: 128,
            knownOllamaEndpoints: registry)
        XCTAssertEqual(oversizedModels, [])
        XCTAssertFalse(registry.contains(endpoint: endpoint))

        BYOKMockURLProtocol.handler = { request in
            if request.url?.path == "/api/tags" {
                let response = HTTPURLResponse(
                    url: request.url!,
                    statusCode: 302,
                    httpVersion: nil,
                    headerFields: ["Location": "http://127.0.0.1:11434/api/tags"])!
                return (response, Data())
            }
            let data = Data(#"{"data":[{"id":"my-renamed-alias"}]}"#.utf8)
            let response = HTTPURLResponse(
                url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (response, data)
        }

        let redirectedModels = try await BYOKModelDiscovery.listModels(
            endpoint: endpoint,
            apiKey: nil,
            session: session,
            knownOllamaEndpoints: registry)
        XCTAssertEqual(redirectedModels, [])
        XCTAssertFalse(registry.contains(endpoint: endpoint))
    }

    func testBYOKModelDiscoveryPreservesRememberedPortOnNullOrMalformedModelsArray() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [BYOKMockURLProtocol.self]
        let session = URLSession(configuration: configuration)
        defer {
            BYOKMockURLProtocol.handler = nil
            session.invalidateAndCancel()
        }

        let registry = LoopbackOllamaRegistry()
        let endpoint = URL(string: "http://127.0.0.1:11435/v1")!
        registry.remember(endpoint: endpoint)

        for payload in [#"{"models":null}"#, #"{"models":[null]}"#, #"{"models":"bad"}"#] {
            BYOKMockURLProtocol.handler = { request in
                if request.url?.path == "/api/tags" {
                    let response = HTTPURLResponse(
                        url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
                    return (response, Data(payload.utf8))
                }
                let data = Data(#"{"data":[{"id":"my-renamed-alias"}]}"#.utf8)
                let response = HTTPURLResponse(
                    url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
                return (response, data)
            }

            let models = try await BYOKModelDiscovery.listModels(
                endpoint: endpoint,
                apiKey: nil,
                session: session,
                knownOllamaEndpoints: registry)
            XCTAssertEqual(models, [], "Malformed models payload \(payload) must fail closed")
            XCTAssertTrue(registry.contains(endpoint: endpoint), "Malformed models payload \(payload) must not evict port")
        }
    }

    func testBYOKModelDiscoveryHidesUnverifiedModelsOnDefaultPortWhenTagsFails() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [BYOKMockURLProtocol.self]
        let session = URLSession(configuration: configuration)
        defer {
            BYOKMockURLProtocol.handler = nil
            session.invalidateAndCancel()
        }

        let endpoint = URL(string: "http://127.0.0.1:11434/v1")!
        let failures: [(String, (URLRequest) throws -> (HTTPURLResponse, Data))] = [
            ("503", { request in
                (HTTPURLResponse(url: request.url!, statusCode: 503, httpVersion: nil, headerFields: nil)!, Data())
            }),
            ("302", { request in
                (HTTPURLResponse(url: request.url!, statusCode: 302, httpVersion: nil, headerFields: nil)!, Data())
            }),
            ("timeout", { _ in
                throw URLError(.timedOut)
            }),
            ("truncated JSON", { request in
                (
                    HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!,
                    Data(#"{"models":["#.utf8)
                )
            }),
        ]

        for (label, tagsHandler) in failures {
            BYOKMockURLProtocol.handler = { request in
                if request.url?.path == "/api/tags" {
                    return try tagsHandler(request)
                }
                let data = Data(#"{"data":[{"id":"my-alias"},{"id":"llama3.2:latest"}]}"#.utf8)
                let response = HTTPURLResponse(
                    url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
                return (response, data)
            }
            let models = try await BYOKModelDiscovery.listModels(
                endpoint: endpoint,
                apiKey: nil,
                session: session,
                knownOllamaEndpoints: LoopbackOllamaRegistry())
            XCTAssertEqual(models, [], label)
        }
    }

    func testBYOKModelDiscoveryQueriesTagsEvenWhenCandidatesAreEmpty() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [BYOKMockURLProtocol.self]
        let session = URLSession(configuration: configuration)
        defer {
            BYOKMockURLProtocol.handler = nil
            session.invalidateAndCancel()
        }

        // Remembered port replaced by a non-Ollama server returning {"data":[]} is forgotten on /api/tags 404.
        let replacedEndpoint = URL(string: "http://127.0.0.1:11435/v1")!
        let forgetRegistry = LoopbackOllamaRegistry()
        forgetRegistry.remember(endpoint: replacedEndpoint)
        BYOKMockURLProtocol.handler = { request in
            if request.url?.path == "/api/tags" {
                return (
                    HTTPURLResponse(url: request.url!, statusCode: 404, httpVersion: nil, headerFields: nil)!,
                    Data()
                )
            }
            return (
                HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!,
                Data(#"{"data":[]}"#.utf8)
            )
        }
        let emptyModels = try await BYOKModelDiscovery.listModels(
            endpoint: replacedEndpoint,
            apiKey: nil,
            session: session,
            knownOllamaEndpoints: forgetRegistry)
        XCTAssertEqual(emptyModels, [])
        XCTAssertFalse(forgetRegistry.contains(endpoint: replacedEndpoint))

        // Fresh custom-port Ollama listing only :cloud models is remembered via /api/tags.
        let cloudOnlyEndpoint = URL(string: "http://127.0.0.1:11436/v1")!
        let rememberRegistry = LoopbackOllamaRegistry()
        BYOKMockURLProtocol.handler = { request in
            if request.url?.path == "/api/tags" {
                return (
                    HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!,
                    Data(#"{"models":[{"name":"gemma4:cloud"}]}"#.utf8)
                )
            }
            return (
                HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!,
                Data(#"{"data":[{"id":"gemma4:cloud"}]}"#.utf8)
            )
        }
        let filteredModels = try await BYOKModelDiscovery.listModels(
            endpoint: cloudOnlyEndpoint,
            apiKey: nil,
            session: session,
            knownOllamaEndpoints: rememberRegistry)
        XCTAssertEqual(filteredModels, [])
        XCTAssertTrue(rememberRegistry.contains(endpoint: cloudOnlyEndpoint))
    }
}

private final class DiscoveryRequestRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var paths: [String] = []
    private var tagsAuthorizationHeaders: [String?] = []

    func record(path: String, authorization: String?) {
        lock.withLock {
            paths.append(path)
            if path == "/api/tags" {
                tagsAuthorizationHeaders.append(authorization)
            }
        }
    }

    func snapshot() -> (paths: [String], tagsAuthorizationHeaders: [String?]) {
        lock.withLock {
            (paths, tagsAuthorizationHeaders)
        }
    }
}

private actor ScriptedBYOKGateway: DataEgressGateway {
    private var responses: [DataEgressResponse]
    private var requests: [URLRequest] = []

    init(responses: [DataEgressResponse]) {
        self.responses = responses
    }

    func perform(
        _ networkRequest: URLRequest,
        metadata: DataEgressRequest
    ) async throws -> DataEgressResponse {
        requests.append(networkRequest)
        guard !responses.isEmpty else {
            return DataEgressResponse(data: Data(), statusCode: 500)
        }
        return responses.removeFirst()
    }

    func recordedBodyData() -> [Data] {
        requests.compactMap(\.httpBody)
    }
}

private final class BYOKMockURLProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var handler: ((URLRequest) throws -> (HTTPURLResponse, Data))?

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let handler = Self.handler else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        do {
            let (response, data) = try handler(request)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}
