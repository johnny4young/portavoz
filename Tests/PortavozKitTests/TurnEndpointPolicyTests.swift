import Foundation
import PortavozCore
import XCTest

@testable import IntelligenceKit

/// D138 stage 0: the deterministic end-of-turn endpointer. Closing is
/// delta-driven, so these rules are what stands between "a question followed
/// by silence" and "no card until someone speaks again".
final class TurnEndpointPolicyTests: XCTestCase {

    // MARK: - Candidate gates (must mirror the real-close gates exactly)

    func testRemoteQuestionAfterSilenceIsACandidate() {
        XCTAssertTrue(TurnEndpointPolicy.isTurnEndCandidate(
            channel: .system,
            text: "¿Cuándo sale el rollout a producción?",
            confidence: 0.9,
            ownerName: nil))
    }

    func testMicrophoneRowsAreNeverCandidates() {
        // Live cards answer the ROOM, not the user — same rule as the close.
        XCTAssertFalse(TurnEndpointPolicy.isTurnEndCandidate(
            channel: .microphone,
            text: "¿Cuándo sale el rollout a producción?",
            confidence: 0.9,
            ownerName: nil))
    }

    func testGarbledLowConfidenceTextDoesNotBurnAModelCall() {
        XCTAssertFalse(TurnEndpointPolicy.isTurnEndCandidate(
            channel: .system,
            text: "el qué no",
            confidence: 0.2,
            ownerName: nil))
    }

    func testPlainStatementsReachTheCalibratedClassifier() {
        XCTAssertTrue(TurnEndpointPolicy.isTurnEndCandidate(
            channel: .system,
            text: "El rollout quedó agendado para el viernes.",
            confidence: 0.9,
            ownerName: nil))
    }

    func testOwnerMentionOpensTheGateWithoutAQuestionMark() {
        // "Asked you" (D26): being addressed by name is a turn worth
        // detecting even when the sentence is imperative.
        XCTAssertTrue(TurnEndpointPolicy.isTurnEndCandidate(
            channel: .system,
            text: "Johnny, cuéntanos del despliegue de la semana pasada.",
            confidence: 0.9,
            ownerName: "Johnny Young"))
        XCTAssertTrue(TurnEndpointPolicy.isTurnEndCandidate(
            channel: .system,
            text: "Cuéntanos del despliegue de la semana pasada.",
            confidence: 0.9,
            ownerName: "Johnny Young"))
    }

    // MARK: - Detection dedup (row identity + text growth)

    func testFirstDetectionOnARowAlwaysRuns() {
        XCTAssertTrue(TurnEndpointPolicy.shouldDetect(
            after: nil, rowID: UUID(), textCount: 40))
    }

    func testRealCloseWithUnchangedTextAddsNothing() {
        // The speculative detection already ran on this exact material; the
        // close must not burn a second classifier call.
        let rowID = UUID()
        let mark = SpeculativeTurnMark(rowID: rowID, textCount: 40)
        XCTAssertFalse(TurnEndpointPolicy.shouldDetect(
            after: mark, rowID: rowID, textCount: 40))
    }

    func testGrownTextIsAGenuinelyNewCandidate() {
        // The question was only half-spoken when the deadline fired; a late
        // delta completed it, so the close must re-detect.
        let rowID = UUID()
        let mark = SpeculativeTurnMark(rowID: rowID, textCount: 40)
        XCTAssertTrue(TurnEndpointPolicy.shouldDetect(
            after: mark, rowID: rowID, textCount: 62))
    }

    func testADifferentRowIsUnaffectedByThePreviousMark() {
        let mark = SpeculativeTurnMark(rowID: UUID(), textCount: 40)
        XCTAssertTrue(TurnEndpointPolicy.shouldDetect(
            after: mark, rowID: UUID(), textCount: 40))
    }

    // MARK: - The deadline constant is anchored to the pipeline's numbers

    func testSilenceDeadlineExceedsTheWorstCaseStructuralWindowLatency() {
        // Parakeet's live window is 1.0 s chunk + 0.4 s right context: a
        // delta can arrive up to 1.4 s after the words were spoken. Firing
        // earlier than that would speculate on rows that are still growing
        // in the normal case.
        let structuralWorstCase: TimeInterval = 1.4
        XCTAssertGreaterThan(
            TurnEndpointPolicy.silenceSeconds, structuralWorstCase,
            "the deadline must outwait the ASR window, not race it")
        XCTAssertLessThanOrEqual(
            TurnEndpointPolicy.silenceSeconds, 3.0,
            "much beyond this and the endpointer stops being an improvement")
    }

    // MARK: - Speculative silence gate (EN/ES mid-sentence fragment rejection)

    func testSpeculativeGateRejectsEnglishAndSpanishMidSentenceFragments() {
        let fragments = [
            "are we delivering for",
            "far? Vehicle be on the other",
            "Alex, where we can",
            "give you something? I",
            "vamos a entregar para",
            "creo que lo vemos en la reunión de esta",
            "Alex, donde podemos"
        ]
        for text in fragments {
            XCTAssertFalse(
                TurnEndpointPolicy.isSpeculativeTurnEndCandidate(
                    channel: .system,
                    text: text,
                    confidence: 0.9,
                    ownerName: "Alex Rivera"),
                "Mid-sentence fragment should not trigger speculative inference: \(text)")
        }
    }

    func testSpeculativeGateAdmitsCompleteQuestionsAndOwnerPrompts() {
        let valid = [
            "What did we decide about the rollout date?",
            "Alex, share the deployment timeline",
            "¿Cuál es la fecha límite para la entrega?",
            "Oye Alex, ¿cómo quedó el despliegue hoy?",
            "What about pricing?",
            "¿Qué opinas tú?",
            "I think we should probably ship this",
            "me parece que el informe ya está"
        ]
        for text in valid {
            XCTAssertTrue(
                TurnEndpointPolicy.isSpeculativeTurnEndCandidate(
                    channel: .system,
                    text: text,
                    confidence: 0.9,
                    ownerName: "Alex Rivera"),
                "Complete prompt should remain eligible on silence: \(text)")
        }
    }

    func testACardNeverRepeatsItsOwnQuestion() throws {
        guard #available(macOS 26.0, *) else { throw XCTSkip("requires macOS 26+") }
        func card(_ answer: String) -> CompanionCard? {
            LiveCompanion.card(
                question: "When is the launch?", rawAnswer: answer, kind: .knowledge,
                source: "test", directed: false, askedAt: 0)
        }
        XCTAssertNil(card("When is the launch?"))
        XCTAssertEqual(card("On Friday.")?.answer, "On Friday.")
    }

    func testCompanionAnswerFilterRejectsMetaCommentaryRefusalsAndEchoes() {
        XCTAssertNil(CompanionAnswer.usable(
            "The phrase 'where we can' appears as a spoken segment in the meeting log at 05:50."))
        XCTAssertNil(CompanionAnswer.usable(
            "I cannot accept physical items or personal data from you."))
        XCTAssertNil(CompanionAnswer.usable(
            "La frase aparece como un segmento en el registro de la reunión."))
        XCTAssertNil(CompanionAnswer.usable(
            "Are we delivering today?",
            question: "Are we delivering today?"))
        let answers = [
            ("Should we use PostgreSQL or MySQL for this?", "PostgreSQL."),
            ("¿El despliegue es el viernes o el lunes?", "El viernes."),
            ("Do you know if S3 is strongly consistent?", "No."),
            ("What does the anonymizer do?", "El anonimizador elimina los datos personales."),
            ("What is the upload limit?", "The API cannot accept files over 10 MB."),
            ("When is the launch?", "Según consta en el registro de la reunión, el viernes.")
        ]
        for (question, answer) in answers {
            XCTAssertEqual(CompanionAnswer.usable(answer, question: question), answer)
        }
        XCTAssertEqual(
            CompanionAnswer.usable(
                "Deployment is scheduled for Friday after QA sign-off.",
                question: "When is the deployment?"),
            "Deployment is scheduled for Friday after QA sign-off.")
    }
}
