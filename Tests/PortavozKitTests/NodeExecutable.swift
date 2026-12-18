import Foundation

/// Finds Node for tests that launch repository tooling. Xcode runs tests with
/// a minimal PATH, so the usual fnm and Homebrew locations are probed too.
enum NodeExecutable {
    static func url(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> URL? {
        if let override = environment["PORTAVOZ_NODE"], !override.isEmpty {
            return FileManager.default.isExecutableFile(atPath: override)
                ? URL(fileURLWithPath: override) : nil
        }
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        var candidates = (environment["PATH"] ?? "")
            .split(separator: ":")
            .map { "\($0)/node" }
        if let fnm = environment["FNM_DIR"] {
            candidates.append("\(fnm)/aliases/default/bin/node")
        }
        candidates += [
            "\(home)/.local/share/fnm/aliases/default/bin/node",
            "\(home)/Library/Application Support/fnm/aliases/default/bin/node",
            "/opt/homebrew/bin/node",
            "/usr/local/bin/node"
        ]
        return candidates
            .first { FileManager.default.isExecutableFile(atPath: $0) }
            .map { URL(fileURLWithPath: $0) }
    }
}
