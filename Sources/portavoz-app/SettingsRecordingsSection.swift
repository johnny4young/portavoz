import AppKit
import ApplicationKit
import Combine
import PortavozCore
import SwiftUI

/// Settings › Data & privacy › Recordings: audio footprint, automatic
/// compression and retention policies, batch AAC compression, unmounted custom
/// root status, and recordings folder relocation.
struct SettingsRecordingsSection: View {
    let model: AudioStorageSettingsModel

    var body: some View {
        Section("Recordings") {
            audioUsageRow
            if let footprint = model.footprint, footprint.recentUncompressedMeetingCount > 0 {
                Text(Self.recentExcludedSummary(for: footprint))
                    .font(.caption)
                    .foregroundStyle(.ink3)
                    .accessibilityIdentifier("settings-recordings-recent-excluded")
            }
            unavailableRootRow
            batchCompressionRow
            if let status = model.batchStatus {
                Text(status)
                    .font(.caption)
                    .foregroundStyle(.ink3)
                    .accessibilityIdentifier("settings-recordings-compress-status")
            }
            orphanCleanupRow
            if let orphanStatus = model.orphanCleanupStatus {
                Text(orphanStatus)
                    .font(.caption)
                    .foregroundStyle(.ink3)
                    .accessibilityIdentifier("settings-recordings-orphans-status")
            }
            autoCompressionRow
            retentionRow
            if let retentionStatus = model.retentionStatus {
                Text(retentionStatus)
                    .font(.caption)
                    .foregroundStyle(.ink3)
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
        .confirmationDialog(
            L10n.text("Delete older audio automatically?"),
            isPresented: Binding(
                get: { model.pendingRetentionConfirmation != nil },
                set: { if !$0 { model.cancelPendingRetentionChange() } }),
            titleVisibility: .visible,
            presenting: model.pendingRetentionConfirmation
        ) { _ in
            Button("Delete older audio", role: .destructive) {
                model.confirmPendingRetentionChange()
            }
            .accessibilityIdentifier("settings-recordings-retention-confirm")
            Button("Cancel", role: .cancel) {
                model.cancelPendingRetentionChange()
            }
            .accessibilityIdentifier("settings-recordings-retention-cancel")
        } message: { request in
            Text(Self.retentionConfirmationMessage(for: request))
        }
        .confirmationDialog(
            L10n.text("Clean up leftover audio folders?"),
            isPresented: Binding(
                get: { model.isShowingOrphanCleanupConfirmation },
                set: { if !$0 { model.cancelOrphanCleanupConfirmation() } }),
            titleVisibility: .visible,
            presenting: model.orphanCleanupOffer
        ) { _ in
            Button("Move to macOS Trash", role: .destructive) {
                model.confirmOrphanCleanup()
            }
            .accessibilityIdentifier("settings-recordings-clean-orphans-confirm")
            Button("Cancel", role: .cancel) {
                model.cancelOrphanCleanupConfirmation()
            }
            .accessibilityIdentifier("settings-recordings-clean-orphans-cancel")
        } message: { offer in
            Text(Self.cleanOrphansConfirmationMessage(for: offer))
        }
        .confirmationDialog(
            L10n.text("Compress recent recordings?"),
            isPresented: Binding(
                get: { model.isShowingRecentBatchConfirmation },
                set: { if !$0 { model.cancelRecentBatchCompression() } }),
            titleVisibility: .visible,
            presenting: model.recentBatchOffer
        ) { _ in
            Button("Compress anyway", role: .destructive) {
                model.confirmRecentBatchCompression()
            }
            .accessibilityIdentifier("settings-recordings-compress-recent-confirm")
            Button("Cancel", role: .cancel) {
                model.cancelRecentBatchCompression()
            }
            .accessibilityIdentifier("settings-recordings-compress-recent-cancel")
        } message: { offer in
            Text(Self.recentBatchConfirmationMessage(for: offer))
        }
        .confirmationDialog(
            L10n.text("Use default recordings folder?"),
            isPresented: Binding(
                get: { model.disconnectedRootToForget != nil },
                set: { if !$0 { model.cancelDefaultFolder() } }),
            titleVisibility: .visible,
            presenting: model.disconnectedRootToForget
        ) { _ in
            Button("Use default folder", role: .destructive) {
                model.confirmDefaultFolder()
            }
            .accessibilityIdentifier("settings-recordings-reset-confirm")
            Button("Cancel", role: .cancel) {
                model.cancelDefaultFolder()
            }
            .accessibilityIdentifier("settings-recordings-reset-cancel")
        } message: { path in
            Text(AudioStorageSettingsModel.forgetRootMessage(path: path, retention: model.retention))
        }
        .task {
            await model.refresh()
        }
        .onReceive(Self.rootAvailabilityEvents) { _ in
            Task { await model.refreshIfRootAvailabilityChanged() }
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
        if let unavailablePath = model.unavailableCustomRootPath {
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
        } else if let footprint = model.footprint,
                  footprint.compressibleMeetingCount > 0 || footprint.recentUncompressedMeetingCount > 0 {
            HStack(spacing: 10) {
                if footprint.compressibleMeetingCount > 0 {
                    Button("Compress existing recordings") {
                        model.startBatchCompression()
                    }
                    .disabled(model.isBusy || footprint.isCustomRootUnavailable)
                    .accessibilityIdentifier("settings-recordings-compress-existing")
                }
                if footprint.recentUncompressedMeetingCount > 0 {
                    Button(footprint.compressibleMeetingCount > 0
                        ? "Include recent recordings…"
                        : "Compress recent recordings…") {
                        model.requestRecentBatchCompression()
                    }
                    .disabled(model.isBusy || footprint.isCustomRootUnavailable)
                    .accessibilityIdentifier("settings-recordings-compress-recent")
                }
            }
        }
    }

    @ViewBuilder
    private var orphanCleanupRow: some View {
        if model.isCleaningOrphans {
            HStack(spacing: 10) {
                ProgressView()
                    .controlSize(.small)
                Text("Cleaning up leftover audio folders…")
                    .font(.caption)
                    .foregroundStyle(PVDesign.ink2)
            }
        } else if let footprint = model.footprint,
                  !footprint.isCustomRootUnavailable,
                  footprint.orphanDirectoryCount > 0 {
            Button(Self.cleanOrphansButtonTitle(for: footprint)) {
                model.requestOrphanCleanup()
            }
            .disabled(model.isBusy)
            .accessibilityIdentifier("settings-recordings-clean-orphans")
        }
    }

    private var autoCompressionRow: some View {
        Picker("Automatically compress audio", selection: autoCompressionBinding) {
            ForEach(AudioAutoCompressionSetting.allCases, id: \.self) { option in
                Text(Self.autoCompressionLabel(for: option)).tag(option)
            }
        }
        .accessibilityIdentifier("settings-recordings-auto-compress")
    }

    private var retentionRow: some View {
        Picker("Delete audio automatically", selection: retentionBinding) {
            ForEach(AudioRetentionSetting.allCases, id: \.self) { option in
                Text(Self.retentionLabel(for: option)).tag(option)
            }
        }
        .disabled(model.isCountingRetentionImpact)
        .accessibilityIdentifier("settings-recordings-retention")
    }

    private var autoCompressionBinding: Binding<AudioAutoCompressionSetting> {
        Binding(
            get: { model.autoCompression },
            set: { model.setAutoCompression($0) })
    }

    private var retentionBinding: Binding<AudioRetentionSetting> {
        Binding(
            get: { model.retention },
            set: { model.requestRetentionChange(to: $0) })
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
                .disabled(!model.canChangeLocation)
                .accessibilityIdentifier("settings-recordings-change")
            if model.showsUseDefaultLocationAction {
                Button("Use default folder") { model.requestDefaultFolder() }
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

    /// App activation covers a folder renamed or restored without a volume change.
    private static let rootAvailabilityEvents = Publishers.Merge3(
        NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didMountNotification),
        NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didUnmountNotification),
        NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification))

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
}

private extension SettingsRecordingsSection {
    static func autoCompressionLabel(for option: AudioAutoCompressionSetting) -> String {
        switch option {
        case .manual:
            L10n.text("Manual only")
        case .after7Days:
            L10n.text("After 7 days")
        case .after30Days:
            L10n.text("After 30 days")
        }
    }

    static func retentionLabel(for option: AudioRetentionSetting) -> String {
        switch option {
        case .keep:
            L10n.text("Keep audio")
        case .after30Days:
            L10n.text("After 30 days")
        case .after90Days:
            L10n.text("After 90 days")
        case .after180Days:
            L10n.text("After 180 days")
        case .after365Days:
            L10n.text("After 1 year")
        }
    }

    static func retentionConfirmationMessage(
        for request: RetentionConfirmationRequest
    ) -> String {
        let days = request.target.retentionDays ?? 0
        if request.affectedMeetingCount == 0 {
            return L10n.format(
                // swiftlint:disable:next line_length
                "Audio files will be deleted after %d days once a meeting finishes processing. Transcripts, summaries, and notes are kept.",
                days)
        }
        if request.affectedMeetingCount == 1 {
            return L10n.format(
                // swiftlint:disable:next line_length
                "Audio for 1 existing meeting is older than %d days and will be deleted. Transcripts, summaries, and notes are kept.",
                days)
        }
        return L10n.format(
            // swiftlint:disable:next line_length
            "Audio for %d existing meetings is older than %d days and will be deleted. Transcripts, summaries, and notes are kept.",
            request.affectedMeetingCount,
            days)
    }

    static func cleanOrphansButtonTitle(for footprint: RecordingStorageFootprint) -> String {
        let size = ByteCountFormatter.string(fromByteCount: footprint.orphanBytes, countStyle: .file)
        if footprint.orphanDirectoryCount == 1 {
            return L10n.format("Clean up 1 leftover audio folder (%@)", size)
        }
        return L10n.format(
            "Clean up %d leftover audio folders (%@)",
            footprint.orphanDirectoryCount,
            size)
    }

    static func cleanOrphansConfirmationMessage(
        for footprint: RecordingStorageFootprint
    ) -> String {
        let size = ByteCountFormatter.string(fromByteCount: footprint.orphanBytes, countStyle: .file)
        if footprint.orphanDirectoryCount == 1 {
            return L10n.format(
                // swiftlint:disable:next line_length
                "Move 1 audio folder (%@) that no meeting in this Mac's library uses to the macOS Trash? It can include recordings from another Mac that shares your recordings folder, or ones missing from a restored library.",
                size)
        }
        return L10n.format(
            // swiftlint:disable:next line_length
            "Move %d audio folders (%@) that no meeting in this Mac's library uses to the macOS Trash? They can include recordings from another Mac that shares your recordings folder, or ones missing from a restored library.",
            footprint.orphanDirectoryCount,
            size)
    }

    static func reclaimableSummary(for footprint: RecordingStorageFootprint) -> String {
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

    static func recentExcludedSummary(for footprint: RecordingStorageFootprint) -> String {
        if footprint.recentUncompressedMeetingCount == 1 {
            return L10n.text("1 recent meeting kept uncompressed for 7 days.")
        }
        return L10n.format(
            "%d recent meetings kept uncompressed for 7 days.",
            footprint.recentUncompressedMeetingCount)
    }

    static func recentBatchConfirmationMessage(
        for footprint: RecordingStorageFootprint
    ) -> String {
        let reclaimable = ByteCountFormatter.string(
            fromByteCount: footprint.recentEstimatedReclaimableBytes, countStyle: .file)
        if footprint.recentUncompressedMeetingCount == 1 {
            return L10n.format(
                // swiftlint:disable:next line_length
                "Audio settled within the last 7 days will be replaced with compressed AAC (1 meeting, ~%@ reclaimable). Originals cannot be restored, and refining later may separate speakers less accurately (especially in Spanish).",
                reclaimable)
        }
        return L10n.format(
            // swiftlint:disable:next line_length
            "Audio settled within the last 7 days will be replaced with compressed AAC (%d meetings, ~%@ reclaimable). Originals cannot be restored, and refining later may separate speakers less accurately (especially in Spanish).",
            footprint.recentUncompressedMeetingCount,
            reclaimable)
    }
}
