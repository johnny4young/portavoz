import Foundation

/// A user-confirmed misheard word or short phrase paired with its preferred spelling.
/// Only saved when the user explicitly opts in while correcting a transcript line.
public struct VocabularyCorrection: Codable, Equatable, Hashable, Identifiable, Sendable {
    public let wrong: String
    public let right: String
    /// Primary language subtag the rule was learned in. `nil` (including every
    /// rule saved before languages were recorded) applies to any transcript.
    public let language: String?

    public var id: String { VocabularyCorrectionEngine.key(wrong) }

    public init(wrong: String, right: String, language: String? = nil) {
        self.wrong = VocabularyCorrectionEngine.normalizedPhrase(wrong)
        self.right = VocabularyCorrectionEngine.normalizedPhrase(right)
        self.language = LanguageCode(language)?.identifier
    }

    public func scoped(to language: String?) -> VocabularyCorrection {
        VocabularyCorrection(wrong: wrong, right: right, language: language)
    }
}

/// Pure, word-boundary-safe engine for extracting, storing, and applying
/// opt-in learned vocabulary corrections (`wrong → right`).
public enum VocabularyCorrectionEngine {
    public static let maxStoredCorrections = 200
    static let maxPhraseWords = 3
    static let maxPhraseLength = 48
    /// Shorter all-lowercase words are too likely to be ordinary vocabulary.
    static let minimumPlainWordLength = 4

    /// Extracts a single safe `wrong → right` candidate when a transcript edit
    /// replaced one word or short phrase (1–3 words) without rewriting the line.
    public static func extractCandidate(
        original: String,
        corrected: String
    ) -> VocabularyCorrection? {
        let origTokens = tokenize(original)
        let corrTokens = tokenize(corrected)
        guard !origTokens.isEmpty, !corrTokens.isEmpty else { return nil }

        var prefix = 0
        let minCount = min(origTokens.count, corrTokens.count)
        while prefix < minCount, origTokens[prefix].text == corrTokens[prefix].text {
            prefix += 1
        }

        var suffix = 0
        while suffix < minCount - prefix,
              origTokens[origTokens.count - 1 - suffix].text
                == corrTokens[corrTokens.count - 1 - suffix].text {
            suffix += 1
        }

        let origMid = Array(origTokens[prefix..<(origTokens.count - suffix)])
        let corrMid = Array(corrTokens[prefix..<(corrTokens.count - suffix)])
        guard (1...maxPhraseWords).contains(origMid.count),
              (1...maxPhraseWords).contains(corrMid.count)
        else { return nil }

        let candidate = VocabularyCorrection(
            wrong: origMid.map(\.text).joined(separator: " "),
            right: corrMid.map(\.text).joined(separator: " "))
        // A capital is only ambiguous at a sentence start; mid-sentence it marks a name.
        let isProperNoun = !origMid[0].startsSentence
            && origMid[0].text.first?.isUppercase == true
        return isLearnable(candidate, isProperNoun: isProperNoun) ? candidate : nil
    }

    /// Applies saved corrections in one pass. Prefer a prepared
    /// `VocabularyCorrectionMatcher` when correcting more than one text.
    public static func apply(
        _ corrections: [VocabularyCorrection],
        to text: String,
        language: String? = nil
    ) -> String {
        VocabularyCorrectionMatcher(corrections).apply(to: text, language: language)
    }

    public static func mergedVocabulary(
        base: [String],
        corrections: [VocabularyCorrection]
    ) -> [String] {
        var result: [String] = []
        var seen = Set<String>()
        for term in base + corrections.map(\.right) {
            let trimmed = term.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, seen.insert(trimmed.lowercased()).inserted else { continue }
            result.append(trimmed)
        }
        return result
    }

    /// Adds a candidate already vetted by `extractCandidate`; only structural
    /// checks run here. The newest decision wins: a rule for the same
    /// misheard form or for the new preferred form is dropped, and `X → wrong`
    /// collapses to `X → right`, so no rule's output feeds another rule.
    public static func adding(
        _ correction: VocabularyCorrection,
        to existing: [VocabularyCorrection],
        limit: Int = maxStoredCorrections
    ) -> [VocabularyCorrection] {
        let current = sanitized(existing)
        guard isStructurallyValid(correction) else { return current }
        return Array(inserting(correction, into: current).suffix(max(limit, 0)))
    }

    public static func removing(
        id: String,
        from existing: [VocabularyCorrection]
    ) -> [VocabularyCorrection] {
        let target = key(id)
        return sanitized(existing).filter { $0.id != target }
    }

    public static func encode(_ corrections: [VocabularyCorrection]) -> String {
        let cleaned = sanitized(corrections)
        guard !cleaned.isEmpty,
              let data = try? JSONEncoder().encode(cleaned),
              let string = String(data: data, encoding: .utf8)
        else { return "" }
        return string
    }

    /// Unreadable entries are skipped individually, so one damaged rule
    /// never discards the rest of the list.
    public static func decode(_ raw: String) -> [VocabularyCorrection] {
        guard !raw.isEmpty,
              let data = raw.data(using: .utf8),
              let decoded = try? JSONDecoder().decode([LossyCorrection].self, from: data)
        else { return [] }
        return sanitized(decoded.compactMap(\.value))
    }

    static func key(_ phrase: String) -> String {
        normalizedPhrase(phrase).lowercased()
    }

    static func normalizedPhrase(_ phrase: String) -> String {
        phrase
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
            .precomposedStringWithCanonicalMapping
    }

    static func sanitized(_ corrections: [VocabularyCorrection]) -> [VocabularyCorrection] {
        let valid = corrections
            .map { VocabularyCorrection(wrong: $0.wrong, right: $0.right, language: $0.language) }
            .filter(isStructurallyValid)
        // A stored list already satisfies the insertion rules; replaying it
        // costs a quadratic pass on every load, so only repair lists that need it.
        let wrongKeys = Set(valid.map { $0.wrong.lowercased() })
        let consistent = wrongKeys.count == valid.count && valid.allSatisfy { rule in
            let right = rule.right.lowercased()
            return right == rule.wrong.lowercased() || !wrongKeys.contains(right)
        }
        let kept = consistent
            ? valid
            : valid.reduce(into: []) { rules, rule in rules = inserting(rule, into: rules) }
        return Array(kept.suffix(maxStoredCorrections))
    }

    private static func inserting(
        _ correction: VocabularyCorrection,
        into rules: [VocabularyCorrection]
    ) -> [VocabularyCorrection] {
        // Every caller passes initializer-normalized rules, so lowercasing is the key.
        let wrongKey = correction.wrong.lowercased()
        let rightKey = correction.right.lowercased()
        var inserted = correction
        var result: [VocabularyCorrection] = []
        for rule in rules {
            let ruleWrong = rule.wrong.lowercased()
            if ruleWrong == wrongKey, rule.right == correction.right,
               rule.language != correction.language {
                // The same fix taught in another language applies everywhere.
                inserted = correction.scoped(to: nil)
            }
            if ruleWrong == wrongKey || ruleWrong == rightKey { continue }
            if rule.right.lowercased() == wrongKey {
                let collapsed = VocabularyCorrection(
                    wrong: rule.wrong, right: correction.right, language: rule.language)
                if isStructurallyValid(collapsed) { result.append(collapsed) }
                continue
            }
            result.append(rule)
        }
        result.append(inserted)
        return result
    }

    private struct LossyCorrection: Decodable {
        let value: VocabularyCorrection?

        init(from decoder: any Decoder) throws {
            value = try? VocabularyCorrection(from: decoder)
        }
    }
}
