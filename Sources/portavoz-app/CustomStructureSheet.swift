import PortavozCore
import SwiftUI

/// Create or edit a custom summary structure: a name, the sections (one per
/// line), and optional shaping instructions. Saving hands back the `Recipe`.
struct CustomStructureSheet: View {
    @Environment(\.dismiss) private var dismiss
    /// The structure being edited, or nil for a brand-new one.
    let existing: Recipe?
    let onSave: (Recipe) -> Void

    @State private var name: String
    @State private var sectionsText: String
    @State private var instructions: String

    init(existing: Recipe?, onSave: @escaping (Recipe) -> Void) {
        self.existing = existing
        self.onSave = onSave
        _name = State(initialValue: existing?.displayName ?? "")
        _sectionsText = State(
            initialValue: (existing?.sections ?? Self.defaultSections)
                .joined(separator: "\n"))
        _instructions = State(initialValue: existing?.instructions ?? "")
    }

    /// Prefilled in the app language, since the sections are saved as typed.
    static var defaultSections: [String] {
        [L10n.text("Overview"), L10n.text("Highlights"), L10n.text("Next Steps")]
    }

    private var canSave: Bool {
        CustomRecipeStore.makeRecipe(
            id: existing?.id, name: name, sectionsText: sectionsText, instructions: instructions
        ) != nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(existing == nil ? "New structure" : "Edit structure")
                .font(.headline)

            TextField("Name", text: $name, prompt: Text("Hangout"))
                .textFieldStyle(.roundedBorder)
                .accessibilityIdentifier("structure-name")

            VStack(alignment: .leading, spacing: 4) {
                Text("Sections — one per line").font(.caption).foregroundStyle(.ink3)
                TextEditor(text: $sectionsText)
                    .font(.body.monospaced())
                    .frame(height: 92)
                    .overlay(
                        RoundedRectangle(cornerRadius: 6)
                            .strokeBorder(PVDesign.line2))
                    .accessibilityIdentifier("structure-sections")
            }

            VStack(alignment: .leading, spacing: 4) {
                Text("Extra instructions (optional)").font(.caption).foregroundStyle(.ink3)
                TextField(
                    "How this summary should be shaped…", text: $instructions, axis: .vertical
                )
                .lineLimit(2...4)
                .textFieldStyle(.roundedBorder)
                .accessibilityIdentifier("structure-instructions")
            }

            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("structure-cancel")
                Button("Save") { save() }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.pvPrimary)
                    .disabled(!canSave)
                    .accessibilityIdentifier("structure-save")
            }
        }
        .padding(20)
        .frame(width: 440)
    }

    private func save() {
        guard let recipe = CustomRecipeStore.makeRecipe(
            id: existing?.id, name: name, sectionsText: sectionsText, instructions: instructions)
        else { return }
        onSave(recipe)
        dismiss()
    }
}
