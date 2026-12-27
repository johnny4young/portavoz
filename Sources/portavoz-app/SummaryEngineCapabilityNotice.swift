import ApplicationKit
import IntelligenceKit
import SwiftUI

struct SummaryEngineCapabilityNotice: View {
    let engine: String
    let capability: FoundationModelsCapability
    let ollamaModel: String
    let ollamaModels: [LocalSummaryModel]

    /// The saved Ollama model runs on Ollama's servers. The name decides before
    /// the first detection; the list also knows a copy saved under another name.
    nonisolated static func runsInCloud(_ model: String, listed: [LocalSummaryModel]) -> Bool {
        OllamaModelLocality.isCloudName(model)
            || listed.contains { OllamaModelLocality.namesMatch($0.name, model) && $0.isRemote }
    }

    @ViewBuilder
    var body: some View {
        if engine == SummaryEngine.ollama.rawValue,
           Self.runsInCloud(ollamaModel, listed: ollamaModels) {
            Label(
                L10n.format(
                    "“%@” runs on Ollama’s servers, so Portavoz won’t send it anything. Choose a local model.",
                    ollamaModel),
                systemImage: PVSymbol.error
            )
            .font(.caption)
            .foregroundStyle(PVDesign.caution)
            .accessibilityIdentifier("settings-summary-ollama-cloud-model")
        } else if engine == SummaryEngine.appleOnDevice.rawValue {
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
