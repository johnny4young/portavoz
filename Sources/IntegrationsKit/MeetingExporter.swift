import CoreGraphics
import CoreText
import Foundation
import PortavozCore

/// Renders a meeting into shareable documents (L0 of the sharing ladder,
/// D12). Markdown is the canonical open format; the PDF is typeset from
/// that same markdown with CoreText — no AppKit, so it works on iOS too.
public enum MeetingExporter {
    // MARK: - Markdown

    /// `actionItemOwners` is for a cast in `speakers` that leaves out voices without a
    /// line: a task can still belong to one of them.
    public static func markdown(
        meeting: Meeting,
        speakers: [Speaker],
        segments: [TranscriptSegment],
        summary: SummaryDraft? = nil,
        actionItemOwners: [Speaker]? = nil,
        summaryVersion: Int? = nil,
        correctionProvenance: TranscriptCorrectionExportProvenance? = nil,
        translationLanguage: String? = nil
    ) -> String {
        var parts: [String] = ["# \(meeting.title)"]

        var facts = [meeting.startedAt.formatted(date: .abbreviated, time: .shortened)]
        if let ended = meeting.endedAt {
            facts.append("\(max(1, Int(ended.timeIntervalSince(meeting.startedAt) / 60))) min")
        }
        if !speakers.isEmpty {
            facts.append("\(speakers.count) speaker(s)")
        }
        facts.append("transcrito localmente por Portavoz")
        parts.append("> " + facts.joined(separator: " · "))

        if let summary {
            let versionTag = summaryVersion.map { " (v\($0) · \(summary.language))" } ?? " (\(summary.language))"
            var block = "## Summary\(versionTag)\n\n"
            let summaryMarkdown = summary.actionItems.isEmpty
                ? summary.markdown
                : removingActionItemsBlock(from: summary.markdown)
            block += demoteHeadings(in: summaryMarkdown)
            if !summary.actionItems.isEmpty {
                block += "\n\n### \(SummaryActionItemsHeading.text(for: summary.language))\n"
                let labelsByID = Dictionary(
                    uniqueKeysWithValues: (actionItemOwners ?? speakers).map { ($0.id, displayName($0)) })
                for item in summary.actionItems {
                    let mark = item.isDone ? "x" : " "
                    let resolvedOwner = item.ownerSpeakerID.flatMap { labelsByID[$0] } ?? item.ownerHint
                    let owner = resolvedOwner.map { " — \($0)" } ?? ""
                    let deadline = item.deadlineText.map { " (\($0))" } ?? ""
                    block += "- [\(mark)] \(item.text)\(owner)\(deadline)\n"
                }
            }
            parts.append(block.trimmingCharacters(in: .whitespacesAndNewlines))
        }

        if !segments.isEmpty {
            let labelsByID = Dictionary(
                uniqueKeysWithValues: speakers.map { ($0.id, displayName($0)) })
            var block = "## Transcript" + (translationLanguage.map {
                " (\(languageName($0)) translation, made on this Mac)"
            } ?? "") + "\n"
            for segment in segments {
                let label = segment.speakerID.flatMap { labelsByID[$0] } ?? "?"
                block += "\n- **[\(timestamp(segment.startTime))] \(label):** \(segment.text)"
            }
            parts.append(block)
        }

        if let correctionProvenance {
            parts.append(correctionProvenanceMarkdown(correctionProvenance))
        }

        return parts.joined(separator: "\n\n") + "\n"
    }

    static func languageName(_ code: String) -> String {
        code == "es" ? "Spanish" : code == "en" ? "English" : code
    }

    private static func correctionProvenanceMarkdown(
        _ provenance: TranscriptCorrectionExportProvenance
    ) -> String {
        var lines = [
            "## Transcript correction provenance",
            "",
            "> Corrected text is a local overlay. The accepted transcript and original audio remain unchanged.",
            "",
            "- Accepted transcript revision: \(provenance.baseTranscriptRevision)",
            "- Correction revision: `\(provenance.correctionRevision.rawValue)`",
            "- Applied corrections: \(provenance.activeCorrectionIDs.count)"
        ]
        let mappings = provenance.sourceSegmentIDsByExportedSegmentID.sorted {
            $0.key.uuidString < $1.key.uuidString
        }
        if !mappings.isEmpty {
            lines.append("- Corrected row sources:")
            for (rowID, sourceIDs) in mappings {
                let sources = sourceIDs.map(\.uuidString).joined(separator: ", ")
                lines.append("  - `\(rowID.uuidString)` ← `\(sources)`")
            }
        }
        return lines.joined(separator: "\n")
    }

    /// The summary's own `##` headings become `###` so they nest under
    /// the document's "## Summary" section instead of colliding with it.
    static func demoteHeadings(in markdown: String) -> String {
        let lines = MarkdownDocument.normalizedLines(markdown)
        var activeFence: MarkdownDocument.CodeFence?
        return lines.indices.map { index in
            let line = lines[index]
            if let fence = activeFence {
                if fence.isClosed(by: line) { activeFence = nil }
                return line
            }
            if let opening = MarkdownDocument.closedFenceOpening(in: lines, at: index) {
                activeFence = opening
                return line
            }
            return line.hasPrefix("## ") ? "#\(line)" : line
        }.joined(separator: "\n")
    }

    static func displayName(_ speaker: Speaker) -> String {
        speaker.displayName ?? speaker.label
    }

    static func timestamp(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds.rounded()))
        return String(format: "%02d:%02d", total / 60, total % 60)
    }

    // MARK: - Summary copy (plain text / Markdown / Slack mrkdwn)

    public enum SummaryFormat: String, CaseIterable, Sendable {
        case plainText
        case markdown
        case slack
        case notion
        case email
    }

    /// The summary (overview + sections + pending items) rendered for the
    /// clipboard. Markdown is canonical; plain text strips syntax; Slack uses
    /// mrkdwn (`*bold*`, `•` bullets, no `#` headings — what Slack renders);
    /// Notion formats an opening callout plus native Markdown checklists;
    /// Email strips raw syntax into a ready-to-send digest.
    public static func summary(
        _ summary: SummaryDraft,
        speakers: [Speaker] = [],
        format: SummaryFormat
    ) -> String {
        var markdown = summary.markdown
        if !summary.actionItems.isEmpty {
            // The snapshot's own "## Action Items" block duplicates what we
            // are about to append with the REAL done-state from the library.
            markdown = removingActionItemsBlock(from: markdown)
            let labelsByID = Dictionary(
                uniqueKeysWithValues: speakers.map { ($0.id, displayName($0)) })
            markdown += "\n\n## \(SummaryActionItemsHeading.text(for: summary.language))\n"
            for item in summary.actionItems {
                let mark = item.isDone ? "x" : " "
                let resolvedOwner = item.ownerSpeakerID.flatMap { labelsByID[$0] } ?? item.ownerHint
                let owner = resolvedOwner.map { " — \($0)" } ?? ""
                let deadline = item.deadlineText.map { " (\($0))" } ?? ""
                markdown += "- [\(mark)] \(item.text)\(owner)\(deadline)\n"
            }
        }
        return render(markdown, format: format)
    }

    /// Shapes any Portavoz-authored Markdown — a summary, a recap — for one
    /// channel. One renderer keeps every shared surface using the same
    /// conventions instead of each growing its own Slack dialect.
    public static func render(_ markdown: String, format: SummaryFormat) -> String {
        let trimmed = markdown.trimmingCharacters(in: .whitespacesAndNewlines)
        switch format {
        case .markdown: return trimmed + "\n"
        case .plainText: return renderLines(trimmed, slack: false)
        case .slack: return renderLines(trimmed, slack: true)
        case .notion: return renderNotion(trimmed)
        case .email: return renderEmail(trimmed)
        }
    }

    /// Formats Markdown for direct paste into Notion: converts the opening
    /// overview paragraph into a callout quote and normalizes `▸ ` coauthoring
    /// bullets to native `- ` list items while keeping headings, tables, and checkboxes.
    private static func renderNotion(_ markdown: String) -> String {
        let lines = MarkdownDocument.normalizedLines(markdown)
        var out: [String] = []
        var seenHeading = false
        var activeFence: MarkdownDocument.CodeFence?
        var index = 0

        while index < lines.count {
            let line = lines[index]
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if let fence = activeFence {
                if fence.isClosed(by: line) { activeFence = nil }
                out.append(line)
                index += 1
                continue
            }
            if let opening = MarkdownDocument.closedFenceOpening(in: lines, at: index) {
                activeFence = opening
                out.append(line)
                index += 1
                continue
            }
            if let (_, nextIndex) = MarkdownDocument.parseTable(in: lines, startingAt: index) {
                // Notion renders GFM pipe tables natively; never wrap them in callouts.
                out.append(contentsOf: lines[index..<nextIndex])
                index = nextIndex
                continue
            }
            if trimmed.hasPrefix("#") {
                seenHeading = true
                out.append(line)
            } else if !seenHeading, !trimmed.isEmpty {
                out.append("> \(trimmed)")
            } else if trimmed.hasPrefix("▸ ") {
                out.append("- " + trimmed.dropFirst(2))
            } else {
                out.append(line)
            }
            index += 1
        }
        return out.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines) + "\n"
    }

    /// Formats a clean, syntax-free email digest ready to paste into Mail/Gmail.
    private static func renderEmail(_ markdown: String) -> String {
        let lines = MarkdownDocument.normalizedLines(markdown)
        var out: [String] = []
        var activeFence: MarkdownDocument.CodeFence?
        var index = 0

        while index < lines.count {
            let line = lines[index]
            // Mail shows fence markers literally, so only the code lines are kept.
            if let fence = activeFence {
                if fence.isClosed(by: line) {
                    activeFence = nil
                } else {
                    out.append(line)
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
                out.append(contentsOf: formatPlainTable(table, wrapInFence: false))
                index = nextIndex
                continue
            }
            out.append(renderEmailLine(line))
            index += 1
        }
        return out.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines) + "\n"
    }

    private static func renderEmailLine(_ line: String) -> String {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        if let hashes = trimmed.firstIndex(where: { $0 != "#" }), trimmed.hasPrefix("#") {
            let heading = inlines(
                trimmed[hashes...].trimmingCharacters(in: .whitespaces),
                slack: false)
            return "\(heading):"
        }
        if let range = trimmed.range(of: #"^[-*] \[( |x)\] "#, options: .regularExpression) {
            let done = trimmed[range].contains("x")
            let text = inlines(String(trimmed[range.upperBound...]), slack: false)
            return done ? "- [Done] \(text)" : "- [ ] \(text)"
        }
        if let range = trimmed.range(of: #"^([-*] |▸ )"#, options: .regularExpression) {
            let text = inlines(String(trimmed[range.upperBound...]), slack: false)
            return "- \(text)"
        }
        return inlines(line, slack: false)
    }

    /// Rewrites summary markdown for Slack or plain text, keeping GFM tables
    /// aligned and readable in channels that do not render pipe tables.
    private static func renderLines(_ markdown: String, slack: Bool) -> String {
        let lines = MarkdownDocument.normalizedLines(markdown)
        var out: [String] = []
        var activeFence: MarkdownDocument.CodeFence?
        var index = 0

        while index < lines.count {
            let line = lines[index]
            // Slack renders fences; plain text keeps only the code lines.
            if let fence = activeFence {
                let closes = fence.isClosed(by: line)
                if closes { activeFence = nil }
                if slack || !closes { out.append(line) }
                index += 1
                continue
            }
            if let opening = MarkdownDocument.closedFenceOpening(in: lines, at: index) {
                activeFence = opening
                if slack { out.append(line) }
                index += 1
                continue
            }
            if let (table, nextIndex) = MarkdownDocument.parseTable(in: lines, startingAt: index) {
                out.append(contentsOf: formatPlainTable(table, wrapInFence: slack))
                index = nextIndex
                continue
            }
            out.append(renderLine(line, slack: slack))
            index += 1
        }
        return out.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines) + "\n"
    }

    private static func renderLine(_ line: String, slack: Bool) -> String {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        if let hashes = trimmed.firstIndex(where: { $0 != "#" }), trimmed.hasPrefix("#") {
            let text = trimmed[hashes...].trimmingCharacters(in: .whitespaces)
            return slack ? "*\(inlines(text, slack: true))*" : inlines(text, slack: false)
        }
        if let range = trimmed.range(of: #"^[-*] \[( |x)\] "#, options: .regularExpression) {
            let done = trimmed[range].contains("x")
            let text = String(trimmed[range.upperBound...])
            let box = done ? "✓" : "☐"
            return "• \(box) \(inlines(text, slack: slack))"
        }
        if let range = trimmed.range(of: #"^([-*] |▸ )"#, options: .regularExpression) {
            let text = String(trimmed[range.upperBound...])
            return "• \(inlines(text, slack: slack))"
        }
        return inlines(line, slack: slack)
    }

    /// Rewrites inline emphasis: plain text strips `**`/`*`/`_`; Slack folds
    /// `**bold**` into its single-star bold.
    private static func inlines(_ text: String, slack: Bool) -> String {
        if slack {
            return text.replacingOccurrences(of: "**", with: "*")
        }
        return text
            .replacingOccurrences(of: "**", with: "")
            .replacingOccurrences(of: "`", with: "")
    }

    // MARK: - PDF (CoreText, US Letter)

    public enum ExportError: Error, LocalizedError {
        case pdfContextFailed

        public var errorDescription: String? {
            switch self {
            case .pdfContextFailed: return "could not create the PDF context"
            }
        }
    }

    /// Typesets exporter markdown (including GFM tables) into a paginated PDF.
    public static func pdf(fromMarkdown markdown: String) throws -> Data {
        try pdf(from: pdfItems(fromMarkdown: markdown))
    }

    /// Flattened attributed-string representation for callers outside PDF pagination.
    static func attributedString(fromMarkdown markdown: String) -> NSAttributedString {
        let output = NSMutableAttributedString()
        let codeFont = CTFontCreateWithName("Courier" as CFString, 10, nil)
        let fontKey = NSAttributedString.Key(kCTFontAttributeName as String)
        for item in pdfItems(fromMarkdown: markdown) {
            switch item {
            case .text(let attributed):
                output.append(attributed)
            case .table(let table):
                let plainLines = formatPlainTable(table, wrapInFence: false).joined(separator: "\n")
                output.append(NSAttributedString(string: plainLines + "\n", attributes: [fontKey: codeFont]))
            }
        }
        return output
    }

    static func pdf(from attributed: NSAttributedString) throws -> Data {
        try pdf(from: [.text(attributed)])
    }
}

extension MeetingExporter {
    /// Drops the snapshot's canonical action-items block (up to the next heading
    /// or the end) so exports carry one authoritative pending list.
    static func removingActionItemsBlock(from markdown: String) -> String {
        var lines = markdown.components(separatedBy: "\n")
        guard let start = lines.lastIndex(where: {
            let line = $0.trimmingCharacters(in: .whitespaces)
            return line.hasPrefix("## ")
                && SummaryActionItemsHeading.isCanonical(String(line.dropFirst(3)))
        }) else { return markdown }
        var end = start + 1
        while end < lines.count,
            !lines[end].trimmingCharacters(in: .whitespaces).hasPrefix("## ") {
            end += 1
        }
        lines.removeSubrange(start..<end)
        return lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
