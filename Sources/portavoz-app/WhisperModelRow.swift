import SwiftUI
import PortavozDesignKit
import PortavozFeatureKit

/// One selectable Whisper variant with app-scoped download status. Download
/// ownership lives in AppServices, so this row can disappear without stopping
/// verified preparation.
struct WhisperModelRow: View {
    let variant: AppServices.WhisperVariant
    let active: Bool
    let belowCatalogRAM: Bool
    let preparationState: AppServices.WhisperPreparationState
    let select: () -> Void
    let download: () -> Void
    let delete: () -> Void

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            Button(action: select) {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: active ? "largecircle.fill.circle" : "circle")
                        .foregroundStyle(
                            active ? AnyShapeStyle(PVDesign.accent) : AnyShapeStyle(PVDesign.ink2))
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(variantTitle)
                            .font(.callout)
                            .foregroundStyle(PVDesign.ink)
                        status
                        Text(L10n.format("Recommended memory: %d GB or more.", variant.minimumRAMGB))
                            .font(.caption)
                            .foregroundStyle(.ink3)
                        if belowCatalogRAM {
                            Text("This Mac has less memory than recommended; performance may be slower.")
                                .font(.caption)
                                .foregroundStyle(.ink3)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .contentShape(.focusEffect, RoundedRectangle(cornerRadius: PVDesign.radiusSmall, style: .continuous))
            .accessibilityAddTraits(active ? .isSelected : [])
            .accessibilityIdentifier(
                "settings-whisper-\(variant.accessibilitySuffix)")

            trailingAction
        }
    }

    @ViewBuilder
    private var status: some View {
        if case .preparing(let id, _, let percent, let isDownloading) = preparationState,
            id == variant.id {
            VStack(alignment: .leading, spacing: 3) {
                if isDownloading {
                    ProgressView(value: Double(percent), total: 100)
                } else {
                    ProgressView()
                }
                Text(isDownloading
                    ? L10n.format("Downloading in background… %d%%", percent)
                    : L10n.text("Checking files already on this Mac…"))
                    .font(.caption)
                    .foregroundStyle(.ink3)
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier(
                "settings-whisper-progress-\(variant.accessibilitySuffix)")
        } else if case .failed(let id, let message) = preparationState,
            id == variant.id {
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                PVStatusIcon(.error)
                    .font(.caption)
                Text(L10n.format("Preparation failed: %@", message))
                    .font(.caption)
                    .cautionText()
                    .lineLimit(2)
            }
            .accessibilityElement(children: .combine)
        } else {
            HStack(spacing: 0) {
                Text(L10n.text(
                    variant.downloaded ? "Downloaded · " : "Not downloaded · "))
                Text(ByteCountFormatter.string(
                    fromByteCount: variant.bytes,
                    countStyle: .file))
            }
            .font(.caption)
            .foregroundStyle(.ink3)
        }
    }

    private var variantTitle: String {
        switch variant.kind {
        case .turbo:
            L10n.text("Turbo — best quality")
        case .compact:
            L10n.text("Compact — less disk")
        case .cohere2:
            L10n.text("Cohere Transcribe 2.0 — highest accuracy")
        }
    }

    @ViewBuilder
    private var trailingAction: some View {
        if variant.downloaded && !active {
            Button("Delete", role: .destructive, action: delete)
                .controlSize(.small)
                .help("Free disk used by the variant you do not use")
                .accessibilityHint(variantTitle)
                .accessibilityIdentifier(
                    "settings-whisper-delete-\(variant.accessibilitySuffix)")
        } else if !variant.downloaded && !isThisVariantPreparing {
            Button(action: download) {
                Text(L10n.text(isThisVariantFailed ? "Try again" : "Download now"))
            }
            .controlSize(.small)
            .disabled(preparationState.isPreparing)
            .accessibilityHint(variantTitle)
            .accessibilityIdentifier(
                "settings-whisper-download-\(variant.accessibilitySuffix)")
        }
    }

    private var isThisVariantPreparing: Bool {
        guard case .preparing(let id, _, _, _) = preparationState else { return false }
        return id == variant.id
    }

    private var isThisVariantFailed: Bool {
        guard case .failed(let id, _) = preparationState else { return false }
        return id == variant.id
    }
}
