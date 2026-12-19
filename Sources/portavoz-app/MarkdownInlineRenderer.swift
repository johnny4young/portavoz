import Foundation
import PortavozCore
import SwiftUI
import PortavozDesignKit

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

    /// A run of styled text, or the `[n]` marker of citation `n`.
    enum Piece: Equatable {
        case text(AttributedString)
        case marker(Int)
    }

    /// Splits `[n]` markers that point at a citation out of the text; a space before
    /// a marker goes, as the marker sits against its word. Markers in code or links stay text.
    static func pieces(of attr: AttributedString, citationCount: Int) -> [Piece] {
        guard !attr.characters.isEmpty else { return [] }
        let plain = String(attr.characters)
        let matches = citationCount > 0 ? plain.matches(of: #/ ?\[(\d{1,2})\]/#) : []

        var pieces: [Piece] = []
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
                pieces.append(.text(AttributedString(attr[emittedCursor..<attrStart])))
            }
            pieces.append(.marker(number))
            emittedCursor = attrEnd
        }

        if emittedCursor < attr.endIndex {
            pieces.append(.text(AttributedString(attr[emittedCursor..<attr.endIndex])))
        }
        return pieces
    }

    static func textView(
        for raw: String,
        citationCount: Int = 0,
        normalizeLineBreaks: Bool = false,
        markerFont: Font = .system(size: 15, weight: .semibold)
    ) -> Text {
        let parts = pieces(
            of: attributed(raw, normalizeLineBreaks: normalizeLineBreaks),
            citationCount: citationCount
        ).map { piece in
            switch piece {
            case .text(let run): Text(run)
            case .marker(let number): citationMarker(number, font: markerFont)
            }
        }
        guard let first = parts.first else { return Text(verbatim: "") }
        return parts.dropFirst().reduce(first) { combined, next in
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
