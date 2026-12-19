import PortavozCore
import SwiftUI
import PortavozDesignKit
import PortavozFeatureKit

/// Create or edit a custom summary structure: a name, the sections (one per
/// line), and optional shaping instructions. Saving hands back the `Recipe`.
struct CustomStructureSheet: View {
    private enum Focus: Hashable {
        case name, instructions
    }

    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @FocusState private var focusedField: Focus?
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
                .focused($focusedField, equals: .name)
                .accessibilityIdentifier("structure-name")

            VStack(alignment: .leading, spacing: 4) {
                let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)
                let border = colorSchemeContrast == .increased ? PVDesign.ink3 : PVDesign.line2
                Text("Sections — one per line").font(.caption).foregroundStyle(.ink3)
                TextEditor(text: $sectionsText)
                    .font(.body.monospaced())
                    .scrollContentBackground(.hidden)
                    .foregroundStyle(PVDesign.ink)
                    .padding(6)
                    .frame(height: 96)
                    .background(PVDesign.raise, in: shape)
                    .overlay(shape.strokeBorder(border, lineWidth: 1))
                    .onKeyPress(.tab, phases: [.down, .repeat]) { press in
                        guard press.modifiers.held.subtracting(.shift).isEmpty else { return .ignored }
                        focusedField = press.modifiers.contains(.shift) ? .name : .instructions
                        return .handled
                    }
                    .accessibilityLabel(L10n.text("Sections — one per line"))
                    .accessibilityIdentifier("structure-sections")
            }

            VStack(alignment: .leading, spacing: 4) {
                Text("Extra instructions (optional)").font(.caption).foregroundStyle(.ink3)
                TextField(
                    "How this summary should be shaped…", text: $instructions, axis: .vertical
                )
                .lineLimit(2...4)
                .textFieldStyle(.roundedBorder)
                .focused($focusedField, equals: .instructions)
                .accessibilityLabel(L10n.text("Extra instructions (optional)"))
                .accessibilityIdentifier("structure-instructions")
            }

            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .buttonStyle(.pvSecondary)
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
