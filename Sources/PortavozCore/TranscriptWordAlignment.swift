import Foundation

/// Word-level alignment helpers shared between speaker-turn slicing and
/// capture-discontinuity splitting so normalized `text` and original `rawText`
/// split along identical boundaries.
public enum TranscriptWordAlignment {
    /// Deals raw words to the pieces that show them. Words shared by both texts
    /// anchor the cut; a rewritten run ("fast api" -> "FastAPI") goes with its output.
    public static func rawShares(_ raw: String, of pieceTexts: [String]) -> [String] {
        let rawWords = raw.split(separator: " ").map(String.init)
        let words = pieceTexts.flatMap { $0.split(separator: " ").map(String.init) }
        let anchors = commonWordPairs(words, rawWords)
        var shares: [String] = []
        var rawStart = 0
        var wordEnd = 0
        for (offset, text) in pieceTexts.enumerated() {
            wordEnd += text.split(separator: " ").count
            let rawEnd: Int
            if offset == pieceTexts.count - 1 {
                rawEnd = rawWords.count
            } else {
                let previous = anchors.last { $0.word < wordEnd }
                let next = anchors.first { $0.word >= wordEnd }
                let rewrittenBeforeCut = (previous?.word ?? -1) + 1 < wordEnd
                rawEnd = rewrittenBeforeCut ? (next?.raw ?? rawWords.count) : (previous?.raw ?? -1) + 1
            }
            let end = max(rawStart, min(rawEnd, rawWords.count))
            shares.append(rawWords[rawStart..<end].joined(separator: " "))
            rawStart = end
        }
        return shares
    }

    /// Longest common subsequence of two word lists, as index pairs in order.
    private static func commonWordPairs(
        _ lhs: [String],
        _ rhs: [String]
    ) -> [(word: Int, raw: Int)] {
        guard !lhs.isEmpty, !rhs.isEmpty else { return [] }
        var lengths = Array(
            repeating: Array(repeating: 0, count: rhs.count + 1),
            count: lhs.count + 1)
        for lhsIndex in stride(from: lhs.count - 1, through: 0, by: -1) {
            for rhsIndex in stride(from: rhs.count - 1, through: 0, by: -1) {
                lengths[lhsIndex][rhsIndex] = lhs[lhsIndex] == rhs[rhsIndex]
                    ? lengths[lhsIndex + 1][rhsIndex + 1] + 1
                    : max(lengths[lhsIndex + 1][rhsIndex], lengths[lhsIndex][rhsIndex + 1])
            }
        }
        var pairs: [(word: Int, raw: Int)] = []
        var lhsIndex = 0
        var rhsIndex = 0
        while lhsIndex < lhs.count, rhsIndex < rhs.count {
            if lhs[lhsIndex] == rhs[rhsIndex] {
                pairs.append((lhsIndex, rhsIndex))
                lhsIndex += 1
                rhsIndex += 1
            } else if lengths[lhsIndex + 1][rhsIndex] >= lengths[lhsIndex][rhsIndex + 1] {
                lhsIndex += 1
            } else {
                rhsIndex += 1
            }
        }
        return pairs
    }
}
