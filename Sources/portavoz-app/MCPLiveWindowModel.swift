import ApplicationKit
import Foundation
import Observation
import PortavozFeatureKit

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
    /// The live window is Pro: turning it on and each day it stays on spend the day's taste slot.
    @ObservationIgnored weak var proAccess: (any ProAccessGate)?

    init(
        manage: ManageMCPLiveWindow,
        onPolicyChanged: @escaping @MainActor (Bool) -> Void = { _ in }
    ) {
        self.manage = manage
        self.onPolicyChanged = onPolicyChanged
    }

    /// True when the stored policy was read and applied.
    @discardableResult
    func refresh() async -> Bool {
        guard !isUpdating else { return false }
        generation &+= 1
        let requestGeneration = generation
        do {
            let enabled = try await manage.isEnabled()
            guard !isUpdating, generation == requestGeneration else { return false }
            isEnabled = enabled
            failure = nil
            onPolicyChanged(enabled)
            return true
        } catch {
            guard !isUpdating, generation == requestGeneration else { return false }
            isEnabled = false
            onPolicyChanged(false)
            return false
        }
    }

    func setEnabled(_ enabled: Bool) async {
        guard !isUpdating else { return }
        if enabled, let proAccess, !proAccess.checkAccess(to: .developerIntegrations, meetingID: nil) { return }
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
            if enabled { proAccess?.settleEarlyUserGrantEnd(for: .mcpLiveWindow) }
        } catch {
            guard generation == requestGeneration else { return }
            failure = L10n.text("Could not update live recording access for MCP clients.")
        }
    }

    /// Turns the window off when the plan no longer covers it, including one left on before Pro existed.
    func enforcePro() async {
        let known = await refresh()
        guard known, let proAccess else { return }
        // A background check never spends taste; it only turns the window off (D708, D712).
        if proAccess.earlyUserGrantEndIsPending(for: .mcpLiveWindow) {
            if isEnabled { await setEnabled(false) }
            // Settled only once the window is known to be off, so a failed write is retried.
            if !isEnabled { proAccess.settleEarlyUserGrantEnd(for: .mcpLiveWindow) }
            return
        }
        guard isEnabled, !proAccess.allowsFeatureLeftOn(.developerIntegrations) else { return }
        await setEnabled(false)
    }
}
