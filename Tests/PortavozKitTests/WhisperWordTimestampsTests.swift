import Foundation
import PortavozCore
import WhisperKit
import XCTest

@testable import TranscriptionKit

final class WhisperWordTimestampsTests: XCTestCase {
    func testDefaultWordTimestampsRemainsOptInAfterSeekRegressionGate() {
        XCTAssertFalse(WhisperEngine.defaultWordTimestamps)
    }

    func testMapWordTimingsAlignsSpacedWordsStrippingSpecialTokensAndCaptionMarkers() throws {
        // Multi-token subtitle speaker prefix ("JOHN MUELLER: ") stripped from the segment
        // must be consumed across leading WordTimings before aligning the spoken words.
        let timings = [
            WordTiming(word: "<|0.00|>JOHN", tokens: [1], start: 0.0, end: 0.1, probability: 0.9),
            WordTiming(word: " MUELLER:", tokens: [2], start: 0.1, end: 0.2, probability: 0.9),
            WordTiming(word: " Hello,", tokens: [3], start: 0.3, end: 0.7, probability: 0.95),
            WordTiming(word: " world!<|1.50|>", tokens: [4], start: 0.8, end: 1.4, probability: 0.98),
        ]
        let cleaned = "Hello, world!"
        let mapped = try XCTUnwrap(WhisperEngine.mapWordTimings(
            timings, cleanedSegmentText: cleaned, strippedPrefix: "JOHN MUELLER: "))

        XCTAssertEqual(mapped.count, 2)
        XCTAssertEqual(mapped[0].text, "Hello,")
        XCTAssertEqual(mapped[0].startTime, 0.3, accuracy: 1e-5)
        XCTAssertEqual(mapped[0].endTime, 0.7, accuracy: 1e-5)
        XCTAssertFalse(mapped[0].hasLeadingSpace)
        XCTAssertFalse(mapped[0].isInterpolated)

        XCTAssertEqual(mapped[1].text, "world!")
        XCTAssertEqual(mapped[1].startTime, 0.8, accuracy: 1e-5)
        XCTAssertEqual(mapped[1].endTime, 1.4, accuracy: 1e-5)
        XCTAssertTrue(mapped[1].hasLeadingSpace)
        XCTAssertFalse(mapped[1].isInterpolated)

        XCTAssertTrue(TimedWord.joinedText(mapped).utf8.elementsEqual(cleaned.utf8))
    }

    func testMapWordTimingsHandlesUnspacedCJKAndSplitContractions() throws {
        let cjkTimings = [
            WordTiming(word: "今日", tokens: [1], start: 0.1, end: 0.5, probability: 0.9),
            WordTiming(word: "は", tokens: [2], start: 0.5, end: 0.7, probability: 0.9),
            WordTiming(word: "会議", tokens: [3], start: 0.8, end: 1.4, probability: 0.9),
            WordTiming(word: "です", tokens: [4], start: 1.4, end: 1.9, probability: 0.9),
        ]
        let cjkText = "今日は会議です"
        let cjkMapped = try XCTUnwrap(
            WhisperEngine.mapWordTimings(cjkTimings, cleanedSegmentText: cjkText))
        XCTAssertEqual(cjkMapped.map(\.text), ["今日", "は", "会議", "です"])
        XCTAssertTrue(cjkMapped.allSatisfy { !$0.hasLeadingSpace })
        XCTAssertTrue(TimedWord.joinedText(cjkMapped).utf8.elementsEqual(cjkText.utf8))

        let contractionTimings = [
            WordTiming(word: " We", tokens: [1], start: 0.0, end: 0.3, probability: 0.9),
            WordTiming(word: " don", tokens: [2], start: 0.3, end: 0.6, probability: 0.9),
            WordTiming(word: "'t", tokens: [3], start: 0.6, end: 0.8, probability: 0.9),
            WordTiming(word: " stop.", tokens: [4], start: 0.9, end: 1.3, probability: 0.9),
        ]
        let contractionText = "We don't stop."
        let contractionMapped = try XCTUnwrap(
            WhisperEngine.mapWordTimings(contractionTimings, cleanedSegmentText: contractionText))
        XCTAssertEqual(contractionMapped.map(\.text), ["We", "don", "'t", "stop."])
        XCTAssertEqual(contractionMapped.map(\.hasLeadingSpace), [false, true, false, true])
        XCTAssertTrue(
            TimedWord.joinedText(contractionMapped).utf8.elementsEqual(contractionText.utf8))
    }

    func testMapWordTimingsClampsReversedBoundsAndFailsClosedOnMismatchOrNonFinite() throws {
        // Reversed end < start clamps cleanly to start.
        let reversed = [
            WordTiming(word: "hello", tokens: [1], start: 2.0, end: 1.5, probability: 0.9)
        ]
        let clamped = try XCTUnwrap(WhisperEngine.mapWordTimings(reversed, cleanedSegmentText: "hello"))
        XCTAssertEqual(clamped[0].startTime, 2.0, accuracy: 1e-5)
        XCTAssertEqual(clamped[0].endTime, 2.0, accuracy: 1e-5)

        // Character mismatch fails closed.
        XCTAssertNil(WhisperEngine.mapWordTimings(
            [WordTiming(word: "goodbye", tokens: [1], start: 0, end: 1, probability: 0.9)],
            cleanedSegmentText: "hello"))

        // Trailing unconsumed characters fail closed.
        XCTAssertNil(WhisperEngine.mapWordTimings(
            [WordTiming(word: "hello", tokens: [1], start: 0, end: 1, probability: 0.9)],
            cleanedSegmentText: "hello world"))

        // Negative or non-finite start/end fail closed.
        XCTAssertNil(WhisperEngine.mapWordTimings(
            [WordTiming(word: "hello", tokens: [1], start: -0.2, end: 1, probability: 0.9)],
            cleanedSegmentText: "hello"))
        XCTAssertNil(WhisperEngine.mapWordTimings(
            [WordTiming(word: "hello", tokens: [1], start: .nan, end: 1, probability: 0.9)],
            cleanedSegmentText: "hello"))
        XCTAssertNil(WhisperEngine.mapWordTimings(
            [WordTiming(word: "hello", tokens: [1], start: 0, end: .infinity, probability: 0.9)],
            cleanedSegmentText: "hello"))

        // Leading zero-width space trimmed identically by CharacterSet.whitespacesAndNewlines.
        let zwsp = try XCTUnwrap(WhisperEngine.mapWordTimings(
            [WordTiming(word: "\u{200B}Hello", tokens: [1], start: 0.1, end: 0.5, probability: 0.9)],
            cleanedSegmentText: "\u{200B}Hello"))
        XCTAssertEqual(zwsp.map(\.text), ["Hello"])

        // Unicode NFC vs NFD mismatch fails closed so UTF-8 byte lengths stay exact.
        XCTAssertNil(WhisperEngine.mapWordTimings(
            [WordTiming(word: "cafe\u{0301}", tokens: [1], start: 0, end: 1, probability: 0.9)],
            cleanedSegmentText: "caf\u{00E9}"))

        // Caption marker split across two timings fails closed rather than misaligning.
        XCTAssertNil(WhisperEngine.mapWordTimings(
            [
                WordTiming(word: "[", tokens: [1], start: 0, end: 0.1, probability: 0.9),
                WordTiming(word: "Music]", tokens: [2], start: 0.1, end: 0.2, probability: 0.9),
                WordTiming(word: " hello", tokens: [3], start: 0.3, end: 0.8, probability: 0.9),
            ],
            cleanedSegmentText: "hello"))
    }

    func testBuildSegmentsAttachesWordsAndShiftedPreservesMetadataAndOffsetsWords() throws {
        let meetingID = MeetingID()
        let whisperSegment = TranscriptionSegment(
            id: 0,
            seek: 0,
            start: 1.0,
            end: 3.5,
            text: "<|1.00|>- First second.<|3.50|>",
            tokens: [1, 2, 3],
            temperature: 0,
            avgLogprob: -0.2,
            compressionRatio: 1.0,
            noSpeechProb: 0.01,
            words: [
                WordTiming(word: "-", tokens: [1], start: 1.0, end: 1.05, probability: 0.9),
                WordTiming(word: " First", tokens: [2], start: 1.1, end: 1.9, probability: 0.95),
                WordTiming(word: " second.", tokens: [3], start: 2.0, end: 3.4, probability: 0.97),
            ])
        let result = TranscriptionResult(
            text: "- First second.",
            segments: [whisperSegment],
            language: "en",
            timings: TranscriptionTimings(),
            seekTime: nil)

        // When includeWordTimings is false, words stay nil even if segment.words is populated.
        let disabled = WhisperEngine.buildSegments(
            from: [result], meetingID: meetingID, channel: .system, language: "en",
            includeWordTimings: false)
        XCTAssertEqual(disabled.count, 1)
        XCTAssertNil(disabled[0].words)

        let built = WhisperEngine.buildSegments(
            from: [result], meetingID: meetingID, channel: .system, language: "en",
            includeWordTimings: true)
        XCTAssertEqual(built.count, 1)
        let base = built[0]
        XCTAssertEqual(base.text, "First second.")
        XCTAssertNotNil(base.alignedWords)
        XCTAssertEqual(base.words?.map(\.text), ["First", "second."])

        // Non-finite offset leaves bounds and word timings intact instead of producing NaN.
        let unchanged = base.shifted(by: .nan)
        XCTAssertEqual(unchanged.startTime, base.startTime, accuracy: 1e-5)
        XCTAssertEqual(unchanged.words, base.words)

        // Shifting offsets segment bounds AND word timings while preserving rawText and liveUpdateMode.
        var annotated = base
        annotated.rawText = "first second."
        annotated.liveUpdateMode = .rangeRevision
        let shifted = annotated.shifted(by: 12.5)

        XCTAssertEqual(shifted.id, annotated.id)
        XCTAssertEqual(shifted.rawText, "first second.")
        XCTAssertEqual(shifted.liveUpdateMode, .rangeRevision)
        XCTAssertEqual(shifted.startTime, 13.5, accuracy: 1e-5)
        XCTAssertEqual(shifted.endTime, 16.0, accuracy: 1e-5)
        let shiftedWords = try XCTUnwrap(shifted.words)
        XCTAssertEqual(shiftedWords.count, 2)
        XCTAssertEqual(shiftedWords[0].startTime, 13.6, accuracy: 1e-5)
        XCTAssertEqual(shiftedWords[0].endTime, 14.4, accuracy: 1e-5)
        XCTAssertFalse(shiftedWords[0].hasLeadingSpace)
        XCTAssertEqual(shiftedWords[1].startTime, 14.5, accuracy: 1e-5)
        XCTAssertEqual(shiftedWords[1].endTime, 15.9, accuracy: 1e-5)
        XCTAssertTrue(shiftedWords[1].hasLeadingSpace)
    }
}
