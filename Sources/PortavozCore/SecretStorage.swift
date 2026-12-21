/// Keychain accessibility policy per secret class (D21, D733, D734).
public enum SecretAccessibility: Equatable, Sendable {
    /// Readable only while the device is unlocked (voiceprint/voice-gallery keys, BYOK/integration tokens).
    case whenUnlockedThisDeviceOnly
    /// Readable in background/locked sessions after first unlock (Polar activation and iOS Pro taste slots).
    case afterFirstUnlockThisDeviceOnly
}

/// Stable identity for a device-local secret. Identifiers are domain values;
/// concrete persistence belongs to an outer platform/security adapter.
public struct SecretIdentifier: Hashable, RawRepresentable, Sendable {
    public let rawValue: String

    public init(rawValue: String) {
        self.rawValue = rawValue
    }

    public var accessibility: SecretAccessibility {
        switch self {
        case .proLicenseActivation, .proTasteMeetings:
            .afterFirstUnlockThisDeviceOnly
        default:
            .whenUnlockedThisDeviceOnly
        }
    }
}

extension SecretIdentifier {
    public static let gitHubToken = Self(rawValue: "app.portavoz.github-token")
    public static let linearToken = Self(rawValue: "app.portavoz.linear-token")
    public static let byokAPIKey = Self(rawValue: "app.portavoz.byok-api-key")
    public static let voiceprintKey = Self(rawValue: "app.portavoz.voiceprint-key")
    public static let voiceGalleryKey = Self(rawValue: "app.portavoz.voice-gallery-key")
    public static let proLicenseActivation = Self(rawValue: "app.portavoz.pro-license-activation")
    public static let proTasteMeetings = Self(rawValue: "app.portavoz.pro-taste-meetings")
}

/// Storage port for secrets that must never enter SQLite, UserDefaults, sync,
/// or diagnostics. Implementations must keep values device-local.
public protocol SecretStoring: Sendable {
    func set(_ secret: String, for identifier: SecretIdentifier) throws
    func value(for identifier: SecretIdentifier) throws -> String?
    func delete(_ identifier: SecretIdentifier) throws
}
