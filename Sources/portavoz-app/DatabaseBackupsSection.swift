import Foundation
import PortavozCore
import SwiftUI

/// Settings › Data & privacy controls for automatic pre-migration SQLite backups.
struct DatabaseBackupsSection: View {
    @Bindable var model: DatabaseBackupsModel
    @Environment(\.locale) private var locale

    var body: some View {
        Section("Database backups") {
            contentView
            if let statusMessage = model.statusMessage {
                Text(statusMessage)
                    .font(.caption)
                    .foregroundStyle(
                        model.statusIsError
                            ? AnyShapeStyle(PVDesign.caution)
                            : AnyShapeStyle(.ink3)
                    )
                    .accessibilityIdentifier("settings-db-backups-status")
            }
            Text(
                // swiftlint:disable:next line_length
                "Created before database updates. Removed automatically after 14 days or when you permanently delete a meeting."
            )
            .font(.caption)
            .foregroundStyle(.ink3)
            .accessibilityIdentifier("settings-db-backups-footnote")
        }
        .confirmationDialog(
            L10n.text("Delete database backups?"),
            isPresented: $model.confirmingDelete,
            titleVisibility: .visible
        ) {
            Button("Delete backups", role: .destructive) {
                Task { await model.deleteBackups() }
            }
            .accessibilityIdentifier("settings-db-backups-delete-confirm")
            Button("Cancel", role: .cancel) {
                model.confirmingDelete = false
            }
            .accessibilityIdentifier("settings-db-backups-delete-cancel")
        } message: {
            Text(
                // swiftlint:disable:next line_length
                "This removes automatic pre-update copies of your database from this Mac. Your current meetings stay intact."
            )
        }
        .task { model.requestRefresh() }
    }

    @ViewBuilder
    private var contentView: some View {
        if model.isLoading && !model.hasLoadedOnce {
            ProgressView()
                .controlSize(.small)
                .accessibilityLabel(L10n.text("Checking database backups"))
        } else if !model.summary.isReadable {
            HStack(alignment: .center, spacing: 8) {
                Image(systemName: PVSymbol.warning)
                    .foregroundStyle(PVDesign.caution)
                    .accessibilityHidden(true)
                Text("Database backups folder could not be read.")
                    .font(.caption)
                    .foregroundStyle(PVDesign.ink2)
                    .accessibilityIdentifier("settings-db-backups-unreadable")
                Spacer()
                deleteButton
            }
        } else if model.summary.isEmpty {
            Text("No database backups on disk.")
                .font(.caption)
                .foregroundStyle(.ink3)
                .accessibilityIdentifier("settings-db-backups-empty")
        } else {
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(summaryText)
                        .foregroundStyle(PVDesign.ink)
                        .monospacedDigit()
                        .accessibilityIdentifier("settings-db-backups-summary")
                    if !model.summary.backups.isEmpty, model.summary.leftoverFileCount > 0 {
                        Text(leftoverCaptionText)
                            .font(.caption)
                            .foregroundStyle(.ink3)
                    }
                }
                Spacer()
                deleteButton
            }
            if !model.summary.backups.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(Array(model.summary.backups.prefix(5).enumerated()), id: \.element.id) { index, backup in
                        HStack {
                            Text(dateText(for: backup))
                                .font(.caption)
                                .foregroundStyle(.ink3)
                            Spacer()
                            Text(formattedBytes(backup.byteCount))
                                .font(.caption)
                                .monospacedDigit()
                                .foregroundStyle(.ink3)
                        }
                        .accessibilityElement(children: .combine)
                        .accessibilityIdentifier("settings-db-backups-row-\(index)")
                    }
                }
            }
        }
    }

    private var deleteButton: some View {
        Button(
            model.isDeleting ? L10n.text("Deleting…") : L10n.text("Delete backups"),
            role: .destructive
        ) {
            model.confirmingDelete = true
        }
        .disabled(model.isDeleting)
        .accessibilityIdentifier("settings-db-backups-delete")
    }

    private var summaryText: String {
        let size = formattedBytes(model.summary.totalBytes)
        if !model.summary.backups.isEmpty {
            if model.summary.count == 1 {
                return L10n.format("1 backup · %@", size)
            }
            return L10n.format("%d backups · %@", model.summary.count, size)
        }
        if model.summary.leftoverFileCount == 1 {
            return L10n.format("1 leftover backup file · %@", size)
        }
        return L10n.format("%d leftover backup files · %@", model.summary.leftoverFileCount, size)
    }

    private var leftoverCaptionText: String {
        if model.summary.leftoverFileCount == 1 {
            return L10n.text("1 leftover file")
        }
        return L10n.format("%d leftover files", model.summary.leftoverFileCount)
    }

    private func dateText(for backup: PreMigrationBackupInfo) -> String {
        Self.formattedDate(backup.createdAt, locale: locale)
    }

    static func formattedDate(_ date: Date?, locale: Locale) -> String {
        guard let date else {
            return L10n.text("Date unavailable")
        }
        return date.formatted(
            Date.FormatStyle(
                date: .abbreviated,
                time: .shortened,
                locale: locale))
    }

    private func formattedBytes(_ bytes: UInt64) -> String {
        ByteCountFormatter.string(
            fromByteCount: Int64(clamping: bytes),
            countStyle: .file)
    }
}
