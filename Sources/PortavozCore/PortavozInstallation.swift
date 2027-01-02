import Foundation

/// Which Portavoz this process belongs to. Every local build (Portavoz Dev,
/// ad hoc, `swift run`) keeps its secrets and voices apart from the release app.
public enum PortavozInstallation: Equatable, Sendable {
    case release, development

    public static let current: Self = {
        #if os(macOS)
        Self(executable: Bundle.main.executableURL)
        #else
        .release
        #endif
    }()

    /// Only a public build embeds a provisioning profile. Links are followed,
    /// because `portavoz-cli` starts through one and then has no main bundle.
    init(executable: URL?) {
        guard let executable else { self = .development; return }
        let contents = executable.resolvingSymlinksInPath()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let profile = contents.appendingPathComponent("embedded.provisionprofile")
        let isRelease = contents.lastPathComponent == "Contents"
            && Bundle(url: contents.deletingLastPathComponent())?.bundleIdentifier == "app.portavoz.mac"
            && FileManager.default.fileExists(atPath: profile.path)
        self = isRelease ? .release : .development
    }
}
