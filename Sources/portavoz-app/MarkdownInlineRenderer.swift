import Foundation
import PortavozCore
import SwiftUI

/// Renders inline Markdown (**bold**, *italic*, `code`, ~~strikethrough~~,
/// links) and optionally substitutes valid `[n]` citation markers without
/// breaking enclosing emphasis spans.
enum MarkdownInlineRenderer {
    static func attributed(
        _ raw: String,
        normalizeLineBreaks: Bool = false
    ) -> AttributedString {
        let text = normalizeLineBreaks
            ? MarkdownDocument.normalizingLineBreakTags(in: raw)
            : raw
        guard !text.isEmpty else { return AttributedString() }
        return (try? AttributedString(
            markdown: text,
            options: AttributedString.MarkdownParsingOptions(
                interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            ?? AttributedString(text)
    }

    static func textView(
        for raw: String,
        citationCount: Int = 0,
        normalizeLineBreaks: Bool = false,
        markerFont: Font = .system(size: 15, weight: .semibold)
    ) -> Text {
        let attr = attributed(raw, normalizeLineBreaks: normalizeLineBreaks)
        guard citationCount > 0 else { return Text(attr) }

        let plain = String(attr.characters)
        let matches = plain.matches(of: #/ ?\[(\d{1,2})\]/#)
        guard !matches.isEmpty else { return Text(attr) }

        var parts: [Text] = []
        var stringCursor = plain.startIndex
        var attrCursor = attr.startIndex
        var emittedCursor = attr.startIndex

        for match in matches {
            let startDistance = plain.distance(from: stringCursor, to: match.range.lowerBound)
            let matchLength = plain.distance(from: match.range.lowerBound, to: match.range.upperBound)
            let attrStart = attr.characters.index(attrCursor, offsetBy: startDistance)
            let attrEnd = attr.characters.index(attrStart, offsetBy: matchLength)
            stringCursor = match.range.upperBound
            attrCursor = attrEnd

            guard let number = Int(match.output.1),
                  number >= 1,
                  number <= citationCount,
                  !hasProtectedAttribute(in: attr[attrStart..<attrEnd])
            else { continue }

            if emittedCursor < attrStart {
                parts.append(Text(AttributedString(attr[emittedCursor..<attrStart])))
            }
            parts.append(citationMarker(number, font: markerFont))
            emittedCursor = attrEnd
        }

        if emittedCursor < attr.endIndex {
            parts.append(Text(AttributedString(attr[emittedCursor..<attr.endIndex])))
        }
        guard !parts.isEmpty else { return Text(attr) }
        return parts.dropFirst().reduce(parts[0]) { combined, next in
            Text("\(combined)\(next)")
        }
    }

    static func citationMarker(_ number: Int, font: Font) -> Text {
        let glyph = Text(Image(systemName: "\(number).circle.fill"))
            .font(font)
            .foregroundStyle(PVDesign.green)
        return Text("\(Text(verbatim: "\u{2009}"))\(glyph)")
    }

    private static func hasProtectedAttribute(in slice: AttributedSubstring) -> Bool {
        slice.runs.contains { run in
            run.inlinePresentationIntent?.contains(.code) == true || run.link != nil
        }
    }
}
