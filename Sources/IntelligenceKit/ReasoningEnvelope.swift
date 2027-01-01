import Foundation

/// Separates the private `<think>` / `<thinking>` reasoning that local and
/// hosted models may emit from the answer they actually return.
enum ReasoningEnvelope {
    private static let thinkBytes = Array("think".utf8)
    private static let ingBytes = Array("ing".utf8)

    private enum OpenTagMatch {
        case matched(String.UTF8View.Index)
        case mismatch
        case noClosingAngle
    }

    private enum CloseTagMatch {
        case matched(String.UTF8View.Index)
        case mismatch(String.UTF8View.Index)
    }

    /// The answer without reasoning, or nil when a reasoning block never
    /// closed. Reasoning only precedes the answer, so tags quoted later stay.
    /// A closing tag with no opening tag before it means the chat template
    /// opened the block, so everything before it is reasoning too.
    static func visibleText(_ text: String) -> String? {
        let utf8 = text.utf8
        let prefixEnd = fenceEnd(in: utf8)
        var cursor = prefixEnd
        var lastBlockEnd = prefixEnd
        var removedAny = false

        while cursor < utf8.endIndex {
            let probe = skipASCIIWhitespace(in: utf8, from: cursor)
            guard case .matched(let openEnd) = matchOpenTag(in: utf8, at: probe) else { break }
            guard let closeEnd = findCloseTag(in: utf8, from: openEnd) else { return nil }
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

    private static func fenceEnd(in utf8: String.UTF8View) -> String.UTF8View.Index {
        let leadingEnd = skipASCIIWhitespace(in: utf8, from: utf8.startIndex)
        var index = leadingEnd
        for _ in 0..<3 {
            guard index < utf8.endIndex, utf8[index] == UInt8(ascii: "`") else {
                return leadingEnd
            }
            utf8.formIndex(after: &index)
        }
        while index < utf8.endIndex, isASCIIAlpha(utf8[index]) {
            utf8.formIndex(after: &index)
        }
        return skipASCIIWhitespace(in: utf8, from: index)
    }

    private static func findCloseTag(
        in utf8: String.UTF8View,
        from start: String.UTF8View.Index
    ) -> String.UTF8View.Index? {
        var index = start
        while index < utf8.endIndex {
            guard utf8[index] == UInt8(ascii: "<") else {
                utf8.formIndex(after: &index)
                continue
            }
            switch matchCloseTag(in: utf8, at: index) {
            case .matched(let end):
                return end
            case .mismatch(let next):
                index = next
            }
        }
        return nil
    }

    private static func stripOrphanLeadingClose(in text: String) -> String {
        let utf8 = text.utf8
        var index = utf8.startIndex
        while index < utf8.endIndex {
            guard utf8[index] == UInt8(ascii: "<") else {
                utf8.formIndex(after: &index)
                continue
            }
            switch matchOpenTag(in: utf8, at: index) {
            case .matched:
                return text
            case .noClosingAngle:
                return text
            case .mismatch:
                break
            }
            switch matchCloseTag(in: utf8, at: index) {
            case .matched(let end):
                return String(text[end...])
            case .mismatch(let next):
                index = next
            }
        }
        return text
    }

    private static func matchOpenTag(
        in utf8: String.UTF8View,
        at start: String.UTF8View.Index
    ) -> OpenTagMatch {
        guard start < utf8.endIndex, utf8[start] == UInt8(ascii: "<") else { return .mismatch }
        let afterLT = utf8.index(after: start)
        guard let afterName = matchTagName(in: utf8, at: afterLT), afterName < utf8.endIndex else {
            return .mismatch
        }
        if utf8[afterName] == UInt8(ascii: ">") {
            return .matched(utf8.index(after: afterName))
        }
        guard isASCIIWhitespace(utf8[afterName]) else { return .mismatch }
        var index = utf8.index(after: afterName)
        while index < utf8.endIndex {
            if utf8[index] == UInt8(ascii: ">") {
                return .matched(utf8.index(after: index))
            }
            utf8.formIndex(after: &index)
        }
        return .noClosingAngle
    }

    private static func matchCloseTag(
        in utf8: String.UTF8View,
        at start: String.UTF8View.Index
    ) -> CloseTagMatch {
        let fallbackNext = utf8.index(after: start)
        guard start < utf8.endIndex, utf8[start] == UInt8(ascii: "<"),
              fallbackNext < utf8.endIndex, utf8[fallbackNext] == UInt8(ascii: "/")
        else { return .mismatch(fallbackNext) }
        let afterSlash = utf8.index(after: fallbackNext)
        guard let afterName = matchTagName(in: utf8, at: afterSlash) else {
            return .mismatch(fallbackNext)
        }
        let end = skipASCIIWhitespace(in: utf8, from: afterName)
        guard end < utf8.endIndex, utf8[end] == UInt8(ascii: ">") else {
            return .mismatch(end)
        }
        return .matched(utf8.index(after: end))
    }

    private static func matchTagName(
        in utf8: String.UTF8View,
        at start: String.UTF8View.Index
    ) -> String.UTF8View.Index? {
        guard let afterThink = matchASCII(thinkBytes, in: utf8, at: start) else { return nil }
        return matchASCII(ingBytes, in: utf8, at: afterThink) ?? afterThink
    }

    private static func matchASCII(
        _ expectedLower: [UInt8],
        in utf8: String.UTF8View,
        at start: String.UTF8View.Index
    ) -> String.UTF8View.Index? {
        var index = start
        for byte in expectedLower {
            guard index < utf8.endIndex, asciiLower(utf8[index]) == byte else { return nil }
            utf8.formIndex(after: &index)
        }
        return index
    }

    private static func skipASCIIWhitespace(
        in utf8: String.UTF8View,
        from start: String.UTF8View.Index
    ) -> String.UTF8View.Index {
        var index = start
        while index < utf8.endIndex, isASCIIWhitespace(utf8[index]) {
            utf8.formIndex(after: &index)
        }
        return index
    }

    private static func isASCIIWhitespace(_ byte: UInt8) -> Bool {
        byte == 0x20 || byte == 0x09 || byte == 0x0A || byte == 0x0D || byte == 0x0B || byte == 0x0C
    }

    private static func isASCIIAlpha(_ byte: UInt8) -> Bool {
        (0x41...0x5A).contains(byte) || (0x61...0x7A).contains(byte)
    }

    private static func asciiLower(_ byte: UInt8) -> UInt8 {
        (0x41...0x5A).contains(byte) ? byte | 0x20 : byte
    }
}
