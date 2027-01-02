import ModelStoreKit
import PortavozDesignKit
import SwiftUI

/// Embedded MLX profile picker for Settings › Intelligence. Selection and
/// downloads live in `MLXModelLibrary`, so reopening Settings rejoins a
/// running download instead of waiting for it.
struct MLXModelRow: View {
    let library: MLXModelLibrary
    let answersAvailable: Bool
    var freeDiskGB: Int?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if library.shouldSuggestMigration(freeDiskGB: freeDiskGB) {
                migrationBanner
            }
            ForEach(ModelCatalog.mlxSummaryProfiles) { profile in
                MLXProfileRow(
                    library: library, profile: profile, answersAvailable: answersAvailable, freeDiskGB: freeDiskGB)
                    .task { await library.refresh(profile.descriptor) }
            }
            ForEach(library.retiredInstalled) { legacy in
                retiredRow(legacy)
            }
            if let errorMessage = library.errorMessage {
                Text(errorMessage)
                    .font(.caption)
                    .cautionText()
                    .lineLimit(2)
                    .accessibilityIdentifier("settings-mlx-error")
            }
        }
        .task {
            await library.reconcileActiveIfNeeded()
            for legacy in ModelCatalog.retiredMLXSummaryModels {
                await library.refresh(legacy)
            }
        }
    }

    private var migrationBanner: some View {
        HStack(alignment: .center, spacing: 10) {
            PVStatusIcon(.warning)
            Text(L10n.format(
                "Your active model uses too much memory for this Mac. %@ fits better.",
                library.recommendedProfile(freeDiskGB: freeDiskGB).modelLabel))
                .font(.caption)
                .foregroundStyle(PVDesign.ink2)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            Button("Switch to Recommended") {
                library.applyRecommendation(freeDiskGB: freeDiskGB)
            }
            .controlSize(.small)
            .accessibilityIdentifier("settings-mlx-switch-recommended")
        }
        .padding(10)
        .background(
            PVDesign.caution.opacity(0.08),
            in: RoundedRectangle(cornerRadius: PVDesign.radiusSmall, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: PVDesign.radiusSmall, style: .continuous)
                .strokeBorder(PVDesign.caution.opacity(0.25), lineWidth: 1))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("settings-mlx-migration-banner")
    }

    private func retiredRow(_ legacy: ModelDescriptor) -> some View {
        HStack(spacing: 8) {
            PVStatusIcon(.quiet("archivebox"))
            Text(L10n.format(
                "Unused older model (%@)",
                MLXModelLibrary.bytesText(Int64(legacy.totalSizeBytes))))
                .font(.caption)
                .foregroundStyle(.ink3)
            Spacer()
            Button("Delete", role: .destructive) {
                Task { await library.delete(legacy) }
            }
            .controlSize(.small)
            .disabled(library.isBusy(legacy.id))
            .accessibilityHint(L10n.format(
                "Unused older model (%@)",
                MLXModelLibrary.bytesText(Int64(legacy.totalSizeBytes))))
            .accessibilityIdentifier("settings-mlx-delete-retired-\(legacy.id)")
        }
    }
}

private struct MLXProfileRow: View {
    let library: MLXModelLibrary
    let profile: MLXSummaryProfile
    let answersAvailable: Bool
    let freeDiskGB: Int?

    private var suffix: String { profile.accessibilitySuffix }
    private var installed: Bool { library.installedIDs.contains(profile.id) }
    private var checked: Bool { library.checkedIDs.contains(profile.id) }
    private var selected: Bool { library.displayedProfile.id == profile.id }
    private var sizeText: String { MLXModelLibrary.bytesText(Int64(profile.totalSizeBytes)) }

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Button {
                    library.select(profile)
                } label: {
                    HStack(spacing: 8) {
                        radio(selected)
                        Text(verbatim: "\(L10n.text(profile.titleKey)) — \(profile.modelLabel)")
                            .font(.callout)
                            .foregroundStyle(PVDesign.ink)
                        if library.recommendedProfile(freeDiskGB: freeDiskGB).id == profile.id {
                            Text("Recommended")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(PVDesign.green)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .contentShape(
                    .focusEffect,
                    RoundedRectangle(cornerRadius: PVDesign.radiusSmall, style: .continuous))
                .disabled(!installed && !library.fitsMemory(profile))
                .accessibilityIdentifier("settings-mlx-select-\(suffix)")
                .accessibilityValue(statusText)
                .accessibilityAddTraits(selected ? .isSelected : [])

                // Outside the button so each status keeps its own identifier.
                HStack(spacing: 8) {
                    radio(false).hidden()
                    status
                }
                if library.activeProfile?.id == profile.id,
                   library.showsCompactNote(answersAvailable: answersAvailable) {
                    HStack(spacing: 8) {
                        radio(false).hidden()
                        caption(L10n.text("Live answers need Compact"))
                            .accessibilityIdentifier("settings-mlx-live-needs-compact")
                    }
                }
            }

            trailingActions
        }
    }

    private func radio(_ on: Bool) -> some View {
        Image(systemName: on ? "largecircle.fill.circle" : "circle")
            .foregroundStyle(on ? AnyShapeStyle(PVDesign.accent) : AnyShapeStyle(PVDesign.ink2))
            .accessibilityHidden(true)
    }

    @ViewBuilder
    private var status: some View {
        switch library.state(for: profile.id) {
        case .downloading:
            VStack(alignment: .leading, spacing: 3) {
                ProgressView(value: library.state(for: profile.id).fraction)
                    .frame(width: 180)
                caption(statusText)
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("settings-mlx-progress-\(suffix)")
        case .paused:
            caption(statusText)
                .accessibilityIdentifier("settings-mlx-paused-\(suffix)")
        case .failed:
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                PVStatusIcon(.error)
                    .font(.caption)
                Text(statusText)
                    .font(.caption)
                    .cautionText()
                    .lineLimit(2)
                    .accessibilityIdentifier("settings-mlx-failed-\(suffix)")
            }
        case .idle:
            idleStatus
        }
    }

    @ViewBuilder
    private var idleStatus: some View {
        if !checked {
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                caption(statusText)
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("settings-mlx-verifying-\(suffix)")
        } else if installed {
            caption(statusText)
        } else if !library.fitsMemory(profile) {
            caption(statusText)
                .accessibilityIdentifier("settings-mlx-memory-\(suffix)")
        } else if library.targetID == profile.id {
            caption(statusText)
                .accessibilityIdentifier("settings-mlx-pending-\(suffix)")
        } else {
            caption(statusText)
        }
    }

    @ViewBuilder
    private var trailingActions: some View {
        switch library.state(for: profile.id) {
        case .downloading:
            HStack(spacing: 6) {
                Button("Pause") { library.pause(profile) }
                    .accessibilityHint(L10n.text(profile.titleKey))
                    .accessibilityIdentifier("settings-mlx-pause-\(suffix)")
                cancelButton
            }
            .controlSize(.small)
        case .paused:
            HStack(spacing: 6) {
                Button("Resume") { library.startDownload(profile) }
                    .disabled(!library.canStartDownload(profile))
                    .accessibilityHint(L10n.text(profile.titleKey))
                    .accessibilityIdentifier("settings-mlx-resume-\(suffix)")
                cancelButton
            }
            .controlSize(.small)
        case .failed where !installed:
            HStack(spacing: 6) {
                downloadButton
                cancelButton
            }
            .controlSize(.small)
        case .idle, .failed:
            if installed {
                Button("Delete", role: .destructive) {
                    Task { await library.delete(profile.descriptor) }
                }
                .controlSize(.small)
                .disabled(library.isBusy(profile.id))
                .accessibilityHint(L10n.text(profile.titleKey))
                .accessibilityIdentifier("settings-mlx-delete-\(suffix)")
            } else if checked {
                downloadButton.controlSize(.small)
            }
        }
    }

    /// One status string for the visible caption and the select button's value.
    private var statusText: String {
        switch library.state(for: profile.id) {
        case .downloading(let done, let total):
            return L10n.format(
                "Downloading · %@ of %@",
                MLXModelLibrary.bytesText(done),
                MLXModelLibrary.bytesText(total))
        case .paused(let kept, let total):
            return L10n.format(
                "Paused · %@ of %@",
                MLXModelLibrary.bytesText(kept),
                MLXModelLibrary.bytesText(total))
        case .failed(let message):
            return message
        case .idle:
            let fit = library.memoryFit(profile)
            if !checked {
                return L10n.text("Verifying model integrity…")
            } else if installed {
                if fit != .normal {
                    return L10n.format("Downloaded · high memory use · %@", sizeText)
                }
                return L10n.text("Downloaded · ") + sizeText
            } else if fit == .blocked {
                return L10n.format("Leaves too little free memory · %@", sizeText)
            } else if library.targetID == profile.id {
                return L10n.format("Becomes active after download · %@", sizeText)
            } else if fit == .selectableWithWarning {
                return L10n.format("High memory use · %@", sizeText)
            } else {
                return L10n.text("Not downloaded · ") + sizeText
            }
        }
    }

    private var downloadButton: some View {
        Button {
            library.startDownload(profile)
        } label: {
            Text(L10n.text(
                library.state(for: profile.id) == .idle ? "Download now" : "Try again"))
        }
        .disabled(!library.canStartDownload(profile))
        .accessibilityHint(L10n.text(profile.titleKey))
        .accessibilityIdentifier("settings-mlx-download-\(suffix)")
    }

    private var cancelButton: some View {
        Button("Cancel") { library.cancel(profile) }
            .accessibilityHint(L10n.text(profile.titleKey))
            .accessibilityIdentifier("settings-mlx-cancel-\(suffix)")
    }

    private func caption(_ text: String) -> some View {
        Text(verbatim: text)
            .font(.caption)
            .foregroundStyle(.ink3)
    }
}
