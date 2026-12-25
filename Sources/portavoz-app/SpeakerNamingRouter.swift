import ApplicationKit
import Foundation
import IntelligenceKit
import OSLog

/// The local engine that answers Suggest names for one request.
enum SpeakerNamingRoute: Equatable, Sendable {
    case appleOnDevice
    case mlx(URL)
    case ollama(model: String)
}

/// Readiness of each local engine, injected so routing is testable without
/// Apple Intelligence, a downloaded MLX model or a running Ollama.
struct SpeakerNamingEngineProbe: Sendable {
    var appleUnavailableReason: @Sendable () -> String?
    var mlxDirectory: @Sendable () async -> URL?
    var ollamaHasModel: @Sendable (_ model: String) async -> Bool
}

enum SpeakerNamingSetupError: LocalizedError, Equatable {
    case setupRequired(SummarySetupIssue)

    var errorDescription: String? {
        switch self {
        case .setupRequired(let issue): issue.message
        }
    }
}

/// The selected summary engine names speakers when it can run. When it can't,
/// Apple's on-device model (also local) keeps Suggest names working, as it did
/// before engine routing; the setup error shows only when neither can run.
enum SpeakerNamingRouter {
    private static let log = Logger(subsystem: "app.portavoz.mac", category: "speaker-naming")

    static func route(
        engine: SummaryEngine,
        ollamaModel: String?,
        probe: SpeakerNamingEngineProbe
    ) async throws -> SpeakerNamingRoute {
        switch engine {
        case .appleOnDevice:
            return .appleOnDevice
        case .mlx:
            if let directory = await probe.mlxDirectory() { return .mlx(directory) }
            if let fallback = appleFallback(from: engine, probe: probe) { return fallback }
            throw SpeakerNamingSetupError.setupRequired(.mlxModelNotDownloaded)
        case .ollama:
            let trimmed = ollamaModel?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let model = trimmed.isEmpty ? nil : trimmed
            if let model, await probe.ollamaHasModel(model) { return .ollama(model: model) }
            if let fallback = appleFallback(from: engine, probe: probe) { return fallback }
            // With no fallback, a configured model still gets its own attempt and error.
            guard let model else { throw SpeakerNamingSetupError.setupRequired(.ollamaModelNotSelected) }
            return .ollama(model: model)
        }
    }

    private static func appleFallback(
        from engine: SummaryEngine,
        probe: SpeakerNamingEngineProbe
    ) -> SpeakerNamingRoute? {
        guard probe.appleUnavailableReason() == nil else { return nil }
        log.info("Suggest names fell back to Apple on-device: \(engine.rawValue, privacy: .public) not ready")
        return .appleOnDevice
    }
}

extension SpeakerNamingEngineProbe {
    /// Live probes: Apple availability, the selected MLX install, and whether
    /// the local Ollama server lists the chosen model and runs it on this Mac.
    static func live(mlxDirectory: @escaping @Sendable () async -> URL?) -> Self {
        Self(
            appleUnavailableReason: {
                #if canImport(FoundationModels)
                guard #available(macOS 26.0, *) else {
                    return "Apple on-device naming requires macOS 26"
                }
                return FoundationModelSummaryProvider.unavailabilityReason()
                #else
                return "Apple on-device naming requires macOS 26"
                #endif
            },
            mlxDirectory: mlxDirectory,
            ollamaHasModel: { model in
                ollamaLists(model, in: await OllamaService.models().filter { !$0.isRemote }.map(\.name))
            })
    }

    /// Ollama lists an untagged pull as `name:latest`.
    static func ollamaLists(_ model: String, in installed: [String]) -> Bool {
        installed.contains { $0 == model || $0 == "\(model):latest" }
    }
}
