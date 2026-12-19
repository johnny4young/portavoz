import PortavozCore
import SwiftUI

/// Renders one typed glossary entry with role selection, optional alias/note
/// editing, and removal while preserving existing `settings-vocabulary-*` IDs.
struct SettingsVocabularyRow: View {
    let entry: GlossaryEntry
    let onUpdate: (GlossaryEntry) -> Void
    let onRemove: () -> Void

    @State private var editing = false
    @State private var aliasesDraft = ""
    @State private var noteDraft = ""

    var body: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.canonical)
                if let detail = subtitle {
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(.ink3)
                        .lineLimit(1)
                }
            }
            Spacer()
            Picker(
                L10n.text("Entity type"),
                selection: Binding(
                    get: { entry.kind },
                    set: { onUpdate(entry.with(kind: $0)) })
            ) {
                ForEach(GlossaryEntityKind.allCases, id: \.self) { kind in
                    Text(kind.localizedLabel).tag(kind)
                }
            }
            .labelsHidden()
            .controlSize(.small)
            .frame(maxWidth: 120)
            .accessibilityIdentifier("settings-vocabulary-kind-\(entry.canonical)")

            Button {
                aliasesDraft = entry.aliases.joined(separator: ", ")
                noteDraft = entry.roleOrNote ?? ""
                editing = true
            } label: {
                Image(systemName: "pencil.circle")
                    .foregroundStyle(PVDesign.ink2)
                    .frame(minWidth: 24, minHeight: 24)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(L10n.format("Edit \"%@\"", entry.canonical))
            .accessibilityIdentifier("settings-vocabulary-edit-\(entry.canonical)")
            .popover(isPresented: $editing) {
                detailsEditor
            }

            Button(action: onRemove) {
                Image(systemName: "minus.circle.fill")
                    .foregroundStyle(PVDesign.ink2)
                    .frame(minWidth: 24, minHeight: 24)
            }
            .buttonStyle(.plain)
            .contentShape(Circle())
            .contentShape(.focusEffect, Circle())
            .help("Remove \"\(entry.canonical)\"")
            .accessibilityLabel(L10n.format("Remove \"%@\"", entry.canonical))
            .accessibilityIdentifier("settings-vocabulary-remove-\(entry.canonical)")
        }
    }

    private var subtitle: String? {
        var parts: [String] = []
        if !entry.aliases.isEmpty {
            parts.append(entry.aliases.joined(separator: ", "))
        }
        if let note = entry.roleOrNote, !note.isEmpty {
            parts.append(note)
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private var detailsEditor: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(entry.canonical)
                .font(.headline)
            TextField(L10n.text("Aliases"), text: $aliasesDraft)
                .textFieldStyle(.roundedBorder)
                .accessibilityIdentifier("settings-vocabulary-aliases-field")
            TextField(L10n.text("Context note"), text: $noteDraft)
                .textFieldStyle(.roundedBorder)
                .accessibilityIdentifier("settings-vocabulary-note-field")
            HStack {
                Spacer()
                Button(L10n.text("Cancel")) {
                    editing = false
                }
                .buttonStyle(.pvSecondary)
                .accessibilityIdentifier("settings-vocabulary-edit-cancel")
                Button(L10n.text("Save")) {
                    let parsedAliases = VocabularyNormalizer.parse(aliasesDraft)
                    let note = GlossaryStore.sanitizeNote(noteDraft)
                    onUpdate(entry.with(aliases: parsedAliases, roleOrNote: .some(note)))
                    editing = false
                }
                .buttonStyle(.pvPrimary)
                .keyboardShortcut(.defaultAction)
                .accessibilityIdentifier("settings-vocabulary-edit-save")
            }
        }
        .padding(12)
        .frame(width: 280)
    }
}

private extension GlossaryEntityKind {
    var localizedLabel: String {
        switch self {
        case .term: L10n.text("Term")
        case .person: L10n.text("Person")
        case .organization: L10n.text("Organization")
        case .product: L10n.text("Product")
        }
    }
}
