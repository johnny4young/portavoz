import CoreGraphics
import CoreText
import Foundation
import PortavozCore

extension MeetingExporter {
    enum PDFItem {
        case text(NSAttributedString)
        case table(MarkdownTable)
    }

    private struct PDFTableFonts {
        let body: CTFont
        let header: CTFont
        let strong: CTFont
        let emphasis: CTFont
        let code: CTFont
        let codeHeader: CTFont
    }

    static func formatPlainTable(
        _ table: MarkdownTable,
        wrapInFence: Bool
    ) -> [String] {
        guard !table.headers.isEmpty else { return [] }
        let cleanHeaders = table.headers.map(cleanPlainTableCell)
        let cleanRows = table.rows.map { $0.map(cleanPlainTableCell) }

        var widths = cleanHeaders.map { max(1, $0.count) }
        for row in cleanRows {
            for (col, cell) in row.enumerated() where col < widths.count {
                widths[col] = max(widths[col], cell.count)
            }
        }

        var lines: [String] = []
        lines.append(formatPlainRow(cleanHeaders, widths: widths, alignments: table.alignments))
        let separator = widths
            .map { String(repeating: "-", count: $0) }
            .joined(separator: "-+-")
        lines.append(separator)
        for row in cleanRows {
            lines.append(formatPlainRow(row, widths: widths, alignments: table.alignments))
        }
        if wrapInFence {
            return ["```"] + lines + ["```"]
        }
        return lines
    }

    static func pdfItems(fromMarkdown markdown: String) -> [PDFItem] {
        let styles = PDFLineStyles()
        let lines = MarkdownDocument.normalizedLines(markdown)
        var items: [PDFItem] = []
        var buffer = NSMutableAttributedString()
        var activeFence: MarkdownDocument.CodeFence?
        var index = 0

        func flushBuffer() {
            guard buffer.length > 0 else { return }
            items.append(.text(buffer))
            buffer = NSMutableAttributedString()
        }

        while index < lines.count {
            let line = lines[index]
            if let fence = activeFence {
                if fence.isClosed(by: line) {
                    activeFence = nil
                } else {
                    buffer.append(NSAttributedString(string: line + "\n", attributes: [styles.fontKey: styles.code]))
                }
                index += 1
                continue
            }
            if let opening = MarkdownDocument.closedFenceOpening(in: lines, at: index) {
                activeFence = opening
                index += 1
                continue
            }
            if let (table, nextIndex) = MarkdownDocument.parseTable(in: lines, startingAt: index) {
                flushBuffer()
                items.append(.table(table))
                index = nextIndex
                continue
            }
            buffer.append(pdfAttributedLine(line, styles: styles))
            index += 1
        }
        flushBuffer()
        return items
    }

    private struct PDFLineStyles {
        let body = CTFontCreateWithName("Helvetica" as CFString, 11, nil)
        let strong = CTFontCreateWithName("Helvetica-Bold" as CFString, 11, nil)
        let emphasis = CTFontCreateWithName("Helvetica-Oblique" as CFString, 11, nil)
        let code = CTFontCreateWithName("Courier" as CFString, 10, nil)
        let h1 = CTFontCreateWithName("Helvetica-Bold" as CFString, 20, nil)
        let h2 = CTFontCreateWithName("Helvetica-Bold" as CFString, 14, nil)
        let h3 = CTFontCreateWithName("Helvetica-Bold" as CFString, 12, nil)
        let fontKey = NSAttributedString.Key(kCTFontAttributeName as String)
        let colorKey = NSAttributedString.Key(kCTForegroundColorAttributeName as String)
        let gray = CGColor(gray: 0.35, alpha: 1)
    }

    private static func pdfAttributedLine(
        _ line: String,
        styles: PDFLineStyles
    ) -> NSAttributedString {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        if line.hasPrefix("# ") {
            return NSAttributedString(
                string: String(line.dropFirst(2)) + "\n", attributes: [styles.fontKey: styles.h1])
        }
        if line.hasPrefix("## ") {
            return NSAttributedString(
                string: "\n" + String(line.dropFirst(3)) + "\n", attributes: [styles.fontKey: styles.h2])
        }
        if line.hasPrefix("### ") {
            return NSAttributedString(
                string: "\n" + String(line.dropFirst(4)) + "\n", attributes: [styles.fontKey: styles.h3])
        }
        if line.hasPrefix("> ") {
            return NSAttributedString(
                string: String(line.dropFirst(2)) + "\n",
                attributes: [styles.fontKey: styles.body, styles.colorKey: styles.gray])
        }
        if trimmed.hasPrefix("- [x] ") || trimmed.hasPrefix("- [X] ") {
            return pdfPrefixedLine(prefix: "•  [x] ", text: String(trimmed.dropFirst(6)), styles: styles)
        }
        if trimmed.hasPrefix("- [ ] ") {
            return pdfPrefixedLine(prefix: "•  [ ] ", text: String(trimmed.dropFirst(6)), styles: styles)
        }
        if trimmed.hasPrefix("- ▸ ") || trimmed.hasPrefix("▸ ") {
            let dropCount = trimmed.hasPrefix("- ▸ ") ? 4 : 2
            return pdfPrefixedLine(prefix: "▸  ", text: String(trimmed.dropFirst(dropCount)), styles: styles)
        }
        if line.hasPrefix("- ") {
            return pdfPrefixedLine(prefix: "•  ", text: String(line.dropFirst(2)), styles: styles)
        }
        if line.isEmpty {
            return NSAttributedString(string: "\n", attributes: [styles.fontKey: styles.body])
        }
        return pdfPrefixedLine(prefix: "", text: line, styles: styles)
    }

    private static func pdfPrefixedLine(
        prefix: String,
        text: String,
        styles: PDFLineStyles
    ) -> NSAttributedString {
        let combined = NSMutableAttributedString(string: prefix, attributes: [styles.fontKey: styles.body])
        combined.append(inlinePDFString(
            text, body: styles.body, strong: styles.strong, emphasis: styles.emphasis, code: styles.code))
        combined.append(NSAttributedString(string: "\n", attributes: [styles.fontKey: styles.body]))
        return combined
    }

    static func pdf(from items: [PDFItem]) throws -> Data {
        let data = NSMutableData()
        var mediaBox = CGRect(x: 0, y: 0, width: 612, height: 792)  // US Letter
        guard
            let consumer = CGDataConsumer(data: data as CFMutableData),
            let context = CGContext(consumer: consumer, mediaBox: &mediaBox, nil)
        else {
            throw ExportError.pdfContextFailed
        }

        let inset = mediaBox.insetBy(dx: 54, dy: 54)
        var state = PDFPaginationState(context: context, printable: inset)

        for item in items {
            switch item {
            case .text(let attributed):
                drawPDFText(attributed, state: &state)
            case .table(let table):
                drawPDFTable(table, state: &state)
            }
        }
        state.finishDocument()
        return data as Data
    }

    private struct PDFPaginationState {
        let context: CGContext
        let printable: CGRect
        var cursorY: CGFloat
        var pageOpen = false

        init(context: CGContext, printable: CGRect) {
            self.context = context
            self.printable = printable
            self.cursorY = printable.maxY
        }

        mutating func ensurePageOpen() {
            guard !pageOpen else { return }
            context.beginPDFPage(nil)
            pageOpen = true
            cursorY = printable.maxY
        }

        mutating func startNewPage() {
            if pageOpen {
                context.endPDFPage()
            }
            context.beginPDFPage(nil)
            pageOpen = true
            cursorY = printable.maxY
        }

        mutating func finishDocument() {
            if pageOpen {
                context.endPDFPage()
                pageOpen = false
            }
            context.closePDF()
        }
    }

    private static func drawPDFText(
        _ attributed: NSAttributedString,
        state: inout PDFPaginationState
    ) {
        guard attributed.length > 0 else { return }
        let framesetter = CTFramesetterCreateWithAttributedString(attributed)
        var location = 0
        while location < attributed.length {
            if !state.pageOpen || state.cursorY - state.printable.minY < 18 {
                state.startNewPage()
            }
            let rect = CGRect(
                x: state.printable.minX,
                y: state.printable.minY,
                width: state.printable.width,
                height: state.cursorY - state.printable.minY)
            let path = CGPath(rect: rect, transform: nil)
            let frame = CTFramesetterCreateFrame(
                framesetter, CFRange(location: location, length: 0), path, nil)
            let visible = CTFrameGetVisibleStringRange(frame)
            guard visible.length > 0 else {
                if state.cursorY < state.printable.maxY {
                    state.startNewPage()
                    continue
                }
                break
            }
            CTFrameDraw(frame, state.context)
            location += visible.length
            if location < attributed.length {
                state.startNewPage()
            } else {
                state.cursorY = max(
                    state.printable.minY,
                    bottomY(of: frame, in: rect) - 6)
            }
        }
    }

    private static func drawPDFTable(
        _ table: MarkdownTable,
        state: inout PDFPaginationState
    ) {
        guard !table.headers.isEmpty else { return }
        let fonts = PDFTableFonts(
            body: CTFontCreateWithName("Helvetica" as CFString, 9.5, nil),
            header: CTFontCreateWithName("Helvetica-Bold" as CFString, 9.5, nil),
            strong: CTFontCreateWithName("Helvetica-Bold" as CFString, 9.5, nil),
            emphasis: CTFontCreateWithName("Helvetica-Oblique" as CFString, 9.5, nil),
            code: CTFontCreateWithName("Courier" as CFString, 9, nil),
            codeHeader: CTFontCreateWithName("Courier-Bold" as CFString, 9, nil))
        let padX: CGFloat = 6
        let padY: CGFloat = 5
        let colWidths = pdfColumnWidths(
            table: table, fonts: fonts, padX: padX, totalWidth: state.printable.width)
        let headerCells = pdfCellStrings(
            row: table.headers, alignments: table.alignments, isHeader: true, fonts: fonts)
        let bodyCells = table.rows.map {
            pdfCellStrings(row: $0, alignments: table.alignments, isHeader: false, fonts: fonts)
        }
        let headerHeight = min(
            state.printable.height / 2,
            pdfRowHeight(cells: headerCells, colWidths: colWidths, padX: padX, padY: padY))
        let bodyHeights = bodyCells.map {
            pdfRowHeight(cells: $0, colWidths: colWidths, padX: padX, padY: padY)
        }

        let layout = PDFTableLayout(
            headerCells: headerCells,
            headerHeight: headerHeight,
            colWidths: colWidths,
            padX: padX,
            padY: padY)
        let minimumStartHeight = headerHeight + min(bodyHeights.first ?? 0, state.printable.height / 2)
        if !state.pageOpen || state.cursorY - state.printable.minY < minimumStartHeight {
            state.startNewPage()
        }
        drawPDFTableRow(
            PDFTableRowSpec(
                cells: headerCells,
                height: headerHeight,
                isHeader: true,
                rowIndex: 0),
            layout: layout,
            state: &state)
        drawPDFTableBody(
            bodyCells: bodyCells,
            bodyHeights: bodyHeights,
            layout: layout,
            state: &state)
        state.cursorY = max(state.printable.minY, state.cursorY - 8)
    }

    private struct PDFTableLayout {
        let headerCells: [NSAttributedString]
        let headerHeight: CGFloat
        let colWidths: [CGFloat]
        let padX: CGFloat
        let padY: CGFloat
    }

    private struct PDFTableRowSpec {
        let cells: [NSAttributedString]
        let height: CGFloat
        let isHeader: Bool
        let rowIndex: Int
    }

    private static func drawPDFTableBody(
        bodyCells: [[NSAttributedString]],
        bodyHeights: [CGFloat],
        layout: PDFTableLayout,
        state: inout PDFPaginationState
    ) {
        var hasDrawnRowBelowHeader = false
        for (index, row) in bodyCells.enumerated() {
            var cells = row
            var rowHeight = bodyHeights[index]
            // A row taller than the space left continues on the next page under a repeated header.
            while true {
                if hasDrawnRowBelowHeader, state.cursorY - rowHeight < state.printable.minY {
                    state.startNewPage()
                    drawPDFTableRow(
                        PDFTableRowSpec(
                            cells: layout.headerCells,
                            height: layout.headerHeight,
                            isHeader: true,
                            rowIndex: 0),
                        layout: layout,
                        state: &state)
                    hasDrawnRowBelowHeader = false
                }
                let drawn = drawPDFTableRow(
                    PDFTableRowSpec(
                        cells: cells,
                        height: min(rowHeight, state.cursorY - state.printable.minY),
                        isHeader: false,
                        rowIndex: index + 1),
                    layout: layout,
                    state: &state)
                hasDrawnRowBelowHeader = true
                let rest = zip(cells, drawn).map { cell, length in
                    cell.attributedSubstring(from: NSRange(location: length, length: cell.length - length))
                }
                guard rest.contains(where: { $0.length > 0 }), drawn.contains(where: { $0 > 0 }) else { break }
                cells = rest
                rowHeight = pdfRowHeight(
                    cells: cells, colWidths: layout.colWidths, padX: layout.padX, padY: layout.padY)
            }
        }
    }

    /// Draws one row and returns how many characters of each cell fit.
    @discardableResult
    private static func drawPDFTableRow(
        _ row: PDFTableRowSpec,
        layout: PDFTableLayout,
        state: inout PDFPaginationState
    ) -> [Int] {
        let context = state.context
        let rowBottom = state.cursorY - row.height
        let rowRect = CGRect(
            x: state.printable.minX,
            y: rowBottom,
            width: layout.colWidths.reduce(0, +),
            height: row.height)

        if row.isHeader {
            context.setFillColor(CGColor(gray: 0.94, alpha: 1))
            context.fill(rowRect)
        } else if row.rowIndex.isMultiple(of: 2) {
            context.setFillColor(CGColor(gray: 0.98, alpha: 1))
            context.fill(rowRect)
        }

        context.setStrokeColor(CGColor(gray: 0.78, alpha: 1))
        context.setLineWidth(0.5)

        var x = state.printable.minX
        var drawn = row.cells.map { _ in 0 }
        for (col, colWidth) in layout.colWidths.enumerated() {
            let cellRect = CGRect(x: x, y: rowBottom, width: colWidth, height: row.height)
            context.stroke(cellRect)

            if col < row.cells.count, row.cells[col].length > 0 {
                let textRect = CGRect(
                    x: x + layout.padX,
                    y: rowBottom + layout.padY,
                    width: max(1, colWidth - 2 * layout.padX),
                    height: max(1, row.height - 2 * layout.padY))
                let framesetter = CTFramesetterCreateWithAttributedString(row.cells[col])
                let frame = CTFramesetterCreateFrame(
                    framesetter,
                    CFRange(location: 0, length: 0),
                    CGPath(rect: textRect, transform: nil),
                    nil)
                CTFrameDraw(frame, context)
                drawn[col] = CTFrameGetVisibleStringRange(frame).length
            }
            x += colWidth
        }

        if row.isHeader {
            context.setStrokeColor(CGColor(gray: 0.55, alpha: 1))
            context.setLineWidth(0.75)
            context.move(to: CGPoint(x: rowRect.minX, y: rowBottom))
            context.addLine(to: CGPoint(x: rowRect.maxX, y: rowBottom))
            context.strokePath()
        }

        state.cursorY = rowBottom
        return drawn
    }

    private static func pdfColumnWidths(
        table: MarkdownTable,
        fonts: PDFTableFonts,
        padX: CGFloat,
        totalWidth: CGFloat
    ) -> [CGFloat] {
        let count = table.headers.count
        var ideals = [CGFloat](repeating: 36, count: count)
        let allRows = [table.headers] + table.rows
        for (rowOffset, row) in allRows.enumerated() {
            let isHeader = rowOffset == 0
            for col in 0..<count {
                let text = col < row.count ? row[col] : ""
                let attr = pdfCellString(
                    text,
                    alignment: col < table.alignments.count ? table.alignments[col] : .left,
                    isHeader: isHeader,
                    fonts: fonts)
                let framesetter = CTFramesetterCreateWithAttributedString(attr)
                let fit = CTFramesetterSuggestFrameSizeWithConstraints(
                    framesetter,
                    CFRange(location: 0, length: 0),
                    nil,
                    CGSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude),
                    nil)
                ideals[col] = max(ideals[col], ceil(fit.width) + 2 * padX)
            }
        }

        let idealSum = ideals.reduce(0, +)
        guard idealSum > 0 else {
            return Array(repeating: totalWidth / CGFloat(max(1, count)), count: count)
        }
        if idealSum <= totalWidth {
            let extra = (totalWidth - idealSum) / CGFloat(count)
            return ideals.map { $0 + extra }
        }

        let minimumFloor = min(44, totalWidth / CGFloat(count))
        var widths = ideals.map { max(minimumFloor, $0 * totalWidth / idealSum) }
        // Iteratively trim excess across columns above the floor so wide tables
        // stay within `totalWidth` while keeping equal columns symmetric.
        for _ in 0..<(count + 2) {
            let excess = widths.reduce(0, +) - totalWidth
            guard excess > 0.001 else { break }
            let slack = widths.map { max(0, $0 - minimumFloor) }
            let totalSlack = slack.reduce(0, +)
            guard totalSlack > 0.001 else { break }
            for index in widths.indices where slack[index] > 0 {
                let reduction = min(slack[index], excess * (slack[index] / totalSlack))
                widths[index] -= reduction
            }
        }
        let remainder = totalWidth - widths.reduce(0, +)
        if remainder < 0, let widest = widths.indices.max(by: { widths[$0] < widths[$1] }) {
            widths[widest] = max(minimumFloor, widths[widest] + remainder)
        }
        return widths
    }

    static func pdfTableColumnWidths(
        for table: MarkdownTable,
        totalWidth: CGFloat
    ) -> [CGFloat] {
        let fonts = PDFTableFonts(
            body: CTFontCreateWithName("Helvetica" as CFString, 9.5, nil),
            header: CTFontCreateWithName("Helvetica-Bold" as CFString, 9.5, nil),
            strong: CTFontCreateWithName("Helvetica-Bold" as CFString, 9.5, nil),
            emphasis: CTFontCreateWithName("Helvetica-Oblique" as CFString, 9.5, nil),
            code: CTFontCreateWithName("Courier" as CFString, 9, nil),
            codeHeader: CTFontCreateWithName("Courier-Bold" as CFString, 9, nil))
        return pdfColumnWidths(table: table, fonts: fonts, padX: 6, totalWidth: totalWidth)
    }

    private static func pdfCellStrings(
        row: [String],
        alignments: [MarkdownTableAlignment],
        isHeader: Bool,
        fonts: PDFTableFonts
    ) -> [NSAttributedString] {
        alignments.indices.map { col in
            let raw = col < row.count ? row[col] : ""
            return pdfCellString(
                raw,
                alignment: alignments[col],
                isHeader: isHeader,
                fonts: fonts)
        }
    }

    private static func pdfCellString(
        _ raw: String,
        alignment: MarkdownTableAlignment,
        isHeader: Bool,
        fonts: PDFTableFonts
    ) -> NSAttributedString {
        var ctAlignment: CTTextAlignment = switch alignment {
        case .left: .left
        case .center: .center
        case .right: .right
        }
        let paragraphStyle = withUnsafePointer(to: &ctAlignment) { ptr in
            let setting = CTParagraphStyleSetting(
                spec: .alignment,
                valueSize: MemoryLayout<CTTextAlignment>.size,
                value: ptr)
            return CTParagraphStyleCreate([setting], 1)
        }
        let normalized = MarkdownDocument.normalizingLineBreakTags(in: raw)
        return inlinePDFString(
            normalized,
            body: isHeader ? fonts.header : fonts.body,
            strong: fonts.strong,
            emphasis: fonts.emphasis,
            code: isHeader ? fonts.codeHeader : fonts.code,
            paragraphStyle: paragraphStyle)
    }

    private static func pdfRowHeight(
        cells: [NSAttributedString],
        colWidths: [CGFloat],
        padX: CGFloat,
        padY: CGFloat
    ) -> CGFloat {
        var tallest: CGFloat = 14
        for (col, colWidth) in colWidths.enumerated() where col < cells.count {
            let framesetter = CTFramesetterCreateWithAttributedString(cells[col])
            let fit = CTFramesetterSuggestFrameSizeWithConstraints(
                framesetter,
                CFRange(location: 0, length: 0),
                nil,
                CGSize(width: max(1, colWidth - 2 * padX), height: CGFloat.greatestFiniteMagnitude),
                nil)
            tallest = max(tallest, ceil(fit.height))
        }
        return tallest + 2 * padY
    }

    private static func bottomY(of frame: CTFrame, in rect: CGRect) -> CGFloat {
        let lines = CTFrameGetLines(frame)
        let count = CFArrayGetCount(lines)
        guard count > 0, let rawLine = CFArrayGetValueAtIndex(lines, count - 1) else { return rect.maxY }
        var origins = [CGPoint](repeating: .zero, count: count)
        CTFrameGetLineOrigins(frame, CFRange(location: 0, length: 0), &origins)
        let lastLine = unsafeBitCast(rawLine, to: CTLine.self)
        var descent: CGFloat = 0
        var leading: CGFloat = 0
        CTLineGetTypographicBounds(lastLine, nil, &descent, &leading)
        return rect.minY + origins[count - 1].y - descent - max(0, leading)
    }

    private static func inlinePDFString(
        _ raw: String,
        body: CTFont,
        strong: CTFont,
        emphasis: CTFont,
        code: CTFont,
        paragraphStyle: CTParagraphStyle? = nil
    ) -> NSAttributedString {
        guard !raw.isEmpty else { return NSAttributedString() }
        let parsed = (try? AttributedString(
            markdown: raw,
            options: AttributedString.MarkdownParsingOptions(
                interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            ?? AttributedString(raw)
        let result = NSMutableAttributedString()
        let fontKey = NSAttributedString.Key(kCTFontAttributeName as String)
        let styleKey = NSAttributedString.Key(kCTParagraphStyleAttributeName as String)
        for run in parsed.runs {
            let text = String(parsed[run.range].characters)
            let intent = run.inlinePresentationIntent ?? []
            let font: CTFont = if intent.contains(.code) {
                code
            } else if intent.contains(.stronglyEmphasized) {
                strong
            } else if intent.contains(.emphasized) {
                emphasis
            } else {
                body
            }
            var attrs: [NSAttributedString.Key: Any] = [fontKey: font]
            if let paragraphStyle { attrs[styleKey] = paragraphStyle }
            result.append(NSAttributedString(string: text, attributes: attrs))
        }
        return result
    }

    private static func cleanPlainTableCell(_ raw: String) -> String {
        let withSpaces = MarkdownDocument.normalizingLineBreakTags(in: raw)
            .replacingOccurrences(of: "\n", with: " / ")
        let parsed = (try? AttributedString(
            markdown: withSpaces,
            options: AttributedString.MarkdownParsingOptions(
                interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            ?? AttributedString(withSpaces)
        return String(parsed.characters)
    }

    private static func formatPlainRow(
        _ row: [String],
        widths: [Int],
        alignments: [MarkdownTableAlignment]
    ) -> String {
        widths.indices.map { col in
            let text = col < row.count ? row[col] : ""
            let alignment = col < alignments.count ? alignments[col] : .left
            return padCell(text, width: widths[col], alignment: alignment)
        }.joined(separator: " | ")
    }

    private static func padCell(
        _ text: String,
        width: Int,
        alignment: MarkdownTableAlignment
    ) -> String {
        let gap = max(0, width - text.count)
        switch alignment {
        case .left:
            return text + String(repeating: " ", count: gap)
        case .right:
            return String(repeating: " ", count: gap) + text
        case .center:
            let leading = gap / 2
            let trailing = gap - leading
            return String(repeating: " ", count: leading) + text + String(repeating: " ", count: trailing)
        }
    }
}
