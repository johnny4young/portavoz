import PortavozCore
import SwiftUI
import PortavozDesignKit

/// Block-level markdown renderer for summaries, notes, and Ask responses:
/// headings, bullets, checkboxes, coauthoring marks, quotes, fenced code, and GFM tables.
struct MarkdownText: View {
    let document: MarkdownDocument
    var citationCount: Int = 0

    init(text: String, citationCount: Int = 0) {
        self.document = MarkdownDocument.parse(text)
        self.citationCount = citationCount
    }

    init(document: MarkdownDocument, citationCount: Int = 0) {
        self.document = document
        self.citationCount = citationCount
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            ForEach(Array(document.blocks.enumerated()), id: \.offset) { _, block in
                blockView(block)
            }
        }
        .tint(PVDesign.green)
        .textSelection(.enabled)
    }

    @ViewBuilder
    private func blockView(_ block: MarkdownBlock) -> some View {
        switch block {
        case .heading(let level, let headingText):
            headingView(level: level, text: headingText)
        case .checkbox(let checked, let itemText):
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: checked ? "checkmark.square" : "square")
                    .foregroundStyle(.ink3)
                    .imageScale(.small)
                inlineText(itemText)
                    .strikethrough(checked)
            }
        case .coauthorBullet(let bulletText):
            // Coauthoring (D28): distinguishes bullets born from the user's notes.
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(verbatim: "▸").foregroundStyle(PVDesign.accent)
                inlineText(bulletText)
                    .fontWeight(.medium)
            }
        case .bullet(let bulletText):
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(verbatim: "•").foregroundStyle(.ink3)
                inlineText(bulletText)
            }
        case .blockquote(let quoteText):
            inlineText(quoteText)
                .font(.callout)
                .foregroundStyle(.ink3)
        case .codeBlock(_, let code):
            ScrollView(.horizontal, showsIndicators: true) {
                Text(verbatim: code)
                    .font(.callout.monospaced())
                    .tracking(0)
                    .foregroundStyle(PVDesign.ink)
                    .padding(.horizontal, PVDesign.space3)
                    .padding(.vertical, PVDesign.space2)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
            .fixedSize(horizontal: false, vertical: true)
            .pvCardSurface(cornerRadius: PVDesign.radiusSmall)
            .padding(.vertical, 2)
        case .paragraph(let paragraphText):
            inlineText(paragraphText)
        case .table(let table):
            MarkdownTableView(table: table, citationCount: citationCount)
                .padding(.vertical, 4)
        }
    }

    @ViewBuilder
    private func headingView(level: Int, text: String) -> some View {
        switch level {
        case 1:
            inlineText(text)
                .font(.title2.bold())
                .padding(.top, 4)
        case 2:
            inlineText(text)
                .font(.headline)
                .padding(.top, 8)
        default:
            inlineText(text)
                .font(.subheadline.bold())
                .padding(.top, 6)
        }
    }

    private func inlineText(_ raw: String) -> Text {
        MarkdownInlineRenderer.textView(for: raw, citationCount: citationCount)
    }
}
