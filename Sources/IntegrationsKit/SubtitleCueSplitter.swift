import Foundation
import PortavozCore

/// Cuts one oversized transcript row into caption-sized cues and wraps cue
/// text. Breaks fall only between words, or between the word units of scripts
/// written without spaces, so an oversized word stays whole.
enum SubtitleCueSplitter {
    private static let pauseSeconds: TimeInterval = 0.3

    private struct Token {
        var text: String
        let hasLeadingSpace: Bool
        var start: TimeInterval = 0
        var end: TimeInterval = 0

        var width: Int { text.count + (hasLeadingSpace ? 1 : 0) }
    }

    static func split(_ row: SubtitleExport.Cue, words: [TimedWord]?) -> [SubtitleExport.Cue] {
        // A row this short has no room for two readable cues.
        guard row.end - row.start >= SubtitleExport.minimumCueSeconds,
              (row.end - row.start).isFinite
        else { return [row] }
        if let tokens = timedTokens(words, in: row) {
            let cues = split(row, into: tokens)
            if cues.allSatisfy({ $0.end - $0.start >= 0.001 }) { return cues }
        }
        return split(row, into: proportionalTokens(in: row))
    }

    private static func split(
        _ row: SubtitleExport.Cue, into tokens: [Token]
    ) -> [SubtitleExport.Cue] {
        // Every piece reserves the prefix: an overlapping voice can bring it back.
        // A very long name still leaves one line of speech.
        let budget = max(
            SubtitleExport.maximumCueCharacters - row.prefix.count,
            SubtitleExport.maximumLineCharacters)
        var cues: [SubtitleExport.Cue] = []
        var rest = tokens[...]
        while let first = rest.first {
            var fit = rest.startIndex + 1
            var length = first.text.count
            while fit < rest.endIndex,
                  length + rest[fit].width <= budget,
                  rest[fit].end - first.start <= SubtitleExport.maximumCueSeconds {
                length += rest[fit].width
                fit += 1
            }
            let cut = fit == rest.endIndex ? fit : bestCut(in: rest, upTo: fit)
            let nextStart = cut == rest.endIndex ? row.end : rest[cut].start
            var cue = row
            cue.text = joined(rest[..<cut])
            cue.start = first.start
            // A brief utterance borrows the silence after it to stay readable.
            cue.end = max(
                rest[cut - 1].end,
                min(first.start + SubtitleExport.minimumCueSeconds, nextStart))
            cue.isContinuation = !cues.isEmpty
            cues.append(cue)
            rest = rest[cut...]
        }
        return cues
    }

    /// The latest of the strongest breaks that leaves neither side too brief.
    private static func bestCut(in tokens: ArraySlice<Token>, upTo fit: Int) -> Int {
        let start = tokens[tokens.startIndex].start
        let end = tokens[tokens.endIndex - 1].end
        func strength(_ cut: Int) -> Int {
            let text = tokens[cut - 1].text
            switch text.last(where: { !"\"')]}»”’」』".contains($0) }) {
            case let mark? where ".?!…。？！".contains(mark): return 3
            case let mark? where ",;:、，；：".contains(mark): return 2
            default: return tokens[cut].start - tokens[cut - 1].end >= pauseSeconds ? 1 : 0
            }
        }
        return (tokens.startIndex + 1...fit)
            .filter {
                tokens[$0 - 1].end - start >= SubtitleExport.minimumCueSeconds
                    && end - tokens[$0].start >= SubtitleExport.minimumCueSeconds
            }
            .max { (strength($0), $0) < (strength($1), $1) } ?? fit
    }

    /// Stored word timings, or nil when they do not describe this exact text in order.
    private static func timedTokens(_ words: [TimedWord]?, in row: SubtitleExport.Cue) -> [Token]? {
        guard let words, TimedWord.joinedText(words) == row.text else { return nil }
        // Engines time subwords or single characters; only a whole word unit may end a token.
        var unitEnds: Set<Int> = [0]
        var offset = 0
        for unit in units(of: row.text) {
            offset += unit.text.utf8.count
            unitEnds.insert(offset)
        }
        offset = 0
        var tokens: [Token] = []
        for word in words {
            let start = min(max(word.startTime, row.start), row.end)
            let end = min(word.endTime, row.end)
            guard end >= start, start >= tokens.last?.end ?? row.start else { return nil }
            if unitEnds.contains(offset) {
                tokens.append(Token(
                    text: word.text,
                    hasLeadingSpace: !tokens.isEmpty && word.hasLeadingSpace,
                    start: start, end: end))
            } else {
                tokens[tokens.count - 1].text += word.text
                tokens[tokens.count - 1].end = end
            }
            offset += word.text.utf8.count { $0 != UInt8(ascii: " ") }
        }
        return tokens
    }

    private static func proportionalTokens(in row: SubtitleExport.Cue) -> [Token] {
        var tokens = units(of: row.text)
        let secondsPerCharacter = (row.end - row.start)
            / Double(tokens.reduce(0) { $0 + $1.text.count })
        var characters = 0
        for index in tokens.indices {
            tokens[index].start = row.start + Double(characters) * secondsPerCharacter
            characters += tokens[index].text.count
            tokens[index].end = min(row.end, row.start + Double(characters) * secondsPerCharacter)
        }
        return tokens
    }

    private static func units(of text: String) -> [Token] {
        text.split(separator: " ").enumerated().flatMap { index, word in
            let word = String(word)
            let units = TranscriptDiscontinuitySplitter.containsUnspacedScript(word)
                ? TranscriptDiscontinuitySplitter.unspacedUnits(for: word) : [word]
            return units.enumerated().map {
                Token(text: $1, hasLeadingSpace: index > 0 && $0 == 0)
            }
        }
    }

    private static func joined(_ tokens: ArraySlice<Token>) -> String {
        tokens.enumerated().map { $0 > 0 && $1.hasLeadingSpace ? " " + $1.text : $1.text }.joined()
    }

    /// Breaks a long cue into its two most even lines, never right after the prefix.
    static func wrap(_ text: String, prefix: String) -> String {
        let total = prefix.count + text.count
        guard total > SubtitleExport.maximumLineCharacters else { return prefix + text }
        let units = units(of: text)
        var firstLine = prefix.count
        var best: (cut: Int, longest: Int)?
        for cut in units.indices.dropFirst() {
            firstLine += units[cut - 1].width
            let secondLine = total - firstLine - (units[cut].hasLeadingSpace ? 1 : 0)
            let longest = max(firstLine, secondLine)
            if longest < best?.longest ?? .max { best = (cut, longest) }
        }
        guard let best else { return prefix + text }
        return prefix + joined(units[..<best.cut]) + "\n" + joined(units[best.cut...])
    }
}
