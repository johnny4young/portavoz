import Foundation

/// Learned corrections compiled once for a whole transcript run.
///
/// Each text is matched in a single pass, longest phrase first, so
/// replacements never corrupt substrings or cascade. A language-scoped rule
/// only applies to text in its language; text whose language is unknown
/// receives every rule.
public struct VocabularyCorrectionMatcher: Sendable {
    private let anyLanguage: CompiledRules?
    private let unscoped: CompiledRules?
    private let byLanguage: [String: CompiledRules]

    public let isEmpty: Bool
    public let hasLanguageScopedRules: Bool

    public init(_ corrections: [VocabularyCorrection]) {
        let rules = VocabularyCorrectionEngine.sanitized(corrections)
        let unscopedRules = rules.filter { $0.language == nil }
        let languages = Set(rules.compactMap(\.language))
        anyLanguage = CompiledRules(rules)
        unscoped = CompiledRules(unscopedRules)
        byLanguage = Dictionary(uniqueKeysWithValues: languages.compactMap { language in
            CompiledRules(rules.filter { $0.language == nil || $0.language == language })
                .map { (language, $0) }
        })
        isEmpty = rules.isEmpty
        hasLanguageScopedRules = !languages.isEmpty
    }

    public func apply(to text: String, language: String?) -> String {
        rules(for: language)?.apply(to: text) ?? text
    }

    /// A segment without its own language uses `fallbackLanguage`.
    public func apply(
        to segments: [TranscriptSegment],
        fallbackLanguage: String?
    ) -> [TranscriptSegment] {
        guard !isEmpty else { return segments }
        return segments.map { segment in
            let updated = apply(to: segment.text, language: segment.language ?? fallbackLanguage)
            guard updated != segment.text else { return segment }
            var copy = segment
            copy.rawText = copy.rawText ?? segment.text
            copy.text = updated
            copy.words = nil
            return copy
        }
    }

    private func rules(for language: String?) -> CompiledRules? {
        guard let code = LanguageCode(language)?.identifier else { return anyLanguage }
        return byLanguage[code] ?? unscoped
    }
}

/// `NSRegularExpression` is immutable and documented as thread-safe.
private struct CompiledRules: @unchecked Sendable {
    private static let wordCharacter = #"[\p{L}\p{M}\p{N}_]"#

    private let regex: NSRegularExpression
    private let replacements: [String: String]

    init?(_ rules: [VocabularyCorrection]) {
        guard !rules.isEmpty else { return nil }
        let ordered = rules.sorted { lhs, rhs in
            lhs.wrong.count != rhs.wrong.count
                ? lhs.wrong.count > rhs.wrong.count
                : lhs.id < rhs.id
        }
        let alternation = ordered
            .map { rule in
                rule.wrong
                    .split(separator: " ")
                    .map { NSRegularExpression.escapedPattern(for: String($0)) }
                    .joined(separator: #"\s+"#)
            }
            .joined(separator: "|")
        let pattern = "(?<!\(Self.wordCharacter))(?:\(alternation))(?!\(Self.wordCharacter))"
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive])
        else { return nil }
        self.regex = regex
        replacements = Dictionary(
            ordered.map { ($0.id, $0.right) },
            uniquingKeysWith: { first, _ in first })
    }

    func apply(to text: String) -> String {
        guard !text.isEmpty else { return text }
        // NFC lets decomposed text match precomposed rules; `\p{M}` in the
        // boundary keeps "ana" from matching inside a decomposed "anã".
        let normalized = text.precomposedStringWithCanonicalMapping
        let source = normalized as NSString
        let matches = regex.matches(
            in: normalized,
            range: NSRange(location: 0, length: source.length))
        guard !matches.isEmpty else { return text }

        let output = NSMutableString(string: normalized)
        var changed = false
        for match in matches.reversed() {
            let matched = source.substring(with: match.range)
            guard let replacement = replacements[VocabularyCorrectionEngine.key(matched)],
                  replacement != matched
            else { continue }
            output.replaceCharacters(in: match.range, with: replacement)
            changed = true
        }
        return changed ? output as String : text
    }
}
