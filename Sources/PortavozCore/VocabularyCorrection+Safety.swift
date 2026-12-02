import Foundation

/// What may be learned, and how an edited line is split into comparable words.
extension VocabularyCorrectionEngine {
    /// Load-time check: rules saved by earlier versions stay unless they
    /// cannot work at all. The stricter learning rules apply to new candidates.
    static func isStructurallyValid(_ correction: VocabularyCorrection) -> Bool {
        let wrong = correction.wrong
        let right = correction.right
        guard wrong != right,
              (2...maxPhraseLength).contains(wrong.count),
              (2...maxPhraseLength).contains(right.count),
              wrong.contains(where: isWordCharacter),
              right.contains(where: isWordCharacter)
        else { return false }
        // `visual → Visual Studio` would re-expand its own output on every pass.
        return wrong.lowercased() == right.lowercased() || !containsWord(wrong, in: right)
    }

    /// A new candidate must look like a mishearing, not an everyday word.
    /// `isProperNoun` marks a misheard side capitalized mid-sentence, i.e. a name.
    static func isLearnable(_ correction: VocabularyCorrection, isProperNoun: Bool) -> Bool {
        guard isStructurallyValid(correction) else { return false }
        let wrong = correction.wrong
        let right = correction.right
        let wrongWords = wrong.split(separator: " ").map(String.init)
        guard wrongWords.count <= maxPhraseWords,
              right.split(separator: " ").count <= maxPhraseWords
        else { return false }
        guard !isProperNoun else { return true }
        guard !wrongWords.allSatisfy(isStopword) else { return false }
        // Only digits, symbols and inner capitals set a token apart; a capital
        // first letter may just start the sentence.
        guard !isDistinctive(wrong) else { return true }

        let sameLetters = wrong.lowercased() == right.lowercased()
        // Accent-only edits of an ordinary word change its meaning, not its spelling.
        if !sameLetters, fold(wrong) == fold(right) { return false }
        // Capitalizing ordinary words (mark → Mark) would rewrite every common use.
        if sameLetters, !hasInnerCapitals(right) { return false }
        // Short plain words are too often real words, unless the fix is an acronym.
        if wrongWords.count == 1, wrong.count < minimumPlainWordLength, !hasInnerCapitals(right) {
            return false
        }
        return true
    }

    struct Token {
        let text: String
        /// First word of the text, after a line break or sentence end, or opened by an inverted mark.
        let startsSentence: Bool
    }

    static func tokenize(_ text: String) -> [Token] {
        var tokens: [Token] = []
        var atSentenceStart = true
        var rest = Substring(text)
        while let start = rest.firstIndex(where: { !$0.isWhitespace }) {
            if rest[..<start].contains(where: \.isNewline) { atSentenceStart = true }
            let end = rest[start...].firstIndex(where: \.isWhitespace) ?? rest.endIndex
            let raw = rest[start..<end]
            rest = rest[end...]

            var token = raw
            if token.hasPrefix("..") { token = token.drop(while: { $0 == "." }) }
            let leading = token.prefix(while: leadingPunctuation.contains)
            token = token.dropFirst(leading.count)
            var trailing = Substring()
            while let last = token.last, trailingPunctuation.contains(last) {
                token = token.dropLast()
                trailing = raw[token.endIndex...]
            }
            let opensSentence = leading.contains { $0 == "\u{BF}" || $0 == "\u{A1}" }
            if token.contains(where: isWordCharacter) {
                tokens.append(Token(
                    text: String(token),
                    startsSentence: atSentenceStart || opensSentence))
                atSentenceStart = false
            }
            if trailing.contains(where: sentenceTerminators.contains) { atSentenceStart = true }
        }
        return tokens
    }

    static func isStopword(_ word: String) -> Bool {
        stopwords.contains(fold(word))
    }

    private static func isWordCharacter(_ character: Character) -> Bool {
        character.isLetter || character.isNumber
    }

    private static func isDistinctive(_ phrase: String) -> Bool {
        phrase.split(separator: " ").contains { word in
            word.contains { !$0.isLetter } || word.dropFirst().contains(where: \.isUppercase)
        }
    }

    /// Capitals after a word's first letter: `API`, `iOS`, `QVTL`.
    private static func hasInnerCapitals(_ phrase: String) -> Bool {
        phrase.split(separator: " ").contains { word in
            word.dropFirst().contains(where: \.isUppercase)
        }
    }

    private static func containsWord(_ phrase: String, in text: String) -> Bool {
        var searchRange = text.startIndex..<text.endIndex
        while let found = text.range(of: phrase, options: .caseInsensitive, range: searchRange) {
            let before = found.lowerBound == text.startIndex
                ? nil : text[text.index(before: found.lowerBound)]
            let after = found.upperBound == text.endIndex ? nil : text[found.upperBound]
            if !(before.map(isBoundaryBlocking) ?? false),
               !(after.map(isBoundaryBlocking) ?? false) {
                return true
            }
            searchRange = text.index(after: found.lowerBound)..<text.endIndex
        }
        return false
    }

    private static func isBoundaryBlocking(_ character: Character) -> Bool {
        character.isLetter || character.isNumber || character == "_"
    }

    private static func fold(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    }

    private static let sentenceTerminators: Set<Character> = [".", "?", "!", "…"]

    // Sentence punctuation only: `.NET`, `C#`, `C++` and `@handle` keep their symbols.
    private static let leadingPunctuation: Set<Character> = [
        "\u{BF}", "\u{A1}", "\"", "'", "(", "[", "{", "«", "“", "‘", "‹", "—", "–", "-", "…",
        ",", ";", ":", "!", "?", "*", "_"
    ]
    private static let trailingPunctuation: Set<Character> = [
        ".", ",", ";", ":", "!", "?", "\"", "'", ")", "]", "}", "»", "”", "’", "›",
        "—", "–", "-", "…", "*", "_"
    ]

    /// Folded (lowercase, no accents) common English and Spanish words.
    private static let stopwords: Set<String> = [
        // Spanish
        "a", "al", "algo", "alla", "alli", "ante", "antes", "aqui", "asi", "aun", "bien",
        "bueno", "cada", "casi", "como", "con", "cual", "cuando", "cuanto", "de", "del",
        "desde", "donde", "dos", "el", "ella", "ellas", "ello", "ellos", "en", "entonces",
        "entre", "era", "eres", "es", "esa", "esas", "ese", "eso", "esos", "esta", "estaba",
        "estan", "estar", "estas", "este", "esto", "estos", "estoy", "fue", "ha", "han",
        "hay", "hasta", "he", "hoy", "la", "las", "le", "les", "lo", "los", "mas", "me",
        "menos", "mi", "mia", "mio", "mis", "mucho", "muy", "nada", "ni", "no", "nos",
        "nosotros", "o", "otra", "otro", "para", "pero", "poco", "por", "porque", "pues",
        "que", "quien", "se", "sea", "ser", "si", "sin", "sobre", "solo", "son", "soy", "su",
        "sus", "tal", "tambien", "tan", "tanto", "te", "ti", "tiene", "todo", "todos", "tu",
        "tus", "un", "una", "unas", "uno", "unos", "usted", "va", "vale", "vamos", "y", "ya",
        "yo",
        // English
        "about", "after", "all", "also", "am", "an", "and", "any", "are", "as", "at", "be",
        "been", "but", "by", "can", "could", "did", "do", "does", "don't", "for", "from",
        "get", "got", "had", "has", "have", "he's", "her", "here", "him", "his", "how", "i",
        "i'm", "if", "in", "into", "is", "it", "it's", "its", "just", "let's", "like",
        "may", "might", "more", "much", "must", "my", "not", "now", "of", "off", "oh",
        "ok", "okay", "on", "one", "only", "or", "our", "out", "over", "really", "right",
        "she", "should", "so", "some", "than", "that", "that's", "the", "their", "them",
        "then", "there", "these", "they", "this", "those", "to", "too", "two", "up", "us",
        "very", "was", "we", "we're", "well", "were", "what", "when", "where", "which",
        "who", "why", "will", "with", "would", "yeah", "yes", "you", "you're", "your"
    ]
}
