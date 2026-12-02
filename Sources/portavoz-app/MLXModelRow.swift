import ModelStoreKit
import SwiftUI

/// Multi-profile embedded MLX model picker for Settings › Intelligence.
/// Mirrors `WhisperModelRow`: select a RAM tier, verify integrity, download
/// or remove individual checkpoints, and clean up any retired local checkpoint.
struct MLXModelRow: View {
    let services: AppServices
    @AppStorage(AppServices.selectedMLXModelIDKey)
    private var selectedModelID = ModelCatalog.mlxQwen35.id
    @State private var checking = true
    @State private var activeDownloadID: String?
    @State private var downloadStatus: String?
    @State private var errorMessage: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if checking {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Verifying model integrity…")
                        .font(.caption)
                        .foregroundStyle(.ink3)
                }
                .accessibilityIdentifier("settings-mlx-verifying")
            } else {
                ForEach(ModelCatalog.mlxSummaryProfiles) { profile in
                    profileRow(profile)
                }
                ForEach(services.mlxRetiredInstalled) { legacy in
                    retiredRow(legacy)
                }
            }
            if let errorMessage {
                Text(errorMessage)
                    .font(.caption)
                    .cautionText()
                    .lineLimit(2)
            }
        }
        .task {
            await services.refreshMLXVariants()
            checking = false
        }
    }

    private func profileRow(_ profile: MLXSummaryProfile) -> some View {
        let active = selectedModelID == profile.id
        let downloaded = services.mlxInstalledIDs.contains(profile.id)
        let isDownloading = activeDownloadID == profile.id
        let isRecommended = services.recommendedMLXProfile.id == profile.id
        let belowRAM = services.modelMemoryPreferences.capacity.isBelowCatalogRAM(profile.minimumRAMGB)

        return HStack(alignment: .center, spacing: 10) {
            Button {
                selectedModelID = profile.id
                services.selectMLXProfile(profile)
                errorMessage = nil
            } label: {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: active ? "largecircle.fill.circle" : "circle")
                        .foregroundStyle(
                            active ? AnyShapeStyle(PVDesign.accent) : AnyShapeStyle(.ink3))
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Text("\(L10n.text(profile.titleKey)) — \(profile.modelLabel)")
                                .font(.callout)
                            if isRecommended {
                                Text("Recommended")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(PVDesign.green)
                                    .accessibilityIdentifier("settings-mlx-recommended-\(profile.accessibilitySuffix)")
                            }
                        }
                        profileStatus(profile, downloaded: downloaded, isDownloading: isDownloading)
                        Text(L10n.format("Recommended memory: %d GB or more.", profile.minimumRAMGB))
                            .font(.caption)
                            .foregroundStyle(.ink3)
                        if belowRAM {
                            Text("This Mac has less memory than recommended; performance may be slower.")
                                .font(.caption)
                                .foregroundStyle(.ink3)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("settings-mlx-select-\(profile.accessibilitySuffix)")

            trailingAction(profile, downloaded: downloaded, isDownloading: isDownloading)
        }
    }

    @ViewBuilder
    private func profileStatus(
        _ profile: MLXSummaryProfile,
        downloaded: Bool,
        isDownloading: Bool
    ) -> some View {
        if isDownloading {
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text(downloadStatus ?? "").font(.caption).foregroundStyle(.ink3)
            }
        } else {
            HStack(spacing: 0) {
                Text(L10n.text(downloaded ? "Downloaded · " : "Not downloaded · "))
                Text(ByteCountFormatter.string(
                    fromByteCount: Int64(profile.totalSizeBytes),
                    countStyle: .file))
            }
            .font(.caption)
            .foregroundStyle(.ink3)
        }
    }

    @ViewBuilder
    private func trailingAction(
        _ profile: MLXSummaryProfile,
        downloaded: Bool,
        isDownloading: Bool
    ) -> some View {
        if downloaded {
            Button("Delete", role: .destructive) {
                delete(profile.descriptor)
            }
            .controlSize(.small)
            .disabled(activeDownloadID != nil)
            .accessibilityIdentifier("settings-mlx-delete-\(profile.accessibilitySuffix)")
        } else if !isDownloading {
            Button("Download now") {
                download(profile.descriptor)
            }
            .controlSize(.small)
            .disabled(activeDownloadID != nil)
            .accessibilityIdentifier("settings-mlx-download-\(profile.accessibilitySuffix)")
        }
    }

    private func retiredRow(_ legacy: ModelDescriptor) -> some View {
        let size = ByteCountFormatter.string(
            fromByteCount: Int64(legacy.totalSizeBytes),
            countStyle: .file)
        return HStack(spacing: 8) {
            PVStatusIcon(.quiet("archivebox"))
            Text(L10n.format("Unused older model (%@)", size))
                .font(.caption)
                .foregroundStyle(.ink3)
            Spacer()
            Button("Delete", role: .destructive) {
                delete(legacy)
            }
            .controlSize(.small)
            .disabled(activeDownloadID != nil)
            .accessibilityIdentifier("settings-mlx-delete-retired-\(legacy.id)")
        }
    }

    private func download(_ descriptor: ModelDescriptor) {
        activeDownloadID = descriptor.id
        errorMessage = nil
        Task { @MainActor in
            defer {
                activeDownloadID = nil
                downloadStatus = nil
            }
            do {
                try await services.downloadMLXModel(descriptor) { status in
                    downloadStatus = status
                }
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    private func delete(_ descriptor: ModelDescriptor) {
        errorMessage = nil
        Task { @MainActor in
            do {
                try await services.deleteMLXModel(descriptor)
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }
}
