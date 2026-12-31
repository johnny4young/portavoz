import ApplicationKit
import SwiftUI

/// Sidebar section: soft-deleted meetings with one-click restore. Deletes
/// were ALWAYS tombstones (D4) — this finally gives them a door back.
/// Collapsed by default; invisible while the trash is empty.
struct TrashSection: View {
    @AppStorage("trashSectionExpanded") private var expanded = false
    /// Supplied by LibraryModel's parent-level observation — a lifecycle
    /// modifier on a Section-producing view inside a List does not reliably fire.
    let items: [LibraryTrashItem]
    var waitingForDriveCount = 0
    var unavailableRootPath: String?
    let onRestore: (LibraryTrashItem) -> Void
    let onPurge: (LibraryTrashItem) -> Void

    var body: some View {
        if !items.isEmpty {
            Section(isExpanded: $expanded) {
                ForEach(items) { entry in
                    row(entry)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text("Kept for 30 days, then removed for good.")
                        .font(.caption2)
                        .foregroundStyle(.ink3)
                    if waitingForDriveCount > 0 {
                        Text(Self.waitingForDriveText(
                            count: waitingForDriveCount,
                            rootPath: unavailableRootPath))
                            .font(.caption2)
                            .foregroundStyle(PVDesign.caution)
                            .accessibilityIdentifier("trash-waiting-for-drive")
                    }
                }
            } header: {
                HStack(spacing: 6) {
                    LibrarySectionHeader("Recently deleted", id: "trash")
                    if waitingForDriveCount > 0 {
                        Text(verbatim: "\(waitingForDriveCount)")
                            .font(.caption2.weight(.semibold).monospacedDigit())
                            .foregroundStyle(PVDesign.caution)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(PVDesign.caution.opacity(0.14), in: Capsule())
                            .accessibilityLabel(Self.waitingForDriveText(
                                count: waitingForDriveCount,
                                rootPath: unavailableRootPath))
                            .accessibilityIdentifier("trash-waiting-count")
                    }
                }
            }
        }
    }

    static func waitingForDriveText(count: Int, rootPath: String?) -> String {
        let drive = rootPath.map(RecordingRootDisplay.label(for:)) ?? L10n.text("the recordings folder")
        if count == 1 {
            return L10n.format("1 expired meeting waiting for %@.", drive)
        }
        return L10n.format("%d expired meetings waiting for %@.", count, drive)
    }

    static func textOnlyPurgeMessage(for path: String) -> String {
        let label = RecordingRootDisplay.label(for: path)
        if label == path {
            return L10n.format(
                // swiftlint:disable:next line_length
                "This deletes the transcript, notes, and summary now. The audio stays on %@ until it reconnects, when Portavoz will remove it automatically.",
                path)
        }
        return L10n.format(
            // swiftlint:disable:next line_length
            "This deletes the transcript, notes, and summary now. The audio stays on %@ (%@) until it reconnects, when Portavoz will remove it automatically.",
            label,
            path)
    }

    private func row(_ entry: LibraryTrashItem) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.meeting.title).lineLimit(1)
                Text(L10n.format(
                    "Deleted %@",
                    entry.deletedAt.formatted(.relative(presentation: .named))))
                .font(.caption)
                .foregroundStyle(.ink3)
            }
            Spacer()
            Button {
                onRestore(entry)
            } label: {
                Image(systemName: "arrow.uturn.backward")
            }
            .buttonStyle(.plain)
            .help(L10n.text("Restore this meeting"))
            .accessibilityLabel(L10n.text("Restore this meeting"))
            .accessibilityIdentifier("trash-restore-\(entry.meeting.id.rawValue.uuidString)")
        }
        .selectionDisabled()
        .contextMenu {
            Button("Delete permanently", role: .destructive) {
                onPurge(entry)
            }
            .accessibilityIdentifier("trash-purge-\(entry.meeting.id.rawValue.uuidString)")
        }
    }
}
