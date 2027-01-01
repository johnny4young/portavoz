import Foundation

/// Separates the private `<think>` / `<thinking>` reasoning that local and
/// hosted models may emit from the answer they actually return.
enum ReasoningEnvelope {
    private static let thinkScalars: [UInt32] = Array("think".utf8).map(UInt32.init)
    private static let ingScalars: [UInt32] = Array("ing".utf8).map(UInt32.init)

    private enum OpenTagMatch {
        case matched(String.UnicodeScalarView.Index)
        case mismatch
        case noClosingAngle
    }

    private enum CloseTagMatch {
        case matched(String.UnicodeScalarView.Index)
        case mismatch(String.UnicodeScalarView.Index)
    }

    /// The answer without reasoning, or nil when a reasoning block never
    /// closed. Reasoning only precedes the answer, so tags quoted later stay.
    /// A closing tag with no opening tag before it means the chat template
    /// opened the block, so everything before it is reasoning too.
    static func visibleText(_ text: String) -> String? {
        let scalars = text.unicodeScalars
        let prefixEnd = fenceEnd(in: scalars)
        var cursor = prefixEnd
        var lastBlockEnd = prefixEnd
        var removedAny = false

        while cursor < scalars.endIndex {
            let probe = skipWhitespace(in: scalars, from: cursor)
            guard case .matched(let openEnd) = matchOpenTag(in: scalars, at: probe) else { break }
            guard let closeEnd = findCloseTag(in: scalars, from: openEnd) else { return nil }
            removedAny = true
            lastBlockEnd = closeEnd
            cursor = closeEnd
        }

        let visible = removedAny
            ? String(text[..<prefixEnd]) + String(text[lastBlockEnd...])
            : text
        return stripOrphanLeadingClose(in: visible)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func fenceEnd(
        in scalars: String.UnicodeScalarView
    ) -> String.UnicodeScalarView.Index {
        let leadingEnd = skipWhitespace(in: scalars, from: scalars.startIndex)
        var index = leadingEnd
        for _ in 0..<3 {
            guard index < scalars.endIndex, scalars[index] == "`" else {
                return leadingEnd
            }
            scalars.formIndex(after: &index)
        }
        while index < scalars.endIndex, isASCIIAlpha(scalars[index]) {
            scalars.formIndex(after: &index)
        }
        return skipWhitespace(in: scalars, from: index)
    }

    private static func findCloseTag(
        in scalars: String.UnicodeScalarView,
        from start: String.UnicodeScalarView.Index
    ) -> String.UnicodeScalarView.Index? {
        var index = start
        while index < scalars.endIndex {
            guard scalars[index] == "<" else {
                scalars.formIndex(after: &index)
                continue
            }
            switch matchCloseTag(in: scalars, at: index) {
            case .matched(let end):
                return end
            case .mismatch(let next):
                index = next
            }
        }
        return nil
    }

    private static func stripOrphanLeadingClose(in text: String) -> String {
        let scalars = text.unicodeScalars
        var index = scalars.startIndex
        while index < scalars.endIndex {
            guard scalars[index] == "<" else {
                scalars.formIndex(after: &index)
                continue
            }
            switch matchOpenTag(in: scalars, at: index) {
            case .matched, .noClosingAngle:
                return text
            case .mismatch:
                break
            }
            switch matchCloseTag(in: scalars, at: index) {
            case .matched(let end):
                return String(text[end...])
            case .mismatch(let next):
                index = next
            }
        }
        return text
    }

    private static func matchOpenTag(
        in scalars: String.UnicodeScalarView,
        at start: String.UnicodeScalarView.Index
    ) -> OpenTagMatch {
        guard start < scalars.endIndex, scalars[start] == "<" else { return .mismatch }
        let afterLT = scalars.index(after: start)
        guard let afterName = matchTagName(in: scalars, at: afterLT),
              afterName < scalars.endIndex
        else { return .mismatch }
        if scalars[afterName] == ">" {
            return .matched(scalars.index(after: afterName))
        }
        guard scalars[afterName].properties.isWhitespace else { return .mismatch }
        var index = scalars.index(after: afterName)
        while index < scalars.endIndex {
            if scalars[index] == ">" {
                return .matched(scalars.index(after: index))
            }
            scalars.formIndex(after: &index)
        }
        return .noClosingAngle
    }

    private static func matchCloseTag(
        in scalars: String.UnicodeScalarView,
        at start: String.UnicodeScalarView.Index
    ) -> CloseTagMatch {
        guard start < scalars.endIndex else { return .mismatch(start) }
        let fallbackNext = scalars.index(after: start)
        guard scalars[start] == "<",
              fallbackNext < scalars.endIndex,
              scalars[fallbackNext] == "/"
        else { return .mismatch(fallbackNext) }
        let afterSlash = scalars.index(after: fallbackNext)
        guard let afterName = matchTagName(in: scalars, at: afterSlash) else {
            return .mismatch(fallbackNext)
        }
        let end = skipWhitespace(in: scalars, from: afterName)
        guard end < scalars.endIndex, scalars[end] == ">" else {
            return .mismatch(end)
        }
        return .matched(scalars.index(after: end))
    }

    private static func matchTagName(
        in scalars: String.UnicodeScalarView,
        at start: String.UnicodeScalarView.Index
    ) -> String.UnicodeScalarView.Index? {
        guard let afterThink = matchASCII(thinkScalars, in: scalars, at: start) else { return nil }
        return matchASCII(ingScalars, in: scalars, at: afterThink) ?? afterThink
    }

    private static func matchASCII(
        _ expectedLower: [UInt32],
        in scalars: String.UnicodeScalarView,
        at start: String.UnicodeScalarView.Index
    ) -> String.UnicodeScalarView.Index? {
        var index = start
        for expected in expectedLower {
            guard index < scalars.endIndex,
                  asciiLower(scalars[index].value) == expected
            else { return nil }
            scalars.formIndex(after: &index)
        }
        return index
    }

    private static func skipWhitespace(
        in scalars: String.UnicodeScalarView,
        from start: String.UnicodeScalarView.Index
    ) -> String.UnicodeScalarView.Index {
        var index = start
        while index < scalars.endIndex, scalars[index].properties.isWhitespace {
            scalars.formIndex(after: &index)
        }
        return index
    }

    private static func isASCIIAlpha(_ scalar: Unicode.Scalar) -> Bool {
        (0x41...0x5A).contains(scalar.value) || (0x61...0x7A).contains(scalar.value)
    }

    private static func asciiLower(_ value: UInt32) -> UInt32 {
        (0x41...0x5A).contains(value) ? value | 0x20 : value
    }
}
