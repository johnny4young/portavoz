import SwiftUI

/// Settings › Data & privacy controls for persisting or clearing local search queries.
struct SearchHistorySettingsSection: View {
    let model: SearchHistorySettingsModel
    @State private var confirmingDisable = false

    var body: some View {
        Section("Search history") {
            Toggle("Save recent searches", isOn: persistenceBinding)
                .disabled(!model.canEditPersistence)
                .accessibilityIdentifier("settings-search-history-toggle")
            HStack {
                Text(savedCountText)
                    .font(.caption)
                    .foregroundStyle(.ink3)
                    .accessibilityIdentifier("settings-search-history-count")
                Spacer()
                Button("Clear search history", role: .destructive) {
                    Task { @MainActor in await model.clearAll() }
                }
                .disabled(!model.canEditPersistence || model.totalCount == 0)
                .accessibilityIdentifier("settings-search-history-clear")
            }
            if let errorMessage = model.errorMessage {
                Text(errorMessage)
                    .font(.caption)
                    .foregroundStyle(PVDesign.caution)
                    .accessibilityIdentifier("settings-search-history-error")
            }
        }
        .task { await model.observe() }
        .onChange(of: model.isPersistenceEnabled) { _, isEnabled in
            if !isEnabled { confirmingDisable = false }
        }
        .onChange(of: model.totalCount) { _, count in
            if count == 0 { confirmingDisable = false }
        }
        .onChange(of: model.hasLoadedSnapshot) { _, hasLoaded in
            if !hasLoaded { confirmingDisable = false }
        }
        .confirmationDialog(
            "Stop saving recent searches?",
            isPresented: $confirmingDisable,
            titleVisibility: .visible
        ) {
            Button("Turn off and clear", role: .destructive) {
                Task { @MainActor in await model.setPersistenceEnabled(false, clearExisting: true) }
            }
            .accessibilityIdentifier("settings-search-history-disable-and-clear")
            Button("Turn off and keep") {
                Task { @MainActor in await model.setPersistenceEnabled(false, clearExisting: false) }
            }
            .accessibilityIdentifier("settings-search-history-disable-and-keep")
            Button("Cancel", role: .cancel) {}
                .accessibilityIdentifier("settings-search-history-disable-cancel")
        } message: {
            Text("Existing searches stay on this Mac unless you clear them.")
        }
    }

    private var persistenceBinding: Binding<Bool> {
        Binding(
            get: { model.isPersistenceEnabled },
            set: { newValue in
                switch model.persistenceToggleDecision(for: newValue) {
                case .ignore:
                    return
                case .confirmDisable:
                    confirmingDisable = true
                case .apply(let enabled):
                    Task { @MainActor in await model.setPersistenceEnabled(enabled) }
                }
            })
    }

    private var savedCountText: String {
        switch (model.totalCount, model.isPersistenceEnabled) {
        case (0, _):
            L10n.text("No saved searches.")
        case (1, true):
            L10n.text("1 saved search.")
        case (1, false):
            L10n.text("1 saved search — kept until cleared.")
        case (_, true):
            L10n.format("%d saved searches.", model.totalCount)
        case (_, false):
            L10n.format("%d saved searches — kept until cleared.", model.totalCount)
        }
    }
}
