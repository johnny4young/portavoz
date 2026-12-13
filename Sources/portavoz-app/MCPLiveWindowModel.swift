import ApplicationKit
import Foundation
import Observation

/// Process-scoped Settings owner for the opt-in MCP live recording window toggle.
/// Authoritative state lives in local SQLite so `portavoz-app` and `portavoz-cli mcp`
/// always agree, and changes are reflected only after persistence confirms them.
@MainActor
@Observable
final class MCPLiveWindowModel {
    private(set) var isEnabled = false
    private(set) var isUpdating = false
    private(set) var failure: String?

    @ObservationIgnored private let manage: ManageMCPLiveWindow
    @ObservationIgnored private let onPolicyChanged: @MainActor (Bool) -> Void
    @ObservationIgnored private var generation: UInt64 = 0

    init(
        manage: ManageMCPLiveWindow,
        onPolicyChanged: @escaping @MainActor (Bool) -> Void = { _ in }
    ) {
        self.manage = manage
        self.onPolicyChanged = onPolicyChanged
    }

    func refresh() async {
        guard !isUpdating else { return }
        generation &+= 1
        let requestGeneration = generation
        do {
            let enabled = try await manage.isEnabled()
            guard !isUpdating, generation == requestGeneration else { return }
            isEnabled = enabled
            failure = nil
            onPolicyChanged(enabled)
        } catch {
            guard !isUpdating, generation == requestGeneration else { return }
            isEnabled = false
            onPolicyChanged(false)
        }
    }

    func setEnabled(_ enabled: Bool) async {
        guard !isUpdating else { return }
        isUpdating = true
        generation &+= 1
        let requestGeneration = generation
        defer { isUpdating = false }
        do {
            try await manage.setEnabled(enabled)
            guard generation == requestGeneration else { return }
            isEnabled = enabled
            failure = nil
            onPolicyChanged(enabled)
        } catch {
            guard generation == requestGeneration else { return }
            failure = L10n.text("Could not update live recording access for MCP clients.")
        }
    }
}
