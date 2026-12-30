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
        XCTAssertEqual(bodies.count, 3)
        XCTAssertEqual(bodies[0]["max_tokens"] as? Int, CompanionBYOKClient.standardAnswerMaxTokens)
        XCTAssertEqual(bodies[0]["temperature"] as? Double, 0.3)

        XCTAssertNil(bodies[1]["max_tokens"])
        XCTAssertEqual(bodies[1]["max_completion_tokens"] as? Int, CompanionBYOKClient.standardAnswerMaxTokens)
        XCTAssertNil(bodies[1]["temperature"])

        // Cached variant avoids a second 400 round-trip.
        XCTAssertNil(bodies[2]["max_tokens"])
        XCTAssertEqual(bodies[2]["max_completion_tokens"] as? Int, CompanionBYOKClient.standardAnswerMaxTokens)
        XCTAssertNil(bodies[2]["temperature"])
    }

    private static let exhausted =
        #"{"choices":[{"message":{"content":"","reasoning_content":"thinking"},"finish_reason":"length"}]}"#
    private static let rejected = #"{"error":{"code":"unsupported_parameter","param":"max_tokens"}}"#
    private static let answered = #"{"choices":[{"message":{"content":"Use let."},"finish_reason":"stop"}]}"#

    func testCompanionRetriesOnceWithTheReasoningBudgetAndCachesIt() async throws {
        let probe = try CompanionBudgetProbe([(200, Self.exhausted), (200, Self.answered), (200, Self.answered)])

        for _ in 0..<2 {
            let answer = try await probe.ask()
            XCTAssertEqual(answer, "Use let.")
        }

        let caps = try await probe.requestedCaps()
        XCTAssertEqual(caps, ["max_tokens=400", "max_tokens=2000", "max_tokens=2000"])
        let notices = await probe.notices.value
        XCTAssertEqual(notices, 0)
    }

    func testCompanionReportsAnExhaustedReasoningBudgetInEveryResponseShape() async throws {
        let shapes = [
            Self.exhausted,
            #"{"choices":[{"message":{"content":null,"reasoning":"thinking"}}],"done_reason":"length"}"#,
            #"{"choices":[{"message":{"content":"<think>thinking"},"finish_reason":"length"}]}"#,
            #"{"choices":[{"message":{"content":"<think>thinking</think>  "},"finish_reason":"length"}]}"#,
            #"{"choices":[{"message":{"content":""},"finish_reason":"length"}]}"#,
            #"{"choices":[{"message":{"content":null},"finish_reason":"length"}]}"#
        ]
        for shape in shapes {
            let probe = try CompanionBudgetProbe([(200, shape), (200, shape), (200, shape)])
            await probe.assertExhausted(shape)
            await probe.assertExhausted(shape)

            // The server took the larger cap, so the next question starts with it.
            let caps = try await probe.requestedCaps()
            XCTAssertEqual(caps, ["max_tokens=400", "max_tokens=2000", "max_tokens=2000"], shape)
            let notices = await probe.notices.value
            XCTAssertEqual(notices, 2, shape)
        }
    }

    func testMissingCreditNeverBlamesTheModel() async throws {
        let probe = try CompanionBudgetProbe(provider: [
            "max_tokens=400": (200, Self.exhausted), "max_tokens=2000": (402, "{}")
        ])

        for question in 1...2 {
            let error = await probe.failure()
            XCTAssertNotEqual(error as? IntelligenceError, .reasoningBudgetExhausted, "\(question)")
        }

        let caps = try await probe.requestedCaps()
        XCTAssertEqual(caps, ["max_tokens=400", "max_tokens=2000", "max_tokens=400", "max_tokens=2000"])
        let notices = await probe.notices.value
        XCTAssertEqual(notices, 0)
    }

    func testThreeFailuresInARowPauseTheLargerCapForTenMinutes() async throws {
        let ranOut = (200, Self.exhausted)
        let answered = (200, Self.answered)
        let clock = ManualClock()
        let probe = try CompanionBudgetProbe([
            ranOut, ranOut, answered, // an answer at the larger cap clears the first failure
            ranOut, ranOut, ranOut, // three in a row
            ranOut, answered, answered, // paused: one standard request each
            ranOut, answered, // ten minutes later one failure pauses again
            answered, ranOut, ranOut, answered // an answer ends the count
        ], now: { clock.now })
        func ask(_ count: Int) async { for _ in 0..<count { _ = try? await probe.ask() } }

        await ask(7)
        clock.advance(by: .seconds(599))
        await ask(1)
        clock.advance(by: .seconds(1))
        await ask(2)
        clock.advance(by: .seconds(600))
        await ask(4)

        let caps = try await probe.requestedCaps()
        XCTAssertEqual(caps.map { $0.replacingOccurrences(of: "max_tokens=", with: "") }, [
            "400", "2000", "2000",
            "2000", "2000", "2000",
            "400", "400", "400",
            "2000", "400",
            "2000", "2000", "2000", "2000"
        ])
        let notices = await probe.notices.value
        XCTAssertEqual(notices, 7, "the paused question never sent the larger cap")
    }

    func testCancellingAQuestionNeverCountsAgainstTheLargerCap() async throws {
        let ranOut = (200, Self.exhausted)
        let answered = (200, Self.answered)
        let probe = try CompanionBudgetProbe(
            [ranOut, answered, ranOut, answered, ranOut, answered, ranOut, answered],
            delays: [0, 600, 0, 600, 0, 600, 0, 0])

        for question in 1...3 {
            let task = Task { try await probe.ask() }
            await probe.gateway.waitForRequests(question * 2)
            task.cancel()
            do {
                _ = try await task.value
                XCTFail("a cancelled question must not be answered")
            } catch {
                XCTAssertTrue(error is CancellationError, "\(error)")
            }
        }
        let answer = try await probe.ask()

        XCTAssertEqual(answer, "Use let.")
        let caps = try await probe.requestedCaps().suffix(2)
        XCTAssertEqual(Array(caps), ["max_tokens=400", "max_tokens=2000"])
        let notices = await probe.notices.value
        XCTAssertEqual(notices, 0)
    }

    func testAnOverlappingStandardAnswerDoesNotForgetTheLargerCap() async throws {
        let probe = try CompanionBudgetProbe(
            [(200, Self.answered), (200, Self.exhausted), (200, Self.answered), (200, Self.answered)],
            holdsFirstReply: true)

        let slow = Task { try await probe.ask() }
        await probe.gateway.waitForRequests(1)
        _ = try await probe.ask()
        await probe.gateway.releaseFirstReply()
        _ = try await slow.value
        _ = try await probe.ask()

        let caps = try await probe.requestedCaps()
        XCTAssertEqual(caps, ["max_tokens=400", "max_tokens=400", "max_tokens=2000", "max_tokens=2000"])
    }

    func testSummariesShareOnlyWhatTheyProvedWithApuntador() async throws {
        let onlyTemperature = #"{"error":{"code":"unsupported_value","param":"temperature"}}"#
        let rows: [(name: String, maxTokens: Int?, error: String, retry: String, expected: String)] = [
            ("no token field", nil, onlyTemperature, Self.answered, "max_tokens=400"),
            ("token field", 800, Self.rejected, Self.answered, "max_completion_tokens=400"),
            ("not a completion", 800, Self.rejected, #"{"error":{"code":"overloaded"}}"#, "max_tokens=400")
        ]
        for row in rows {
            let probe = try CompanionBudgetProbe([(400, row.error), (200, row.retry), (200, Self.answered)])
            _ = try? await probe.summaryClient.completeSummary(
                system: "sys", user: "transcript", meetingID: MeetingID(), maxTokens: row.maxTokens)

            _ = try await probe.ask()

            let sent = await probe.gateway.recordedBodyData()
            let last = try XCTUnwrap(sent.last)
            XCTAssertEqual(try ScriptedBYOKGateway.requestedCap(last), row.expected, row.name)
            let body = try XCTUnwrap(JSONSerialization.jsonObject(with: last) as? [String: Any])
            XCTAssertEqual(body["temperature"] == nil, row.retry == Self.answered, row.name)
        }
    }

    func testASavedKeyForgetsWhatTheOldKeyProved() async throws {
        let defaults = makeIsolatedDefaults().defaults
        let probe = try CompanionBudgetProbe([(200, Self.exhausted), (200, Self.answered), (200, Self.answered)])
        _ = try await probe.ask()

        BYOKSettings.storedKeyChanged(host: "api.example.com", in: defaults, cache: probe.cache)
        _ = try await probe.ask()

        XCTAssertEqual(defaults.string(forKey: BYOKSettings.apiKeyEndpointHostKey), "api.example.com")
        let caps = try await probe.requestedCaps()
        XCTAssertEqual(caps, ["max_tokens=400", "max_tokens=2000", "max_tokens=400"])
        BYOKSettings.storedKeyChanged(host: nil, in: defaults, cache: probe.cache)
        XCTAssertNil(defaults.object(forKey: BYOKSettings.apiKeyEndpointHostKey))
    }

    func testARejectedDialectIsNotRemembered() async throws {
        let alsoRejected = #"{"error":{"code":"unsupported_parameter","param":"max_completion_tokens"}}"#
        let probe = try CompanionBudgetProbe([(400, Self.rejected), (400, alsoRejected), (200, Self.answered)])

        _ = await probe.failure()
        let answer = try await probe.ask()

        XCTAssertEqual(answer, "Use let.")
        let caps = try await probe.requestedCaps()
        XCTAssertEqual(caps, ["max_tokens=400", "max_completion_tokens=400", "max_tokens=400"])
    }

    /// Repeats each outcome of one request three times and reads what was remembered from the
    /// requests of a fourth question.
    func testOnlyACompletedRequestChangesWhatIsRemembered() async throws {
        typealias Row = (name: String, reply: (Int, String), fourth: [String], notices: Int)
        let ignored: [(Int, String)] = [400, 401, 402, 403, 408, 413, 422, 429, 503].map { ($0, "{}") } + [
            (URLError.cancelled.rawValue, ""), (URLError.networkConnectionLost.rawValue, ""),
            (200, "<html>"), (200, #"{"error":{"code":"overloaded"}}"#)
        ]
        let timedOut = (URLError.timedOut.rawValue, "")
        func largerCap(_ field: String) -> [Row] {
            [
                ("answer", (200, Self.answered), ["\(field)=2000"], 0),
                ("ran out", (200, Self.exhausted), ["\(field)=400"], 3),
                ("timed out", timedOut, ["\(field)=400"], 0)
            ] + ignored.map { ("\($0)", $0, ["\(field)=400", "\(field)=2000"], 0) }
        }
        let dialect: [Row] = [("answer", (200, Self.answered), ["max_completion_tokens=400"], 0)]
            + (ignored + [timedOut]).map { ("\($0)", $0, ["max_tokens=400", "max_completion_tokens=400"], 0) }

        let ranOut = (200, Self.exhausted)
        let rejected = (400, Self.rejected)
        for (known, request, rows) in [
            (["max_tokens=400": ranOut], "max_tokens=2000", largerCap("max_tokens")),
            (["max_tokens=400": rejected, "max_completion_tokens=400": ranOut],
             "max_completion_tokens=2000", largerCap("max_completion_tokens")),
            (["max_tokens=400": rejected], "max_completion_tokens=400", dialect)
        ] {
            for row in rows {
                let label = "\(request) \(row.name)"
                let probe = try CompanionBudgetProbe(provider: known.merging([request: row.reply]) { $1 })
                for question in 0..<3 {
                    let error = await probe.failure()
                    if question == 0, row.notices == 0 {
                        XCTAssertNotEqual(error as? IntelligenceError, .reasoningBudgetExhausted, label)
                    }
                }
                let before = try await probe.requestedCaps().count
                _ = await probe.failure()
                let fourth = try await probe.requestedCaps().dropFirst(before)
                XCTAssertEqual(Array(fourth), row.fourth, label)
                let notices = await probe.notices.value
                XCTAssertEqual(notices, row.notices, label)
            }
        }
    }

    func testAServerThatRefusesTheLargerCompletionCapStillAnswers() async throws {
        for status in [400, 402, 413, 422] {
            // origin/main answered here, so the larger cap must never replace the standard one.
            let unknown = try CompanionBudgetProbe(provider: [
                "max_tokens=400": (400, Self.rejected),
                "max_completion_tokens=400": (200, Self.answered),
                "max_completion_tokens=2000": (status, "{}")
            ])
            // The larger cap worked once and is refused later in the session.
            let known = try CompanionBudgetProbe(
                [(200, Self.exhausted), (200, Self.answered), (status, "{}"), (200, Self.answered)],
                variant: .reasoningCompatible)
            for probe in [unknown, known] {
                for _ in 0..<2 {
                    let answer = try? await probe.ask()
                    XCTAssertEqual(answer, "Use let.", "\(status)")
                }
                let notices = await probe.notices.value
                XCTAssertEqual(notices, 0, "\(status)")
            }
            let unknownCaps = try await unknown.requestedCaps()
            XCTAssertEqual(
                unknownCaps,
                ["max_tokens=400", "max_completion_tokens=400", "max_completion_tokens=400"], "\(status)")
            let knownCaps = try await known.requestedCaps()
            XCTAssertEqual(knownCaps, [
                "max_completion_tokens=400", "max_completion_tokens=2000",
                "max_completion_tokens=2000", "max_completion_tokens=400"
            ], "\(status)")
        }
    }

    func testAnUnknownDialectAllowsAThirdRequestWithinTheSameLimit() async throws {
        let learning = ["max_tokens=400", "max_completion_tokens=400"]
        for (delays, expected) in [
            ([0, 0, 0], learning + ["max_completion_tokens=2000"]),
            ([1.3, 1.3, 0], learning) // less than half of the limit is left
        ] as [([TimeInterval], [String])] {
            let probe = try CompanionBudgetProbe(
                [(400, Self.rejected), (200, Self.exhausted), (200, Self.answered)],
                delays: delays,
                requestTimeout: 5)

            _ = try? await probe.ask()

            let caps = try await probe.requestedCaps()
            XCTAssertEqual(caps, expected)
            let notices = await probe.notices.value
            XCTAssertEqual(notices, 0)
        }
    }

    func testASlowFirstAnswerDoesNotDecideAgainstTheLargerCap() async throws {
        let probe = try CompanionBudgetProbe(
            [(200, Self.exhausted), (200, Self.exhausted), (200, Self.answered)],
            delays: [2.6],
            requestTimeout: 5)

        await probe.assertExhausted("model still loading")
        let answer = try await probe.ask()

        XCTAssertEqual(answer, "Use let.")
        let caps = try await probe.requestedCaps()
        XCTAssertEqual(caps, ["max_tokens=400", "max_tokens=400", "max_tokens=2000"])
        let notices = await probe.notices.value
        XCTAssertEqual(notices, 0, "the larger cap was not sent, so nothing blames the model")
    }

    func testBothRequestsShareOneTimeLimitAndATimeoutDecidesNothing() async throws {
        let probe = try CompanionBudgetProbe(
            [(200, Self.exhausted), (200, Self.answered), (200, Self.exhausted), (200, Self.answered)],
            delays: [1, 4.5, 0, 0],
            requestTimeout: 5)

        do {
            _ = try await probe.ask()
            XCTFail("the larger request must stop at the limit of the whole question")
        } catch {
            XCTAssertEqual((error as? URLError)?.code, .timedOut)
        }
        let answer = try await probe.ask()
        XCTAssertEqual(answer, "Use let.")
        let caps = try await probe.requestedCaps()
        XCTAssertEqual(caps, ["max_tokens=400", "max_tokens=2000", "max_tokens=400", "max_tokens=2000"])
        let notices = await probe.notices.value
        XCTAssertEqual(notices, 0)
    }

    func testNothingIsSentAgainAfterTheUserLeavesTheConfiguration() async throws {
        for first in [(200, Self.exhausted), (400, Self.rejected)] {
            let probe = try CompanionBudgetProbe([first, (200, Self.answered)], leavesAtRequest: 1)

            do {
                _ = try await probe.ask()
                XCTFail("a withdrawn question must not be answered")
            } catch {}

            let caps = try await probe.requestedCaps()
            XCTAssertEqual(caps, ["max_tokens=400"])
            let notices = await probe.notices.value
            XCTAssertEqual(notices, 0)
        }
    }

    func testAResultThatOutlivesItsConfigurationIsNotRemembered() async throws {
        let ranOut = (200, Self.exhausted)
        for late in [(200, Self.answered), ranOut, (URLError.timedOut.rawValue, "")] {
            // The configuration changes while the third larger request runs.
            let probe = try CompanionBudgetProbe([ranOut, ranOut, ranOut, late], leavesAtRequest: 4)
            for _ in 0..<3 { _ = try? await probe.ask() }

            let endpoint = probe.client.endpoint
            XCTAssertFalse(
                probe.cache.largerCap(for: endpoint, model: "any-model").paused, "a late failure was stored")
            probe.cache.recordLargerCap(completed: false, failed: true, for: endpoint, model: "any-model")
            XCTAssertTrue(probe.cache.largerCap(for: endpoint, model: "any-model").paused, "a late answer was stored")
        }

        let probe = try CompanionBudgetProbe([(400, Self.rejected), (200, Self.answered)], leavesAtRequest: 2)
        _ = try await probe.ask()
        XCTAssertEqual(probe.cache.variant(for: probe.client.endpoint, model: "any-model"), .standard)
    }

    func testFallbackDoesNotAskAProviderTheChallengerAlreadyAsked() async throws {
        let probe = try CompanionBudgetProbe([(200, Self.exhausted), (200, Self.exhausted), (200, Self.answered)])
        var companion = ProviderNeutralProvenanceCompanion(detector: KnowledgeQuestionDetector(), byok: probe.client)
        companion.challenger = { byok in
            do {
                _ = try await XCTUnwrap(byok).completeCompanionQuestion(
                    system: "sys",
                    user: "var or let?",
                    context: CompanionDataEgressContext(meetingID: nil, consentSource: .companionBYOKSettings))
                throw IntelligenceError.providerFailed("the stub must run out of tokens")
            } catch {
                throw CompanionProcessFailure(
                    trace: CompanionProcessTrace(externalTransferOccurred: true),
                    underlying: error)
            }
        }

        let result = await companion.generate(CompanionGenerationRequest(
            meetingID: MeetingID(),
            sourceTranscriptRevision: 0,
            sourceCorrectionRevision: .accepted,
            workflow: .liveRecording,
            candidate: "var or let?",
            recentTranscript: [],
            ownerName: nil,
            outputLanguage: "en",
            askedAt: 0))

        let caps = try await probe.requestedCaps()
        XCTAssertEqual(caps, ["max_tokens=400", "max_tokens=2000"])
        guard case .artifact(let artifact) = result else { return XCTFail("expected a question-only card") }
        XCTAssertEqual(artifact.card.answer, "")
    }

    func testPartialAnswerAtTheTokenLimitIsReturnedWithoutRetry() async throws {
        let probe = try CompanionBudgetProbe([
            (200, #"{"choices":[{"message":{"content":"Use let","reasoning":"r"},"finish_reason":"length"}]}"#)
        ])

        let answer = try await probe.ask()

        XCTAssertEqual(answer, "Use let")
        let caps = try await probe.requestedCaps()
        XCTAssertEqual(caps, ["max_tokens=400"])
        let notices = await probe.notices.value
        XCTAssertEqual(notices, 0)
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

    func testBYOKModelDiscoveryHidesOllamaCloudModelsUnderAnyNameOnLoopback() async throws {
        let models = #"{"data":[{"id":"my-alias:latest"},{"id":"gemma4:cloud"},{"id":"llama3.2:latest"}]}"#
        let tags = """
            {"models":[
              {"name":"my-alias:latest","remote_host":"https://ollama.com:443","remote_model":"gpt-oss:120b"},
              {"name":"gemma4:cloud"},
              {"name":"llama3.2:latest"}
            ]}
            """
        for port in [11434, 11435] {
            let listed = try await discoverLoopbackModels(models, port: port) { (200, tags) }
            XCTAssertEqual(listed, ["llama3.2:latest"], "port \(port)")
        }

        // A server without Ollama's list keeps its models.
        let lmStudio = try await discoverLoopbackModels(models, port: 1234) {
            (200, #"{"error":"Unexpected endpoint or method. (GET /api/tags)"}"#)
        }
        XCTAssertEqual(lmStudio, ["llama3.2:latest", "my-alias:latest"])
    }

    func testBYOKModelDiscoveryOffersNothingWhenALoopbackListCannotBeRead() async throws {
        let models = #"{"data":[{"id":"my-alias:latest"}]}"#
        for status in [401, 500] {
            do {
                let listed = try await discoverLoopbackModels(models, port: 11435) { (status, "{}") }
                XCTFail("offered unverified models: \(listed)")
            } catch {
                XCTAssertEqual(error as? BYOKModelDiscoveryError, .invalidPayload)
            }
        }
        do {
            let listed = try await discoverLoopbackModels(models, port: 11435) { throw URLError(.timedOut) }
            XCTFail("offered unverified models: \(listed)")
        } catch {
            XCTAssertEqual((error as? URLError)?.code, .timedOut)
        }
    }

    private func discoverLoopbackModels(
        _ models: String,
        port: Int,
        tags: @escaping () throws -> (status: Int, body: String)
    ) async throws -> [String] {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [BYOKMockURLProtocol.self]
        let session = URLSession(configuration: configuration)
        defer {
            BYOKMockURLProtocol.handler = nil
            session.invalidateAndCancel()
        }
        BYOKMockURLProtocol.handler = { request in
            var answer = (status: 200, body: models)
            if request.url?.path == "/api/tags" {
                XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer sk-local")
                answer = try tags()
            }
            let response = HTTPURLResponse(
                url: request.url!, statusCode: answer.status, httpVersion: nil, headerFields: nil)!
            return (response, Data(answer.body.utf8))
        }
        return try await BYOKModelDiscovery.listModels(
            endpoint: URL(string: "http://127.0.0.1:\(port)/v1")!,
            apiKey: "sk-local",
            session: session)
    }
}

private actor ScriptedBYOKGateway: DataEgressGateway {
    private var responses: [DataEgressResponse]
    private var delays: [TimeInterval]
    /// Fixed replies by requested cap, used instead of `responses`.
    private let provider: [String: DataEgressResponse]
    private var requests: [URLRequest] = []
    private var holdsFirstReply: Bool
    private var firstReply: CheckedContinuation<Void, Never>?

    init(
        responses: [DataEgressResponse],
        delays: [TimeInterval] = [],
        holdsFirstReply: Bool = false,
        provider: [String: DataEgressResponse] = [:]
    ) {
        self.responses = responses
        self.delays = delays
        self.holdsFirstReply = holdsFirstReply
        self.provider = provider
    }

    static func requestedCap(_ body: Data?) throws -> String {
        let fields = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(body)) as? [String: Any])
        return ["max_tokens", "max_completion_tokens"]
            .compactMap { field in (fields[field] as? Int).map { "\(field)=\($0)" } }
            .joined(separator: ",")
    }

    func perform(
        _ networkRequest: URLRequest,
        metadata: DataEgressRequest
    ) async throws -> DataEgressResponse {
        requests.append(networkRequest)
        if let reply = provider[try Self.requestedCap(networkRequest.httpBody)] {
            // URLError codes are negative, so they stand for a request that never completed.
            guard reply.statusCode > 0 else { throw URLError(URLError.Code(rawValue: reply.statusCode)) }
            return reply
        }
        guard !responses.isEmpty else {
            return DataEgressResponse(data: Data(), statusCode: 500)
        }
        let response = responses.removeFirst()
        if holdsFirstReply {
            holdsFirstReply = false
            await withCheckedContinuation { firstReply = $0 }
        }
        if !delays.isEmpty { try await Task.sleep(for: .seconds(delays.removeFirst())) }
        return response
    }

    func waitForRequests(_ count: Int) async {
        while requests.count < count { await Task.yield() }
    }

    func releaseFirstReply() {
        firstReply?.resume()
        firstReply = nil
    }

    func recordedBodyData() -> [Data] {
        requests.compactMap(\.httpBody)
    }
}

private final class ManualClock: @unchecked Sendable {
    private let lock = NSLock()
    private var instant = ContinuousClock.now

    var now: ContinuousClock.Instant { lock.withLock { instant } }

    func advance(by duration: Duration) {
        lock.withLock { instant += duration }
    }
}

private actor ExhaustionCounter {
    private(set) var value = 0

    func increment() {
        value += 1
    }
}

private struct KnowledgeQuestionDetector: LiveQuestionDetecting {
    func detect(candidate: String, ownerName: String?) async throws -> LiveQuestionDetection {
        LiveQuestionDetection(
            decision: .question,
            question: candidate,
            kind: .knowledge,
            confidence: 0.95,
            providerID: LiveQuestionAdmissionPolicy.providerID,
            modelID: LiveQuestionAdmissionPolicy.modelID)
    }
}

/// One Apuntador client over scripted responses, with its own variant cache.
private struct CompanionBudgetProbe {
    let notices = ExhaustionCounter()
    let gateway: ScriptedBYOKGateway
    let cache: OpenAICompatibleRequestVariantCache
    let client: CompanionBYOKClient
    let summaryClient: OpenAICompatibleSummaryClient

    init(
        _ responses: [(status: Int, body: String)] = [],
        provider: [String: (Int, String)] = [:],
        delays: [TimeInterval] = [],
        requestTimeout: TimeInterval = CompanionBYOKClient.defaultRequestTimeout,
        leavesAtRequest: Int = .max,
        variant: OpenAICompatibleRequestVariant = .standard,
        holdsFirstReply: Bool = false,
        now: @escaping @Sendable () -> ContinuousClock.Instant = { .now }
    ) throws {
        let endpoint = try XCTUnwrap(URL(string: "https://api.example.com/v1"))
        cache = OpenAICompatibleRequestVariantCache(now: now)
        cache.remember(variant, for: endpoint, model: "any-model")
        gateway = ScriptedBYOKGateway(
            responses: responses.map { DataEgressResponse(data: Data($0.body.utf8), statusCode: $0.status) },
            delays: delays,
            holdsFirstReply: holdsFirstReply,
            provider: provider.mapValues { DataEgressResponse(data: Data($0.1.utf8), statusCode: $0.0) })
        client = CompanionBYOKClient(
            endpoint: endpoint,
            model: "any-model",
            apiKey: "sk-test",
            gateway: gateway,
            requestTimeout: requestTimeout,
            variantCache: cache
        ).observing(
            isCurrent: { [gateway] in await gateway.recordedBodyData().count < leavesAtRequest },
            reasoningBudgetExhausted: { [notices] in await notices.increment() })
        summaryClient = OpenAICompatibleSummaryClient(
            endpoint: endpoint,
            model: "any-model",
            apiKey: "sk-test",
            gateway: gateway,
            variantCache: cache)
    }

    func ask() async throws -> String {
        try await client.completeCompanionQuestion(
            system: "sys",
            user: "var or let?",
            context: CompanionDataEgressContext(meetingID: MeetingID(), consentSource: .companionBYOKSettings))
    }

    /// Nil when the question was answered.
    func failure() async -> (any Error)? {
        do {
            _ = try await ask()
            return nil
        } catch {
            return error
        }
    }

    func assertExhausted(_ label: String) async {
        do {
            let answer = try await ask()
            XCTFail("expected an exhausted budget, got \(answer): \(label)")
        } catch {
            XCTAssertEqual(error as? IntelligenceError, .reasoningBudgetExhausted, label)
        }
    }

    func requestedCaps() async throws -> [String] {
        try await gateway.recordedBodyData().map { try ScriptedBYOKGateway.requestedCap($0) }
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
