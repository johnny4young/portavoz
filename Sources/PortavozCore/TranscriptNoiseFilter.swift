import Foundation

/// Decides whether a transcript segment is likely non-speech noise rather than
/// real words. A far-field or barely-used microphone makes the model emit
/// stray single letters and low-confidence fragments ("R", "SR", "IT'NAKE
/// THINKE") when the user isn't really speaking — garbage that pollutes the
/// transcript, meeting health and chapters. Callers gate the microphone
/// channel on this so silence and room noise don't become text.
///
/// Tuned from field data (jul 2026): real quiet speech scored ≥ 0.6
/// confidence; the noise fragments scored ≤ 0.4.
public enum TranscriptNoiseFilter {
    /// Below this the model was mostly guessing.
    public static let confidenceFloor = 0.42
    /// Short replies survive below `confidenceFloor` but not below this, where
    /// replies hallucinated on silence score.
    public static let shortReplyFloor = 0.15

    private static let vowels = Set("aeiouy")
    private static let decimalDigits = CharacterSet.decimalDigits

    public static func isLikelyNoise(
        text: String, confidence: Double?, allowsTokenFragments: Bool = false
    ) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return true }
        let letters = trimmed.filter(\.isLetter)
        let digitCount = trimmed.unicodeScalars.reduce(into: 0) { count, scalar in
            if decimalDigits.contains(scalar) { count += 1 }
        }
        // Numeric replies ("50.", "2027.", "$1.500.000") carry few or no
        // letters; keep them at `confidenceFloor`, or with 2+ decimal digits
        // when confidence is missing, unless sound/music-decorated or a loop.
        let isSoundLike = TranscriptContentPolicy.isSoundAnnotation(trimmed)
            || TranscriptContentPolicy.containsMusicSymbol(trimmed)
        let keepsNumeric = digitCount > 0 && !isSoundLike && !isRepeatedDigitRun(trimmed) && (
            confidence.map { $0 >= confidenceFloor } ?? (digitCount >= 2)
        )
        // Phrase-shaped results cannot be a lone letter. A producer-owned
        // token can legitimately be "I", a digit, punctuation or a subword;
        // retain it only with the same confidence floor used below.
        if letters.count <= 1, !keepsNumeric,
            !(allowsTokenFragments && confidence.map({ $0 >= confidenceFloor }) == true) { return true }
        let words = trimmed.split(whereSeparator: \Character.isWhitespace)
        // Diacritic-fold so accented Spanish vowels count as vowels.
        let foldedLetters = String(letters)
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .lowercased()
        let hasVowel = foldedLetters.contains { vowels.contains($0) }
        // A short single token with no vowel is shape-junk only when the model
        // was unsure (or provided no score). High-confidence acronyms such as
        // "ML" and "HR" are real meeting vocabulary and must survive.
        let keepsShortReply = confidence.map { $0 >= shortReplyFloor } ?? true && isShortReply(words)
        if words.count == 1, letters.count <= 3, !hasVowel,
            confidence.map({ $0 < confidenceFloor }) ?? true, !keepsShortReply, !keepsNumeric { return true }
        // Confidence alone is only decisive for a FRAGMENT. A quiet but real
        // sentence can score below the floor; deleting the whole sentence is
        // much worse than keeping an uncertain transcription.
        if let confidence, confidence < confidenceFloor, words.count <= 3,
            !keepsShortReply { return true }
        return false
    }

    /// What engines loop on noise: one figure said three or more times, or a
    /// single digit six or more times.
    private static func isRepeatedDigitRun(_ text: String) -> Bool {
        let figures = text.unicodeScalars
            .split { !decimalDigits.contains($0) }
            .map { String($0) }
        if figures.count >= 3, Set(figures).count == 1 { return true }
        let digits = figures.joined()
        return digits.count >= 6 && Set(digits).count == 1
    }

    /// English and Spanish short replies carry decisions ("yes", "agreed") and
    /// can score below the floor. Thanks-phrases stay out: models hallucinate
    /// them on silence.
    private static let shortReplies: Set<String> = [
        "yes", "yeah", "yep", "yup", "no", "nope", "ok", "okay", "sure", "right",
        "exactly", "correct", "agreed", "absolutely", "definitely", "perfect",
        "alright", "all right", "got it", "of course", "sounds good", "makes sense",
        "for sure", "not yet", "uhhuh", "uh huh", "mmhmm", "mm hmm", "mmhm", "mm hm", "mhmm", "mhm",
        "si", "vale", "claro", "exacto", "exactamente", "correcto", "perfecto",
        "listo", "dale", "bueno", "aja", "okey", "entendido", "de acuerdo",
        "por supuesto", "esta bien", "todavia no", "aun no", "tal cual"
    ]

    public static func isShortReply(_ words: [Substring]) -> Bool {
        let tokens = words
            .map { $0.folding(options: .diacriticInsensitive, locale: nil).lowercased().filter(\.isLetter) }
            .filter { !$0.isEmpty }
        return !tokens.isEmpty && isCoveredByShortReplies(tokens[...])
    }

    private static func isCoveredByShortReplies(_ tokens: ArraySlice<String>) -> Bool {
        if tokens.isEmpty { return true }
        return (1...min(2, tokens.count)).contains { length in
            shortReplies.contains(tokens.prefix(length).joined(separator: " "))
                && isCoveredByShortReplies(tokens.dropFirst(length))
        }
    }
}
