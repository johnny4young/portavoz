import CoreML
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

    func testFailureSurfacesWhenTheRetryFindsNothing() async {
        do {
            _ = try await Self.decode(sequential: { [] }) { throw ChunkFailure() }
            XCTFail("a failed decode must not look like an empty transcript")
        } catch {
            XCTAssertTrue(error is ChunkFailure)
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

    func testLastAttemptStillRejectsAnUncertainFirstToken() async throws {
        let base = RecordingTextDecoder()
        let decoder = WindowScoringTextDecoder(
            base, firstTokenLogProbThreshold: WhisperEngine.firstTokenLogProbThreshold)
        // WhisperKit clears the threshold for the last temperature.
        var lastAttempt = WhisperEngine.decodingOptions(
            for: TranscriptionHints(), promptTokens: nil, wordTimestamps: false)
        lastAttempt.firstTokenLogProbThreshold = nil

        _ = try await decoder.decodeText(
            from: MLMultiArray(shape: [1], dataType: .float16), using: StubInputs(),
            sampler: GreedyTokenSampler(temperature: 1, eotToken: Self.endToken, decodingOptions: lastAttempt),
            options: lastAttempt, callback: nil)

        XCTAssertEqual(base.thresholds, [-1.5])
    }

    func testBriefWindowKeepsGreedyRepliesAndDropsFallbackGuesses() {
        func texts(temperature: Float, seek: Int = 0, samples: Int) -> [String] {
            let segment = TranscriptionSegment(
                seek: seek, start: 0, end: 0.5, text: "Yes.", temperature: temperature, avgLogprob: -0.05)
            return WhisperEngine.buildSegments(
                from: [TranscriptionResult(
                    text: "", segments: [segment], language: "en", timings: TranscriptionTimings())],
                meetingID: MeetingID(), channel: .system, language: "en", audioSampleCount: samples
            ).map(\.text)
        }
        let rate = WhisperKit.sampleRate
        XCTAssertEqual(texts(temperature: 0, samples: rate * 9 / 10), ["Yes."])
        XCTAssertEqual(texts(temperature: 0.2, samples: rate * 9 / 10), [])
        XCTAssertEqual(texts(temperature: 0.2, samples: rate), [])
        XCTAssertEqual(texts(temperature: 0.2, samples: rate * 3 / 2), ["Yes."])
        // The last second of a whole file counts from its own window.
        XCTAssertEqual(texts(temperature: 0.2, seek: rate * 30, samples: rate * 61 / 2), [])
        XCTAssertEqual(texts(temperature: 0.2, seek: rate * 30, samples: rate * 40), ["Yes."])
    }

    func testBriefWindowDropsUncertainGreedyTextButKeepsShortReplies() {
        func texts(_ text: String, sampled: [Float], samples: Int = WhisperKit.sampleRate / 2) -> [String] {
            let window = Self.rescore(Self.window(sampled: sampled, end: -0.05))
            XCTAssertNil(window.fallback)
            let segment = TranscriptionSegment(
                start: 0, end: 0.5, text: "<|0.00|>\(text)<|0.50|>", tokenLogProbs: window.tokenLogProbs,
                temperature: 0, avgLogprob: window.avgLogProb)
            return WhisperEngine.buildSegments(
                from: [TranscriptionResult(
                    text: "", segments: [segment], language: "en", timings: TranscriptionTimings())],
                meetingID: MeetingID(), channel: .system, language: "en", audioSampleCount: samples
            ).map(\.text)
        }
        // Scores 0.64 with the prompt counted, 0.41 over its own tokens.
        let click: [Float] = [-1.4, -1, -1.1]
        XCTAssertEqual(texts("you.", sampled: click), [])
        XCTAssertEqual(texts("you.", sampled: click, samples: WhisperKit.sampleRate * 3 / 2), ["you."])
        for reply in ["Sí.", "No.", "Ok."] {
            XCTAssertEqual(texts(reply, sampled: click), [reply])
        }
        XCTAssertEqual(texts("Tuesday.", sampled: [-0.6, -0.2, -0.7]), ["Tuesday."])
    }
}

private final class StubInputs: DecodingInputsType {
    var initialPrompt: [Int] = []
    var inputIds = MLMultiArray()
    var cacheLength = MLMultiArray()
    func reset(maxTokenContext: Int) {}
}

private final class RecordingTextDecoder: TextDecoding {
    var thresholds: [Float?] = []
    var tokenizer: WhisperTokenizer?
    var isModelMultilingual = true
    var logitsFilters: [any LogitsFiltering]?
    let supportsWordTimestamps = false
    let logitsSize: Int? = nil
    let kvCacheEmbedDim: Int? = nil
    let kvCacheMaxSequenceLength: Int? = nil
    let windowSize: Int? = nil
    let embedSize: Int? = nil

    func predictLogits(_ inputs: any TextDecoderInputType) async throws -> TextDecoderOutputType? { nil }

    func decodeText(
        from encoderOutput: any AudioEncoderOutputType,
        using decoderInputs: any DecodingInputsType,
        sampler tokenSampler: TokenSampling,
        options decoderOptions: DecodingOptions,
        callback: TranscriptionCallback?
    ) async throws -> DecodingResult {
        thresholds.append(decoderOptions.firstTokenLogProbThreshold)
        return .emptyResults
    }

    func detectLanguage(
        from encoderOutput: any AudioEncoderOutputType,
        using decoderInputs: any DecodingInputsType,
        sampler tokenSampler: TokenSampling,
        options: DecodingOptions,
        temperature: FloatType
    ) async throws -> DecodingResult { .emptyResults }
}
