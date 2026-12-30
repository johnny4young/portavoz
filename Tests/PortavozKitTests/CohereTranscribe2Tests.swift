import AVFoundation
import FluidAudio
import Foundation
import ModelStoreKit
import PortavozCore
import XCTest

@testable import TranscriptionKit

final class CohereTranscribe2Tests: XCTestCase {
    func testDescriptorPinsRuntimeSubsetAndStaysNonServing() {
        let descriptor = ModelCatalog.cohereTranscribe2
        XCTAssertEqual(descriptor.license, "Apache-2.0")
        XCTAssertEqual(descriptor.artifacts.count, 17)
        XCTAssertTrue(descriptor.resolveBase.absoluteString.contains(
            "FluidInference/cohere-transcribe-2.0-coreml/resolve/3f6bb6d6f043ce1b3f642a1e879f3aea01ece01c/f16"))
        XCTAssertNotEqual(ModelCatalog.recommended(for: .liveTranscription)?.id, descriptor.id)
        XCTAssertNotEqual(ModelCatalog.recommended(for: .finalTranscription)?.id, descriptor.id)
        XCTAssertTrue(ModelCatalog.all.contains { $0.id == descriptor.id })
    }

    func testValidateAllowsAutoLanguageAndSupportedCodes() throws {
        XCTAssertNil(try CohereTranscribe2Engine.validate(hints: TranscriptionHints()))
        XCTAssertNil(try CohereTranscribe2Engine.validate(hints: TranscriptionHints(language: "  ")))
        XCTAssertEqual(
            try CohereTranscribe2Engine.validate(hints: TranscriptionHints(language: "es-CO")),
            .spanish)
        XCTAssertEqual(
            try CohereTranscribe2Engine.validate(hints: TranscriptionHints(language: "en")),
            .english)
        XCTAssertThrowsError(
            try CohereTranscribe2Engine.validate(hints: TranscriptionHints(language: "xx"))
        ) { error in
            XCTAssertEqual(error as? CohereTranscribe2Error, .unsupportedLanguage("xx"))
        }
        XCTAssertThrowsError(
            try CohereTranscribe2Engine.validate(hints: TranscriptionHints(vocabulary: ["Portavoz"]))
        ) { error in
            XCTAssertEqual(error as? CohereTranscribe2Error, .vocabularyUnsupported)
        }
    }

    func testModelLayoutAcceptsExactSetAndRejectsMissingExtraOrSymlink() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("cohere2-layout-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)

        for artifact in ModelCatalog.cohereTranscribe2.artifacts {
            let url = root.appendingPathComponent(artifact.path)
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("ok".utf8).write(to: url)
        }
        XCTAssertNoThrow(try CohereTranscribe2ModelLayout.validate(directory: root))

        let extra = root.appendingPathComponent("cohere_decoder_cache_external_v3.mlmodelc/model.mil")
        try FileManager.default.createDirectory(
            at: extra.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("legacy".utf8).write(to: extra)
        XCTAssertThrowsError(try CohereTranscribe2ModelLayout.validate(directory: root))
        try FileManager.default.removeItem(at: extra.deletingLastPathComponent())

        let target = root.appendingPathComponent("vocab.json")
        try FileManager.default.removeItem(at: target)
        XCTAssertThrowsError(try CohereTranscribe2ModelLayout.validate(directory: root))

        let external = FileManager.default.temporaryDirectory
            .appendingPathComponent("cohere2-ext-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: external) }
        try Data("{}".utf8).write(to: external)
        try FileManager.default.createSymbolicLink(at: target, withDestinationURL: external)
        XCTAssertThrowsError(try CohereTranscribe2ModelLayout.validate(directory: root))
    }

    func testFileLoadKeepsEveryChunkAtNativeDeviceRates() throws {
        for rate in [48_000.0, 44_100.0] {
            let url = FileManager.default.temporaryDirectory
                .appendingPathComponent("cohere-resample-\(UUID().uuidString).wav")
            defer { try? FileManager.default.removeItem(at: url) }
            let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1))
            let frames = AVAudioFrameCount(rate * 10)
            let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames))
            buffer.frameLength = frames
            let channel = try XCTUnwrap(buffer.floatChannelData?[0])
            for index in 0..<Int(frames) { channel[index] = sin(Float(index) * 0.05) * 0.5 }
            try AVAudioFile(forWriting: url, settings: format.settings).write(from: buffer)

            let samples = try CohereTranscribe2Engine.loadMono16k(at: url)
            XCTAssertEqual(Double(samples.count), 160_000, accuracy: 16, "\(rate) Hz")
        }
    }

    func testSegmentsKeepTheTextOfAWindowTheAlignerCouldNotTime() throws {
        // The middle window failed alignment: its words are in the text but untimed.
        let timings = [
            TokenTiming(token: "▁Hola", tokenId: -1, startTime: 0.1, endTime: 0.4, confidence: 0.9),
            TokenTiming(token: "▁mundo.", tokenId: -1, startTime: 0.4, endTime: 0.9, confidence: 0.9),
            TokenTiming(token: "▁Last", tokenId: -1, startTime: 70.0, endTime: 70.3, confidence: 0.9),
            TokenTiming(token: "▁words.", tokenId: -1, startTime: 70.3, endTime: 70.8, confidence: 0.9)
        ]
        let result = CoherePipeline.TranscriptionResult(
            text: "Hola mundo. Fast speech here. Last words.",
            tokenIds: [],
            encoderSeconds: 0.1,
            decoderSeconds: 0.1,
            totalSeconds: 0.2,
            cappedWindows: 0,
            tokenTimings: timings,
            alignmentError: "35 frames are too few for 80 CTC labels")
        let segments = CohereTranscribe2Engine.segments(
            from: result, audioDuration: 71, meetingID: MeetingID(), channel: .system, language: nil)
        XCTAssertEqual(segments.map(\.text).joined(separator: " "), result.text)
        let untimed = try XCTUnwrap(segments.first { $0.text.contains("Fast") })
        XCTAssertGreaterThanOrEqual(untimed.startTime, 0.9)
        XCTAssertLessThanOrEqual(untimed.endTime, 70.0)
        // Aligned Cohere words (even with tokenId == -1) stay real; only synthesized words are interpolated.
        let alignedFirst = try XCTUnwrap(segments.first { $0.text.contains("Hola") })
        XCTAssertEqual(alignedFirst.words?.allSatisfy { !$0.isInterpolated }, true)
        XCTAssertEqual(untimed.words?.allSatisfy(\.isInterpolated), true)
        let alignedLast = try XCTUnwrap(segments.first { $0.text.contains("Last") })
        XCTAssertEqual(alignedLast.words?.allSatisfy { !$0.isInterpolated }, true)
    }

    func testSegmentsPreserveRealAlignedCohereJapaneseWordTimings() throws {
        // CohereWordAligner prepends "▁" to every aligned unit, including ja/zh.
        let timings = [
            TokenTiming(token: "▁日本", tokenId: -1, startTime: 0.1, endTime: 0.4, confidence: 0.9),
            TokenTiming(token: "▁語", tokenId: -1, startTime: 0.4, endTime: 0.6, confidence: 0.9),
            TokenTiming(token: "▁テスト", tokenId: -1, startTime: 0.6, endTime: 1.0, confidence: 0.9)
        ]
        let result = CoherePipeline.TranscriptionResult(
            text: "日本語テスト",
            tokenIds: [],
            encoderSeconds: 0.1,
            decoderSeconds: 0.1,
            totalSeconds: 0.2,
            cappedWindows: 0,
            tokenTimings: timings)
        let segments = CohereTranscribe2Engine.segments(
            from: result, audioDuration: 1.2, meetingID: MeetingID(), channel: .system, language: "ja")
        let first = try XCTUnwrap(segments.first)
        let words = try XCTUnwrap(first.words)
        XCTAssertEqual(words.count, 3)
        XCTAssertTrue(words.allSatisfy { !$0.isInterpolated })
        XCTAssertEqual(TimedWord.joinedText(words), first.text)
    }

    func testSegmentsGroupWordTimingsAndFallbackWithoutTimings() {
        let meetingID = MeetingID()
        let timings = [
            TokenTiming(token: "▁Hola", tokenId: -1, startTime: 0.1, endTime: 0.4, confidence: 0.9),
            TokenTiming(token: "▁mundo.", tokenId: -1, startTime: 0.4, endTime: 0.9, confidence: 0.95),
            TokenTiming(token: "▁Next", tokenId: -1, startTime: 1.0, endTime: 1.3, confidence: 0.8),
            TokenTiming(token: "▁turn.", tokenId: -1, startTime: 1.3, endTime: 1.7, confidence: 0.85)
        ]
        let timed = CoherePipeline.TranscriptionResult(
            text: "Hola mundo. Next turn.",
            tokenIds: [],
            encoderSeconds: 0.1,
            decoderSeconds: 0.2,
            totalSeconds: 0.3,
            cappedWindows: 0,
            tokenTimings: timings)
        let segments = CohereTranscribe2Engine.segments(
            from: timed, audioDuration: 2.0, meetingID: meetingID, channel: .system, language: nil)
        XCTAssertEqual(segments.map(\.text), ["Hola mundo.", "Next turn."])
        XCTAssertEqual(segments[0].startTime, 0.1, accuracy: 0.001)
        XCTAssertEqual(segments[1].endTime, 1.7, accuracy: 0.001)

        let untimed = CoherePipeline.TranscriptionResult(
            text: "Single fallback line.",
            tokenIds: [],
            encoderSeconds: 0.1,
            decoderSeconds: 0.1,
            totalSeconds: 0.2,
            cappedWindows: 0,
            tokenTimings: nil)
        let fallback = CohereTranscribe2Engine.segments(
            from: untimed, audioDuration: 3.5, meetingID: meetingID, channel: .microphone, language: "en")
        XCTAssertEqual(fallback.count, 1)
        XCTAssertEqual(fallback[0].text, "Single fallback line.")
        XCTAssertEqual(fallback[0].endTime, 3.5, accuracy: 0.001)
        XCTAssertEqual(fallback[0].language, "en")
    }

    func testCoveredTimingsBandedDPAnchorsCommonWordToTimedWindowAndHandlesLargeAndCJKInputs() {
        let timings = [
            TokenTiming(token: "▁the", tokenId: -1, startTime: 35.0, endTime: 35.2, confidence: 0.9),
            TokenTiming(token: "▁launch", tokenId: -1, startTime: 35.2, endTime: 35.7, confidence: 0.9),
            TokenTiming(token: "▁is", tokenId: -1, startTime: 35.7, endTime: 36.0, confidence: 0.9),
            TokenTiming(token: "▁Friday.", tokenId: -1, startTime: 36.0, endTime: 37.0, confidence: 0.9)
        ]
        let text = "We discussed the roadmap. the launch is Friday."
        let covered = CohereTranscribe2Engine.coveredTimings(text, timings: timings, audioDuration: 40.0)

        XCTAssertEqual(covered.timings.count, 8)
        XCTAssertEqual(covered.interpolatedIndices, Set([0, 1, 2, 3]))
        XCTAssertEqual(covered.timings[4].startTime, 35.0, accuracy: 0.001)
        XCTAssertLessThanOrEqual(covered.timings[3].endTime, 35.001)

        // CJK per-character timings pass through unchanged.
        let cjkTimings = [
            TokenTiming(token: "▁日", tokenId: -1, startTime: 0.1, endTime: 0.2, confidence: 0.9),
            TokenTiming(token: "▁本", tokenId: -1, startTime: 0.2, endTime: 0.3, confidence: 0.9),
            TokenTiming(token: "▁語", tokenId: -1, startTime: 0.3, endTime: 0.4, confidence: 0.9)
        ]
        let cjk = CohereTranscribe2Engine.coveredTimings("日本語", timings: cjkTimings, audioDuration: 1.0)
        XCTAssertEqual(cjk.timings.count, 3)
        XCTAssertTrue(cjk.interpolatedIndices.isEmpty)

        // Large transcript with small untimed prefix stays fast within banded DP cap.
        let untimedPrefix = (0..<10).map { "pre\($0)" }
        let timedWords = (0..<4_000).map { "w\($0)" }
        let largeTimings = timedWords.enumerated().map { idx, word in
            TokenTiming(
                token: "▁" + word,
                tokenId: -1,
                startTime: 10.0 + Double(idx) * 0.1,
                endTime: 10.0 + Double(idx + 1) * 0.1,
                confidence: 0.9)
        }
        let large = CohereTranscribe2Engine.coveredTimings(
            (untimedPrefix + timedWords).joined(separator: " "),
            timings: largeTimings,
            audioDuration: 500.0)
        XCTAssertEqual(large.timings.count, 4_010)
        XCTAssertEqual(large.interpolatedIndices, Set(0..<10))
    }
}
