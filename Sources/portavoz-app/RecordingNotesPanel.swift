import PortavozCore
import SwiftUI

/// The coauthoring input (D28): jot notes while the meeting happens. Each note
/// is anchored to the moment it is added and woven into the final summary as
/// intent — expanded with facts and marked as yours (▸).
///
/// The field sits under every assist tab, so a note never waits for a tab
/// switch; quick marker pills stamp structured decisions, actions and questions.
struct RecordingNoteField: View {
    @Bindable var controller: RecordingController
    var showsQuickMarkers = true
    var enableShortcuts = true

    var body: some View {
        let isDraftEmpty = controller.drafts.note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        VStack(alignment: .leading, spacing: 4) {
            if showsQuickMarkers {
                markerBar
            }
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: "pencil")
                    .pvScaledFont(size: 12, weight: .medium, relativeTo: .callout)
                    .foregroundStyle(.ink3)
                    .accessibilityHidden(true)
                TextField("", text: $controller.drafts.note, axis: .vertical)
                    .textFieldStyle(.plain)
                    .pvScaledFont(size: 12.5, relativeTo: .callout)
                    .lineLimit(1...3)
                    .onSubmit(add)
                    .accessibilityLabel(L10n.text("Add a note…"))
                    .accessibilityIdentifier("recording-note-field")
                    .overlay(alignment: .topLeading) {
                        if isDraftEmpty {
                            RecordingNotePlaceholder(startedAt: controller.startedAt)
                        }
                    }
                if !isDraftEmpty {
                    Button(action: add) {
                        Image(systemName: "arrow.up.circle.fill").imageScale(.medium)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(PVDesign.accent)
                    .help(L10n.text("Add note (⏎)"))
                    .accessibilityLabel(L10n.text("Add note (⏎)"))
                    .accessibilityIdentifier("recording-note-add")
                }
            }
            .padding(.horizontal, 13)
            .padding(.vertical, 7)
            .frame(minHeight: 32)
            .pvCardSurface(cornerRadius: PVDesign.radiusSmall)
        }
        .disabled(controller.inputPersistence.isSaving || controller.inputPersistence.hasFailure)
    }

    private var markerBar: some View {
        HStack(spacing: 6) {
            ForEach(LiveNoteMarker.allCases) { marker in
                markerButton(marker)
            }
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("recording-note-markers")
    }

    @ViewBuilder
    private func markerButton(_ marker: LiveNoteMarker) -> some View {
        let button = Button {
            controller.applyNoteMarker(marker)
        } label: {
            Label(marker.shortLabel, systemImage: marker.symbol)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(PVDesign.ink2)
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(PVDesign.line, in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(marker.accessibilityIdentifier)
        .help(L10n.format("Mark as %@", marker.shortLabel))

        if enableShortcuts {
            button.keyboardShortcut(marker.shortcutKey, modifiers: [.control, .shift])
        } else {
            button
        }
    }

    private func add() {
        let note = controller.drafts.note.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !note.isEmpty else { return }
        if let parsed = LiveNoteMarker.parse(note), parsed.body.isEmpty { return }
        controller.addContextNote(note)
    }
}

/// "Note at 12:04…": the moment a note would be anchored to. Its own
/// timeline, so the tick repaints the placeholder and never the field.
private struct RecordingNotePlaceholder: View {
    let startedAt: Date

    var body: some View {
        TimelineView(.periodic(from: startedAt, by: 1)) { context in
            Text(L10n.format(
                "Note at %@…",
                ClockFormat.mmss(context.date.timeIntervalSince(startedAt))))
                .pvScaledFont(size: 12.5, relativeTo: .callout)
                .foregroundStyle(.ink3)
                .lineLimit(1)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// The Summary tab: the rolling live summary promoted out of Notes so it stays
/// one click away throughout the call.
struct RecordingLiveSummaryPanel: View {
    let controller: RecordingController

    var body: some View {
        if let markdown = controller.liveSummary {
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    MarkdownText(text: markdown)
                        .font(.callout)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("recording-live-summary")
            }
        } else {
            RecordingAssistEmptyState(
                symbol: "doc.text",
                message: L10n.text(
                    "Live highlights update here as the conversation progresses."))
        }
    }
}

/// The Notes tab: your anchored notes, newest first.
struct RecordingNotesPanel: View {
    @Bindable var controller: RecordingController

    var body: some View {
        if controller.contextItems.isEmpty {
            RecordingAssistEmptyState(
                symbol: "square.and.pencil",
                message: L10n.text(
                    "They guide the final summary: they are expanded with facts and marked as yours (▸)."))
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 6) {
                    // Newest first — the note you just took is right there.
                    ForEach(controller.contextItems.reversed()) { item in
                        note(item)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityIdentifier("recording-notes-list")
            }
        }
    }

    private func note(_ item: ContextItem) -> some View {
        let parsed = LiveNoteMarker.parse(item.content)
        return HStack(alignment: .firstTextBaseline, spacing: 6) {
            if let parsed {
                Image(systemName: parsed.marker.symbol)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(PVDesign.youInk)
                    .accessibilityHidden(true)
            } else {
                Text("▸").foregroundStyle(PVDesign.youInk)
            }
            Text(ClockFormat.mmss(item.timestamp))
                .font(PVFont.timeCode(.caption2))
                .foregroundStyle(.ink3)
            if let parsed {
                Text(parsed.marker.shortLabel)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(PVDesign.youInk)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(PVDesign.youInk.opacity(0.12), in: Capsule())
                Text(parsed.body.isEmpty ? item.content : parsed.body)
                    .font(.callout)
                    .textSelection(.enabled)
            } else {
                Text(item.content)
                    .font(.callout)
                    .textSelection(.enabled)
            }
            Spacer(minLength: 2)
            Button {
                controller.removeContextItem(item.id)
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .foregroundStyle(.ink3)
            }
            .buttonStyle(.plain)
            .help(L10n.text("Remove note"))
            .accessibilityLabel(L10n.text("Remove note"))
            .accessibilityIdentifier("recording-note-remove-\(item.id.uuidString)")
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("recording-note-\(item.id.uuidString)")
        .disabled(controller.inputPersistence.isSaving || controller.inputPersistence.hasFailure)
    }
}
