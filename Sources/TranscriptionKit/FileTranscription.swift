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

    /// Applies explicit learned/alias rules and 0-shot deterministic vocabulary
    /// normalization off the main actor, keeping `rawText` only on segments
    /// whose text changed. `text` stays the engine's raw output.
    @concurrent
    public func applyingLearnedCorrections(
        _ corrections: [VocabularyCorrection],
        glossary: [GlossaryEntry] = [],
        lexicon: VocabularyLexicon = .system
    ) async -> FileTranscription {
        let updated = VocabularyNormalizer.apply(
            glossary: glossary,
            corrections: corrections,
            to: segments,
            lexicon: lexicon)
        return FileTranscription(
            text: text,
            segments: updated,
            audioDuration: audioDuration,
            processingTime: processingTime,
            detectedSpeechSeconds: detectedSpeechSeconds)
    }
}

extension VocabularyNormalizer {
    /// Applies explicit learned/alias pairs plus 0-shot normalization across a
    /// transcript's segments, falling back to the homogeneous language when a
    /// segment has none. Preserves the earliest `rawText` on modified segments.
    public static func apply(
        glossary: [GlossaryEntry],
        corrections: [VocabularyCorrection],
        to segments: [TranscriptSegment],
        lexicon: VocabularyLexicon = .system
    ) -> [TranscriptSegment] {
        let explicitRules = corrections + GlossaryStore.aliasCorrections(from: glossary)
        let matcher = VocabularyCorrectionMatcher(explicitRules)
        guard !matcher.isEmpty || !glossary.isEmpty else { return segments }
        let fallback = matcher.hasLanguageScopedRules
            ? SpokenLanguageDetector.homogeneousLanguage(in: segments)
            : nil
        let explicitTargets = Set(explicitRules.map {
            $0.right.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
        })
        let terms = GlossaryStore.plainTerms(glossary)
        return segments.map { segment in
            let afterExplicit = matcher.apply(
                to: segment.text,
                language: segment.language ?? fallback)
            let normalized = terms.isEmpty
                ? afterExplicit
                : applying(
                    terms,
                    to: afterExplicit,
                    claimed: { span in
                        let key = span.folding(
                            options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
                        return explicitTargets.contains(key)
                    },
                    lexicon: lexicon)
            guard normalized != segment.text else { return segment }
            var copy = segment
            copy.rawText = copy.rawText ?? segment.text
            copy.text = normalized
            return copy
        }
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
