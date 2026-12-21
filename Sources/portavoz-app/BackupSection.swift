import AppKit
import ApplicationKit
import SwiftUI
import PortavozDesignKit
import PortavozFeatureKit

/// Settings keeps only the native destination picker and declarative state.
/// Snapshot, rendering, naming, partial failure, and publication live behind
/// the process-scoped application workflow.
struct BackupSection: View {
    @Environment(AppServices.self) private var services

    private var model: LibraryMarkdownBackupModel {
        services.libraryMarkdownBackup
    }

    private var vaultSync: MarkdownVaultAutoSyncModel {
        services.markdownVaultAutoSync
    }

    var body: some View {
        Section("Your data") {
            Button {
                chooseFolderAndExport()
            } label: {
                Label("Export all meetings (Markdown)…", systemImage: "externaldrive")
            }
            .disabled(!model.canStartExport)
            .accessibilityIdentifier("settings-export-all-button")

            progressView
            if let statusText {
                Text(statusText)
                    .font(.caption)
                    .foregroundStyle(.ink3)
                    .accessibilityIdentifier("settings-backup-status")
            }

            PVDivider()

            Toggle(
                "Auto-sync finished meetings to Markdown folder",
                isOn: vaultSyncEnabledBinding
            )
            .disabled(vaultSync.folderURL == nil && !vaultSync.isEnabled)
            .accessibilityIdentifier("settings-vault-autosync-toggle")

            HStack(spacing: 8) {
                Button("Choose folder…") {
                    chooseVaultFolder()
                }
                .accessibilityIdentifier("settings-vault-choose-folder")
                if vaultSync.folderURL != nil {
                    Button(vaultSync.isSyncing ? "Syncing…" : "Sync now") {
                        guard services.proEntitlement.checkChoice(
                            of: .developerIntegrations,
                            host: .settings) else { return }
                        Task { await vaultSync.syncNow() }
                    }
                    .disabled(vaultSync.isSyncing)
                    .accessibilityIdentifier("settings-vault-sync-now")
                    Button("Clear", role: .destructive) {
                        vaultSync.clearFolder()
                    }
                    .disabled(vaultSync.isSyncing)
                    .accessibilityHint(Text(vaultSync.folderDisplayName ?? ""))
                    .accessibilityIdentifier("settings-vault-clear-folder")
                }
                if let folderName = vaultSync.folderDisplayName {
                    Text(folderName)
                        .font(.caption.monospaced())
                        .foregroundStyle(.ink3)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .accessibilityIdentifier("settings-vault-folder-name")
                }
            }
            if let vaultStatusText {
                Text(vaultStatusText)
                    .font(.caption)
                    .foregroundStyle(
                        vaultSync.lastError == nil
                            ? AnyShapeStyle(.ink3)
                            : AnyShapeStyle(PVDesign.caution)
                    )
                    .accessibilityIdentifier("settings-vault-status")
            }
            Text(
                // One-line UI help text.
                // swiftlint:disable:next line_length
                "Writes one Markdown file per meeting — summary, action items and full transcript — into a folder you choose. Plain files you can read, search, and back up without Portavoz."
            )
            .font(.caption)
            .foregroundStyle(.ink3)
        }
        .task { await model.retryFailedLaunchRecovery() }
    }

    private var vaultSyncEnabledBinding: Binding<Bool> {
        Binding(
            get: { vaultSync.isEnabled },
            set: { newValue in
                if newValue {
                    // Ask here so a refusal opens over Settings; the model spends the slot.
                    guard services.proEntitlement.checkChoice(
                        of: .developerIntegrations,
                        host: .settings) else { return }
                }
                vaultSync.isEnabled = newValue
            })
    }

    private var vaultStatusText: String? {
        if let error = vaultSync.lastError {
            return error
        }
        if vaultSync.lastFailedCount > 0 {
            return L10n.format(
                "%d synced · %d could not be synced.",
                vaultSync.lastSyncedCount,
                vaultSync.lastFailedCount)
        }
        if vaultSync.lastSyncedCount == 1 {
            return L10n.text("1 meeting synced to Markdown folder.")
        }
        if vaultSync.lastSyncedCount > 1 {
            return L10n.format("%d meetings synced to Markdown folder.", vaultSync.lastSyncedCount)
        }
        return nil
    }

    private func chooseVaultFolder() {
        guard let folder = chooseDestination(
            environmentKey: "PORTAVOZ_UI_TEST_VAULT_FOLDER",
            prompt: L10n.text("Choose folder")
        ) else { return }
        vaultSync.chooseFolder(folder)
    }

    @ViewBuilder
    private var progressView: some View {
        if case .running(let event) = model.phase {
            switch event {
            case .preparing:
                ProgressView("Exporting…")
                    .controlSize(.small)
                    .accessibilityIdentifier("settings-backup-progress")
            case .exporting(let progress):
                ProgressView(
                    value: Double(progress.completedMeetings),
                    total: Double(max(1, progress.totalMeetings))
                ) {
                    Text(L10n.format(
                        "Exporting… %d of %d",
                        progress.completedMeetings,
                        progress.totalMeetings))
                }
                .controlSize(.small)
                .accessibilityIdentifier("settings-backup-progress")
            }
        }
    }

    private var statusText: String? {
        switch model.phase {
        case .idle, .running:
            nil
        case .completed(let result)
            where result.failures.isEmpty && result.exportedCount == 1:
            L10n.text("1 meeting exported.")
        case .completed(let result) where result.failures.isEmpty:
            L10n.format("%d meetings exported.", result.exportedCount)
        case .completed(let result):
            L10n.format(
                "%d exported · %d could not be exported.",
                result.exportedCount,
                result.failures.count)
        case .failed(.libraryUnavailable):
            L10n.text("Couldn’t read the library. Your meetings were not changed.")
        case .failed(.destinationUnavailable):
            L10n.text("Couldn’t use that folder. Choose another folder and try again.")
        case .failed(.unexpected):
            L10n.text("Couldn’t export the library. Your meetings were not changed.")
        }
    }

    private func chooseFolderAndExport() {
        guard !model.isRunning,
              let folder = chooseDestination(
                  environmentKey: "PORTAVOZ_UI_TEST_BACKUP_FOLDER",
                  prompt: L10n.text("Export here"))
        else { return }
        Task { await model.export(to: folder) }
    }

    @MainActor
    private func chooseDestination(environmentKey: String, prompt: String) -> URL? {
        let process = ProcessInfo.processInfo
        if process.arguments.contains("-use-temp-store"),
           let path = process.environment[environmentKey] {
            return URL(fileURLWithPath: path, isDirectory: true)
        }

        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = prompt
        return panel.runModal() == .OK ? panel.url : nil
    }
}
