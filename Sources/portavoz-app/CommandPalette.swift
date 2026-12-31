import AppKit
import ApplicationKit
import PortavozCore
import SwiftUI

/// The ⌘K ask-your-week palette: AppKit owns only panel, navigation, and
/// clipboard concerns. Query/answer state belongs to CommandPaletteModel and
/// all business coordination enters through the shared Ask application flow.
@MainActor
final class CommandPaletteController {
    let model: CommandPaletteModel
    private let panel = CommandPalettePanelController()

    /// Registered by ContentView (the only place with `openWindow`); lets a
    /// citation reopen the library window when it was closed.
    var openMainWindow: (() -> Void)?
    /// Composition-owned navigation request. The controller never reaches a
    /// Store or mutates SwiftUI route state directly.
    var onOpenCitation: ((AskCitation) -> Void)?

    init(model: CommandPaletteModel) {
        self.model = model
        model.onProRefused = { [weak self] in
            self?.hide()
            self?.openMainWindow?()
        }
    }

    func toggle() {
        if panel.isVisible {
            hide()
        } else {
            show()
        }
    }

    func show() {
        model.reset()
        model.startObservingHistory()
        panel.show(controller: self, model: model)
    }

    func hide() {
        panel.close()
        model.reset()
    }

    /// A citation: open the meeting and seek the player to that moment.
    func navigate(to citation: AskCitation) {
        hide()
        onOpenCitation?(citation)
        openMainWindow?()
    }

    func navigate(to hit: AskSearchResult) {
        model.recordCurrentQuery()
        navigate(to: AskCitation(
            segmentID: hit.segmentID,
            meetingID: hit.meetingID,
            meetingTitle: hit.meetingTitle,
            timestamp: hit.timestamp,
            text: hit.snippet))
    }

    func copyAnswer() {
        guard let markdown = model.markdownAnswer() else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(markdown, forType: .string)
    }
}

/// Spotlight-style floating panel: 620 pt, radius 16, material, and key so its
/// text field remains a real keyboard destination. Closing it also
/// discards/cancels state.
@MainActor
final class CommandPalettePanelController {
    private var panel: PalettePanel?

    var isVisible: Bool { panel != nil }

    func show(
        controller: CommandPaletteController,
        model: CommandPaletteModel
    ) {
        guard panel == nil else { return }
        let panel = Self.makePanel()
        panel.onResignKey = { [weak controller] in controller?.hide() }
        panel.contentView = NSHostingView(
            rootView: CommandPaletteView(
                controller: controller,
                model: model)
                .portavozLocalized()
                .portavozSurfaceAppearance()
                .tint(PVDesign.controlTint))
        if let screen = NSScreen.main {
            let frame = screen.visibleFrame
            panel.setFrameOrigin(NSPoint(
                x: frame.midX - 310,
                y: frame.minY + frame.height * 0.62))
        }
        panel.makeKeyAndOrderFront(nil)
        self.panel = panel
    }

    func close() {
        panel?.onResignKey = nil
        panel?.orderOut(nil)
        panel = nil
    }

    static func makePanel() -> PalettePanel {
        let panel = PalettePanel(
            contentRect: NSRect(x: 0, y: 0, width: 620, height: 76),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false)
        panel.level = UITestWindowPlacement.floatingPanelLevel()
        panel.identifier = NSUserInterfaceItemIdentifier("command-palette-window")
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        // Best-effort parity with the other floating panels when sharing screen.
        panel.sharingType = .none
        return panel
    }
}

final class PalettePanel: NSPanel {
    var onResignKey: (() -> Void)?
    override var canBecomeKey: Bool { true }

    override func resignKey() {
        super.resignKey()
        onResignKey?()
    }
}

private struct CommandPaletteView: View {
    let controller: CommandPaletteController
    let model: CommandPaletteModel
    @State private var focused = true

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            inputRow
            if model.state.isAnswering {
                PVDivider()
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Searching your meetings…").foregroundStyle(.ink3)
                }
                .padding(12)
                .accessibilityIdentifier("palette-progress")
            } else if let answer = model.state.answer {
                PVDivider()
                answerView(answer)
            } else if !model.state.hits.isEmpty || !model.state.recentSuggestions.isEmpty {
                PVDivider()
                if !model.state.hits.isEmpty {
                    hitsList
                }
                if !model.state.recentSuggestions.isEmpty {
                    if !model.state.hits.isEmpty { PVDivider() }
                    historyList
                }
            }
        }
        .frame(width: 620)
        .pvFloatingPanelSurface(cornerRadius: 16, material: .regularMaterial)
        .onExitCommand { controller.hide() }
        .onAppear { focused = true }
    }

    private var inputRow: some View {
        HStack(spacing: 10) {
            Image(systemName: PVSymbol.ask)
                .foregroundStyle(PVDesign.accent)
            SearchQueryTextField(
                placeholder: L10n.text("Ask your week…"),
                text: Binding(
                    get: { model.state.query },
                    set: { model.updateQuery($0) }),
                isFocused: $focused,
                identifier: "palette-query-field",
                font: .preferredFont(forTextStyle: .title3),
                onSubmit: { model.submit() },
                onMoveUp: { model.recallPrevious() },
                onMoveDown: { model.recallNext() },
                onCancel: {
                    if model.cancelRecallOrClear() { return true }
                    controller.hide()
                    return true
                })
                .accessibilityIdentifier("palette-query-field")
            Label("Library", systemImage: "books.vertical")
                .font(.caption)
                .foregroundStyle(.ink3)
                .help(L10n.text(
                    "Searches only your meeting library"))
                .accessibilityLabel(L10n.text("Answer source: Library"))
                .accessibilityIdentifier("palette-source-library")
            if model.state.answer != nil {
                Button {
                    controller.copyAnswer()
                } label: {
                    Image(systemName: "doc.on.doc")
                }
                .buttonStyle(.plain)
                .foregroundStyle(.ink3)
                .keyboardShortcut("c", modifiers: [.command, .shift])
                .help(L10n.text("Copy answer with citations (Markdown)"))
                .accessibilityLabel(L10n.text("Copy answer with citations (Markdown)"))
                .accessibilityIdentifier("palette-copy-answer")
            }
        }
        .padding(14)
    }

    private var historyList: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("Recent searches")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.ink3)
                .padding(.horizontal, 14)
                .padding(.top, 4)
            ForEach(Array(model.state.recentSuggestions.enumerated()), id: \.element.id) { index, entry in
                let highlighted = model.state.highlightedHistoryID == entry.id
                HStack(spacing: 6) {
                    Button {
                        model.selectHistory(entry)
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: PVSymbol.history)
                                .font(.caption)
                                .foregroundStyle(highlighted ? PVDesign.accent : PVDesign.ink3)
                                .accessibilityHidden(true)
                            Text(verbatim: entry.query)
                                .fontWeight(highlighted ? .semibold : .regular)
                                .lineLimit(1)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(highlighted ? .isSelected : [])
                    .accessibilityIdentifier("palette-history-\(index)")

                    Button {
                        model.removeHistory(entry.id)
                    } label: {
                        Image(systemName: "xmark")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.ink3)
                            .frame(width: 18, height: 18)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(L10n.text("Remove from search history"))
                    .accessibilityLabel(L10n.format("Remove \"%@\" from search history", entry.query))
                    .accessibilityIdentifier("palette-history-remove-\(index)")
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 5)
                .background(
                    highlighted ? PVDesign.accent.opacity(PVDesign.chipTint) : .clear,
                    in: RoundedRectangle(cornerRadius: 6))
            }
        }
        .padding(.vertical, 4)
    }

    private var hitsList: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(Array(model.state.hits.enumerated()), id: \.element.segmentID) { index, hit in
                Button {
                    controller.navigate(to: hit)
                } label: {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(hit.snippet).lineLimit(1)
                        Text(PVFont.timeCoded(hit.meetingTitle, at: AskMarkdown.clock(hit.timestamp)))
                            .font(.caption)
                            .foregroundStyle(.ink3)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(.horizontal, 14)
                .padding(.vertical, 5)
                .accessibilityIdentifier("palette-hit-\(index)")
            }
            Text("Enter for a full answer with sources.")
                .font(.caption2)
                .foregroundStyle(.ink3)
                .padding(.horizontal, 14)
                .padding(.vertical, 6)
        }
        .padding(.vertical, 4)
    }

    private func answerView(_ answer: CommandPaletteModel.PaletteAnswer) -> some View {
        let document = MarkdownDocument.parse(answer.text)
        return VStack(alignment: .leading, spacing: 8) {
            if let range = answer.appliedDateRange {
                AskDateFilterChip(
                    range: range,
                    chipIdentifier: "palette-date-filter-chip",
                    removeIdentifier: "palette-date-filter-remove",
                    isBusy: model.state.isAnswering,
                    onRemove: { model.removeDateFilter() })
            }
            if let error = model.state.dateFilterError {
                Label(error, systemImage: PVSymbol.error)
                    .font(.caption)
                    .foregroundStyle(.ink3)
                    .accessibilityIdentifier("palette-date-filter-error")
            }
            if document.hasStructuredBlocks {
                ScrollView {
                    MarkdownText(document: document, citationCount: answer.citations.count)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 340)
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("palette-answer")
            } else {
                MarkdownInlineRenderer.textView(
                    for: answer.text,
                    citationCount: answer.citations.count,
                    markerFont: .system(size: 13, weight: .semibold))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityIdentifier("palette-answer")
            }
            if let status = AskAnswerPresentation.statusText(
                for: answer.generationOutcome,
                hasCitations: !answer.citations.isEmpty
            ) {
                Label(status, systemImage: "cpu")
                    .font(.caption)
                    .foregroundStyle(.ink3)
                    .accessibilityIdentifier(
                        "palette-generation-\(answer.generationOutcome.rawValue)")
            }
            if !answer.citations.isEmpty {
                FlowCitations(citations: answer.citations) { citation in
                    controller.navigate(to: citation)
                }
            }
        }
        .padding(14)
    }
}

/// Citation chips: `↗ {title} · {mm:ss}` — the capsule language of the DS.
private struct FlowCitations: View {
    let citations: [AskCitation]
    let onTap: (AskCitation) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(Array(citations.enumerated()), id: \.offset) { index, citation in
                Button {
                    onTap(citation)
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.up.right")
                            .font(.caption2)
                        Text(PVFont.timeCoded(
                            citation.meetingTitle, at: AskMarkdown.clock(citation.timestamp), weight: .semibold))
                            .lineLimit(1)
                    }
                    .font(.caption.weight(.semibold))
                    .pvPill(PVDesign.line)
                }
                .buttonStyle(.plain)
                .help(citation.text)
                .accessibilityIdentifier("palette-citation-\(index)")
            }
        }
    }
}
