import Foundation
import PortavozCore
import SwiftUI

/// Settings › Data & privacy: the copies of the database kept from before each migration.
struct DatabaseBackupsSection: View {
    let model: DatabaseBackupsModel
    @State private var confirmingDelete = false

    var body: some View {
        Section("Database backups") {
            switch model.contents {
            case .loading:
                EmptyView()
            case .unreadable:
                PVStatusLabel("Database backups folder could not be read.", status: .warning)
                    .font(.caption)
                    .accessibilityIdentifier("settings-db-backups-unreadable")
            case .loaded(let backups) where backups.isEmpty:
                Text("No database backups on disk.")
                    .font(.caption)
                    .foregroundStyle(.ink3)
                    .accessibilityIdentifier("settings-db-backups-empty")
            case .loaded(let backups):
                list(backups)
            }
            if model.libraryIsDamaged {
                PVStatusLabel(
                    "Your library is damaged. Backups are kept because one may be the only good version.",
                    status: .warning)
                    .font(.caption)
                    .accessibilityIdentifier("settings-db-backups-kept-damaged")
            } else if model.keepsOtherMeetings {
                PVStatusLabel(
                    "Some backups may have meetings that aren’t in this library. They stay until you delete them.",
                    status: .warning)
                    .font(.caption)
                    .accessibilityIdentifier("settings-db-backups-kept-other-meetings")
            }
            if model.removalFailed {
                PVStatusLabel("Some database backups could not be removed.", status: .warning)
                    .font(.caption)
                    .accessibilityIdentifier("settings-db-backups-failure")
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
            isPresented: $confirmingDelete,
            titleVisibility: .visible
        ) {
            Button("Delete backups", role: .destructive) {
                Task { await model.deleteAll() }
            }
            .accessibilityIdentifier("settings-db-backups-delete-confirm")
            Button("Cancel", role: .cancel) {}
                .accessibilityIdentifier("settings-db-backups-delete-cancel")
        } message: {
            Text(deletionMessage)
                .accessibilityIdentifier("settings-db-backups-delete-message")
        }
        .task { await model.refresh() }
    }

    private var deletionMessage: LocalizedStringKey {
        if model.libraryIsDamaged {
            "Your library is damaged, and one of these backups may be the only good version. You can’t undo this."
        } else if model.keepsOtherMeetings {
            "Some backups may have meetings that aren’t in this library. You can’t undo this."
        } else {
            // swiftlint:disable:next line_length
            "This removes automatic pre-update copies of your database from this Mac. Your current meetings stay intact."
        }
    }

    @ViewBuilder
    private func list(_ backups: [PreMigrationBackup]) -> some View {
        HStack {
            Text(summary(of: backups))
                .foregroundStyle(PVDesign.ink)
                .monospacedDigit()
                .accessibilityIdentifier("settings-db-backups-summary")
            Spacer()
            Button("Delete backups", role: .destructive) { confirmingDelete = true }
                .disabled(model.isDeleting)
                .accessibilityIdentifier("settings-db-backups-delete")
        }
        VStack(alignment: .leading, spacing: 4) {
            ForEach(Array(backups.enumerated()), id: \.element.id) { index, backup in
                HStack {
                    Text(backup.createdAt, format: Date.FormatStyle(date: .abbreviated, time: .shortened))
                    Spacer()
                    Text(formattedBytes(backup.byteCount))
                        .monospacedDigit()
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("settings-db-backups-row-\(index)")
            }
        }
        .font(.caption)
        .foregroundStyle(.ink3)
    }

    private func summary(of backups: [PreMigrationBackup]) -> String {
        let size = formattedBytes(backups.reduce(0) { $0 + $1.byteCount })
        return backups.count == 1
            ? L10n.format("1 backup · %@", size)
            : L10n.format("%d backups · %@", backups.count, size)
    }

    private func formattedBytes(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}
