import Foundation

/// What may be learned, and how an edited line is split into comparable words.
extension VocabularyCorrectionEngine {
    static func isValid(_ correction: VocabularyCorrection) -> Bool {
        let wrong = correction.wrong
        let right = correction.right
        guard wrong != right,
              (2...maxPhraseLength).contains(wrong.count),
              (2...maxPhraseLength).contains(right.count),
              wrong.contains(where: isWordCharacter),
              right.contains(where: isWordCharacter)
        else { return false }
        let wrongWords = wrong.split(separator: " ").map(String.init)
        guard wrongWords.count <= maxPhraseWords,
              right.split(separator: " ").count <= maxPhraseWords,
              !wrongWords.allSatisfy(isStopword)
        else { return false }
        guard isPlainLowercase(wrong) else { return true }

        if wrongWords.count == 1, wrong.count < minimumPlainWordLength { return false }
        let sameLetters = wrong.lowercased() == right.lowercased()
        // Accent-only edits of a lowercase word change its meaning, not its spelling.
        if !sameLetters, fold(wrong) == fold(right) { return false }
        // Capitalizing ordinary words (mark → Mark) would rewrite every common use.
        if sameLetters, hasOnlyWordInitialCapitals(right) { return false }
        return true
    }

    static func tokenize(_ text: String) -> [String] {
        text.split(whereSeparator: \.isWhitespace).compactMap { raw in
            var token = Substring(raw)
            if token.hasPrefix("..") { token = token.drop(while: { $0 == "." }) }
            token = token.drop(while: leadingPunctuation.contains)
            while let last = token.last, trailingPunctuation.contains(last) {
                token = token.dropLast()
            }
            return token.contains(where: isWordCharacter) ? String(token) : nil
        }
    }

    static func isStopword(_ word: String) -> Bool {
        stopwords.contains(fold(word))
    }

    private static func isWordCharacter(_ character: Character) -> Bool {
        character.isLetter || character.isNumber
    }

    private static func isPlainLowercase(_ phrase: String) -> Bool {
        phrase.allSatisfy { $0 == " " || ($0.isLetter && $0.isLowercase) }
    }

    private static func hasOnlyWordInitialCapitals(_ phrase: String) -> Bool {
        phrase.split(separator: " ").allSatisfy { word in
            !word.dropFirst().contains(where: \.isUppercase)
        }
    }

    private static func fold(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    }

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
