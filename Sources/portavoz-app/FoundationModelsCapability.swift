import ApplicationKit
import Foundation
import IntelligenceKit
import PortavozFeatureKit

/// One app-owned interpretation of Apple's Foundation Models capability.
/// Presentation, provider composition, and test fixtures consume this value
/// instead of each re-implementing an OS or availability check.
enum FoundationModelsCapability: Equatable, Sendable {
    case available
    case requiresMacOS26
    case unavailable(String)

    var isAvailable: Bool {
        self == .available
    }

    /// A clean install must never default to an engine that cannot run on
    /// this Mac. MLX may still need its explicit verified download, which has
    /// an actionable Settings state rather than an impossible Apple call.
    var defaultSummaryEngine: SummaryEngine {
        isAvailable ? .appleOnDevice : .mlx
    }

    static let simulatedSequoiaArgument = "-simulate-sequoia-capabilities"

    static func current(
        arguments: [String] = ProcessInfo.processInfo.arguments
    ) -> FoundationModelsCapability {
        if arguments.contains(simulatedSequoiaArgument) {
            return .requiresMacOS26
        }
        #if canImport(FoundationModels)
        guard #available(macOS 26.0, *) else {
            return .requiresMacOS26
        }
        guard let reason = FoundationModelSummaryProvider.unavailabilityReason(arguments: arguments) else {
            return .available
        }
        return .unavailable(localized(reason))
        #else
        return .requiresMacOS26
        #endif
    }

    /// The provider reports English reasons; presentation embeds them in localized sentences.
    static func localized(_ reason: String) -> String {
        switch reason {
        case FoundationModelsAvailabilityReasons.deviceNotEligibleReason:
            L10n.text("this device does not support Apple Intelligence")
        case FoundationModelsAvailabilityReasons.appleIntelligenceDisabledReason:
            L10n.text("Apple Intelligence is turned off (System Settings → Apple Intelligence & Siri)")
        case FoundationModelsAvailabilityReasons.modelNotReadyReason:
            L10n.text("the on-device model is still downloading; try again in a few minutes")
        default:
            reason
        }
    }
}
