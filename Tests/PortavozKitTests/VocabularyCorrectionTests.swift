import Foundation
import PortavozCore
import TranscriptionKit
import XCTest

final class VocabularyCorrectionTests: XCTestCase {
    func testExtractCandidateDetectsSingleWordAndShortPhraseReplacements() {
        let single = VocabularyCorrectionEngine.extractCandidate(
            original: "Hablamos con Ilarion sobre el proyecto.",
            corrected: "Hablamos con Hilario sobre el proyecto.")
        XCTAssertEqual(single, VocabularyCorrection(wrong: "Ilarion", right: "Hilario"))

        let phrase = VocabularyCorrectionEngine.extractCandidate(
            original: "Usamos para kit para transcribir.",
            corrected: "Usamos Parakeet para transcribir.")
        XCTAssertEqual(phrase, VocabularyCorrection(wrong: "para kit", right: "Parakeet"))

        let casing = VocabularyCorrectionEngine.extractCandidate(
            original: "Revisamos qvtl esta mañana.",
            corrected: "Revisamos QVTL esta mañana.")
        XCTAssertEqual(casing, VocabularyCorrection(wrong: "qvtl", right: "QVTL"))
    }

    func testExtractCandidateRejectsWholeSentenceRewritesUnchangedAndStopwords() {
        XCTAssertNil(VocabularyCorrectionEngine.extractCandidate(
            original: "El rollout del modelo queda para el viernes.",
            corrected: "El rollout del modelo queda para el viernes."))

        XCTAssertNil(VocabularyCorrectionEngine.extractCandidate(
            original: "One two three four five.",
            corrected: "Six seven eight nine ten."))

        XCTAssertNil(VocabularyCorrectionEngine.extractCandidate(
            original: "We met in the morning.",
            corrected: "We met on the morning."))
    }

    func testApplyUsesUnicodeWordBoundariesWithoutCorruptingSubstringsOrCascading() {
        let corrections = [
            VocabularyCorrection(wrong: "para kit", right: "Parakeet"),
            VocabularyCorrection(wrong: "kit", right: "SDK"),
            VocabularyCorrection(wrong: "portaboz", right: "Portavoz"),
            VocabularyCorrection(wrong: "niño", right: "Nino"),
        ]

        // Longest phrase ("para kit") wins over single word ("kit"), and
        // "toolkit" / "niños" must not be partially rewritten.
        let input = "Probamos para kit, portaboz y toolkit con niño y niños."
        let output = VocabularyCorrectionEngine.apply(corrections, to: input)
        XCTAssertEqual(output, "Probamos Parakeet, Portavoz y toolkit con Nino y niños.")

        // No cascading A -> B -> C in a single pass.
        let chain = [
            VocabularyCorrection(wrong: "alpha", right: "beta"),
            VocabularyCorrection(wrong: "beta", right: "gamma"),
        ]
        XCTAssertEqual(
            VocabularyCorrectionEngine.apply(chain, to: "alpha beta"),
            "beta gamma")
    }

    func testFileTranscriptionApplyingPreservesMetadataAndRewritesSegments() {
        let meetingID = MeetingID()
        let segment = TranscriptSegment(
            meetingID: meetingID,
            channel: .system,
            text: "Conectamos con porta voz hoy.",
            language: "es",
            startTime: 1.5,
            endTime: 4.0,
            confidence: 0.92,
            isFinal: true)
        let transcription = FileTranscription(
            text: segment.text,
            segments: [segment],
            audioDuration: 10.0,
            processingTime: 0.5,
            detectedSpeechSeconds: 8.0)

        let corrected = transcription.applying([
            VocabularyCorrection(wrong: "porta voz", right: "Portavoz")
        ])
        XCTAssertEqual(corrected.text, "Conectamos con Portavoz hoy.")
        XCTAssertEqual(corrected.segments.count, 1)
        XCTAssertEqual(corrected.segments[0].text, "Conectamos con Portavoz hoy.")
        XCTAssertEqual(corrected.segments[0].id, segment.id)
        XCTAssertEqual(corrected.segments[0].startTime, 1.5)
        XCTAssertEqual(corrected.audioDuration, 10.0)
        XCTAssertEqual(corrected.detectedSpeechSeconds, 8.0)
    }

    func testEncodeDecodeDeduplicatesAndMergesPreferredTerms() {
        let list = VocabularyCorrectionEngine.adding(
            VocabularyCorrection(wrong: "porta voz", right: "Portavoz"),
            to: [VocabularyCorrection(wrong: "Porta Voz", right: "Old")])
        XCTAssertEqual(list, [VocabularyCorrection(wrong: "porta voz", right: "Portavoz")])

        let encoded = VocabularyCorrectionEngine.encode(list)
        XCTAssertEqual(VocabularyCorrectionEngine.decode(encoded), list)

        let merged = VocabularyCorrectionEngine.mergedVocabulary(
            base: ["QVTL", "portavoz"],
            corrections: [
                VocabularyCorrection(wrong: "porta voz", right: "Portavoz"),
                VocabularyCorrection(wrong: "para kit", right: "Parakeet"),
            ])
        XCTAssertEqual(merged, ["QVTL", "portavoz", "Parakeet"])
    }
}
