import Foundation

/// Column horizontal alignment parsed from a GFM table delimiter row.
public enum MarkdownTableAlignment: String, Sendable, Equatable {
    case left
    case center
    case right
}

/// A parsed GitHub-Flavored Markdown table with normalized row widths.
public struct MarkdownTable: Sendable, Equatable {
    public let headers: [String]
    public let alignments: [MarkdownTableAlignment]
    public let rows: [[String]]

    public init(
        headers: [String],
        alignments: [MarkdownTableAlignment],
        rows: [[String]]
    ) {
        self.headers = headers
        self.alignments = alignments
        self.rows = rows
    }
}

/// Block-level elements produced by `MarkdownDocument.parse(_:)`.
public enum MarkdownBlock: Sendable, Equatable {
    case heading(level: Int, text: String)
    case checkbox(checked: Bool, text: String)
    case coauthorBullet(text: String)
    case bullet(text: String)
    case blockquote(text: String)
    case codeBlock(language: String?, code: String)
    case paragraph(String)
    case table(MarkdownTable)
}

/// Lightweight block-level parser supporting Portavoz Markdown plus GFM tables
/// and fenced code blocks while preserving line-by-line summary compatibility.
public struct MarkdownDocument: Sendable, Equatable {
    public let blocks: [MarkdownBlock]

    public init(blocks: [MarkdownBlock]) {
        self.blocks = blocks
    }

    /// True when the document contains block structure beyond plain text lines.
    public var hasStructuredBlocks: Bool {
        blocks.contains { block in
            if case .paragraph = block { return false }
            return true
        }
    }

    public static func containsStructuredBlocks(_ markdown: String) -> Bool {
        parse(markdown).hasStructuredBlocks
    }

    public struct CodeFence: Sendable, Equatable {
        public let scalar: UnicodeScalar
        public let length: Int
        public let language: String?

        public func isClosed(by line: String) -> Bool {
            MarkdownDocument.isFenceClosing(
                MarkdownDocument.trimHorizontalWhitespace(line),
                matching: self)
        }
    }

    public static func normalizedLines(_ markdown: String) -> [String] {
        // Normalize CRLF/CR upfront so line scanners never split `\r\n` clusters.
        var normalized = ""
        normalized.reserveCapacity(markdown.count)
        var prevWasCR = false
        for scalar in markdown.unicodeScalars {
            if scalar == "\r" {
                normalized.unicodeScalars.append("\n")
                prevWasCR = true
            } else if scalar == "\n" {
                if !prevWasCR {
                    normalized.unicodeScalars.append("\n")
                }
                prevWasCR = false
            } else {
                normalized.unicodeScalars.append(scalar)
                prevWasCR = false
            }
        }
        return normalized.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
    }

    public static func parseFenceOpening(_ line: String) -> CodeFence? {
        let trimmed = trimHorizontalWhitespace(line)
        let scalars = Array(trimmed.unicodeScalars)
        guard let first = scalars.first, first == "`" || first == "~" else { return nil }
        var count = 0
        while count < scalars.count, scalars[count] == first { count += 1 }
        guard count >= 3 else { return nil }

        var infoView = String.UnicodeScalarView()
        infoView.append(contentsOf: scalars[count...])
        let info = trimHorizontalWhitespace(String(infoView))
        // CommonMark rejects backticks in the info string of a backtick fence.
        if first == "`", info.unicodeScalars.contains("`") { return nil }
        return CodeFence(scalar: first, length: count, language: info.isEmpty ? nil : info)
    }

    /// The fence opened at `index` when a later line closes it. An unclosed fence
    /// stays literal text, so one stray marker cannot swallow the rest of a document.
    public static func closedFenceOpening(in lines: [String], at index: Int) -> CodeFence? {
        guard let fence = parseFenceOpening(lines[index]) else { return nil }
        return lines[(index + 1)...].contains(where: fence.isClosed(by:)) ? fence : nil
    }

    public static func parseTable(
        in lines: [String],
        startingAt index: Int
    ) -> (table: MarkdownTable, nextIndex: Int)? {
        guard index + 1 < lines.count else { return nil }
        let headerTrimmed = trimHorizontalWhitespace(lines[index])
        let delimiterTrimmed = trimHorizontalWhitespace(lines[index + 1])

        guard !headerTrimmed.isEmpty,
              !isNonTableBlockStart(headerTrimmed),
              let alignments = parseDelimiterRow(delimiterTrimmed)
        else { return nil }

        let headers = splitTableRow(headerTrimmed)
        guard !headers.isEmpty, headers.count == alignments.count else { return nil }

        var rows: [[String]] = []
        var nextIndex = index + 2
        while nextIndex < lines.count {
            let trimmed = trimHorizontalWhitespace(lines[nextIndex])
            if trimmed.isEmpty
                || parseFenceOpening(trimmed) != nil
                || isNonTableBlockStart(trimmed)
                || !containsUnescapedPipe(trimmed) {
                break
            }
            var cells = splitTableRow(trimmed)
            if cells.count < headers.count {
                cells.append(contentsOf: repeatElement("", count: headers.count - cells.count))
            } else if cells.count > headers.count {
                cells = Array(cells.prefix(headers.count))
            }
            rows.append(cells)
            nextIndex += 1
        }

        return (MarkdownTable(headers: headers, alignments: alignments, rows: rows), nextIndex)
    }

    public static func parse(_ markdown: String) -> MarkdownDocument {
        let lines = normalizedLines(markdown)
        var blocks: [MarkdownBlock] = []
        var index = 0

        while index < lines.count {
            let line = lines[index]
            let trimmed = trimHorizontalWhitespace(line)

            if let fence = closedFenceOpening(in: lines, at: index) {
                let (codeBlock, nextIndex) = parseCodeBlock(
                    lines: lines,
                    startingAfter: index,
                    fence: fence)
                blocks.append(codeBlock)
                index = nextIndex
                continue
            }

            if let (table, nextIndex) = parseTable(in: lines, startingAt: index) {
                blocks.append(.table(table))
                index = nextIndex
                continue
            }

            if let block = parseSingleLineBlock(raw: line, trimmed: trimmed) {
                blocks.append(block)
            }
            index += 1
        }

        return MarkdownDocument(blocks: blocks)
    }

    /// Splits a single GFM table row into trimmed cell strings, honoring
    /// optional outer pipes and `\|` escapes without mutating other escapes.
    public static func splitTableRow(_ line: String) -> [String] {
        let trimmed = trimHorizontalWhitespace(line)
        guard !trimmed.isEmpty, containsUnescapedPipe(trimmed) else { return [] }
        return splitCells(in: trimmed)
    }

    /// Parses a GFM delimiter row (`| :--- | :---: | ---: |`) when every cell
    /// matches `:?-+?:?` and at least one unescaped pipe is present.
    public static func parseDelimiterRow(_ line: String) -> [MarkdownTableAlignment]? {
        let trimmed = trimHorizontalWhitespace(line)
        guard !trimmed.isEmpty, containsUnescapedPipe(trimmed) else { return nil }
        let rawCells = splitCells(in: trimmed)
        guard !rawCells.isEmpty else { return nil }

        var alignments: [MarkdownTableAlignment] = []
        alignments.reserveCapacity(rawCells.count)
        for cell in rawCells {
            guard let alignment = parseDelimiterCell(cell) else { return nil }
            alignments.append(alignment)
        }
        return alignments
    }

    /// Normalizes `<br>` line-break tags outside backtick code spans to `\n`
    /// for multi-line table cell rendering without altering code literals.
    public static func normalizingLineBreakTags(in cell: String) -> String {
        var output = ""
        output.reserveCapacity(cell.count)
        var index = cell.startIndex
        var closingTickCount: Int?

        while index < cell.endIndex {
            let char = cell[index]
            if char == "`" {
                var end = index
                while end < cell.endIndex, cell[end] == "`" {
                    end = cell.index(after: end)
                }
                let tickCount = cell.distance(from: index, to: end)
                if let expected = closingTickCount {
                    if tickCount == expected { closingTickCount = nil }
                } else {
                    closingTickCount = tickCount
                }
                output.append(contentsOf: cell[index..<end])
                index = end
                continue
            }

            if closingTickCount == nil, char == "<",
               let tagEnd = matchLineBreakTagEnd(in: cell, from: index) {
                output.append("\n")
                index = tagEnd
                continue
            }

            output.append(char)
            index = cell.index(after: index)
        }
        return output
    }
}

private extension MarkdownDocument {
    static func trimHorizontalWhitespace(_ text: String) -> String {
        let scalars = Array(text.unicodeScalars)
        var start = 0
        var end = scalars.count
        while start < end, isHorizontalSpace(scalars[start]) { start += 1 }
        while end > start, isHorizontalSpace(scalars[end - 1]) { end -= 1 }
        var out = String.UnicodeScalarView()
        out.append(contentsOf: scalars[start..<end])
        return String(out)
    }

    static func isHorizontalSpace(_ scalar: UnicodeScalar) -> Bool {
        scalar == " " || scalar == "\t"
    }

    static func isFenceClosing(_ trimmed: String, matching fence: CodeFence) -> Bool {
        let scalars = Array(trimmed.unicodeScalars)
        var count = 0
        while count < scalars.count, scalars[count] == fence.scalar { count += 1 }
        guard count >= fence.length else { return false }
        return scalars[count...].allSatisfy(isHorizontalSpace)
    }

    static func parseCodeBlock(
        lines: [String],
        startingAfter startIndex: Int,
        fence: CodeFence
    ) -> (MarkdownBlock, Int) {
        var codeLines: [String] = []
        var index = startIndex + 1
        while index < lines.count {
            let trimmed = trimHorizontalWhitespace(lines[index])
            if isFenceClosing(trimmed, matching: fence) {
                index += 1
                break
            }
            codeLines.append(lines[index])
            index += 1
        }
        return (.codeBlock(language: fence.language, code: codeLines.joined(separator: "\n")), index)
    }

    static func isNonTableBlockStart(_ trimmed: String) -> Bool {
        if parseATXHeading(trimmed) != nil { return true }
        if trimmed == ">" || trimmed.hasPrefix("> ") { return true }
        return isListItemStart(trimmed)
    }

    static func isListItemStart(_ trimmed: String) -> Bool {
        let prefixes = ["- ", "* ", "· ", "▸ ", "+ "]
        if prefixes.contains(where: trimmed.hasPrefix) { return true }
        return parseOrderedListMarker(trimmed) != nil
    }

    static func parseOrderedListMarker(_ trimmed: String) -> String? {
        let scalars = Array(trimmed.unicodeScalars)
        var digits = 0
        while digits < scalars.count, scalars[digits].value >= 48, scalars[digits].value <= 57 {
            digits += 1
        }
        guard digits > 0, digits <= 9, digits + 1 < scalars.count else { return nil }
        let marker = scalars[digits]
        guard marker == "." || marker == ")", isHorizontalSpace(scalars[digits + 1]) else {
            return nil
        }
        var rest = String.UnicodeScalarView()
        rest.append(contentsOf: scalars[(digits + 2)...])
        return String(rest)
    }

    static func containsUnescapedPipe(_ trimmed: String) -> Bool {
        let scalars = Array(trimmed.unicodeScalars)
        var i = 0
        while i < scalars.count {
            if scalars[i] == "\\" {
                i += 2
                continue
            }
            if scalars[i] == "|" { return true }
            i += 1
        }
        return false
    }

    static func splitCells(in trimmed: String) -> [String] {
        let scalars = Array(trimmed.unicodeScalars)
        var i = 0
        let hadLeadingPipe = scalars.first == "|"
        if hadLeadingPipe { i = 1 }
        if hadLeadingPipe, i >= scalars.count { return [] }

        var cells: [String] = []
        var current = String.UnicodeScalarView()
        var endedWithUnescapedPipe = false

        while i < scalars.count {
            let scalar = scalars[i]
            if scalar == "\\" {
                if i + 1 < scalars.count {
                    let next = scalars[i + 1]
                    if next == "|" {
                        current.append("|")
                        i += 2
                        endedWithUnescapedPipe = false
                        continue
                    }
                    if next == "\\" {
                        current.append("\\")
                        current.append("\\")
                        i += 2
                        endedWithUnescapedPipe = false
                        continue
                    }
                }
                current.append("\\")
                i += 1
                endedWithUnescapedPipe = false
                continue
            }

            if scalar == "|" {
                cells.append(trimHorizontalWhitespace(String(current)))
                current = String.UnicodeScalarView()
                i += 1
                endedWithUnescapedPipe = true
                continue
            }

            current.append(scalar)
            i += 1
            endedWithUnescapedPipe = false
        }

        if !endedWithUnescapedPipe {
            cells.append(trimHorizontalWhitespace(String(current)))
        }
        return cells
    }

    static func parseDelimiterCell(_ cell: String) -> MarkdownTableAlignment? {
        guard !cell.isEmpty else { return nil }
        let scalars = Array(cell.unicodeScalars)
        var start = 0
        var end = scalars.count
        let leadingColon = scalars[start] == ":"
        if leadingColon { start += 1 }
        let trailingColon = start < end && scalars[end - 1] == ":"
        if trailingColon { end -= 1 }
        guard start < end else { return nil }
        for idx in start..<end where scalars[idx] != "-" {
            return nil
        }
        if leadingColon && trailingColon { return .center }
        if trailingColon { return .right }
        return .left
    }

    static func parseSingleLineBlock(raw: String, trimmed: String) -> MarkdownBlock? {
        guard !trimmed.isEmpty else { return nil }
        if let (level, headingText) = parseATXHeading(trimmed) {
            return .heading(level: level, text: headingText)
        }
        if trimmed.hasPrefix("- [x] ") || trimmed.hasPrefix("- [X] ")
            || trimmed.hasPrefix("* [x] ") || trimmed.hasPrefix("* [X] ") {
            return .checkbox(checked: true, text: String(trimmed.dropFirst(6)))
        }
        if trimmed.hasPrefix("- [ ] ") || trimmed.hasPrefix("* [ ] ") {
            return .checkbox(checked: false, text: String(trimmed.dropFirst(6)))
        }
        if trimmed.hasPrefix("- ▸ ") || trimmed.hasPrefix("* ▸ ") {
            return .coauthorBullet(text: String(trimmed.dropFirst(4)))
        }
        if trimmed.hasPrefix("▸ ") {
            return .coauthorBullet(text: String(trimmed.dropFirst(2)))
        }
        for prefix in ["- ", "* ", "· "] where trimmed.hasPrefix(prefix) {
            return .bullet(text: String(trimmed.dropFirst(prefix.count)))
        }
        if trimmed.hasPrefix("> ") {
            return .blockquote(text: String(trimmed.dropFirst(2)))
        }
        if trimmed == ">" {
            return .blockquote(text: "")
        }
        return .paragraph(raw)
    }

    static func parseATXHeading(_ trimmed: String) -> (Int, String)? {
        let scalars = Array(trimmed.unicodeScalars)
        var level = 0
        while level < scalars.count, level < 6, scalars[level] == "#" {
            level += 1
        }
        guard level > 0, level < scalars.count, isHorizontalSpace(scalars[level]) else {
            return nil
        }
        var rest = String.UnicodeScalarView()
        rest.append(contentsOf: scalars[(level + 1)...])
        return (level, trimHorizontalWhitespace(String(rest)))
    }

    static func matchLineBreakTagEnd(
        in text: String,
        from start: String.Index
    ) -> String.Index? {
        let suffix = text[start...]
        for candidate in ["<br>", "<br/>", "<br />", "<BR>", "<BR/>", "<BR />"] where suffix.hasPrefix(candidate) {
            return text.index(start, offsetBy: candidate.count)
        }
        return nil
    }
}
