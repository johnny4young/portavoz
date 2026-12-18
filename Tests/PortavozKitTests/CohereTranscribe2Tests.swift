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
}
