import Foundation

/// Minimum content contract for durable transcript rows and model material.
/// Channel-specific confidence and bleed policies may remove more, but no
/// transcript boundary should admit punctuation-only or symbol-only text.
public enum TranscriptContentPolicy {
    private static let lexicalCharacters = CharacterSet.letters.union(.decimalDigits)

    public static func hasLexicalContent(_ text: String) -> Bool {
        text.unicodeScalars.contains { lexicalCharacters.contains($0) }
    }

    private static let musicMarks = "♩♪♫♬🎵🎶"
    // Not a CharacterSet: on macOS 26 it misses the emoji in this mix.
    private static let musicSymbols = Set(musicMarks.unicodeScalars)
    private static let soundTag = try? NSRegularExpression(
        pattern: #"\[[^\]]*\]|\([^)]*\)|[\#(musicMarks)][^\#(musicMarks)]*[\#(musicMarks)]|[\#(musicMarks)]"#)

    static func containsMusicSymbol(_ text: String) -> Bool {
        text.unicodeScalars.contains { musicSymbols.contains($0) }
    }

    /// Only caption-style sound tags such as "[Music]", "(applause)" or
    /// "♪ melody ♪"; words outside the tags make it speech.
    public static func isSoundAnnotation(_ text: String) -> Bool {
        guard let soundTag else { return false }
        let range = NSRange(text.startIndex..., in: text)
        guard soundTag.firstMatch(in: text, range: range) != nil else { return false }
        return !hasLexicalContent(
            soundTag.stringByReplacingMatches(in: text, range: range, withTemplate: " "))
    }

    public static func retainLexicalSegments(
        _ segments: [TranscriptSegment]
    ) -> [TranscriptSegment] {
        segments.filter { hasLexicalContent($0.text) }
    }

    /// Reading view over stored rows: older transcripts can still hold
    /// punctuation-only rows, which stay only while a correction targets them.
    public static func readableSegments(
        _ segments: [TranscriptSegment],
        keeping targetedIDs: Set<UUID>
    ) -> [TranscriptSegment] {
        segments.filter { targetedIDs.contains($0.id) || hasLexicalContent($0.text) }
    }
}
