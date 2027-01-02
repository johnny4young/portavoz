import Foundation
import PortavozCore
import WhisperKit
import XCTest

@testable import TranscriptionKit

final class WhisperDecodeRecoveryTests: XCTestCase {
    private struct ChunkFailure: Error {}

    private static func speech(seconds: TimeInterval) -> [TranscriptSegment] {
        [TranscriptSegment(
            meetingID: MeetingID(), channel: .system, text: "Real speech.",
            startTime: 0, endTime: seconds, isFinal: true)]
    }

    private static func decode(
        duration: TimeInterval = 300,
        audible: Bool = true,
        sequential: () async throws -> [TranscriptSegment],
        chunked: () async throws -> [TranscriptSegment]
    ) async throws -> [TranscriptSegment] {
        try await WhisperEngine.retryingSparseDecode(
            fileDuration: duration, hasAudibleSignal: { audible },
            chunked: chunked, sequential: sequential)
    }

    func testEveryChunkFailingStillRetriesSequentially() async throws {
        let result = try await Self.decode(sequential: { Self.speech(seconds: 200) }) { throw ChunkFailure() }
        XCTAssertEqual(WhisperEngine.coverage(of: result), 200)
    }

    func testFailureSurfacesWhenTheRetryDoesNotApply() async {
        for (duration, audible) in [(40.0, true), (300.0, false)] {
            do {
                _ = try await Self.decode(
                    duration: duration, audible: audible,
                    sequential: { XCTFail("must not retry"); return [] },
                    chunked: { throw ChunkFailure() })
                XCTFail("a failed decode must not look like an empty transcript")
            } catch {
                XCTAssertTrue(error is ChunkFailure)
            }
        }
    }

    func testSparseDecodeRetriesAndKeepsTheBetterCoverage() async throws {
        let better = try await Self.decode(sequential: { Self.speech(seconds: 200) }) { Self.speech(seconds: 5) }
        XCTAssertEqual(WhisperEngine.coverage(of: better), 200)
        let worse = try await Self.decode(sequential: { [] }) { Self.speech(seconds: 5) }
        XCTAssertEqual(WhisperEngine.coverage(of: worse), 5)
        let healthy = try await Self.decode(
            sequential: { XCTFail("must not retry"); return [] },
            chunked: { Self.speech(seconds: 250) })
        XCTAssertEqual(WhisperEngine.coverage(of: healthy), 250)
    }

    func testCancellationErrorNeverRetries() async {
        do {
            _ = try await Self.decode(
                sequential: { XCTFail("must not retry"); return [] },
                chunked: { throw CancellationError() })
            XCTFail("expected cancellation")
        } catch {
            XCTAssertTrue(error is CancellationError)
        }
    }

    func testCancelledTaskNeverRetriesOnPartialResultsOrAnotherChunksError() async {
        for failing in [false, true] {
            let task = Task {
                try await Self.decode(
                    sequential: { XCTFail("must not retry"); return [] },
                    chunked: {
                        withUnsafeCurrentTask { $0?.cancel() }
                        if failing { throw ChunkFailure() }
                        return Self.speech(seconds: 250)
                    })
            }
            do {
                _ = try await task.value
                XCTFail("expected cancellation")
            } catch {
                XCTAssertTrue(error is CancellationError)
            }
        }
    }

    func testDecodingOptionsPinTheDefaultsThatDecideWhichSpeechSurvives() {
        let options = WhisperEngine.decodingOptions(
            for: TranscriptionHints(), promptTokens: nil, wordTimestamps: false)
        XCTAssertNil(options.maxInitialTimestamp)
        XCTAssertNil(options.noSpeechThreshold)
        XCTAssertEqual(options.firstTokenLogProbThreshold, -1.5)
        XCTAssertEqual(options.logProbThreshold, -1)
        XCTAssertEqual(options.chunkingStrategy, .vad)
        XCTAssertEqual(options.concurrentWorkerCount, 1)
    }

    private static let endToken = 50257

    /// Four prompt tokens, the sampled ones, then the end of text.
    private static func window(
        sampled: [Float], end: Float, fallback: DecodingFallback? = nil
    ) -> DecodingResult {
        var result = DecodingResult.emptyResults
        result.tokenLogProbs = [[50258: 0], [50259: 0], [50360: 0], [50365: 0]]
            + sampled.enumerated().map { [$0.offset: $0.element] } + [[endToken: end]]
        result.avgLogProb = (sampled.reduce(0, +) + end) / Float(sampled.count + 1)
        result.compressionRatio = 1
        result.fallback = fallback
        return result
    }

    private static func rescore(_ result: DecodingResult) -> DecodingResult {
        WindowScoringTextDecoder.rescored(
            result, endToken: endToken,
            options: WhisperEngine.decodingOptions(
                for: TranscriptionHints(), promptTokens: nil, wordTimestamps: false))
    }

    func testShortQuietPhraseKeepsItsFirstDecodeAndConfidence() {
        let quiet = Self.window(
            sampled: [-1.3, -1.3, -1.4], end: -2,
            fallback: DecodingFallback(needsFallback: true, fallbackReason: "logProbThreshold"))
        XCTAssertLessThan(quiet.avgLogProb, -1)

        let rescored = Self.rescore(quiet)

        XCTAssertNil(rescored.fallback)
        XCTAssertEqual(rescored.avgLogProb, -0.5, accuracy: 1e-5)
        XCTAssertFalse(TranscriptNoiseFilter.isLikelyNoise(
            text: "Fix login.", confidence: Double(exp(rescored.avgLogProb))))
    }

    func testUnreliableWindowsStillFallBack() {
        let guessed = Self.rescore(Self.window(sampled: Array(repeating: -2, count: 20), end: 0))
        XCTAssertEqual(guessed.fallback?.fallbackReason, "logProbThreshold")

        let firstToken = DecodingFallback(needsFallback: true, fallbackReason: "firstTokenLogProbThreshold")
        let rejected = Self.rescore(Self.window(sampled: [], end: 0, fallback: firstToken))
        XCTAssertEqual(rejected.fallback?.fallbackReason, "firstTokenLogProbThreshold")
        XCTAssertEqual(rejected.fallback?.needsFallback, true)
    }
}
