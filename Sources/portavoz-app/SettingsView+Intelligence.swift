import IntelligenceKit
import PortavozCore
import SwiftUI
import PortavozDesignKit
import PortavozFeatureKit

private struct SummaryDetailSetting: View {
    @AppStorage(SummaryDetailPreference.key) private var detail = SummaryDetail.standard.rawValue

    var body: some View {
        Picker("Detail", selection: $detail) {
            ForEach(SummaryDetail.allCases, id: \.self) { level in
                Text(level.title).tag(level.rawValue)
            }
        }
        .pickerStyle(.radioGroup)
        .accessibilityIdentifier("settings-summary-detail")
    }
}

// The Intelligence pane's transcript/output language policies and the
// custom-structure manager — split out to keep SettingsView.swift small.
extension SettingsView {
    var companionSection: some View {
        CompanionSettingsSection(
            capability: services.foundationModelsCapability,
            detectorAvailable: services.companionAvailable,
            providerAnswersAvailable: byokAnswersReady,
            companionEnabled: companionEnabledBinding,
            companionUserName: $companionUserName)
    }

    private var companionEnabledBinding: Binding<Bool> {
        Binding(
            get: { services.recording.companionEnabled },
            set: { enabled in
                // Ask here first so a refusal opens the paywall over Settings, not the main window.
                if enabled, !services.proEntitlement.checkChoice(of: .liveApuntador, host: .settings) { return }
                services.recording.companionEnabled = enabled
            })
    }

    var semanticSearchSection: some View {
        let model = services.semanticSearchPreparation
        return Section("Semantic search") {
            HStack(alignment: .top, spacing: 12) {
                PVStatusIcon(model.phase.status)
                    .font(.title2)
                    .frame(width: 28)
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        Text(semanticSearchStatusTitle(model.phase))
                            .font(.headline)
                            .accessibilityIdentifier(
                                "settings-semantic-search-status-"
                                    + semanticSearchStatusIdentifier(model.phase))
                        if model.phase == .checking || model.phase == .preparing {
                            ProgressView()
                                .controlSize(.small)
                                .accessibilityHidden(true)
                        }
                    }
                    Text(semanticSearchStatusDetail(model.phase))
                        .font(.caption)
                        .foregroundStyle(.ink3)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
            }
            .padding(.vertical, 4)

            if semanticSearchCanPrepare(model.phase) {
                Button {
                    Task { await model.prepare() }
                } label: {
                    Label(
                        model.phase == .needsPreparation
                            ? L10n.text("Prepare semantic search")
                            : L10n.text("Try again"),
                        systemImage: "arrow.down.circle")
                }
                .accessibilityIdentifier("settings-semantic-search-prepare")
            }
        }
        .task { await model.refresh() }
    }

    var transcriptionLanguageSection: some View {
        Section("Transcription language") {
            Picker("Spoken language", selection: $transcriptionLanguage) {
                Text("Auto-detect").tag("auto")
                Text("English").tag("en")
                Text("Español").tag("es")
            }
            .pickerStyle(.radioGroup)
            .accessibilityIdentifier("settings-transcription-language")
            AppleSpeechChoiceControls(
                selection: $meetingLiveEngine, language: transcriptionLanguage,
                identifierPrefix: "settings-meeting-live")
            Text(
                // One-line UI help.
                // swiftlint:disable:next line_length
                "Auto-detect preserves each speaker's language in mixed meetings. Pin one language only when quiet or noisy audio was detected incorrectly."
            )
            .font(.caption)
            .foregroundStyle(.ink3)
        }
    }

    var summaryLanguageSection: some View {
        Section("Summary language") {
            Picker("Write summaries in", selection: $summaryLanguage) {
                Text("Meeting language").tag(SummaryLanguagePolicy.followSpokenLanguage.persistedValue)
                Text("English").tag(SummaryLanguagePolicy.fixed(.english).persistedValue)
                Text("Español").tag(SummaryLanguagePolicy.fixed(.spanish).persistedValue)
            }
            .pickerStyle(.radioGroup)
            .accessibilityIdentifier("settings-summary-language")
            SummaryDetailSetting()
            Text(
                "This changes generated summaries only. Transcript language is set in Audio & transcription."
            )
            .font(.caption)
            .foregroundStyle(.ink3)
        }
    }

    var customStructuresSection: some View {
        Section("Custom structures") {
            if customStructures.isEmpty {
                Text(
                    // One-line UI help.
                    // swiftlint:disable:next line_length
                    "Create your own summary shapes — a Hangout, a Brainstorm — beyond the five built-ins. They appear in a meeting's Structure menu."
                )
                .font(.caption)
                .foregroundStyle(.ink3)
            }
            ForEach(customStructures) { recipe in
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(recipe.displayName)
                        Text(recipe.sections.joined(separator: " · "))
                            .font(.caption2)
                            .foregroundStyle(.ink3)
                            .lineLimit(1)
                    }
                    .accessibilityElement(children: .combine)
                    Spacer()
                    Button {
                        editingStructure = recipe
                        showingStructureSheet = true
                    } label: {
                        Image(systemName: "pencil")
                            .foregroundStyle(PVDesign.ink2)
                            .frame(minWidth: 26, minHeight: 26)
                    }
                    .buttonStyle(.plain)
                    .contentShape(Circle())
                    .contentShape(.focusEffect, Circle())
                    .accessibilityLabel(L10n.format("Edit %@", recipe.displayName))
                    .accessibilityIdentifier("settings-edit-structure-\(recipe.id)")
                    Button {
                        CustomRecipeStore.delete(id: recipe.id)
                        customStructures = CustomRecipeStore.custom()
                    } label: {
                        Image(systemName: "trash")
                            .foregroundStyle(PVDesign.caution)
                            .frame(minWidth: 26, minHeight: 26)
                    }
                    .buttonStyle(.plain)
                    .contentShape(Circle())
                    .contentShape(.focusEffect, Circle())
                    .accessibilityLabel(L10n.format("Delete %@", recipe.displayName))
                    .accessibilityIdentifier("settings-delete-structure-\(recipe.id)")
                }
            }
            Button("Add structure") {
                // Opening the sheet only checks; a meeting that uses the structure spends its slot.
                guard services.proEntitlement.checkChoice(of: .automaticRecipes, host: .settings) else { return }
                editingStructure = nil
                showingStructureSheet = true
            }
            .accessibilityIdentifier("settings-add-structure")
        }
    }

    private func semanticSearchCanPrepare(
        _ phase: SemanticSearchPreparationModel.Phase
    ) -> Bool {
        switch phase {
        case .needsPreparation, .blockedByCapture, .failed:
            true
        case .checking, .preparing, .ready, .unsupported:
            false
        }
    }

    private func semanticSearchStatusIdentifier(
        _ phase: SemanticSearchPreparationModel.Phase
    ) -> String {
        switch phase {
        case .checking: "checking"
        case .needsPreparation: "needs-preparation"
        case .preparing: "preparing"
        case .ready: "ready"
        case .unsupported: "unsupported"
        case .blockedByCapture: "blocked-by-capture"
        case .failed: "failed"
        }
    }

    private func semanticSearchStatusTitle(
        _ phase: SemanticSearchPreparationModel.Phase
    ) -> String {
        switch phase {
        case .checking: L10n.text("Checking semantic search…")
        case .needsPreparation: L10n.text("Semantic search is optional")
        case .preparing: L10n.text("Preparing semantic search…")
        case .ready: L10n.text("Semantic search is ready")
        case .unsupported: L10n.text("Semantic search isn't available")
        case .blockedByCapture: L10n.text("Finish the recording first")
        case .failed: L10n.text("Semantic search needs attention")
        }
    }

    private func semanticSearchStatusDetail(
        _ phase: SemanticSearchPreparationModel.Phase
    ) -> String {
        switch phase {
        case .checking:
            L10n.text("Checking Apple's on-device language assets. Exact search stays available.")
        case .needsPreparation:
            L10n.text(
                // One-line UI help.
                "Find related words, not just exact ones. Uses a few hundred MB once.")
        case .preparing:
            L10n.text(
                // swiftlint:disable:next line_length
                "macOS is preparing its on-device language assets. You can close Settings; exact search stays available.")
        case .ready:
            L10n.text(
                // One-line UI help.
                "Related-word matches in English and Spanish, indexed in the background.")
        case .unsupported:
            L10n.text(
                // swiftlint:disable:next line_length
                "This Mac or macOS version doesn't provide the required Apple language model. Exact search still works.")
        case .blockedByCapture:
            L10n.text(
                "Preparing another on-device model could disrupt live capture. Finish the recording, then try again.")
        case .failed:
            L10n.text(
                // swiftlint:disable:next line_length
                "macOS couldn't prepare the language assets. Check your connection and storage, then try again; exact search still works.")
        }
    }
}
