import Foundation
import Observation
import PlatformKit

/// The Settings state for the bundled command-line tool: whether its link is
/// on the shell path, and the commands an MCP client needs.
@MainActor
@Observable
final class CommandLineToolModel {
    static let pathExport = #"export PATH="$HOME/.local/bin:$PATH""#

    private(set) var state = CommandLineToolLink.State.notInstalled
    private(set) var toolAvailable = false
    private(set) var isUpdating = false
    private(set) var failure: String?
    @ObservationIgnored let link: CommandLineToolLink
    @ObservationIgnored private var generation: UInt64 = 0

    init(link: CommandLineToolLink, loadImmediately: Bool = true) {
        self.link = link
        if loadImmediately {
            toolAvailable = link.toolExists
            state = link.state()
        }
    }

    /// What an MCP client runs: the link once installed, otherwise the tool inside the app.
    var commandPath: String { state == .installed ? link.destination.path : link.tool.path }

    var claudeCommand: String { "claude mcp add portavoz -- \"\(commandPath)\" mcp" }

    var mcpConfiguration: String {
        let configuration = ["mcpServers": ["portavoz": ["command": commandPath, "args": ["mcp"]]]]
        let options: JSONSerialization.WritingOptions = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        guard let data = try? JSONSerialization.data(withJSONObject: configuration, options: options) else { return "" }
        return String(bytes: data, encoding: .utf8) ?? ""
    }

    func refresh() {
        generation &+= 1
        toolAvailable = link.toolExists
        state = link.state()
    }

    func refreshAsync() async {
        generation &+= 1
        let requestGeneration = generation
        let link = self.link
        let snapshot = await Task.detached(priority: .userInitiated) {
            (exists: link.toolExists, state: link.state())
        }.value
        guard generation == requestGeneration else { return }
        toolAvailable = snapshot.exists
        state = snapshot.state
    }

    func install() {
        perform { try link.install() }
    }

    func installAsync() async {
        let link = self.link
        await performAsync { try link.install() }
    }

    func remove() {
        perform { try link.remove() }
    }

    func removeAsync() async {
        let link = self.link
        await performAsync { try link.remove() }
    }

    private func perform(_ operation: () throws -> Void) {
        do {
            try operation()
            failure = nil
        } catch CommandLineToolLink.LinkError.destinationBlocked {
            failure = L10n.text("A file Portavoz didn't create is already at ~/.local/bin/portavoz-cli.")
        } catch {
            failure = L10n.text("The command-line tool could not be installed.")
        }
        refresh()
    }

    private func performAsync(_ operation: @escaping @Sendable () throws -> Void) async {
        guard !isUpdating else { return }
        isUpdating = true
        generation &+= 1
        defer { isUpdating = false }
        do {
            try await Task.detached(priority: .userInitiated) {
                try operation()
            }.value
            failure = nil
        } catch CommandLineToolLink.LinkError.destinationBlocked {
            failure = L10n.text("A file Portavoz didn't create is already at ~/.local/bin/portavoz-cli.")
        } catch {
            failure = L10n.text("The command-line tool could not be installed.")
        }
        await refreshAsync()
    }

    /// The installed app's tool and the user's `~/.local/bin`. Disposable launches
    /// use a scratch directory instead, with a stand-in tool only when asked to.
    static func forCurrentLaunch(arguments: [String] = ProcessInfo.processInfo.arguments) -> CommandLineToolModel {
        guard arguments.contains("-use-temp-store") else {
            return CommandLineToolModel(
                link: .standard(
                    appBundle: Bundle.main.bundleURL,
                    home: FileManager.default.homeDirectoryForCurrentUser),
                loadImmediately: false)
        }
        let scratch = FileManager.default.temporaryDirectory
            .appendingPathComponent("portavoz-cli-\(UUID().uuidString)")
        let tool = scratch.appendingPathComponent("Portavoz.app/Contents/Helpers/portavoz-cli")
        if arguments.contains("-seed-command-line-tool") {
            try? FileManager.default.createDirectory(
                at: tool.deletingLastPathComponent(), withIntermediateDirectories: true)
            FileManager.default.createFile(
                atPath: tool.path, contents: Data("#!/bin/sh\n".utf8), attributes: [.posixPermissions: 0o755])
        }
        return CommandLineToolModel(
            link: CommandLineToolLink(
                tool: tool,
                destination: scratch.appendingPathComponent("home/.local/bin/portavoz-cli")),
            loadImmediately: false)
    }
}
