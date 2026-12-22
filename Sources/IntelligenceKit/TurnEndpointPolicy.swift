import Foundation
import PortavozCore

/// D138: the deterministic end-of-turn endpointer.
///
/// Closing a caption row is delta-driven — a row closes only when the NEXT
/// Parakeet delta appends a new one. Silence therefore never closes a row,
/// and a question followed by silence would never produce an Apuntador card
/// during the meeting: the one moment the prompter is most needed is the one
/// moment it structurally cannot act. This policy decides when the still-open
/// remote row may be treated as a finished turn so detection can run early.
///
/// Deterministic by design. The semantic end-of-turn model this stage was
/// researched around (pipecat smart-turn v3: 8.7 MB, BSD-2, ~12 ms, 23
/// languages) ships ONNX-only today, so adopting it means either an
/// onnxruntime dependency or a self-hosted CoreML conversion — neither is
/// worth it while this heuristic covers the transcribable cases. The model's
/// slot and revisit trigger live in GAPS.
public enum TurnEndpointPolicy {
    /// Seconds without a new Parakeet delta before the open remote row is
    /// treated as a finished turn. The live window's worst-case structural
    /// latency is 1.4 s (1.0 s chunk + 0.4 s right context), so 2.0 s of
    /// delta silence implies the speaker actually stopped ≥ 0.6 s ago — the
    /// same sentence pause that would have closed the row had anyone kept
    /// talking (`CaptionCoalescer.systemSentencePauseSeconds`).
    public static let silenceSeconds: TimeInterval = 2.0

    /// Whether the open row is worth a speculative detection once the
    /// deadline fires. Mirrors the real-close gates exactly — remote
    /// channel, not noise, and enough material for calibrated admission. The
    /// 20 KB bundled classifier now owns question shape; making the old lexical
    /// heuristic a hard gate would lose punctuation-free noisy ASR.
    public static func isTurnEndCandidate(
        channel: AudioChannel,
        text: String,
        confidence: Double?,
        ownerName: String?
    ) -> Bool {
        guard channel == .system else { return false }
        guard !TranscriptNoiseFilter.isLikelyNoise(text: text, confidence: confidence)
        else { return false }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.count >= 12
            || ownerName.map { QuestionHeuristic.mentions($0, in: trimmed) } == true
    }

    /// Stricter gate reserved for the 2-second speculative silence deadline so
    /// mid-sentence fragments never trigger live LLM inference while real row
    /// closes keep full recall for short punctuation-free questions.
    public static func isSpeculativeTurnEndCandidate(
        channel: AudioChannel,
        text: String,
        confidence: Double?,
        ownerName: String?
    ) -> Bool {
        guard isTurnEndCandidate(
            channel: channel,
            text: text,
            confidence: confidence,
            ownerName: ownerName)
        else { return false }

        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let endsWithQuestionMark = trimmed.hasSuffix("?")
        if !endsWithQuestionMark, endsWithDanglingFragment(trimmed) {
            return false
        }

        let wordCount = trimmed.split(whereSeparator: \.isWhitespace).count
        let mentionsOwner = ownerName.map { QuestionHeuristic.mentions($0, in: trimmed) } == true
        if mentionsOwner {
            return wordCount >= 3
        }
        if endsWithQuestionMark {
            return wordCount >= 4
        }
        return trimmed.count >= 24 && wordCount >= 5
    }

    private static let danglingTailWords: Set<String> = [
        // English dangling prepositions, conjunctions, articles, pronouns, auxiliaries
        "a", "about", "an", "and", "are", "at", "because", "but", "by", "can",
        "could", "for", "from", "he", "i", "if", "in", "into", "is", "it",
        "my", "of", "on", "or", "other", "our", "she", "should", "that", "the",
        "their", "these", "they", "this", "those", "to", "was", "we", "were",
        "when", "where", "which", "will", "with", "would", "you", "your",
        // Spanish dangling prepositions, conjunctions, articles, pronouns, auxiliaries
        "al", "con", "cuando", "cual", "de", "del", "donde", "el", "ellos",
        "en", "entre", "esta", "estas", "este", "estos", "hacia", "la", "las",
        "los", "mi", "nosotros", "o", "otra", "otro", "para", "pero", "podemos",
        "por", "porque", "puede", "puedo", "que", "si", "sin", "sobre", "su",
        "tu", "un", "una", "unas", "unos", "vamos", "voy", "y", "yo"
    ]

    private static func endsWithDanglingFragment(_ trimmed: String) -> Bool {
        let stripped = trimmed
            .trimmingCharacters(in: CharacterSet.punctuationCharacters.union(.whitespacesAndNewlines))
        guard let last = stripped.split(whereSeparator: \.isWhitespace).last else {
            return true
        }
        let folded = String(last)
            .folding(options: .diacriticInsensitive, locale: nil)
            .lowercased()
        return danglingTailWords.contains(folded)
    }

    /// One detection per (row, text length). The row stays OPEN after a
    /// speculative detection — presentation is untouched, and a late delta
    /// can still extend it. When the row later closes for real with the
    /// same text, re-detecting adds nothing; when the text grew, the
    /// candidate is genuinely new and detection must run again.
    public static func shouldDetect(
        after mark: SpeculativeTurnMark?,
        rowID: UUID,
        textCount: Int
    ) -> Bool {
        guard let mark, mark.rowID == rowID else { return true }
        return mark.textCount != textCount
    }
}

/// The receipt of one speculative detection: which row, at what text length.
public struct SpeculativeTurnMark: Equatable, Sendable {
    public let rowID: UUID
    public let textCount: Int

    public init(rowID: UUID, textCount: Int) {
        self.rowID = rowID
        self.textCount = textCount
    }
}
