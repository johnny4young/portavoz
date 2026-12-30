import Foundation
import IntegrationsKit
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
        let timeouts = await recorder.recordedTimeouts()
        XCTAssertEqual(bodies.count, 3)
        XCTAssertEqual(bodies[0]["max_tokens"] as? Int, CompanionBYOKClient.standardAnswerMaxTokens)
        XCTAssertEqual(bodies[0]["temperature"] as? Double, 0.3)
        XCTAssertLessThanOrEqual(timeouts[0], 30)

        XCTAssertNil(bodies[1]["max_tokens"])
        XCTAssertEqual(bodies[1]["max_completion_tokens"] as? Int, CompanionBYOKClient.reasoningAnswerMaxTokens)
        XCTAssertNil(bodies[1]["temperature"])

        // Cached variant avoids a second 400 round-trip and keeps the reasoning budget.
        XCTAssertNil(bodies[2]["max_tokens"])
        XCTAssertEqual(bodies[2]["max_completion_tokens"] as? Int, CompanionBYOKClient.reasoningAnswerMaxTokens)
        XCTAssertNil(bodies[2]["temperature"])
    }

    func testCompanionTokenBudgetAndDefaultRequestTimeout() {
        XCTAssertEqual(CompanionBYOKClient.standardAnswerMaxTokens, 400)
        XCTAssertEqual(CompanionBYOKClient.reasoningAnswerMaxTokens, 2_000)
        XCTAssertEqual(CompanionBYOKClient.tokenBudget(for: .standard), 400)
        XCTAssertEqual(CompanionBYOKClient.tokenBudget(for: .standard.withExpandedReasoningBudget), 2_000)
        XCTAssertEqual(CompanionBYOKClient.tokenBudget(for: .reasoningCompatible), 2_000)
        XCTAssertEqual(
            CompanionBYOKClient.tokenBudget(for: .reasoningCompatible, standardMaxTokens: 3_000),
            3_000)
        XCTAssertLessThanOrEqual(CompanionBYOKClient.defaultRequestTimeout, 30)
    }

    func testCompanionClientDetectsReasoningBudgetExhaustionAcrossShapesAndNotifiesObserver() async throws {
        let standardPayloads: [(String, String)] = [
            (
                "reasoning-field-empty-content",
                #"{"choices":[{"message":{"content":"","reasoning":"thinking..."},"finish_reason":"length"}]}"#
            ),
            (
                "reasoning-content-null-done-reason",
                #"{"choices":[{"message":{"content":null,"reasoning_content":"thinking..."}}],"done_reason":"length"}"#
            ),
            (
                "unclosed-think-tag",
                #"{"choices":[{"message":{"content":"<think>thinking..."},"finish_reason":"length"}]}"#
            ),
            (
                "closed-think-tag-empty-tail",
                #"{"choices":[{"message":{"content":"<think>thinking...</think>   "},"finish_reason":"length"}]}"#
            ),
            (
                "openai-hidden-reasoning-tokens",
                #"{"choices":[{"message":{"content":""},"finish_reason":"length"}],"usage":{"completion_tokens_details":{"reasoning_tokens":2000}}}"#
            )
        ]

        for (label, payload) in standardPayloads {
            let counter = ExhaustionCounter()
            let gateway = ScriptedBYOKGateway(responses: [
                DataEgressResponse(data: Data(payload.utf8), statusCode: 200),
                DataEgressResponse(data: Data(payload.utf8), statusCode: 200),
            ])
            let client = CompanionBYOKClient(
                endpoint: URL(string: "https://api.example.com/v1")!,
                model: "reasoning-probe",
                apiKey: "sk-test",
                gateway: gateway,
                variantCache: OpenAICompatibleRequestVariantCache()
            ).observingReasoningBudgetExhausted {
                await counter.increment()
            }
            let context = CompanionDataEgressContext(
                meetingID: MeetingID(),
                consentSource: .companionBYOKSettings)

            do {
                _ = try await client.completeCompanionQuestion(
                    system: "sys", user: "q", context: context)
                XCTFail("expected reasoningBudgetExhausted for \(label)")
            } catch let error as IntelligenceError {
                XCTAssertEqual(error, .reasoningBudgetExhausted, label)
                let description = error.localizedDescription
                XCTAssertTrue(description.contains("reasoning never finished"), label)
                XCTAssertTrue(description.contains("only its reasoning"), label)
            }
            let count = await counter.value
            XCTAssertEqual(count, 1, label)
            let bodies = try await gateway.recordedBodyData().map {
                try XCTUnwrap(JSONSerialization.jsonObject(with: $0) as? [String: Any])
            }
            XCTAssertEqual(bodies.count, 2, label)
            XCTAssertEqual(bodies.first?["max_tokens"] as? Int, CompanionBYOKClient.standardAnswerMaxTokens, label)
            XCTAssertEqual(bodies.last?["max_tokens"] as? Int, CompanionBYOKClient.reasoningAnswerMaxTokens, label)
        }

        // Proxy-stripped usage under cached .reasoningCompatible variant.
        for (label, payload) in [
            ("proxy-empty-content", #"{"choices":[{"message":{"content":""},"finish_reason":"length"}]}"#),
            ("proxy-null-content", #"{"choices":[{"message":{"content":null},"finish_reason":"length"}]}"#)
        ] {
            let endpoint = URL(string: "https://proxy.example.com/v1")!
            let cache = OpenAICompatibleRequestVariantCache()
            cache.remember(.reasoningCompatible, for: endpoint, model: "o4-mini")
            let counter = ExhaustionCounter()
            let gateway = ScriptedBYOKGateway(responses: [
                DataEgressResponse(data: Data(payload.utf8), statusCode: 200)
            ])
            let client = CompanionBYOKClient(
                endpoint: endpoint,
                model: "o4-mini",
                apiKey: "sk-test",
                gateway: gateway,
                variantCache: cache
            ).observingReasoningBudgetExhausted {
                await counter.increment()
            }
            let context = CompanionDataEgressContext(
                meetingID: MeetingID(),
                consentSource: .companionBYOKSettings)

            do {
                _ = try await client.completeCompanionQuestion(
                    system: "sys", user: "q", context: context)
                XCTFail("expected reasoningBudgetExhausted for \(label)")
            } catch let error as IntelligenceError {
                XCTAssertEqual(error, .reasoningBudgetExhausted, label)
            }
            let count = await counter.value
            XCTAssertEqual(count, 1, label)
        }
    }

    func testNonReasoningPartialAnswerAtLengthLimitSucceedsWithoutExhaustionNotice() async throws {
        let counter = ExhaustionCounter()
        let gateway = ScriptedBYOKGateway(responses: [
            DataEgressResponse(
                data: Data(#"{"choices":[{"message":{"content":"Use let."},"finish_reason":"length"}]}"#.utf8),
                statusCode: 200)
        ])
        let client = CompanionBYOKClient(
            endpoint: URL(string: "https://api.example.com/v1")!,
            model: "chat-fast",
            apiKey: "sk-test",
            gateway: gateway,
            variantCache: OpenAICompatibleRequestVariantCache()
        ).observingReasoningBudgetExhausted {
            await counter.increment()
        }
        let context = CompanionDataEgressContext(
            meetingID: MeetingID(),
            consentSource: .companionBYOKSettings)

        let answer = try await client.completeCompanionQuestion(
            system: "sys", user: "var vs let?", context: context)
        XCTAssertEqual(answer, "Use let.")
        let count = await counter.value
        XCTAssertEqual(count, 0)

        // Non-length empty content and non-length reasoning-only responses preserve existing contracts.
        XCTAssertEqual(
            try OpenAICompatibleChatCodec.answerContent(
                data: Data(#"{"choices":[{"message":{"content":""}}]}"#.utf8),
                statusCode: 200),
            "")
        XCTAssertThrowsError(
            try OpenAICompatibleChatCodec.answerContent(
                data: Data(#"{"choices":[{"message":{"content":null,"reasoning":"draft"}}]}"#.utf8),
                statusCode: 200)
        ) { error in
            XCTAssertNotEqual(error as? IntelligenceError, .reasoningBudgetExhausted)
            XCTAssertTrue(error.localizedDescription.contains("only its reasoning"))
        }
    }

    func testMaxTokensReasoningModelRetriesOnceAtExpandedBudgetAndCachesWithoutNotice() async throws {
        let cache = OpenAICompatibleRequestVariantCache()
        let counter = ExhaustionCounter()
        let endpoint = URL(string: "https://openrouter.example.com/v1")!
        let gateway = ScriptedBYOKGateway(responses: [
            DataEgressResponse(
                data: Data(
                    #"{"choices":[{"message":{"content":"","reasoning_content":"step 1..."},"finish_reason":"length"}]}"#
                        .utf8),
                statusCode: 200),
            DataEgressResponse(
                data: Data(
                    #"{"choices":[{"message":{"content":"Use let for immutable bindings.","reasoning_content":"done"},"finish_reason":"stop"}]}"#
                        .utf8),
                statusCode: 200),
            DataEgressResponse(
                data: Data(
                    #"{"choices":[{"message":{"content":"Actors isolate mutable state.","reasoning_content":"done"},"finish_reason":"stop"}]}"#
                        .utf8),
                statusCode: 200),
        ])
        let client = CompanionBYOKClient(
            endpoint: endpoint,
            model: "deepseek-r1",
            apiKey: "sk-test",
            gateway: gateway,
            variantCache: cache
        ).observingReasoningBudgetExhausted {
            await counter.increment()
        }
        let context = CompanionDataEgressContext(
            meetingID: MeetingID(),
            consentSource: .companionBYOKSettings)

        let first = try await client.completeCompanionQuestion(
            system: "sys", user: "var vs let?", context: context)
        XCTAssertEqual(first, "Use let for immutable bindings.")
        let countAfterFirst = await counter.value
        XCTAssertEqual(countAfterFirst, 0)

        let second = try await client.completeCompanionQuestion(
            system: "sys", user: "what is an actor?", context: context)
        XCTAssertEqual(second, "Actors isolate mutable state.")
        let countAfterSecond = await counter.value
        XCTAssertEqual(countAfterSecond, 0)

        let bodies = try await gateway.recordedBodyData().map {
            try XCTUnwrap(JSONSerialization.jsonObject(with: $0) as? [String: Any])
        }
        XCTAssertEqual(bodies.count, 3)
        XCTAssertEqual(bodies[0]["max_tokens"] as? Int, CompanionBYOKClient.standardAnswerMaxTokens)
        XCTAssertNil(bodies[0]["max_completion_tokens"])
        XCTAssertEqual(bodies[1]["max_tokens"] as? Int, CompanionBYOKClient.reasoningAnswerMaxTokens)
        XCTAssertNil(bodies[1]["max_completion_tokens"])
        XCTAssertEqual(bodies[2]["max_tokens"] as? Int, CompanionBYOKClient.reasoningAnswerMaxTokens)
        XCTAssertNil(bodies[2]["max_completion_tokens"])
    }

    func testMaxTokensReasoningModelStillExhaustedAtExpandedBudgetThrowsAndNotifiesOnce() async throws {
        let cache = OpenAICompatibleRequestVariantCache()
        let counter = ExhaustionCounter()
        let endpoint = URL(string: "https://ollama.example.com/v1")!
        let exhausted = Data(
            #"{"choices":[{"message":{"content":"","reasoning_content":"still thinking..."},"finish_reason":"length"}]}"#
                .utf8)
        let gateway = ScriptedBYOKGateway(responses: [
            DataEgressResponse(data: exhausted, statusCode: 200),
            DataEgressResponse(data: exhausted, statusCode: 200),
            DataEgressResponse(data: exhausted, statusCode: 200),
        ])
        let client = CompanionBYOKClient(
            endpoint: endpoint,
            model: "qwen3:14b",
            apiKey: "sk-test",
            gateway: gateway,
            variantCache: cache
        ).observingReasoningBudgetExhausted {
            await counter.increment()
        }
        let context = CompanionDataEgressContext(
            meetingID: MeetingID(),
            consentSource: .companionBYOKSettings)

        do {
            _ = try await client.completeCompanionQuestion(
                system: "sys", user: "q1", context: context)
            XCTFail("expected reasoningBudgetExhausted after expanded retry")
        } catch let error as IntelligenceError {
            XCTAssertEqual(error, .reasoningBudgetExhausted)
        }
        let countAfterFirst = await counter.value
        XCTAssertEqual(countAfterFirst, 1)

        // Cached expanded budget skips the 400-token round-trip on the next question.
        do {
            _ = try await client.completeCompanionQuestion(
                system: "sys", user: "q2", context: context)
            XCTFail("expected reasoningBudgetExhausted on cached expanded budget")
        } catch let error as IntelligenceError {
            XCTAssertEqual(error, .reasoningBudgetExhausted)
        }
        let countAfterSecond = await counter.value
        XCTAssertEqual(countAfterSecond, 2)

        let bodies = try await gateway.recordedBodyData().map {
            try XCTUnwrap(JSONSerialization.jsonObject(with: $0) as? [String: Any])
        }
        XCTAssertEqual(bodies.count, 3)
        guard bodies.count == 3 else { return }
        XCTAssertEqual(bodies[0]["max_tokens"] as? Int, CompanionBYOKClient.standardAnswerMaxTokens)
        XCTAssertEqual(bodies[1]["max_tokens"] as? Int, CompanionBYOKClient.reasoningAnswerMaxTokens)
        XCTAssertEqual(bodies[2]["max_tokens"] as? Int, CompanionBYOKClient.reasoningAnswerMaxTokens)
    }

    func testBYOKReasoningBudgetNoticeStateMachineShowsOnceAndResets() {
        let defaults = makeIsolatedDefaults().defaults
        XCTAssertFalse(BYOKSettings.shouldShowReasoningBudgetNotice(in: defaults))

        BYOKSettings.recordReasoningBudgetExhausted(in: defaults)
        XCTAssertTrue(BYOKSettings.shouldShowReasoningBudgetNotice(in: defaults))

        BYOKSettings.dismissReasoningBudgetNotice(in: defaults)
        XCTAssertFalse(BYOKSettings.shouldShowReasoningBudgetNotice(in: defaults))

        // Once dismissed, repeat exhaustion must not re-show the notice.
        BYOKSettings.recordReasoningBudgetExhausted(in: defaults)
        XCTAssertFalse(BYOKSettings.shouldShowReasoningBudgetNotice(in: defaults))

        // Changing model/endpoint resets state so a new model can warn once.
        BYOKSettings.resetReasoningBudgetNotice(in: defaults)
        XCTAssertFalse(BYOKSettings.shouldShowReasoningBudgetNotice(in: defaults))
        BYOKSettings.recordReasoningBudgetExhausted(in: defaults)
        XCTAssertTrue(BYOKSettings.shouldShowReasoningBudgetNotice(in: defaults))
    }

    func testApuntadorPathsUseSharedStandardTokenBudgetConstant() throws {
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        for relativePath in [
            "Sources/IntelligenceKit/Companion.swift",
            "Sources/IntelligenceKit/ProviderNeutralCompanion.swift"
        ] {
            let source = try String(
                contentsOf: repoRoot.appendingPathComponent(relativePath),
                encoding: .utf8)
            XCTAssertFalse(
                source.contains("maxTokens: 400"),
                "\(relativePath) must not hardcode maxTokens: 400")
            XCTAssertTrue(
                source.contains("CompanionBYOKClient.standardAnswerMaxTokens"),
                "\(relativePath) must reference CompanionBYOKClient.standardAnswerMaxTokens")
        }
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

    func recordedTimeouts() -> [TimeInterval] {
        requests.map(\.timeoutInterval)
    }
}

private actor ExhaustionCounter {
    private(set) var value = 0

    func increment() {
        value += 1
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
