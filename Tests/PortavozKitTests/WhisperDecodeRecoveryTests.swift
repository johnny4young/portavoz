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

    func testConfidenceKeepsTheScaleTheNoiseFloorWasTunedOn() throws {
        // Four prefill tokens plus six sampled ones, averaging -1 per sampled token.
        let window = [
            TranscriptionSegment(seek: 0, start: 0, end: 1, text: "Fix login.",
                                 tokens: Array(0..<7), avgLogprob: -1),
            TranscriptionSegment(seek: 0, start: 1, end: 2, text: "Then ship.",
                                 tokens: Array(7..<10), avgLogprob: -1),
        ]
        let result = TranscriptionResult(
            text: "", segments: window, language: "en", timings: TranscriptionTimings())
        let segments = WhisperEngine.buildSegments(
            from: [result], meetingID: MeetingID(), channel: .microphone, language: "en")

        XCTAssertEqual(segments.count, 2)
        for segment in segments {
            XCTAssertEqual(try XCTUnwrap(segment.confidence), exp(-0.6), accuracy: 1e-5)
            XCTAssertFalse(TranscriptNoiseFilter.isLikelyNoise(
                text: segment.text, confidence: segment.confidence))
        }
    }
}
