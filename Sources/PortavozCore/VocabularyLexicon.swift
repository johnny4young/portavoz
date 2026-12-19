import Foundation
import NaturalLanguage

/// Reports whether a word exists in English or Spanish dictionaries, or `nil`
/// when that language embedding is unavailable on the host.
public struct VocabularyLexicon: Sendable {
    let contains: @Sendable (_ word: String, _ spanish: Bool) -> Bool?

    public init(contains: @escaping @Sendable (_ word: String, _ spanish: Bool) -> Bool?) {
        self.contains = contains
    }

    public static let system = Self { word, spanish in
        NLEmbedding.wordEmbedding(for: spanish ? .spanish : .english)?.contains(word)
    }
}
