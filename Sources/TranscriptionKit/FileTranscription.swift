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

    /// Applies opt-in learned vocabulary corrections (`wrong → right`) to
    /// both full text and segment texts without altering timestamps or metadata.
    public func applying(_ corrections: [VocabularyCorrection]) -> FileTranscription {
        guard !corrections.isEmpty else { return self }
        return FileTranscription(
            text: VocabularyCorrectionEngine.apply(corrections, to: text),
            segments: VocabularyCorrectionEngine.apply(corrections, to: segments),
            audioDuration: audioDuration,
            processingTime: processingTime,
            detectedSpeechSeconds: detectedSpeechSeconds)
    }
}
