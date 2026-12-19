import SwiftUI
import PortavozDesignKit
import PortavozFeatureKit

/// Settings › Automations: put the bundled `portavoz-cli` on the shell path
/// and copy what Claude Code or another MCP client needs to reach this Mac.
struct CommandLineToolSection: View {
    @Environment(AppServices.self) private var services
    @State private var model = CommandLineToolModel.forCurrentLaunch()
    @State private var confirmingInstall = false
    @State private var copied: String?

    var body: some View {
        // Modifiers on a Form section reach every row, so each row carries its own.
        Section("Command-line tool & MCP") {
            Text(L10n.text(Self.explanationKey))
                .font(.caption)
                .foregroundStyle(.ink3)
                .task {
                    await model.refreshAsync()
                    await services.mcpLiveWindowModel.refresh()
                }
            if model.toolAvailable {
                installRow
                commandRows
            } else {
                Label("This build doesn't include the command-line tool.", systemImage: PVSymbol.warning)
                    .foregroundStyle(PVDesign.caution)
                    .accessibilityIdentifier("settings-cli-unavailable")
            }
            if let failure = model.failure {
                Text(failure)
                    .font(.caption)
                    .cautionText()
                    .accessibilityIdentifier("settings-cli-error")
            }
            liveWindowRow
        }
    }

    @ViewBuilder private var liveWindowRow: some View {
        let liveWindow = services.mcpLiveWindowModel
        Toggle(
            "Allow MCP clients to read active recording",
            isOn: Binding(
                get: { liveWindow.isEnabled },
                set: { enabled in
                    if enabled {
                        guard services.proEntitlement.checkChoice(
                            of: .developerIntegrations,
                            host: .settings) else { return }
                    }
                    Task { @MainActor in
                        await liveWindow.setEnabled(enabled)
                    }
                })
        )
        .disabled(liveWindow.isUpdating)
        .accessibilityIdentifier("settings-mcp-live-window-toggle")
        Text(L10n.text(Self.liveWindowExplanationKey))
            .font(.caption)
            .foregroundStyle(.ink3)
            .accessibilityIdentifier("settings-mcp-live-window-help")
        if let failure = liveWindow.failure {
            Text(failure)
                .font(.caption)
                .cautionText()
                .accessibilityIdentifier("settings-mcp-live-window-error")
        }
    }

    @ViewBuilder private var installRow: some View {
        HStack {
            Text(statusText)
                .accessibilityIdentifier("settings-cli-status")
            Spacer()
            switch model.state {
            case .installed:
                Button("Remove", role: .destructive) { Task { await model.removeAsync() } }
                    .disabled(model.isUpdating)
                    .accessibilityIdentifier("settings-cli-remove")
            case .notInstalled, .linkedElsewhere:
                Button(model.state == .notInstalled ? "Install…" : "Replace link…") { confirmingInstall = true }
                    .disabled(model.isUpdating)
                    .accessibilityIdentifier("settings-cli-install")
                    .confirmationDialog(
                        "Install the command-line tool?", isPresented: $confirmingInstall, titleVisibility: .visible
                    ) {
                        Button("Install") { Task { await model.installAsync() } }
                            .accessibilityIdentifier("settings-cli-install-confirm")
                        Button("Cancel", role: .cancel) {}
                    } message: {
                        Text(L10n.text(Self.confirmationKey))
                    }
            case .blocked:
                EmptyView()
            }
        }
        if model.state == .installed {
            copyRow(
                L10n.text("If your terminal can't find portavoz-cli, add ~/.local/bin to your PATH."),
                value: CommandLineToolModel.pathExport, identifier: "settings-cli-copy-path")
        }
    }

    @ViewBuilder private var commandRows: some View {
        copyRow(
            L10n.text("Connect Claude Code"), value: model.claudeCommand, identifier: "settings-cli-copy-claude")
        copyRow(
            L10n.text("Other MCP clients (JSON)"), value: model.mcpConfiguration, identifier: "settings-cli-copy-json")
    }

    private func copyRow(_ title: String, value: String, identifier: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title)
                Spacer()
                Button(copied == identifier ? L10n.text("Copied") : L10n.text("Copy")) {
                    if PasteboardCopy.copy(value) { copied = identifier }
                }
                .accessibilityHint(title)
                .accessibilityIdentifier(identifier)
            }
            Text(value)
                .font(.caption.monospaced())
                .foregroundStyle(.ink3)
                .textSelection(.enabled)
                .lineLimit(6)
        }
    }

    private static let explanationKey = "Local AI tools such as Claude Code can read your meetings "
        + "through Portavoz's MCP server. It runs only on this Mac."
    private static let liveWindowExplanationKey = "Off by default. Lets local MCP clients read up to "
        + "the last 30 minutes of unrefined captions and markers while a recording is active. "
        + "Everything stays on this Mac."
    private static let confirmationKey = "Portavoz will create a link at ~/.local/bin/portavoz-cli "
        + "to the tool inside this app. Your shell settings aren't changed."

    private var statusText: String {
        switch model.state {
        case .installed: L10n.text("Installed at ~/.local/bin/portavoz-cli.")
        case .notInstalled: L10n.text("Not on your shell path yet.")
        case .linkedElsewhere: L10n.text("~/.local/bin/portavoz-cli points to another copy.")
        case .blocked: L10n.text("A file Portavoz didn't create is already at ~/.local/bin/portavoz-cli.")
        }
    }
}
