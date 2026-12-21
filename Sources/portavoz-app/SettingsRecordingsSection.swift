import AppKit
import ApplicationKit
import PortavozDesignKit
import PortavozFeatureKit
import SwiftUI

/// Settings › Data & privacy › Recordings: audio footprint, batch AAC
/// compression, unmounted custom root status, and recordings folder relocation.
struct SettingsRecordingsSection: View {
    let model: AudioStorageSettingsModel

    var body: some View {
        Section("Recordings") {
            audioUsageRow
            unavailableRootRow
            batchCompressionRow
            if let status = model.batchStatus {
                Text(status)
                    .font(.caption)
                    .foregroundStyle(.ink3)
                    .accessibilityIdentifier("settings-recordings-compress-status")
            }
            locationRow
            locationActionsRow
            Text(
                // One-line UI help text.
                // swiftlint:disable:next line_length
                "Meeting audio lives in Audio/ inside this folder. When you change it, existing recordings move to the new location; the database and transcripts stay where they are."
            )
            .font(.caption)
            .foregroundStyle(.ink3)
            if let migrationStatus = model.migrationStatus {
                Text(migrationStatus).font(.caption).foregroundStyle(.ink3)
            }
        }
        .task {
            await model.refresh()
        }
    }

    @ViewBuilder
    private var audioUsageRow: some View {
        LabeledContent("Audio on disk") {
            if let footprint = model.footprint {
                VStack(alignment: .trailing, spacing: 2) {
                    Text(ByteCountFormatter.string(
                        fromByteCount: footprint.totalAudioBytes, countStyle: .file))
                        .monospacedDigit()
                        .foregroundStyle(PVDesign.ink)
                    if footprint.compressibleMeetingCount > 0 {
                        Text(Self.reclaimableSummary(for: footprint))
                            .font(.caption)
                            .foregroundStyle(.ink3)
                    }
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("settings-recordings-audio-usage")
            } else if model.footprintFailed {
                Text("Couldn't measure audio on disk.")
                    .font(.caption)
                    .foregroundStyle(.ink3)
            } else {
                ProgressView()
                    .controlSize(.small)
                    .accessibilityLabel(L10n.text("Calculating audio size"))
            }
        }
    }

    @ViewBuilder
    private var unavailableRootRow: some View {
        if let unavailablePath = model.footprint?.unavailableCustomRootPath {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: PVSymbol.warning)
                    .foregroundStyle(PVDesign.caution)
                    .accessibilityHidden(true)
                Text(L10n.format(
                    // swiftlint:disable:next line_length
                    "Custom recordings folder is unavailable (%@). Reconnect it before compressing or moving recordings.",
                    unavailablePath))
                    .font(.caption)
                    .foregroundStyle(PVDesign.ink2)
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("settings-recordings-root-unavailable")
        }
    }

    @ViewBuilder
    private var batchCompressionRow: some View {
        if model.isCompressingBatch {
            HStack(spacing: 10) {
                ProgressView()
                    .controlSize(.small)
                if let progress = model.batchProgress, progress.total > 0 {
                    Text(L10n.format(
                        "Compressing %d of %d…",
                        min(progress.completed + 1, progress.total),
                        progress.total))
                        .font(.caption)
                        .foregroundStyle(PVDesign.ink2)
                } else {
                    Text("Compressing…")
                        .font(.caption)
                        .foregroundStyle(PVDesign.ink2)
                }
                Spacer()
                Button("Cancel") { model.cancelBatchCompression() }
                    .accessibilityIdentifier("settings-recordings-compress-cancel")
            }
        } else if let footprint = model.footprint, footprint.compressibleMeetingCount > 0 {
            Button("Compress existing recordings") {
                model.startBatchCompression()
            }
            .disabled(model.isMigrating || footprint.isCustomRootUnavailable)
            .accessibilityIdentifier("settings-recordings-compress-existing")
        }
    }

    private var locationRow: some View {
        LabeledContent("Save recordings in") {
            if let location = model.location {
                Text(location.currentRoot.path)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .foregroundStyle(.ink3)
                    .help(location.currentRoot.path)
            } else {
                ProgressView()
                    .controlSize(.small)
                    .accessibilityLabel(L10n.text("Loading recording location"))
            }
        }
    }

    private var locationActionsRow: some View {
        HStack {
            Button("Change…") { chooseRecordingsFolder() }
                .disabled(model.isBusy || model.location == nil)
                .accessibilityIdentifier("settings-recordings-change")
            if model.location?.isCustom == true {
                Button("Use default folder") {
                    model.moveRecordings(to: nil)
                }
                .disabled(model.isBusy)
                .accessibilityIdentifier("settings-recordings-use-default")
            }
            if model.isMigrating {
                ProgressView()
                    .controlSize(.small)
                    .accessibilityLabel(L10n.text("Moving recordings…"))
            }
        }
    }

    private func chooseRecordingsFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = model.location?.currentRoot
        panel.prompt = L10n.text("Choose")
        panel.message = L10n.text("Choose the folder where Portavoz will store your recordings")
        guard panel.runModal() == .OK, let chosen = panel.url else { return }
        model.moveRecordings(to: chosen)
    }

    private static func reclaimableSummary(for footprint: RecordingStorageFootprint) -> String {
        let reclaimable = ByteCountFormatter.string(
            fromByteCount: footprint.estimatedReclaimableBytes, countStyle: .file)
        if footprint.compressibleMeetingCount == 1 {
            return L10n.format("1 uncompressed meeting (~%@ reclaimable)", reclaimable)
        }
        return L10n.format(
            "%d uncompressed meetings (~%@ reclaimable)",
            footprint.compressibleMeetingCount,
            reclaimable)
    }
}
