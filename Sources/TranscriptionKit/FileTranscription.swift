import Foundation
import PortavozCore

/// The result of transcribing a whole audio file — shared by every batch
/// engine (Parakeet for speed, Whisper for the final quality pass).
public struct FileTranscription: Sendable {
    public let text: String
    public let segments: [TranscriptSegment]
    public let audioDuration: TimeInterval
    public let processingTime: TimeInterval
    /// Seconds of speech a voice detector found before decoding; nil when the
    /// whole file was decoded without one.
    public let detectedSpeechSeconds: TimeInterval?

    public init(
        text: String,
        segments: [TranscriptSegment],
        audioDuration: TimeInterval,
        processingTime: TimeInterval,
        detectedSpeechSeconds: TimeInterval? = nil
    ) {
        self.text = text
        self.segments = segments
        self.audioDuration = audioDuration
        self.processingTime = processingTime
        self.detectedSpeechSeconds = detectedSpeechSeconds
    }

    /// How many times faster than real time (higher is faster).
    public var speedFactor: Double {
        processingTime > 0 ? audioDuration / processingTime : 0
    }

    /// Applies opt-in learned vocabulary corrections to the segments on the
    /// concurrent executor, never on a main-actor caller. `text` stays the
    /// engine's raw output: every caller of this method reads `segments`.
    @concurrent
    public func applyingLearnedCorrections(
        _ corrections: [VocabularyCorrection]
    ) async -> FileTranscription {
        let matcher = VocabularyCorrectionMatcher(corrections)
        guard !matcher.isEmpty else { return self }
        return FileTranscription(
            text: text,
            segments: matcher.applyDetectingLanguage(to: segments),
            audioDuration: audioDuration,
            processingTime: processingTime,
            detectedSpeechSeconds: detectedSpeechSeconds)
    }
}

extension VocabularyCorrectionMatcher {
    /// Untagged segments fall back to the transcript's homogeneous language,
    /// detected only when a rule is language-scoped.
    public func applyDetectingLanguage(to segments: [TranscriptSegment]) -> [TranscriptSegment] {
        guard !isEmpty else { return segments }
        let fallback = hasLanguageScopedRules
            ? SpokenLanguageDetector.homogeneousLanguage(in: segments)
            : nil
        return apply(to: segments, fallbackLanguage: fallback)
    }
}
