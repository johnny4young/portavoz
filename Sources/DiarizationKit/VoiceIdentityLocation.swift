import Foundation
import PortavozCore

/// Where one installed app keeps its encrypted voice files and which Keychain
/// items open them. Portavoz Dev has its own pair: it cannot read the keys the
/// release app migrated, so sharing would let a Dev reset destroy its voices.
public struct VoiceIdentityLocation: Equatable, Sendable {
    public static let developmentBundleIdentifier = "app.portavoz.mac.dev"

    public let directory: URL
    public let voiceprintKey: SecretIdentifier
    public let voiceGalleryKey: SecretIdentifier

    public init(
        bundleIdentifier: String?,
        applicationSupport: URL = .applicationSupportDirectory
    ) {
        let isDevelopment = bundleIdentifier == Self.developmentBundleIdentifier
        directory = applicationSupport.appendingPathComponent(
            isDevelopment ? "Portavoz Dev" : "Portavoz", isDirectory: true)
        voiceprintKey = isDevelopment ? .developmentVoiceprintKey : .voiceprintKey
        voiceGalleryKey = isDevelopment ? .developmentVoiceGalleryKey : .voiceGalleryKey
    }

    public static var current: Self {
        Self(
            bundleIdentifier: Bundle.main.bundleIdentifier
                ?? bundleIdentifier(ofExecutable: Bundle.main.executableURL))
    }

    /// `portavoz-cli` starts through a link, where `Bundle.main` has no identifier.
    static func bundleIdentifier(ofExecutable executable: URL?) -> String? {
        guard let executable else { return nil }
        let contents = executable.resolvingSymlinksInPath()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        guard contents.lastPathComponent == "Contents" else { return nil }
        return Bundle(url: contents.deletingLastPathComponent())?.bundleIdentifier
    }
}
