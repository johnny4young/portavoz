import Foundation
import PortavozCore
import XCTest

@testable import IntelligenceKit

/// Regression shapes observed from local models in the summary benchmark,
/// plus the truncation, loop and decoding guards around them.
final class SummaryOutputHardeningTests: XCTestCase {
    private let meetingID = MeetingID()

    // MARK: - Benchmark failure shapes

    func testSingleBulletFlatEvidenceAttachesToThatBullet() throws {
        let summary = try OpenAICompatibleSummaryProvider.parseStructured(json(
            sections: #"[{"heading": "Decisions", "bullets": ["Ship on Friday"], "bulletEvidence": ["E27"]}]"#))
        XCTAssertEqual(summary.sections.first?.bulletEvidence, [["E27"]])
    }

    func testUnbalancedNestedEvidenceStillDecodesEverySection() throws {
        let content = """
            {"overview": "Plan agreed.", "sections": [
              {"heading": "Decisions", "bullets": ["Keep the queue"], "bulletEvidence": [["E158","E122"}
            ], "actionItems": [{"text": "Write the migration plan", "owner": "S1", "evidence": []}]}
            """
        let summary = try OpenAICompatibleSummaryProvider.parseStructured(content)
        XCTAssertEqual(summary.sections.first?.bulletEvidence, [["E158", "E122"]])
        XCTAssertEqual(summary.actionItems.map(\.text), ["Write the migration plan"])
    }

    func testNestedActionEvidenceFlattens() throws {
        let summary = try OpenAICompatibleSummaryProvider.parseStructured(json(
            actionItems: #"[{"text": "Send the deck", "owner": "S1", "evidence": [["E251"]]}]"#))
        XCTAssertEqual(summary.actionItems.first?.evidence, ["E251"])
    }

    func testInlineEvidenceTagIsRescuedAndStripped() throws {
        let summary = try OpenAICompatibleSummaryProvider.parseStructured(json(
            overview: "Budget approved [E95].",
            sections: #"[{"heading": "Decisions", "bullets": ["Budget approved [E95]."]}]"#))
        let draft = summary.draft(for: request(text: "The budget was approved today."))
        XCTAssertFalse(draft.markdown.contains("[E95]"))
        XCTAssertTrue(draft.markdown.contains("Budget approved."))
    }

    func testTagOnlyBulletsFoldIntoThePreviousBullet() throws {
        for tagBullet in ["E11", "[E11]", "[E11, E12]", "E11, E12"] {
            let summary = StructuredSummary(
                overview: "Overview.",
                sections: [.init(heading: "Topics", bullets: ["Budget review", tagBullet])],
                actionItems: [])
            let draft = summary.draft(for: request(text: "Budget review happened."))
            XCTAssertEqual(draft.markdown, "Overview.\n\n## Topics\n- Budget review", tagBullet)
        }
    }

    func testExtraClosingBracesAfterTheRootObjectAreIgnored() throws {
        let summary = try OpenAICompatibleSummaryProvider.parseStructured(json() + "}}")
        XCTAssertEqual(summary.overview, "Overview.")
    }

    // MARK: - repairJSONStructure

    func testRepairNeverClosesATruncatedTail() {
        for truncated in [
            #"{"overview": "Ship the rel"#,
            #"{"overview": "x", "sections": [],"#,
            #"{"overview": "x", "sections": [{"heading": "A", "bullets": ["a"]"#
        ] {
            XCTAssertEqual(OpenAICompatibleSummaryProvider.repairJSONStructure(truncated), truncated)
            XCTAssertThrowsError(try OpenAICompatibleSummaryProvider.parseStructured(truncated)) { error in
                guard case SummaryGenerationError.invalidJSONShape(_, true, _) = error else {
                    return XCTFail("unexpected \(error)")
                }
            }
        }
    }

    func testRepairSuppliesOnlyAMissingFinalRootBrace() {
        let input = #"{"overview": "x", "sections": [], "actionItems": []"#
        XCTAssertEqual(OpenAICompatibleSummaryProvider.repairJSONStructure(input), input + "}")
    }

    func testRepairLeavesBracketsAndEscapedQuotesInsideStrings() throws {
        let input = #"{"overview": "say \"}\" then [x} {y]", "sections": [], "actionItems": [],}"#
        let repaired = OpenAICompatibleSummaryProvider.repairJSONStructure(input)
        let summary = try JSONDecoder().decode(StructuredSummary.self, from: Data(repaired.utf8))
        XCTAssertEqual(summary.overview, #"say "}" then [x} {y]"#)
    }

    func testRepairKeepsOnlyTheFirstOfTwoConcatenatedObjects() {
        XCTAssertEqual(
            OpenAICompatibleSummaryProvider.repairJSONStructure(#"{"a": 1}{"b": 2}"#),
            #"{"a": 1}"#)
    }

    // MARK: - Truncation

    func testSummaryGenerationThatHitsTheTokenCapFails() {
        var transcript = MLXGenerationTranscript(tuning: .structuredSummary(detail: .standard))
        XCTAssertTrue(transcript.append(#"{"overview": "Partial", "sections": []"#))
        transcript.finish(reachedTokenLimit: true)
        XCTAssertThrowsError(try transcript.result()) {
            XCTAssertEqual($0 as? SummaryGenerationError, .truncated)
        }
    }

    func testFreeTextGenerationAtTheTokenCapKeepsItsText() throws {
        var transcript = MLXGenerationTranscript(tuning: .general)
        _ = transcript.append("Friday [1].")
        transcript.finish(reachedTokenLimit: true)
        XCTAssertEqual(try transcript.result(), "Friday [1].")
    }

    func testTruncatedMLXSummarySkipsTheRepairRound() async {
        let runtime = TuningRecordingRuntime(error: SummaryGenerationError.truncated)
        let provider = MLXSummaryProvider(
            modelDirectory: URL(fileURLWithPath: "/verified/qwen", isDirectory: true),
            runtime: runtime)
        do {
            _ = try await provider.summarize(request(text: "We agreed to ship."))
            XCTFail("a cut-off summary must not decode as complete")
        } catch {
            XCTAssertEqual(error as? SummaryGenerationError, .truncated)
        }
        let calls = await runtime.tunings().count
        XCTAssertEqual(calls, 1)
    }

    func testEverySummaryDetailKeepsAtLeastTheGeneralTokenCap() async throws {
        let runtime = TuningRecordingRuntime(response: json())
        let provider = MLXSummaryProvider(
            modelDirectory: URL(fileURLWithPath: "/verified/qwen", isDirectory: true),
            runtime: runtime)
        var detailed = request(text: "We agreed to ship.")
        detailed.detail = .detailed
        _ = try await provider.summarize(detailed)
        _ = try await provider.summarize(request(text: "We agreed to ship."))

        let tunings = await runtime.tunings()
        XCTAssertEqual(tunings.map(\.maxTokens), [
            SummaryDetail.detailed.maximumResponseTokens,
            SummaryDetail.standard.maximumResponseTokens
        ])
        XCTAssertTrue(tunings.allSatisfy(\.requiresCompleteOutput))
        // A long meeting's legitimate summary must never get less room than free text.
        for detail in SummaryDetail.allCases {
            XCTAssertGreaterThanOrEqual(
                detail.maximumResponseTokens,
                MLXGenerationTuning.general.maxTokens,
                "\(detail)")
        }
    }

    func testOllamaLengthStopFailsWithoutSendingATokenCap() async {
        let gateway = ChatCompletionGateway(content: json(), finishReason: "length")
        let provider = OllamaService.summaryProvider(model: "qwen3:8b", gateway: gateway)
        do {
            _ = try await provider.summarize(request(text: "We agreed to ship."))
            XCTFail("finish_reason length must surface as truncation")
        } catch {
            XCTAssertEqual(error as? SummaryGenerationError, .truncated)
        }
        let maxTokens = await gateway.maxTokens()
        XCTAssertEqual(maxTokens, [nil])
    }

    func testLengthStopDuringReasoningIsTruncationNotAParseFailure() async {
        let providers: [any SummaryProvider] = [
            OllamaService.summaryProvider(
                model: "qwen3:8b",
                gateway: ChatCompletionGateway(content: nil, finishReason: "length", reasoning: "Thinking")),
            OpenAICompatibleSummaryProvider(
                endpoint: URL(string: "https://api.example.com/v1")!,
                model: "gpt-test",
                apiKey: "key",
                gateway: ChatCompletionGateway(content: "<think>Still weighing", finishReason: "length"))
        ]
        for provider in providers {
            do {
                _ = try await provider.summarize(request(text: "We agreed to ship."))
                XCTFail("a cap hit mid-reasoning must surface as truncation")
            } catch {
                XCTAssertEqual(error as? SummaryGenerationError, .truncated, "\(error)")
            }
        }
    }

    func testProviderContextLengthErrorsMapToContextOverflow() async {
        let bodies = [
            #"{"error": {"message": "too long", "type": "invalid_request_error", "code": "context_length_exceeded"}}"#,
            #"{"error": {"message": "the input length exceeds the context length"}}"#
        ]
        for body in bodies {
            let provider = OpenAICompatibleSummaryProvider(
                endpoint: URL(string: "https://api.example.com/v1")!,
                model: "gpt-test",
                apiKey: "key",
                gateway: ChatCompletionGateway(errorBody: body, statusCode: 400))
            do {
                _ = try await provider.summarize(request(text: "We agreed to ship."))
                XCTFail("a context-length error must be typed")
            } catch {
                XCTAssertEqual(error as? SummaryGenerationError, .contextOverflow, body)
            }
        }
    }

    func testUnrelatedProviderErrorStaysAProviderFailure() async {
        let provider = OpenAICompatibleSummaryProvider(
            endpoint: URL(string: "https://api.example.com/v1")!,
            model: "gpt-test",
            apiKey: "key",
            gateway: ChatCompletionGateway(
                errorBody: #"{"error": {"message": "bad key", "code": "invalid_api_key"}}"#,
                statusCode: 401))
        do {
            _ = try await provider.summarize(request(text: "We agreed to ship."))
            XCTFail("an auth error must fail")
        } catch {
            XCTAssertNil(error as? SummaryGenerationError)
        }
    }

    func testRemoteBYOKSummaryAddsNoTokenCapButStillDetectsLengthStop() async {
        let gateway = ChatCompletionGateway(content: json(), finishReason: "length")
        let provider = OpenAICompatibleSummaryProvider(
            endpoint: URL(string: "https://api.example.com/v1")!,
            model: "gpt-test",
            apiKey: "key",
            gateway: gateway)
        do {
            _ = try await provider.summarize(request(text: "We agreed to ship."))
            XCTFail("finish_reason length must surface as truncation")
        } catch {
            XCTAssertEqual(error as? SummaryGenerationError, .truncated)
        }
        let maxTokens = await gateway.maxTokens()
        XCTAssertEqual(maxTokens, [nil])
    }

    func testOllamaWholeOutputLoopIsRejected() async {
        let loop = String(repeating: "We will review the ticket tomorrow. ", count: 6)
        let gateway = ChatCompletionGateway(
            content: json(overview: loop),
            finishReason: "stop")
        let provider = OllamaService.summaryProvider(model: "qwen3:8b", gateway: gateway)
        do {
            _ = try await provider.summarize(request(text: "We will review the ticket."))
            XCTFail("a looping local answer must fail")
        } catch {
            XCTAssertEqual(error as? SummaryGenerationError, .repetitionLoop)
        }
    }

    // MARK: - Repetition loop detector

    func testLoopDetectorIgnoresRepeatedEvidenceAndEmptyListShapes() {
        for unit in [#"[["E12"]], "#, "[], ", #"["E3", "E4"], "#, #""", "#] {
            var detector = MLXRepetitionLoopDetector()
            let fired = (0..<40).contains { _ in detector.appendAndDetectLoop(unit) }
            XCTAssertFalse(fired, unit)
        }
    }

    func testLoopDetectorIgnoresLegitimateSimilarBullets() {
        let bullets = (1...12).map { #""Ana will review budget line \#($0)", "# }.joined()
        let items = (1...12).map {
            #"{"text": "Send invoice \#($0)", "owner": "S1", "deadline": "", "evidence": ["E\#($0)"]}, "#
        }.joined()
        XCTAssertFalse(MLXRepetitionLoopDetector.containsLoop(in: bullets))
        XCTAssertFalse(MLXRepetitionLoopDetector.containsLoop(in: items))
    }

    func testLoopDetectorStillCatchesARealTextLoop() {
        XCTAssertTrue(MLXRepetitionLoopDetector.containsLoop(
            in: String(repeating: "Revisaremos el ticket mañana. ", count: 6)))
    }

    // MARK: - Element-wise decoding

    func testOneMalformedActionItemDropsOnlyItself() throws {
        let summary = try OpenAICompatibleSummaryProvider.parseStructured(json(actionItems: """
            [{"owner": "S1"}, {"text": null}, {"text": "Send the deck", "owner": null, "deadline": null},
             42, {"text": "Book the room", "owner": "S2"}]
            """))
        XCTAssertEqual(summary.actionItems.map(\.text), ["Send the deck", "Book the room"])
        XCTAssertEqual(summary.actionItems.first?.owner, "")
    }

    func testObjectBulletsWithEvidenceOrNullFieldsKeepTheirText() throws {
        let summary = try OpenAICompatibleSummaryProvider.parseStructured(json(sections: """
            [{"heading": "Risks", "bullets": [
              {"text": "Cache expiry", "evidence": ["E1"]},
              {"description": "Vendor delay", "owner": null},
              7, true,
              "Plain bullet"
            ]}]
            """))
        XCTAssertEqual(summary.sections.first?.bullets, ["Cache expiry", "Vendor delay", "Plain bullet"])
    }

    // MARK: - Admission and rendering

    func testSingleWordActionItemsSurviveWithAnOwnerOrDeadline() {
        let owner = Speaker(meetingID: meetingID, label: "S1")
        let summary = StructuredSummary(
            overview: "Overview.",
            sections: [],
            actionItems: [
                .init(text: "Deploy", owner: "S1"),
                .init(text: "Facturar", deadline: "viernes"),
                .init(text: "Revisar")
            ])
        let draft = summary.draft(for: request(
            text: "S1 will deploy and we invoice on viernes.",
            speakers: [owner]))
        XCTAssertEqual(draft.actionItems.map(\.text), ["Deploy", "Facturar"])
    }

    func testSingleWordActionItemsNeedAGroundedOwnerOrARealDeadline() {
        let summary = StructuredSummary(
            overview: "Overview.",
            sections: [],
            actionItems: [
                .init(text: "Seguimiento", owner: "TBD"),
                .init(text: "Revisar", deadline: "sin fecha"),
                .init(text: "Llamar", owner: "Ramiro"),
                .init(text: "Cotizar", deadline: "N/A"),
                .init(text: "Enviar resumen", owner: "TBD")
            ])
        let draft = summary.draft(for: request(text: "Hablamos del seguimiento y de cotizar."))
        XCTAssertEqual(draft.actionItems.map(\.text), ["Enviar resumen"])
        XCTAssertNil(draft.actionItems.first?.ownerHint)
        XCTAssertNil(draft.actionItems.first?.deadlineText)
    }

    func testTagStrippingKeepsSpacingOutsideTheTag() {
        let summary = StructuredSummary(
            overview: "Migrate to .NET 8 [E3].",
            sections: [.init(heading: "Topics", bullets: ["Use the .env file [E4], then deploy."])],
            actionItems: [])
        let draft = summary.draft(for: request(text: "Migrate to .NET 8."))
        XCTAssertTrue(draft.markdown.hasPrefix("Migrate to .NET 8."))
        XCTAssertTrue(draft.markdown.contains("- Use the .env file, then deploy."))
    }

    func testEchoedPromptPhrasesAreRewrittenToTheOwner() {
        let leaky = StructuredSummary(
            overview: "'Me' (the device owner) will send the deck.",
            sections: [.init(heading: "Decisiones", bullets: [
                "El propietario del dispositivo aprobó el presupuesto."
            ])],
            actionItems: [.init(text: "The device owner shares notes", owner: "Me")])

        let named = Speaker(meetingID: meetingID, label: "Me", displayName: "Johnny", isMe: true)
        let namedDraft = leaky.draft(for: request(text: "I will send the deck.", speakers: [named]))
        XCTAssertTrue(namedDraft.markdown.hasPrefix("Johnny will send the deck."))
        XCTAssertTrue(namedDraft.markdown.contains("- Johnny aprobó el presupuesto."))
        XCTAssertFalse(namedDraft.markdown.localizedCaseInsensitiveContains("device owner"))

        let unnamed = Speaker(meetingID: meetingID, label: "Me", isMe: true)
        let unnamedDraft = leaky.draft(for: request(text: "I will send the deck.", speakers: [unnamed]))
        XCTAssertTrue(unnamedDraft.markdown.hasPrefix("Me will send the deck."))
        XCTAssertFalse(unnamedDraft.markdown.localizedCaseInsensitiveContains("propietario"))
    }

    func testOwnerPhraseSpokenInTheMeetingIsKept() {
        let summary = StructuredSummary(
            overview: "The device owner must approve enrollment. 'Me' (the device owner) agreed.",
            sections: [],
            actionItems: [])
        let me = Speaker(meetingID: meetingID, label: "Me", displayName: "Johnny", isMe: true)
        let draft = summary.draft(for: request(
            text: "Per policy the device owner must approve enrollment.",
            speakers: [me]))
        XCTAssertTrue(draft.markdown.hasPrefix("The device owner must approve enrollment. Johnny agreed."))
    }

    func testMLXCompanionReportsTheSelectedModel() {
        let modelID = "qwen3.5-9b-mlx-4bit"
        let answerer = MLXCompanionAnswerer(
            modelDirectory: URL(fileURLWithPath: "/verified/qwen", isDirectory: true),
            modelID: modelID,
            runtime: TuningRecordingRuntime())
        XCTAssertEqual(answerer.providerID, MLXSummaryProvider.providerID(modelID: modelID))
    }

    func testMLXCompanionKnowledgeAnswerKeepsTheCompanionResponseCap() async throws {
        let runtime = TuningRecordingRuntime(response: "An answer.")
        let answerer = MLXCompanionAnswerer(
            modelDirectory: URL(fileURLWithPath: "/verified/qwen", isDirectory: true),
            runtime: runtime)

        _ = try await answerer.answerKnowledge("What is WAL?", instructions: "Answer.", meetingID: nil)

        let tunings = await runtime.tunings()
        XCTAssertEqual(tunings, [.freeText(maxTokens: 260)])
    }

    // MARK: - Fixtures

    private func json(
        overview: String = "Overview.",
        sections: String = "[]",
        actionItems: String = "[]"
    ) -> String {
        #"{"overview": "\#(overview)", "sections": \#(sections), "actionItems": \#(actionItems)}"#
    }

    private func request(text: String, speakers: [Speaker] = []) -> SummaryRequest {
        SummaryRequest(
            meetingID: meetingID,
            segments: [TranscriptSegment(
                meetingID: meetingID,
                speakerID: speakers.first?.id,
                channel: .system,
                text: text,
                startTime: 0,
                endTime: 5,
                isFinal: true)],
            speakers: speakers,
            recipe: .general,
            targetLanguage: "en")
    }
}

private actor TuningRecordingRuntime: MLXSummaryRuntimeClient {
    private let response: String
    private let error: (any Error)?
    private var recorded: [MLXGenerationTuning] = []

    init(response: String = "", error: (any Error)? = nil) {
        self.response = response
        self.error = error
    }

    func respond(
        system: String,
        user: String,
        directory: URL,
        tuning: MLXGenerationTuning
    ) async throws -> String {
        recorded.append(tuning)
        if let error { throw error }
        return response
    }

    func tunings() -> [MLXGenerationTuning] { recorded }
}

private actor ChatCompletionGateway: DataEgressGateway {
    private let content: String?
    private let finishReason: String
    private let reasoning: String?
    private let errorBody: String?
    private let statusCode: Int
    private var recordedMaxTokens: [Int?] = []

    init(content: String?, finishReason: String, reasoning: String? = nil) {
        self.content = content
        self.finishReason = finishReason
        self.reasoning = reasoning
        self.errorBody = nil
        self.statusCode = 200
    }

    init(errorBody: String, statusCode: Int) {
        self.content = nil
        self.finishReason = "stop"
        self.reasoning = nil
        self.errorBody = errorBody
        self.statusCode = statusCode
    }

    func perform(
        _ request: URLRequest,
        metadata: DataEgressRequest
    ) async throws -> DataEgressResponse {
        let body = request.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        recordedMaxTokens.append(body?["max_tokens"] as? Int)
        if let errorBody {
            return DataEgressResponse(data: Data(errorBody.utf8), statusCode: statusCode)
        }
        var message: [String: Any] = ["content": content ?? NSNull()]
        if let reasoning { message["reasoning"] = reasoning }
        let payload: [String: Any] = [
            "choices": [["message": message, "finish_reason": finishReason]]
        ]
        return DataEgressResponse(
            data: try JSONSerialization.data(withJSONObject: payload),
            statusCode: statusCode)
    }

    func maxTokens() -> [Int?] { recordedMaxTokens }
}
