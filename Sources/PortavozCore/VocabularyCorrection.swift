import Foundation

/// A user-confirmed misheard word or short phrase paired with its preferred spelling.
/// Only saved when the user explicitly opts in while correcting a transcript line.
public struct VocabularyCorrection: Codable, Equatable, Hashable, Identifiable, Sendable {
    public let wrong: String
    public let right: String

    public var id: String { wrong.lowercased() }

    public init(wrong: String, right: String) {
        self.wrong = wrong.trimmingCharacters(in: .whitespacesAndNewlines)
        self.right = right.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// Pure, word-boundary-safe engine for extracting, storing, and applying
/// opt-in learned vocabulary corrections (`wrong → right`).
public enum VocabularyCorrectionEngine {
    public static let maxStoredCorrections = 200
    private static let maxPhraseWords = 3
    private static let maxPhraseLength = 48

    private static let stopwords: Set<String> = [
        "a", "an", "and", "are", "as", "at", "be", "by", "de", "del", "el", "en",
        "es", "for", "from", "in", "is", "it", "la", "las", "lo", "los", "of",
        "on", "or", "para", "por", "que", "se", "si", "su", "the", "to", "un",
        "una", "y"
    ]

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
        while prefix < minCount, origTokens[prefix] == corrTokens[prefix] {
            prefix += 1
        }

        var suffix = 0
        while suffix < minCount - prefix,
              origTokens[origTokens.count - 1 - suffix] == corrTokens[corrTokens.count - 1 - suffix] {
            suffix += 1
        }

        let origMid = Array(origTokens[prefix..<(origTokens.count - suffix)])
        let corrMid = Array(corrTokens[prefix..<(corrTokens.count - suffix)])
        guard (1...maxPhraseWords).contains(origMid.count),
              (1...maxPhraseWords).contains(corrMid.count)
        else { return nil }

        let wrong = origMid.joined(separator: " ")
        let right = corrMid.joined(separator: " ")
        guard isValidPair(wrong: wrong, right: right) else { return nil }
        return VocabularyCorrection(wrong: wrong, right: right)
    }

    /// Applies saved corrections in one single pass using Unicode word boundaries
    /// (longest phrases first), so replacements never corrupt substrings or cascade.
    public static func apply(
        _ corrections: [VocabularyCorrection],
        to text: String
    ) -> String {
        guard !text.isEmpty else { return text }
        let usable = sanitized(corrections)
            .sorted { lhs, rhs in
                lhs.wrong.count != rhs.wrong.count
                    ? lhs.wrong.count > rhs.wrong.count
                    : lhs.wrong.lowercased() < rhs.wrong.lowercased()
            }
        guard !usable.isEmpty else { return text }

        let lookup = Dictionary(
            usable.map { ($0.wrong.lowercased(), $0.right) },
            uniquingKeysWith: { first, _ in first })
        let alternation = usable
            .map { NSRegularExpression.escapedPattern(for: $0.wrong) }
            .joined(separator: "|")
        let pattern = #"(?<![\p{L}\p{N}_])(?:"# + alternation + #")(?![\p{L}\p{N}_])"#
        guard let regex = try? NSRegularExpression(
            pattern: pattern,
            options: [.caseInsensitive, .useUnicodeWordBoundaries]
        ) else { return text }

        let nsText = text as NSString
        let matches = regex.matches(in: text, range: NSRange(location: 0, length: nsText.length))
        guard !matches.isEmpty else { return text }

        let mutable = NSMutableString(string: text)
        for match in matches.reversed() {
            let matched = nsText.substring(with: match.range)
            if let replacement = lookup[matched.lowercased()], replacement != matched {
                mutable.replaceCharacters(in: match.range, with: replacement)
            }
        }
        return mutable as String
    }

    public static func apply(
        _ corrections: [VocabularyCorrection],
        to segments: [TranscriptSegment]
    ) -> [TranscriptSegment] {
        guard !corrections.isEmpty else { return segments }
        return segments.map { segment in
            let updatedText = apply(corrections, to: segment.text)
            guard updatedText != segment.text else { return segment }
            var copy = segment
            copy.text = updatedText
            return copy
        }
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

    public static func adding(
        _ correction: VocabularyCorrection,
        to existing: [VocabularyCorrection],
        limit: Int = maxStoredCorrections
    ) -> [VocabularyCorrection] {
        guard isValidPair(wrong: correction.wrong, right: correction.right) else {
            return sanitized(existing)
        }
        var updated = sanitized(existing).filter { $0.id != correction.id }
        updated.append(correction)
        if updated.count > limit {
            updated = Array(updated.suffix(limit))
        }
        return updated
    }

    public static func removing(
        id: String,
        from existing: [VocabularyCorrection]
    ) -> [VocabularyCorrection] {
        let key = id.lowercased()
        return sanitized(existing).filter { $0.id != key }
    }

    public static func encode(_ corrections: [VocabularyCorrection]) -> String {
        let cleaned = sanitized(corrections)
        guard !cleaned.isEmpty,
              let data = try? JSONEncoder().encode(cleaned),
              let string = String(data: data, encoding: .utf8)
        else { return "" }
        return string
    }

    public static func decode(_ raw: String) -> [VocabularyCorrection] {
        guard !raw.isEmpty,
              let data = raw.data(using: .utf8),
              let decoded = try? JSONDecoder().decode([VocabularyCorrection].self, from: data)
        else { return [] }
        return sanitized(decoded)
    }

    private static func sanitized(_ corrections: [VocabularyCorrection]) -> [VocabularyCorrection] {
        var seen = Set<String>()
        var kept: [VocabularyCorrection] = []
        for item in corrections.reversed() {
            let normalized = VocabularyCorrection(wrong: item.wrong, right: item.right)
            guard isValidPair(wrong: normalized.wrong, right: normalized.right),
                  seen.insert(normalized.id).inserted
            else { continue }
            kept.append(normalized)
        }
        return Array(kept.reversed().suffix(maxStoredCorrections))
    }

    private static func isValidPair(wrong: String, right: String) -> Bool {
        guard wrong != right,
              wrong.count >= 2, right.count >= 2,
              wrong.count <= maxPhraseLength, right.count <= maxPhraseLength,
              wrong.contains(where: { $0.isLetter || $0.isNumber }),
              right.contains(where: { $0.isLetter || $0.isNumber })
        else { return false }
        let wrongLower = wrong.lowercased()
        if stopwords.contains(wrongLower) { return false }
        return true
    }

    private static func tokenize(_ text: String) -> [String] {
        text.split(whereSeparator: \.isWhitespace).compactMap { raw in
            let trimmed = String(raw
                .drop(while: { !$0.isLetter && !$0.isNumber })
                .reversed()
                .drop(while: { !$0.isLetter && !$0.isNumber })
                .reversed())
            return trimmed.isEmpty ? nil : trimmed
        }
    }
}
