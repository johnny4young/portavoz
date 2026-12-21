import ApplicationKit
import SwiftUI
import PortavozDesignKit
import PortavozFeatureKit

struct SummaryEngineCapabilityNotice: View {
    let engine: String
    let capability: FoundationModelsCapability

    @ViewBuilder
    var body: some View {
        if engine == SummaryEngine.appleOnDevice.rawValue {
            switch capability {
            case .available:
                EmptyView()
            case .requiresMacOS26:
                Label(
                    "Apple summaries require macOS 26 and Apple Intelligence. Choose Ollama or Built-in (MLX).",
                    systemImage: PVSymbol.error
                )
                .font(.caption)
                .foregroundStyle(PVDesign.caution)
                .accessibilityIdentifier("settings-summary-apple-unavailable")
            case .unavailable(let reason):
                Label(
                    L10n.format(
                        "Apple summaries are unavailable: %@. Choose Ollama or Built-in (MLX).",
                        reason),
                    systemImage: PVSymbol.error
                )
                .font(.caption)
                .foregroundStyle(PVDesign.caution)
                .accessibilityIdentifier("settings-summary-apple-unavailable")
            }
        }
    }
}
