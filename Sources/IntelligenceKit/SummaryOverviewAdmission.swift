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
        let paragraphs = overview.components(separatedBy: "\n\n")
        var removedAny = false
        var keptParagraphs: [String] = []
        for paragraph in paragraphs {
            let paragraphSentences = sentences(in: paragraph)
            guard !paragraphSentences.isEmpty else { continue }
            let kept = paragraphSentences.filter { !repeated.contains(normalized($0)) }
            if kept.count < paragraphSentences.count {
                removedAny = true
            }
            if !kept.isEmpty {
                keptParagraphs.append(kept.joined(separator: " "))
            }
        }
        guard removedAny, !keptParagraphs.isEmpty else { return overview }
        return keptParagraphs.joined(separator: "\n\n")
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
