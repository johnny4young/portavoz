import Foundation
import IntelligenceKit
import PortavozCore
import XCTest

final class LiveProactiveSignalDetectorTests: XCTestCase {
    private let meetingID = MeetingID()
    private let now = Date(timeIntervalSince1970: 1_790_000_000)

    private func segment(
        _ text: String,
        channel: AudioChannel = .system,
        language: String? = "en",
        start: TimeInterval,
        end: TimeInterval
    ) -> TranscriptSegment {
        TranscriptSegment(
            meetingID: meetingID,
            channel: channel,
            text: text,
            language: language,
            startTime: start,
            endTime: end,
            isFinal: true)
    }

    func testDetectsDecisionsAndCommitmentsInEnglishAndSpanishWithCooldowns() {
        var detector = LiveProactiveSignalDetector()

        let decisionRow = segment(
            "Let's go with SQLite WAL mode for the next release.",
            start: 10,
            end: 16)
        let first = detector.evaluate(LiveProactiveSignalContext(
            closedRow: decisionRow,
            captions: [decisionRow],
            preferredLanguage: "en",
            translationTarget: nil,
            pendingObjectiveCount: 0,
            elapsed: 16,
            eventEndDate: nil,
            now: now))
        XCTAssertEqual(first?.kind, .decision)

        // Within cooldown (45 s), a second decision is suppressed.
        let decisionRow2 = segment(
            "Quedamos en publicar la beta el viernes por la tarde.",
            language: "es",
            start: 20,
            end: 25)
        let suppressed = detector.evaluate(LiveProactiveSignalContext(
            closedRow: decisionRow2,
            captions: [decisionRow, decisionRow2],
            preferredLanguage: "en",
            translationTarget: nil,
            pendingObjectiveCount: 0,
            elapsed: 25,
            eventEndDate: nil,
            now: now))
        XCTAssertNil(suppressed)

        // A commitment with a deadline cue fires immediately on its own lane.
        let commitmentRow = segment(
            "Te lo paso el viernes antes del mediodia.",
            channel: .microphone,
            language: "es",
            start: 30,
            end: 36)
        let commitment = detector.evaluate(LiveProactiveSignalContext(
            closedRow: commitmentRow,
            captions: [decisionRow, decisionRow2, commitmentRow],
            preferredLanguage: "en",
            translationTarget: nil,
            pendingObjectiveCount: 0,
            elapsed: 36,
            eventEndDate: nil,
            now: now))
        XCTAssertEqual(commitment?.kind, .commitment)
        XCTAssertNotNil(commitment?.dueDate)

        // English commitment with curly apostrophe fires after cooldown.
        let englishCommitment = segment(
            "I\u{2019}ll send the RFC tomorrow afternoon.",
            channel: .microphone,
            language: "en",
            start: 90,
            end: 95)
        let enSignal = detector.evaluate(LiveProactiveSignalContext(
            closedRow: englishCommitment,
            captions: [decisionRow, commitmentRow, englishCommitment],
            preferredLanguage: "en",
            translationTarget: nil,
            pendingObjectiveCount: 0,
            elapsed: 95,
            eventEndDate: nil,
            now: now))
        XCTAssertEqual(enSignal?.kind, .commitment)
        XCTAssertNotNil(enSignal?.dueDate)
    }

    func testRejectsNegatedDecisionsAndSpanishMorningFalseDeadlines() {
        var detector = LiveProactiveSignalDetector()

        let negated = segment(
            "This proposal was not approved by security yet.",
            start: 10,
            end: 15)
        XCTAssertNil(detector.evaluate(LiveProactiveSignalContext(
            closedRow: negated,
            captions: [negated],
            preferredLanguage: "en",
            translationTarget: nil,
            pendingObjectiveCount: 0,
            elapsed: 15,
            eventEndDate: nil,
            now: now)))

        let morning = segment(
            "Te lo paso como hablamos esta manana.",
            language: "es",
            start: 20,
            end: 25)
        let signal = detector.evaluate(LiveProactiveSignalContext(
            closedRow: morning,
            captions: [negated, morning],
            preferredLanguage: "es",
            translationTarget: nil,
            pendingObjectiveCount: 0,
            elapsed: 25,
            eventEndDate: nil,
            now: now))
        XCTAssertEqual(signal?.kind, .commitment)
        XCTAssertNil(signal?.dueDate, "'esta manana' must never fabricate tomorrow's due date")
    }

    func testDetectsSustainedLanguageSwitchOnceWhenTranslationIsOff() {
        var detector = LiveProactiveSignalDetector()
        let first = segment("Estamos revisando el estado del despliegue.", language: "es", start: 0, end: 5)
        let second = segment("El equipo confirmo que las pruebas pasaron.", language: "es", start: 6, end: 11)
        let tail = segment("Continuamos con el plan.", language: "es", start: 12, end: 14)

        let signal = detector.evaluate(LiveProactiveSignalContext(
            closedRow: second,
            captions: [first, second, tail],
            preferredLanguage: "en",
            translationTarget: nil,
            pendingObjectiveCount: 0,
            elapsed: 14,
            eventEndDate: nil,
            now: now))
        XCTAssertEqual(signal?.kind, .languageSwitch)
        XCTAssertEqual(signal?.text, "es")
        XCTAssertEqual(signal?.suggestedTargetLanguage, "en")

        // Never fires twice in the same recording.
        let again = detector.evaluate(LiveProactiveSignalContext(
            closedRow: nil,
            captions: [first, second, tail],
            preferredLanguage: "en",
            translationTarget: nil,
            pendingObjectiveCount: 0,
            elapsed: 40,
            eventEndDate: nil,
            now: now))
        XCTAssertNil(again)
    }

    func testDetectsFiveMinuteWrapUpWithOpenObjectives() {
        var detector = LiveProactiveSignalDetector()
        let signal = detector.evaluate(LiveProactiveSignalContext(
            closedRow: nil,
            captions: [],
            preferredLanguage: "en",
            translationTarget: nil,
            pendingObjectiveCount: 2,
            elapsed: 1_500,
            eventEndDate: now.addingTimeInterval(4 * 60),
            now: now))
        XCTAssertEqual(signal?.kind, .meetingEndingSoon)
        XCTAssertEqual(signal?.text, "4")
        XCTAssertEqual(signal?.detail, "2")
    }

    func testDetectsLowTalkBalanceWhenObjectivesRemainOpenAfterTenMinutes() {
        var detector = LiveProactiveSignalDetector()
        let remote1 = segment("Long architecture update from teammate one.", start: 500, end: 545)
        let remote2 = segment("Another detailed walk through of metrics.", start: 546, end: 590)
        let mine = segment("Sounds good.", channel: .microphone, start: 591, end: 594)
        let openTail = segment("Next topic...", start: 605, end: 608)

        let signal = detector.evaluate(LiveProactiveSignalContext(
            closedRow: nil,
            captions: [remote1, remote2, mine, openTail],
            preferredLanguage: "en",
            translationTarget: nil,
            pendingObjectiveCount: 1,
            elapsed: 610,
            eventEndDate: nil,
            now: now))
        XCTAssertEqual(signal?.kind, .talkBalanceLow)
        XCTAssertEqual(signal?.detail, "1")
    }

    func testLiveCardAndParserAgreeOnModifiedWeekdaysAndForbiddenPhrases() throws {
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(secondsFromGMT: 0)!
        let monday = try XCTUnwrap(utc.date(from: DateComponents(year: 2026, month: 10, day: 12, hour: 15)))
        let wednesday = try XCTUnwrap(utc.date(from: DateComponents(year: 2026, month: 10, day: 14, hour: 15)))

        func ymd(_ date: Date?) -> String? {
            guard let date else { return nil }
            let comps = utc.dateComponents([.year, .month, .day], from: date)
            return String(format: "%04d-%02d-%02d", comps.year ?? 0, comps.month ?? 0, comps.day ?? 0)
        }

        let cases: [(sentence: String, language: String, reference: Date, phrase: String, expected: String?)] = [
            ("Te lo paso el próximo viernes antes de salir.", "es", monday, "el próximo viernes", "2026-10-16"),
            ("I'll send the roadmap next Monday morning.", "en", wednesday, "next Monday", "2026-10-19"),
            ("I'll share the checklist next Sunday.", "en", monday, "next Sunday", "2026-10-25"),
            ("I'll send the draft by the end of next week.", "en", monday, "end of next week", nil),
            ("Te lo paso el próximo fin de semana.", "es", monday, "fin de semana", nil),
            ("I'll finish it Friday or Monday.", "en", monday, "Friday or Monday", nil),
            ("I'll finish it the day after tomorrow.", "en", monday, "day after tomorrow", nil)
        ]

        for (index, item) in cases.enumerated() {
            var detector = LiveProactiveSignalDetector()
            let row = segment(
                item.sentence,
                channel: .microphone,
                language: item.language,
                start: TimeInterval(index * 60),
                end: TimeInterval(index * 60 + 5))
            let signal = detector.evaluate(LiveProactiveSignalContext(
                closedRow: row,
                captions: [row],
                preferredLanguage: item.language,
                translationTarget: nil,
                pendingObjectiveCount: 0,
                elapsed: row.endTime,
                eventEndDate: nil,
                now: item.reference,
                calendar: utc))
            let expectedFromParser = RelativeDeadlineParser.parse(
                item.phrase, relativeTo: item.reference, calendar: utc)
            XCTAssertEqual(signal?.kind, .commitment, item.sentence)
            XCTAssertEqual(ymd(signal?.dueDate), item.expected, item.sentence)
            XCTAssertEqual(ymd(signal?.dueDate), ymd(expectedFromParser), item.sentence)
        }
    }

    func testProviderNeutralCompanionUsesLocalAnswererForContextAndKnowledge() async {
        let passageID = UUID()
        let pastMeetingID = MeetingID()
        let pastSegmentID = UUID()
        let detector = StubLiveQuestionDetector(
            detection: LiveQuestionDetection(
                decision: .question,
                question: "What latency target did we set?",
                kind: .context,
                confidence: 0.95,
                providerID: "bundled",
                modelID: "v1"))
        let localAnswerer = StubLocalCompanionAnswerer(
            contextReply: "The target is 100 ms p95 [1] as decided previously [2].",
            knowledgeReply: "WAL allows concurrent reads while writing.")
        let companion = ProviderNeutralProvenanceCompanion(
            detector: detector,
            byok: nil,
            localAnswerer: localAnswerer,
            allowsFoundationModelChallenger: false)

        let request = CompanionGenerationRequest(
            meetingID: meetingID,
            sourceTranscriptRevision: 1,
            sourceCorrectionRevision: .accepted,
            workflow: .liveRecording,
            candidate: "What latency target did we set?",
            questionSegmentIDs: [UUID()],
            recentTranscript: [
                RAGPassage(
                    segmentID: passageID,
                    meetingID: meetingID,
                    meetingTitle: "This meeting",
                    timestamp: 12,
                    text: "We want p95 under 100 ms."),
                RAGPassage(
                    segmentID: pastSegmentID,
                    meetingID: pastMeetingID,
                    meetingTitle: "Last week sync",
                    timestamp: 45,
                    text: "Latency cap is 100 ms.")
            ],
            ownerName: nil,
            outputLanguage: "en",
            askedAt: 30)

        let result = await companion.generate(request)
        guard case .artifact(let artifact) = result else {
            return XCTFail("expected local answer artifact")
        }
        XCTAssertEqual(artifact.card.source, "Ollama")
        XCTAssertEqual(artifact.card.answer, "The target is 100 ms p95 as decided previously.")
        // Only the current meeting's segment ID enters durable current-meeting evidence.
        XCTAssertEqual(artifact.card.evidence?.answerSegmentIDs, [passageID])
        XCTAssertEqual(artifact.generationRun.providerID, "localhost/qwen3:8b")

        let knowledgeDetector = StubLiveQuestionDetector(
            detection: LiveQuestionDetection(
                decision: .question,
                question: "What does SQLite WAL do?",
                kind: .knowledge,
                confidence: 0.95,
                providerID: "bundled",
                modelID: "v1"))
        let knowledgeCompanion = ProviderNeutralProvenanceCompanion(
            detector: knowledgeDetector,
            byok: nil,
            localAnswerer: localAnswerer,
            allowsFoundationModelChallenger: false)
        let knowledgeResult = await knowledgeCompanion.generate(request)
        guard case .artifact(let knowledgeArtifact) = knowledgeResult else {
            return XCTFail("expected local knowledge artifact")
        }
        XCTAssertEqual(knowledgeArtifact.card.kind, .knowledge)
        XCTAssertEqual(knowledgeArtifact.card.source, "Ollama")
        XCTAssertEqual(knowledgeArtifact.card.answer, "WAL allows concurrent reads while writing.")

        // Ungrounded local context answer (no [N] citation) degrades cleanly without corrupting provenance.
        let ungroundedAnswerer = StubLocalCompanionAnswerer(
            contextReply: "It might be 100 ms.",
            knowledgeReply: "")
        let ungroundedCompanion = ProviderNeutralProvenanceCompanion(
            detector: detector,
            byok: nil,
            localAnswerer: ungroundedAnswerer,
            allowsFoundationModelChallenger: false)
        let ungroundedResult = await ungroundedCompanion.generate(request)
        guard case .artifact(let ungroundedArtifact) = ungroundedResult else {
            return XCTFail("expected question-only fallback artifact")
        }
        XCTAssertTrue(ungroundedArtifact.card.answer.isEmpty)
        XCTAssertEqual(ungroundedArtifact.card.source, "question-detector")
        XCTAssertEqual(ungroundedArtifact.generationRun.providerID, "bundled")
    }
}

private struct StubLiveQuestionDetector: LiveQuestionDetecting {
    let detection: LiveQuestionDetection

    func detect(candidate: String, ownerName: String?) async throws -> LiveQuestionDetection {
        detection
    }
}

private struct StubLocalCompanionAnswerer: LocalCompanionAnswering {
    let providerID = "localhost/qwen3:8b"
    let modelID = "qwen3:8b"
    let sourceLabel = "Ollama"
    let contextReply: String
    let knowledgeReply: String

    func answerKnowledge(
        _ question: String,
        instructions: String,
        meetingID: MeetingID?
    ) async throws -> String {
        knowledgeReply
    }

    func answerContext(
        _ question: String,
        passages: [RAGPassage],
        meetingID: MeetingID?
    ) async throws -> String {
        contextReply
    }
}
