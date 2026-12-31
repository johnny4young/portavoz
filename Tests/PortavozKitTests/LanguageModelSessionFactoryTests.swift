import Foundation
import XCTest
@testable import IntegrationsKit
@testable import IntelligenceKit
@testable import PortavozCore

#if canImport(FoundationModels)
import FoundationModels
#endif

final class LanguageModelSessionFactoryTests: XCTestCase {
    func testOnlySessionFactoryConstructsLanguageModelSessions() throws {
        let directory = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Sources/IntelligenceKit")
        let files = try FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "swift" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }

        var directSessionFiles: [String] = []
        for file in files {
            let content = try String(contentsOf: file, encoding: .utf8)
            if content.contains("LanguageModelSession("),
               file.lastPathComponent != "LanguageModelSessionFactory.swift" {
                directSessionFiles.append(file.lastPathComponent)
            }
        }
        XCTAssertEqual(directSessionFiles, [])
    }

    func testDirectSystemUnavailabilityChecksStayInAllowedBoundaryFiles() throws {
        let directory = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Sources/IntelligenceKit")
        let allowed: Set<String> = [
            "LanguageModelSessionFactory.swift",
            "FoundationModelSummaryProvider.swift",
            "CompanionGenerationProvenance.swift",
            "ProviderNeutralCompanion.swift"
        ]
        let files = try FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "swift" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }

        var disallowed: [String] = []
        for file in files where !allowed.contains(file.lastPathComponent) {
            let content = try String(contentsOf: file, encoding: .utf8)
            if content.contains("FoundationModelSummaryProvider.unavailabilityReason(") {
                disallowed.append(file.lastPathComponent)
            }
        }
        XCTAssertEqual(disallowed, [])
    }

    #if canImport(FoundationModels)
    func testSystemFactoryPreservesDefaultsAndSimulatedUnavailability() {
        guard #available(macOS 26.0, iOS 26.0, *) else { return }
        let system = LanguageModelSessionFactory.system
        XCTAssertEqual(system.lane, .appleANE)
        XCTAssertEqual(system.providerID, FoundationModelSummaryProvider.providerID)
        XCTAssertEqual(system.modelID, CompanionGenerationAttempt.foundationModelID)
        XCTAssertEqual(system.cardSourceLabel, "on-device")
        XCTAssertTrue(system.isOnDevice)
        XCTAssertEqual(
            system.unavailabilityReason(
                arguments: [FoundationModelSummaryProvider.simulatedUnavailabilityArgument]),
            FoundationModelSummaryProvider.appleIntelligenceDisabledReason)
    }

    func testRemoteFactoryNeverLabelsCardsOnDevice() {
        guard #available(macOS 26.0, iOS 26.0, *) else { return }
        let variants = ["on-device", "On-Device", " ON-DEVICE "]
        for label in variants {
            let factory = LanguageModelSessionFactory(
                lane: .unscheduled,
                providerID: "api.example.com",
                modelID: "remote-model",
                cardSourceLabel: label,
                isOnDevice: false,
                sessionBuilder: { _, instructions in
                    LanguageModelSession(instructions: instructions)
                })
            XCTAssertFalse(factory.isOnDevice)
            XCTAssertEqual(factory.cardSourceLabel, "api.example.com")
            XCTAssertNil(factory.unavailabilityReason(
                arguments: [FoundationModelSummaryProvider.simulatedUnavailabilityArgument]))
        }

        let spoofedProvider = LanguageModelSessionFactory(
            lane: .unscheduled,
            providerID: " On-Device ",
            modelID: "remote-model",
            cardSourceLabel: "on-device",
            isOnDevice: false,
            sessionBuilder: { _, instructions in
                LanguageModelSession(instructions: instructions)
            })
        XCTAssertEqual(spoofedProvider.cardSourceLabel, "remote")
    }

    func testFailureKindClassifiesSummaryAndPassThroughErrors() {
        guard #available(macOS 26.0, iOS 26.0, *) else { return }
        XCTAssertEqual(
            LanguageModelFailureKind.classify(SummaryGenerationError.contextOverflow),
            .contextWindowExceeded)
        XCTAssertEqual(
            LanguageModelFailureKind.classify(
                SummaryGenerationError.invalidJSONShape(
                    characterCount: 4, unterminated: false, decoderReason: "bad")),
            .decodingOrGuideFailure)
        XCTAssertEqual(
            LanguageModelFailureKind.classify(SummaryGenerationError.reasoningUnfinished),
            .decodingOrGuideFailure)
        XCTAssertEqual(
            LanguageModelFailureKind.classify(SummaryGenerationError.truncated),
            .decodingOrGuideFailure)
        XCTAssertEqual(
            LanguageModelFailureKind.classify(SummaryGenerationError.repetitionLoop),
            .other)
        XCTAssertEqual(
            LanguageModelFailureKind.classify(CancellationError()),
            .other)
        XCTAssertEqual(
            LanguageModelFailureKind.classify(DataEgressGatewayError.invalidMetadata("nope")),
            .other)
    }
    #endif

    #if canImport(FoundationModels) && compiler(>=6.4)
    func testFailureKindClassifiesMacOS27ModelAndParsingErrors() {
        guard #available(macOS 27.0, iOS 27.0, *) else { return }
        let contextExceeded = LanguageModelError.contextSizeExceeded(
            .init(contextSize: 4096, tokenCount: 5000, debugDescription: "too big"))
        let unsupportedGuide = LanguageModelError.unsupportedGenerationGuide(
            .init(schemaName: "Test", debugDescription: "unsupported"))
        let unsupportedCapability = LanguageModelError.unsupportedCapability(
            .init(capability: .guidedGeneration, debugDescription: "missing"))
        let parsingError = GeneratedContent.ParsingError(
            rawContent: "{}", debugDescription: "missing key")

        XCTAssertEqual(LanguageModelFailureKind.classify(contextExceeded), .contextWindowExceeded)
        XCTAssertEqual(LanguageModelFailureKind.classify(unsupportedGuide), .decodingOrGuideFailure)
        XCTAssertEqual(
            LanguageModelFailureKind.classify(unsupportedCapability),
            .decodingOrGuideFailure)
        XCTAssertEqual(LanguageModelFailureKind.classify(parsingError), .decodingOrGuideFailure)
    }

    func testInjectedLanguageModelRoutesAllCallersAndRecordsProvenance() async throws {
        guard #available(macOS 27.0, iOS 27.0, *) else { return }
        let recorder = FakeModelRecorder()
        let fakeModel = FakeLanguageModel(id: "fake-1", recorder: recorder) { _, prompt, schema in
            if schema != nil {
                if prompt.contains("Upcoming meeting:") {
                    return #"{"points":[{"text":"Budget review completed on Friday","source":1}]}"#
                }
                if prompt.contains("Transcript:") && prompt.contains("Calendar attendees") {
                    return #"{"suggestions":[{"label":"S1","name":"Elena","evidence":"Soy Elena"}]}"#
                }
                if prompt.contains("Objectives:") {
                    return #"{"addressed":[1]}"#
                }
                if prompt.contains("Summary:") {
                    return #"{"title":"Budget review sync"}"#
                }
                if prompt.contains("Speakers:") {
                    return #"{"type":"retro"}"#
                }
                if prompt.contains("Caption:") {
                    if prompt.contains("capital") {
                        return #"{"isQuestion":true,"question":"What is the capital of Spain?","kind":"knowledge"}"#
                    }
                    return #"{"isQuestion":true,"question":"What did we decide on budget?","kind":"context"}"#
                }
                if prompt.contains("meeting chapter") || prompt.hasPrefix("Transcript:\n") {
                    return #"{"title":"Budget scope"}"#
                }
                return """
                {"overview":"Team reviewed the budget.","overviewEvidence":[],"sections":[{"heading":"Decisions","bullets":[],"bulletEvidence":[]}],"actionItems":[]}
                """
            }
            if prompt.contains("capital") {
                return "Madrid is the capital of Spain."
            }
            return "The budget was approved for Q3 [1]."
        }

        let recordedPurposes = LockedBox<[LanguageModelSessionPurpose]>([])
        let factory = LanguageModelSessionFactory(
            lane: .unscheduled,
            providerID: "fake-provider",
            modelID: "fake-model",
            cardSourceLabel: "fake-remote",
            isOnDevice: false,
            sessionBuilder: { purpose, instructions in
                recordedPurposes.mutate { $0.append(purpose) }
                return LanguageModelSession(
                    model: fakeModel,
                    instructions: instructions.map { Instructions($0) })
            })

        let meetingID = MeetingID()
        let speaker = Speaker(meetingID: meetingID, label: "S1", displayName: nil, isMe: false)
        let passage = RAGPassage(
            segmentID: UUID(),
            meetingID: meetingID,
            meetingTitle: "Budget Sync",
            timestamp: 10,
            text: "Budget review completed on Friday with finance approval.")
        let brief = await BriefSynthesizer.whatToKnow(
            eventTitle: "Follow-up", passages: [passage], sessionFactory: factory)
        XCTAssertEqual(brief.count, 1)

        let chapter = await ChapterTitler.title(
            forChapterText: String(repeating: "Budget scope review discussion. ", count: 3),
            sessionFactory: factory)
        XCTAssertEqual(chapter, "Budget scope")

        let title = await TitleSuggester.suggest(
            summaryMarkdown: "## Overview\nWe reviewed the budget and approved Q3 goals.",
            currentTitle: "2026-12-31 Meeting",
            sessionFactory: factory)
        XCTAssertEqual(title, "Budget review sync")

        let segments = (0..<4).map { idx in
            TranscriptSegment(
                meetingID: meetingID,
                speakerID: speaker.id,
                channel: .system,
                text: "Soy Elena and let us check topic number \(idx) in detail.",
                startTime: Double(idx * 5),
                endTime: Double(idx * 5 + 4),
                isFinal: true)
        }
        let objectives = await ObjectiveCheckDetector.addressedIndexes(
            objectives: ["Check budget"],
            window: segments,
            sessionFactory: factory)
        XCTAssertEqual(objectives, [0])

        let detectedType = await MeetingTypeDetector.detect(
            segments: segments,
            speakerCount: 2,
            sessionFactory: factory)
        XCTAssertEqual(detectedType?.id, Recipe.retro.id)

        let names = try await SpeakerNamer(sessionFactory: factory).suggestNames(
            segments: [TranscriptSegment(
                meetingID: meetingID,
                speakerID: speaker.id,
                channel: .system,
                text: "Hola, soy Elena y presento el presupuesto.",
                startTime: 0,
                endTime: 3,
                isFinal: true)],
            speakers: [speaker],
            attendeeCandidates: ["Elena"])
        XCTAssertEqual(names.first?.name, "Elena")

        let rag = RAGAnswerer(sessionFactory: factory)
        let answer = try await rag.answer(question: "What about budget?", passages: [passage])
        XCTAssertEqual(answer, "The budget was approved for Q3 [1].")

        let streamed = LockedBox("")
        let streamedFinal = try await rag.streamAnswer(
            question: "What about budget?",
            passages: [passage],
            onSnapshot: { snapshot in
                streamed.set(snapshot)
            })
        XCTAssertEqual(streamedFinal, "The budget was approved for Q3 [1].")
        XCTAssertEqual(streamed.get(), "The budget was approved for Q3 [1].")

        let detector = FoundationModelLiveQuestionDetector(sessionFactory: factory)
        let detection = try await detector.detect(
            candidate: "What is the capital of Spain?")
        XCTAssertEqual(detection.providerID, "fake-provider")
        XCTAssertEqual(detection.modelID, "fake-model")
        XCTAssertEqual(detection.kind, .knowledge)

        let companion = LiveCompanion(sessionFactory: factory)
        let knowledgeResult = try await companion.processWithTrace(
            candidate: "What is the capital of Spain?",
            recentTranscript: [passage],
            askedAt: 10)
        XCTAssertEqual(knowledgeResult.trace.classifierProviderID, "fake-provider")
        XCTAssertEqual(knowledgeResult.trace.classifierModelID, "fake-model")
        XCTAssertEqual(knowledgeResult.trace.answerProviderID, "fake-provider")
        XCTAssertEqual(knowledgeResult.trace.answerModelID, "fake-model")
        XCTAssertTrue(knowledgeResult.trace.externalTransferOccurred)
        XCTAssertTrue(knowledgeResult.trace.externalTransferSucceeded)
        XCTAssertEqual(knowledgeResult.trace.externalDestinationScope, .remote)
        XCTAssertEqual(knowledgeResult.card?.source, "fake-remote")

        let contextResult = try await companion.processWithTrace(
            candidate: "What did we decide on budget?",
            recentTranscript: [passage],
            askedAt: 20)
        XCTAssertEqual(contextResult.trace.answerProviderID, "fake-provider")
        XCTAssertEqual(contextResult.trace.answerModelID, "fake-model")
        XCTAssertTrue(contextResult.trace.externalTransferOccurred)
        XCTAssertTrue(contextResult.trace.externalTransferSucceeded)
        XCTAssertEqual(contextResult.trace.externalDestinationScope, .remote)
        XCTAssertEqual(contextResult.card?.source, "fake-remote")

        let webPassage = RAGWebPassage(
            url: URL(string: "https://example.com/budget")!,
            title: "Budget Guide",
            observedDate: nil,
            text: "Q3 budget approved.",
            isExcerptTruncated: false)
        _ = try await rag.answer(question: "What about budget?", webPassages: [webPassage])
        let notePassage = RAGNotePassage(
            noteID: UUID(),
            meetingID: meetingID,
            meetingTitle: "Budget Sync",
            author: "Ana",
            authoredAt: Date(),
            timestamp: 10,
            text: "Approved Q3 budget.")
        _ = try await rag.answer(question: "What about budget?", notePassages: [notePassage])
        _ = try await rag.suggestFollowUps(
            question: "What about budget?",
            answer: "Approved for Q3.",
            passages: [passage])
        let summaryProvider = FoundationModelSummaryProvider(sessionFactory: factory)
        _ = try await summaryProvider.catchUp(
            segments: segments, speakers: [speaker], targetLanguage: "en")
        _ = try await summaryProvider.suggestNextQuestion(
            segments: segments, speakers: [speaker], pendingObjectives: [], targetLanguage: "en")
        let summaryRequest = SummaryRequest(
            meetingID: MeetingID(),
            segments: segments,
            speakers: [speaker],
            recipe: Recipe(
                id: "custom",
                displayName: "Custom",
                sections: ["Decisions"],
                instructions: ""),
            targetLanguage: "en")
        let draft = try await summaryProvider.summarize(summaryRequest)
        XCTAssertTrue(draft.markdown.contains("Team reviewed the budget."))
        XCTAssertEqual(
            draft.fingerprint,
            SummaryFingerprint.compute(request: summaryRequest, providerID: "fake-provider"))

        let callCount = await recorder.count()
        XCTAssertGreaterThanOrEqual(callCount, 10)
        let seenPurposes = Set(recordedPurposes.get())
        XCTAssertEqual(seenPurposes, Set(LanguageModelSessionPurpose.allCases))

        // Verify unscheduled lane runs directly and respects caller cancellation.
        let ran = try await factory.run(.interactive) { "ok" }
        XCTAssertEqual(ran, "ok")
        let cancelledTask = Task<String, Error> {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await factory.run(.interactive) { "unreachable" }
        }
        do {
            _ = try await cancelledTask.value
            XCTFail("Expected CancellationError")
        } catch is CancellationError {
            // expected
        }
    }

    func testOpenAICompatibleEgressPurposeBindingFailsClosed() throws {
        guard #available(macOS 27.0, iOS 27.0, *) else { return }
        let endpoint = URL(string: "https://api.example.com/v1")!
        let meetingID = MeetingID()
        let unadmittedPurposes: [LanguageModelSessionPurpose] = [
            .companionClassification,
            .titleSuggestion,
            .chapterTitling,
            .briefSynthesis,
            .meetingTypeDetection,
            .objectiveCheck,
            .speakerNaming
        ]
        let summaryContext = OpenAICompatibleEgressContext(
            operation: .summaryGeneration,
            dataClassification: .meetingSummaryMaterial,
            consentSource: .explicitSummaryProvider,
            meetingID: meetingID,
            providerDisclosure: DataEgressProviderDisclosure(
                providerID: "api.example.com",
                modelID: "gpt-test"))
        let gateway = RecordingEgressGateway { _ in
            XCTFail("Rejected purpose must never reach gateway")
            return DataEgressResponse(data: Data(), statusCode: 500)
        }
        let factory = LanguageModelSessionFactory.openAICompatible(
            endpoint: endpoint,
            model: "gpt-test",
            apiKey: "secret",
            gateway: gateway,
            egressContext: summaryContext)
        XCTAssertEqual(factory.lane, .unscheduled)
        XCTAssertFalse(factory.isOnDevice)
        XCTAssertNotEqual(factory.cardSourceLabel, "on-device")

        for purpose in unadmittedPurposes {
            XCTAssertThrowsError(try factory.makeSession(purpose: purpose, instructions: nil)) { error in
                guard case DataEgressGatewayError.invalidMetadata = error else {
                    return XCTFail("Expected invalidMetadata for \(purpose), got \(error)")
                }
            }
        }

        // Mismatched purpose on summary context fails closed.
        XCTAssertThrowsError(
            try factory.makeSession(purpose: .companionKnowledgeAnswer, instructions: nil))
        XCTAssertThrowsError(
            try factory.makeSession(purpose: .askAnswerGeneration, instructions: nil))
        XCTAssertThrowsError(
            try factory.makeSession(purpose: .askWebAnswerGeneration, instructions: nil))
        XCTAssertNoThrow(
            try factory.makeSession(purpose: .summaryGeneration, instructions: nil))

        // Summary context without meetingID or with wrong consent fails closed.
        let missingMeetingIDContext = OpenAICompatibleEgressContext(
            operation: .summaryGeneration,
            dataClassification: .meetingSummaryMaterial,
            consentSource: .explicitSummaryProvider,
            meetingID: nil,
            providerDisclosure: DataEgressProviderDisclosure(
                providerID: "api.example.com",
                modelID: "gpt-test"))
        XCTAssertThrowsError(try missingMeetingIDContext.validate(for: .summaryGeneration))

        let wrongSummaryConsent = OpenAICompatibleEgressContext(
            operation: .summaryGeneration,
            dataClassification: .meetingSummaryMaterial,
            consentSource: .explicitWebAsk,
            meetingID: meetingID,
            providerDisclosure: DataEgressProviderDisclosure(
                providerID: "api.example.com",
                modelID: "gpt-test"))
        XCTAssertThrowsError(try wrongSummaryConsent.validate(for: .summaryGeneration))

        // Companion & Ask valid contexts match their exact purposes, consent, and scope.
        let companionContext = OpenAICompatibleEgressContext(
            operation: .companionKnowledgeAnswer,
            dataClassification: .meetingQuestionOnly,
            consentSource: .explicitCompanionClient,
            meetingID: nil,
            providerDisclosure: DataEgressProviderDisclosure(
                providerID: "api.example.com",
                modelID: "gpt-test"))
        XCTAssertNoThrow(try companionContext.validate(for: .companionKnowledgeAnswer))
        XCTAssertThrowsError(try companionContext.validate(for: .summaryGeneration))

        let settingsCompanionMissingID = OpenAICompatibleEgressContext(
            operation: .companionKnowledgeAnswer,
            dataClassification: .meetingQuestionOnly,
            consentSource: .companionBYOKSettings,
            meetingID: nil,
            providerDisclosure: DataEgressProviderDisclosure(
                providerID: "api.example.com",
                modelID: "gpt-test"))
        XCTAssertThrowsError(try settingsCompanionMissingID.validate(for: .companionKnowledgeAnswer))

        let loopbackDest = DataEgressDestination(
            url: URL(string: "http://127.0.0.1:11434/v1/chat/completions")!)
        let remoteDest = DataEgressDestination(
            url: URL(string: "https://api.example.com/v1/chat/completions")!)
        let askContext = OpenAICompatibleEgressContext(
            operation: .askAnswerGeneration,
            dataClassification: .meetingAnswerMaterial,
            consentSource: .summaryEngineSettings,
            meetingID: nil,
            providerDisclosure: DataEgressProviderDisclosure(
                providerID: "127.0.0.1",
                modelID: "local-model"))
        XCTAssertNoThrow(
            try askContext.validate(for: .askAnswerGeneration, destination: loopbackDest))
        XCTAssertThrowsError(
            try askContext.validate(for: .askAnswerGeneration, destination: remoteDest))
        XCTAssertThrowsError(
            try askContext.validate(for: .askWebAnswerGeneration, destination: loopbackDest))
        XCTAssertThrowsError(try askContext.validate(for: .companionKnowledgeAnswer))

        let webAskContext = OpenAICompatibleEgressContext(
            operation: .askAnswerGeneration,
            dataClassification: .publicWebAnswerMaterial,
            consentSource: .summaryEngineSettings,
            meetingID: nil,
            providerDisclosure: DataEgressProviderDisclosure(
                providerID: "127.0.0.1",
                modelID: "local-model"))
        XCTAssertNoThrow(
            try webAskContext.validate(for: .askWebAnswerGeneration, destination: loopbackDest))
        XCTAssertThrowsError(
            try webAskContext.validate(for: .askWebAnswerGeneration, destination: remoteDest))
        XCTAssertThrowsError(
            try webAskContext.validate(for: .askAnswerGeneration, destination: loopbackDest))
    }

    func testOpenAICompatibleAdapterUsesRealGatewayRetryAndErrorMapping() async throws {
        guard #available(macOS 27.0, iOS 27.0, *) else { return }
        let endpoint = URL(string: "https://api.example.com/v1")!
        let meetingID = MeetingID()
        let variantCache = OpenAICompatibleRequestVariantCache()
        let egressContext = OpenAICompatibleEgressContext(
            operation: .summaryGeneration,
            dataClassification: .meetingSummaryMaterial,
            consentSource: .explicitSummaryProvider,
            meetingID: meetingID,
            providerDisclosure: DataEgressProviderDisclosure(
                providerID: "api.example.com",
                modelID: "reasoning-model"))

        let receiptRecorder = RecordingEventRecorder()
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubURLProtocol.self]
        let session = URLSession(configuration: config)
        let gateway = URLSessionDataEgressGateway(
            session: session,
            receiptRecorder: receiptRecorder)

        let bodies = LockedBox<[String]>([])
        let callIndex = LockedBox(0)
        StubURLProtocol.handler = { request in
            let bodyData = requestBodyData(request)
            bodies.mutate { $0.append(String(decoding: bodyData, as: UTF8.self)) }
            let attempt = callIndex.mutate { value -> Int in
                value += 1
                return value
            }
            let url = request.url!
            if attempt == 1 {
                let err = #"{"error":{"code":"unsupported_parameter","param":"max_tokens","message":"max_tokens is not supported; use max_completion_tokens"}}"#
                return (HTTPURLResponse(url: url, statusCode: 400, httpVersion: nil, headerFields: nil)!, Data(err.utf8))
            }
            let ok = #"{"choices":[{"finish_reason":"stop","message":{"content":"<think>draft</think>\n```json\n{\"title\":\"Retry Worked\"}\n```"}}]}"#
            return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, Data(ok.utf8))
        }
        defer { StubURLProtocol.handler = nil }

        let model = PortavozOpenAICompatibleLanguageModel(
            endpoint: endpoint,
            model: "reasoning-model",
            apiKey: "test-key",
            gateway: gateway,
            egressContext: egressContext,
            variantCache: variantCache)
        // Configuration must contain only non-secret identity.
        XCTAssertEqual(model.executorConfiguration.endpointHost, "api.example.com")
        XCTAssertEqual(model.executorConfiguration.model, "reasoning-model")

        let fmSession = LanguageModelSession(model: model, instructions: Instructions("System"))
        let response = try await fmSession.respond(
            to: "Summary prompt",
            generating: GeneratedChapterTitle.self,
            options: .greedy(maximumResponseTokens: 123))
        XCTAssertEqual(response.content.title, "Retry Worked")
        XCTAssertEqual(bodies.get().count, 2)
        XCTAssertTrue(bodies.get()[0].contains("\"max_tokens\":123"))
        XCTAssertTrue(bodies.get()[1].contains("\"max_completion_tokens\":123"))

        let events = await receiptRecorder.events()
        XCTAssertEqual(events.count, 2)
        XCTAssertEqual(events.first?.operation, .summaryGeneration)
        XCTAssertEqual(events.first?.dataClassification, .meetingSummaryMaterial)
        XCTAssertEqual(events.first?.meetingID, meetingID)

        // Context overflow maps to SummaryGenerationError.contextOverflow.
        let overflowGateway = RecordingEgressGateway { _ in
            DataEgressResponse(
                data: Data(#"{"error":{"code":"context_length_exceeded","message":"maximum context length"}}"#.utf8),
                statusCode: 400)
        }
        let overflowModel = PortavozOpenAICompatibleLanguageModel(
            endpoint: endpoint,
            model: "reasoning-model",
            apiKey: "test-key",
            gateway: overflowGateway,
            egressContext: egressContext,
            variantCache: OpenAICompatibleRequestVariantCache())
        let overflowSession = LanguageModelSession(model: overflowModel)
        do {
            _ = try await overflowSession.respond(to: "Long prompt")
            XCTFail("Expected contextOverflow")
        } catch let error as SummaryGenerationError {
            XCTAssertEqual(error, .contextOverflow)
        }

        // Token-limit stop on schema request maps to SummaryGenerationError.truncated.
        let truncatedGateway = RecordingEgressGateway { _ in
            DataEgressResponse(
                data: Data(#"{"choices":[{"finish_reason":"length","message":{"content":"{\"title\":\"Cut"}}]}"#.utf8),
                statusCode: 200)
        }
        let truncatedModel = PortavozOpenAICompatibleLanguageModel(
            endpoint: endpoint,
            model: "reasoning-model",
            apiKey: "test-key",
            gateway: truncatedGateway,
            egressContext: egressContext,
            variantCache: OpenAICompatibleRequestVariantCache())
        let truncatedSession = LanguageModelSession(model: truncatedModel)
        do {
            _ = try await truncatedSession.respond(
                to: "Prompt",
                generating: GeneratedChapterTitle.self)
            XCTFail("Expected truncated")
        } catch let error as SummaryGenerationError {
            XCTAssertEqual(error, .truncated)
        }

        // Unclosed reasoning throws reasoningUnfinished.
        let reasoningGateway = RecordingEgressGateway { _ in
            DataEgressResponse(
                data: Data(#"{"choices":[{"finish_reason":"stop","message":{"content":"<think>never closed"}}]}"#.utf8),
                statusCode: 200)
        }
        let reasoningModel = PortavozOpenAICompatibleLanguageModel(
            endpoint: endpoint,
            model: "reasoning-model",
            apiKey: "test-key",
            gateway: reasoningGateway,
            egressContext: egressContext,
            variantCache: OpenAICompatibleRequestVariantCache())
        do {
            _ = try await LanguageModelSession(model: reasoningModel).respond(to: "Prompt")
            XCTFail("Expected reasoningUnfinished")
        } catch let error as SummaryGenerationError {
            XCTAssertEqual(error, .reasoningUnfinished)
        }

        // Invalid JSON on schema request throws invalidJSONShape.
        let badJSONGateway = RecordingEgressGateway { _ in
            DataEgressResponse(
                data: Data(#"{"choices":[{"finish_reason":"stop","message":{"content":"not json"}}]}"#.utf8),
                statusCode: 200)
        }
        let badJSONModel = PortavozOpenAICompatibleLanguageModel(
            endpoint: endpoint,
            model: "reasoning-model",
            apiKey: "test-key",
            gateway: badJSONGateway,
            egressContext: egressContext,
            variantCache: OpenAICompatibleRequestVariantCache())
        do {
            _ = try await LanguageModelSession(model: badJSONModel).respond(
                to: "Prompt",
                generating: GeneratedChapterTitle.self)
            XCTFail("Expected invalidJSONShape")
        } catch let error as SummaryGenerationError {
            guard case .invalidJSONShape = error else {
                return XCTFail("Expected invalidJSONShape, got \(error)")
            }
        }

        // Valid JSON with wrong shape fails decoding classification.
        let wrongShapeGateway = RecordingEgressGateway { _ in
            DataEgressResponse(
                data: Data(#"{"choices":[{"finish_reason":"stop","message":{"content":"{\"wrong\":123}"}}]}"#.utf8),
                statusCode: 200)
        }
        let wrongShapeModel = PortavozOpenAICompatibleLanguageModel(
            endpoint: endpoint,
            model: "reasoning-model",
            apiKey: "test-key",
            gateway: wrongShapeGateway,
            egressContext: egressContext,
            variantCache: OpenAICompatibleRequestVariantCache())
        do {
            _ = try await LanguageModelSession(model: wrongShapeModel).respond(
                to: "Prompt",
                generating: GeneratedChapterTitle.self)
            XCTFail("Expected decoding failure")
        } catch {
            XCTAssertEqual(LanguageModelFailureKind.classify(error), .decodingOrGuideFailure)
        }
    }

    func testOpenAICompatibleRejectsMismatchedDisclosureBeforeTransport() async throws {
        guard #available(macOS 27.0, iOS 27.0, *) else { return }
        let loopback = URL(string: "http://127.0.0.1:11434/v1")!
        let recorder = RecordingEventRecorder()
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubURLProtocol.self]
        let gateway = URLSessionDataEgressGateway(
            session: URLSession(configuration: config),
            receiptRecorder: recorder)
        StubURLProtocol.handler = { _ in
            XCTFail("Mismatched or cloud loopback request must never reach transport")
            throw URLError(.cancelled)
        }
        defer { StubURLProtocol.handler = nil }

        let spoofedContext = OpenAICompatibleEgressContext(
            operation: .askAnswerGeneration,
            dataClassification: .meetingAnswerMaterial,
            consentSource: .summaryEngineSettings,
            meetingID: nil,
            providerDisclosure: DataEgressProviderDisclosure(
                providerID: "127.0.0.1",
                modelID: "qwen3:8b"))
        let spoofedModel = PortavozOpenAICompatibleLanguageModel(
            endpoint: loopback,
            model: "deepseek-v3.1:671b-cloud",
            apiKey: "",
            gateway: gateway,
            egressContext: spoofedContext,
            variantCache: OpenAICompatibleRequestVariantCache())
        do {
            _ = try await LanguageModelSession(model: spoofedModel).respond(to: "Question")
            XCTFail("Expected invalidMetadata for mismatched providerDisclosure")
        } catch let error as DataEgressGatewayError {
            guard case .invalidMetadata = error else {
                return XCTFail("Expected invalidMetadata, got \(error)")
            }
        }
        let spoofedEvents = await recorder.events()
        XCTAssertTrue(spoofedEvents.isEmpty)

        // With matching disclosure, URLSessionDataEgressGateway catches the cloud model.
        let matchingCloudContext = OpenAICompatibleEgressContext(
            operation: .askAnswerGeneration,
            dataClassification: .meetingAnswerMaterial,
            consentSource: .summaryEngineSettings,
            meetingID: nil,
            providerDisclosure: DataEgressProviderDisclosure(
                providerID: "127.0.0.1",
                modelID: "deepseek-v3.1:671b-cloud"))
        let cloudModel = PortavozOpenAICompatibleLanguageModel(
            endpoint: loopback,
            model: "deepseek-v3.1:671b-cloud",
            apiKey: "",
            gateway: gateway,
            egressContext: matchingCloudContext,
            variantCache: OpenAICompatibleRequestVariantCache())
        do {
            _ = try await LanguageModelSession(model: cloudModel).respond(to: "Question")
            XCTFail("Expected cloudModel refusal")
        } catch let error as DataEgressGatewayError {
            XCTAssertEqual(error, .cloudModel("deepseek-v3.1:671b-cloud"))
        }

        // RAGAnswerer.expandQuery propagates DataEgressGatewayError instead of swallowing it.
        let expandFactory = LanguageModelSessionFactory.openAICompatible(
            endpoint: loopback,
            model: "deepseek-v3.1:671b-cloud",
            apiKey: "",
            gateway: gateway,
            egressContext: matchingCloudContext,
            variantCache: OpenAICompatibleRequestVariantCache())
        do {
            _ = try await RAGAnswerer(sessionFactory: expandFactory).expandQuery("budget")
            XCTFail("Expected expandQuery to propagate cloudModel error")
        } catch let error as DataEgressGatewayError {
            XCTAssertEqual(error, .cloudModel("deepseek-v3.1:671b-cloud"))
        }
    }

    func testMLXAdapterMapsTranscriptTuningGuidedOutputAndErrors() async throws {
        guard #available(macOS 27.0, iOS 27.0, *) else { return }
        let captured = LockedBox<(system: String, user: String, tuning: MLXGenerationTuning)?>(nil)
        let runtime = FakeMLXRuntime { system, user, _, tuning in
            captured.set((system, user, tuning))
            return #"{"title":"MLX Topic"}"#
        }
        let factory = LanguageModelSessionFactory.mlx(
            modelDirectory: URL(fileURLWithPath: "/tmp/fake-mlx"),
            modelID: "qwen-test",
            runtime: runtime)
        XCTAssertEqual(factory.lane, .mlxGPU)
        XCTAssertEqual(factory.providerID, "mlx/qwen-test")
        XCTAssertEqual(factory.modelID, "qwen-test")
        XCTAssertTrue(factory.isOnDevice)

        let session = try factory.makeSession(
            purpose: .chapterTitling,
            instructions: "Be concise")
        let generated = try await session.respond(
            to: "Discuss launch checklist",
            generating: GeneratedChapterTitle.self,
            options: .greedy(maximumResponseTokens: 77))
        XCTAssertEqual(generated.content.title, "MLX Topic")
        let last = try XCTUnwrap(captured.get())
        XCTAssertTrue(last.system.contains("Be concise"))
        XCTAssertTrue(last.system.contains("Schema:"))
        XCTAssertEqual(last.user, "Discuss launch checklist")
        XCTAssertEqual(last.tuning, .freeText(maxTokens: 77))

        // Unmapped transcript entries throw unsupportedTranscriptContent.
        let toolCallEntry = Transcript.Entry.toolCalls(
            Transcript.ToolCalls([]))
        let badTranscript = Transcript(entries: [toolCallEntry])
        let model = PortavozMLXLanguageModel(
            modelDirectory: URL(fileURLWithPath: "/tmp/fake-mlx"),
            modelID: "qwen-test",
            runtime: runtime)
        let channel = LanguageModelExecutorGenerationChannel()
        let executor = try PortavozMLXLanguageModelExecutor(
            configuration: model.executorConfiguration)
        let badRequest = LanguageModelExecutorGenerationRequest(
            id: UUID(),
            transcript: badTranscript,
            enabledTools: [],
            schema: nil,
            generationOptions: .greedy(),
            contextOptions: ContextOptions(),
            metadata: [:])
        do {
            try await executor.respond(to: badRequest, model: model, streamingInto: channel)
            XCTFail("Expected unsupportedTranscriptContent")
        } catch let error as LanguageModelError {
            guard case .unsupportedTranscriptContent = error else {
                return XCTFail("Expected unsupportedTranscriptContent, got \(error)")
            }
        }

        // Context overflow triggers shrink-and-retry in FoundationModelSummaryProvider.
        let attempts = LockedBox(0)
        let retryRuntime = FakeMLXRuntime { _, _, _, _ in
            let current = attempts.mutate { value -> Int in
                value += 1
                return value
            }
            if current == 1 {
                throw SummaryGenerationError.contextOverflow
            }
            return """
            {"overview":"Recovered summary.","overviewEvidence":[],"sections":[{"heading":"Decisions","bullets":[],"bulletEvidence":[]}],"actionItems":[]}
            """
        }
        let retryFactory = LanguageModelSessionFactory.mlx(
            modelDirectory: URL(fileURLWithPath: "/tmp/fake-mlx"),
            modelID: "qwen-test",
            runtime: retryRuntime)
        let provider = FoundationModelSummaryProvider(sessionFactory: retryFactory)
        let retryMeetingID = MeetingID()
        let retrySpeaker = Speaker(
            meetingID: retryMeetingID, label: "S1", displayName: "Ana", isMe: false)
        let longText = String(repeating: "Detailed engineering discussion about scaling. ", count: 40)
        let request = SummaryRequest(
            meetingID: retryMeetingID,
            segments: [TranscriptSegment(
                meetingID: retryMeetingID,
                speakerID: retrySpeaker.id,
                channel: .system,
                text: longText,
                startTime: 0,
                endTime: 60,
                isFinal: true)],
            speakers: [retrySpeaker],
            recipe: Recipe(id: "custom", displayName: "Custom", sections: ["Decisions"], instructions: ""),
            targetLanguage: "en")
        let draft = try await provider.summarize(request)
        XCTAssertTrue(draft.markdown.contains("Recovered summary."))
        XCTAssertGreaterThanOrEqual(attempts.get(), 2)

        // Reasoning unfinished, invalid JSON, and wrong shape surface cleanly.
        let unfinishedRuntime = FakeMLXRuntime { _, _, _, _ in "<think>cut off" }
        let unfinishedFactory = LanguageModelSessionFactory.mlx(
            modelDirectory: URL(fileURLWithPath: "/tmp/fake-mlx"),
            runtime: unfinishedRuntime)
        do {
            _ = try await unfinishedFactory.makeSession(purpose: .askAnswerGeneration)
                .respond(to: "Hi")
            XCTFail("Expected reasoningUnfinished")
        } catch let error as SummaryGenerationError {
            XCTAssertEqual(error, .reasoningUnfinished)
        }

        let invalidJSONRuntime = FakeMLXRuntime { _, _, _, _ in "plain text" }
        let invalidJSONFactory = LanguageModelSessionFactory.mlx(
            modelDirectory: URL(fileURLWithPath: "/tmp/fake-mlx"),
            runtime: invalidJSONRuntime)
        do {
            _ = try await invalidJSONFactory.makeSession(purpose: .chapterTitling)
                .respond(to: "Hi", generating: GeneratedChapterTitle.self)
            XCTFail("Expected invalidJSONShape")
        } catch let error as SummaryGenerationError {
            guard case .invalidJSONShape = error else {
                return XCTFail("Expected invalidJSONShape, got \(error)")
            }
        }

        let wrongShapeRuntime = FakeMLXRuntime { _, _, _, _ in #"{"unexpected":true}"# }
        let wrongShapeFactory = LanguageModelSessionFactory.mlx(
            modelDirectory: URL(fileURLWithPath: "/tmp/fake-mlx"),
            runtime: wrongShapeRuntime)
        do {
            _ = try await wrongShapeFactory.makeSession(purpose: .chapterTitling)
                .respond(to: "Hi", generating: GeneratedChapterTitle.self)
            XCTFail("Expected decoding failure")
        } catch {
            XCTAssertEqual(LanguageModelFailureKind.classify(error), .decodingOrGuideFailure)
        }
    }
    #endif
}

// MARK: - Test doubles

private final class LockedBox<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Value

    init(_ value: Value) {
        self.value = value
    }

    func get() -> Value {
        lock.lock()
        defer { lock.unlock() }
        return value
    }

    func set(_ newValue: Value) {
        lock.lock()
        defer { lock.unlock() }
        value = newValue
    }

    @discardableResult
    func mutate<R>(_ body: (inout Value) -> R) -> R {
        lock.lock()
        defer { lock.unlock() }
        return body(&value)
    }
}

private struct RecordingEgressGateway: DataEgressGateway {
    let handler: @Sendable (URLRequest) async throws -> DataEgressResponse

    func perform(
        _ networkRequest: URLRequest,
        metadata: DataEgressRequest
    ) async throws -> DataEgressResponse {
        try await handler(networkRequest)
    }
}

private actor RecordingEventRecorder: DataEgressEventRecorder {
    private var storage: [DataEgressEvent] = []

    func recordDataEgressEvent(_ event: DataEgressEvent) async throws {
        storage.append(event)
    }

    func events() -> [DataEgressEvent] { storage }
}

private struct FakeMLXRuntime: MLXSummaryRuntimeClient {
    let handler: @Sendable (String, String, URL, MLXGenerationTuning) async throws -> String

    func respond(
        system: String,
        user: String,
        directory: URL,
        tuning: MLXGenerationTuning
    ) async throws -> String {
        try await handler(system, user, directory, tuning)
    }
}

private final class StubURLProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var handler: (@Sendable (URLRequest) throws -> (HTTPURLResponse, Data))?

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

private func requestBodyData(_ request: URLRequest) -> Data {
    if let body = request.httpBody { return body }
    guard let stream = request.httpBodyStream else { return Data() }
    stream.open()
    defer { stream.close() }
    var data = Data()
    var buffer = [UInt8](repeating: 0, count: 4096)
    while stream.hasBytesAvailable {
        let count = stream.read(&buffer, maxLength: buffer.count)
        if count <= 0 { break }
        data.append(buffer, count: count)
    }
    return data
}

#if canImport(FoundationModels) && compiler(>=6.4)
@available(macOS 27.0, iOS 27.0, *)
private actor FakeModelRecorder {
    private var entries: [(system: String, user: String)] = []

    func record(system: String, user: String) {
        entries.append((system, user))
    }

    func count() -> Int { entries.count }
}

@available(macOS 27.0, iOS 27.0, *)
private struct FakeLanguageModel: LanguageModel {
    typealias Executor = FakeLanguageModelExecutor

    let id: String
    let recorder: FakeModelRecorder
    let responder: @Sendable (String, String, GenerationSchema?) async throws -> String

    var capabilities: LanguageModelCapabilities {
        LanguageModelCapabilities([.guidedGeneration])
    }

    var executorConfiguration: FakeLanguageModelExecutor.Configuration {
        .init(id: id)
    }
}

@available(macOS 27.0, iOS 27.0, *)
private struct FakeLanguageModelExecutor: LanguageModelExecutor {
    typealias Model = FakeLanguageModel

    struct Configuration: Hashable, Sendable {
        let id: String
    }

    let configuration: Configuration

    init(configuration: Configuration) throws {
        self.configuration = configuration
    }

    func prewarm(model: FakeLanguageModel, transcript: Transcript) {}

    func respond(
        to request: LanguageModelExecutorGenerationRequest,
        model: FakeLanguageModel,
        streamingInto channel: LanguageModelExecutorGenerationChannel
    ) async throws {
        let prompt = try TranscriptPromptCodec.extract(from: request)
        await model.recorder.record(system: prompt.system, user: prompt.user)
        let output = try await model.responder(prompt.system, prompt.user, request.schema)
        await channel.send(
            .response(
                action: .appendText(
                    output,
                    tokenCount: TranscriptPromptCodec.estimatedTokenCount(output))))
    }
}
#endif
