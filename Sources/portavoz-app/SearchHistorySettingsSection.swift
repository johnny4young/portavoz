import SwiftUI

/// Settings › Data & privacy controls for persisting or clearing local search queries.
struct SearchHistorySettingsSection: View {
    let model: SearchHistorySettingsModel

    var body: some View {
        Section("Search history") {
            Toggle("Save recent searches", isOn: persistenceBinding)
                .disabled(model.isUpdating)
                .accessibilityIdentifier("settings-search-history-toggle")
            HStack {
                Text(savedCountText)
                    .font(.caption)
                    .foregroundStyle(.ink3)
                    .accessibilityIdentifier("settings-search-history-count")
                Spacer()
                Button("Clear search history", role: .destructive) {
                    Task { await model.clearAll() }
                }
                .disabled(model.totalCount == 0 || model.isUpdating)
                .accessibilityIdentifier("settings-search-history-clear")
            }
            if let errorMessage = model.errorMessage {
                Text(errorMessage)
                    .font(.caption)
                    .foregroundStyle(PVDesign.caution)
                    .accessibilityIdentifier("settings-search-history-error")
            }
            Text("Saved searches stay on this Mac only and never sync or export.")
                .font(.caption)
                .foregroundStyle(.ink3)
        }
        .task { await model.observe() }
    }

    private var persistenceBinding: Binding<Bool> {
        Binding(
            get: { model.isPersistenceEnabled },
            set: { newValue in
                guard newValue != model.isPersistenceEnabled else { return }
                Task { await model.setPersistenceEnabled(newValue) }
            })
    }

    private var savedCountText: String {
        switch model.totalCount {
        case 0:
            L10n.text("No saved searches.")
        case 1:
            L10n.text("1 saved search.")
        default:
            L10n.format("%d saved searches.", model.totalCount)
        }
    }
}
