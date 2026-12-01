import Foundation
import NaturalLanguage

/// Small models restate their decision bullets inside the overview. The
/// bullets carry typed evidence, so the overview keeps only the sentences
/// that add context; it is never emptied.
enum SummaryOverviewAdmission {
    static func overview(
        _ overview: String,
        withoutSentencesRepeatedIn bullets: [String]
    ) -> String {
        let repeated = Set(bullets.map(normalized).filter { !$0.isEmpty })
        guard !repeated.isEmpty else { return overview }
        let sentences = sentences(in: overview)
        let kept = sentences.filter { !repeated.contains(normalized($0)) }
        guard !kept.isEmpty, kept.count < sentences.count else { return overview }
        return kept.joined(separator: " ")
    }

    private static func sentences(in text: String) -> [String] {
        let tokenizer = NLTokenizer(unit: .sentence)
        tokenizer.string = text
        return tokenizer.tokens(for: text.startIndex..<text.endIndex)
            .map { text[$0].trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    private static func normalized(_ text: String) -> String {
        text.replacingOccurrences(of: "▸ ", with: "")
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }
}
