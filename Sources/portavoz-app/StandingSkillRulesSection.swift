import ApplicationKit
import Foundation
import OSLog
import PortavozCore
import StorageKit
import SwiftUI
import PortavozDesignKit
import PortavozFeatureKit

private struct StandingSkillBriefTarget: Identifiable {
    let id: UUID
    let brief: MeetingBrief
}

/// AUTO-5c — explicit creation and review for the only unattended authority
/// currently admitted by the closed catalogue.
struct StandingSkillRulesSection: View {
    private enum Focus { case keepRule }

    private static let logger = Logger(
        subsystem: "app.portavoz.mac",
        category: "standing-skill-control")

    @Environment(AppServices.self) private var services
    @FocusState private var focusedField: Focus?

    let policyRevision: Int
    @Binding var externalMutationInFlight: Bool
    let didChangeExecutionAuthority: () -> Void

    @State private var snapshot: StandingSkillAutomationCenterSnapshot?
    @State private var historyLimit =
        StandingSkillAutomationCenterSnapshot.defaultHistoryLimit
    @State private var dailyLimit =
        StandingSkillRuleTemplate.defaultMaximumDailyExecutions
    @State private var isLoading = false
    @State private var activeLoadID: UUID?
    @State private var isMutating = false
    @State private var loadFailed = false
    @State private var mutationFailed = false
    @State private var deleteConfirmationID: StandingSkillRuleID?
    @State private var loadingBriefID: UUID?
    @State private var briefLoadFailedID: UUID?
    @State private var selectedBrief: StandingSkillBriefTarget?

    var body: some View {
        Section("Automatic local actions") {
            Text(
                """
                You create these rules yourself. They run only reversible work \
                on this Mac and can be paused or deleted at any time.
                """
            )
            .font(.caption)
            .foregroundStyle(.ink3)
            .accessibilityIdentifier("settings-standing-explanation")

            if isLoading, snapshot == nil {
                loadingContent
            } else if loadFailed, snapshot == nil {
                unavailableContent
            } else if let snapshot {
                if snapshot.controls.rules.isEmpty {
                    creationPreview
                } else {
                    ForEach(snapshot.controls.rules) { item in
                        ruleRow(item, controls: snapshot.controls)
                    }
                }
                history(snapshot)
            }

            if mutationFailed {
                VStack(alignment: .leading, spacing: 8) {
                    PVStatusLabel(
                        "The last rule change could not be verified. Reload before trying again.", status: .warning)
                        .font(.caption)
                        .accessibilityIdentifier(
                            "settings-standing-mutation-error")
                    Button("Reload automatic actions") {
                        Task { await load() }
                    }
                    .accessibilityIdentifier("settings-standing-mutation-reload")
                    .disabled(isBusy)
                }
            }
        }
        .task(id: policyRevision) { await load() }
        .sheet(item: $selectedBrief) { target in
            StandingSkillBriefSheet(brief: target.brief)
                .portavozLocalized()
                .tint(PVDesign.controlTint)
                .presentationBackground(PVDesign.paper)
                .pvSheetSurface()
        }
    }
}

private extension StandingSkillRulesSection {
    private var isBusy: Bool {
        isLoading || isMutating || loadingBriefID != nil
    }

    private var durableMutationDisabled: Bool {
        isBusy || externalMutationInFlight || mutationFailed
    }

    private var loadingContent: some View {
        HStack(spacing: 8) {
            ProgressView().controlSize(.small).accessibilityHidden(true)
            Text("Loading automatic actions…")
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("settings-standing-loading")
    }

    private var unavailableContent: some View {
        VStack(alignment: .leading, spacing: 8) {
            PVStatusLabel(
                "Automatic actions are unavailable", status: .warning)
                .accessibilityIdentifier("settings-standing-load-error")
            Button("Try again") { Task { await load() } }
                .accessibilityIdentifier("settings-standing-load-retry")
        }
    }

    private var creationPreview: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(
                "Prepare every upcoming brief",
                systemImage: "calendar.badge.clock")
                .font(.callout.weight(.semibold))
            Text(
                """
                Within two hours of each upcoming calendar event, Portavoz \
                prepares one cited brief from your local library. Nothing is \
                sent, shared, or written to a file.
                """
            )
            .font(.caption)
            .foregroundStyle(.ink3)
            .fixedSize(horizontal: false, vertical: true)
            Stepper(
                L10n.format("Up to %d briefs per day", dailyLimit),
                value: $dailyLimit,
                in: 1...StandingSkillRule.maximumDailyExecutionCount)
                .accessibilityIdentifier("settings-standing-daily-limit")
            Button {
                Task {
                    await mutate {
                        try await services.createStandingPreMeetingBriefRule(
                            maximumDailyExecutions: dailyLimit,
                            historyLimit: historyLimit)
                    }
                }
            } label: {
                Label("Create automatic action", systemImage: "plus.circle")
            }
            .buttonStyle(.pvPrimary)
            .accessibilityIdentifier("settings-standing-create")
            .disabled(durableMutationDisabled)
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("settings-standing-preview")
    }

    private func ruleRow(
        _ item: StandingSkillRuleControlItem,
        controls: StandingSkillRuleControlSnapshot
    ) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Prepare every upcoming brief")
                        .font(.callout.weight(.semibold))
                    Text(ruleStatus(item, controls: controls))
                        .font(.caption)
                        .foregroundStyle(ruleStatusTint(item, controls: controls))
                        .accessibilityIdentifier("settings-standing-status")
                    Text(L10n.format(
                        "Up to %d briefs per day",
                        item.rule.maximumDailyExecutions))
                        .font(.caption2)
                        .foregroundStyle(.ink3)
                }
                Spacer(minLength: 12)
                Toggle(
                    "Automatic pre-meeting briefs",
                    isOn: ruleBinding(item))
                    .labelsHidden()
                    .accessibilityLabel("Automatic pre-meeting briefs")
                    .accessibilityIdentifier("settings-standing-enabled")
                    .disabled(durableMutationDisabled || cannotChangeRule(item))
            }

            if deleteConfirmationID == item.id {
                Text(
                    "Delete this rule? Its history and prepared briefs stay available."
                )
                .font(.caption)
                .foregroundStyle(.ink3)
                HStack {
                    Button("Keep rule") { deleteConfirmationID = nil }
                        .focused($focusedField, equals: .keepRule)
                        .accessibilityIdentifier(
                            "settings-standing-delete-cancel")
                    Button("Delete rule", role: .destructive) {
                        Task {
                            await mutate {
                                try await services
                                    .deleteStandingPreMeetingBriefRule(
                                        item.id,
                                        historyLimit: historyLimit)
                            }
                        }
                    }
                    .accessibilityIdentifier("settings-standing-delete-confirm")
                    .disabled(durableMutationDisabled)
                }
            } else {
                Button("Delete automatic action", role: .destructive) {
                    deleteConfirmationID = item.id
                    focusedField = .keepRule
                }
                .accessibilityIdentifier("settings-standing-delete")
                .disabled(durableMutationDisabled)
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("settings-standing-rule")
    }

    private func history(
        _ snapshot: StandingSkillAutomationCenterSnapshot
    ) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            PVDivider()
            HStack {
                Text("Automatic action history")
                    .font(.callout.weight(.semibold))
                Spacer()
                Button {
                    Task { await load() }
                } label: {
                    Label("Refresh", systemImage: PVSymbol.retry)
                }
                .accessibilityLabel("Refresh automatic action history")
                .accessibilityIdentifier("settings-standing-history-refresh")
                .disabled(isBusy || externalMutationInFlight)
            }

            if snapshot.history.isEmpty {
                Text("No automatic briefs have run on this Mac.")
                    .font(.caption)
                    .foregroundStyle(.ink3)
                    .accessibilityIdentifier("settings-standing-history-empty")
            } else {
                ForEach(snapshot.history) { receipt in
                    historyRow(receipt)
                }
                if snapshot.hasMoreHistory
                    && historyLimit
                        < StandingSkillAutomationCenterSnapshot
                            .maximumHistoryLimit {
                    Button("Show more automatic runs") {
                        historyLimit = StandingSkillAutomationCenterSnapshot
                            .maximumHistoryLimit
                        Task { await load() }
                    }
                    .accessibilityIdentifier("settings-standing-history-more")
                    .disabled(isBusy || externalMutationInFlight)
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("settings-standing-history")
    }

    private func historyRow(
        _ receipt: StandingSkillExecutionReceipt
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Label(
                    historyStatus(receipt),
                    systemImage: receipt.record.state.status.symbol)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(receipt.record.state.status.tint)
                Spacer()
                Text(receipt.record.updatedAt, format: .dateTime
                    .month(.abbreviated).day().hour().minute())
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.ink3)
            }
            if receipt.hasArtifact {
                Button("Review prepared brief") {
                    Task { await loadBrief(receipt.record.proposalID) }
                }
                .accessibilityHint(historyStatus(receipt))
                .accessibilityIdentifier(
                    "settings-standing-history-review-"
                        + receipt.record.proposalID.uuidString.lowercased())
                .disabled(isBusy || externalMutationInFlight)
            } else if receipt.record.state == .failed,
                      receipt.record.attempt
                        < StandingSkillExecutionPolicy.maximumAutomaticAttempts {
                Button("Retry preparation") {
                    Task { await retry(receipt.record.proposalID) }
                }
                .accessibilityHint(historyStatus(receipt))
                .accessibilityIdentifier(
                    "settings-standing-history-retry-"
                        + receipt.record.proposalID.uuidString.lowercased())
                .disabled(durableMutationDisabled)
            }
            if briefLoadFailedID == receipt.record.proposalID {
                Text("The prepared brief could not be verified.")
                    .font(.caption)
                    .cautionText()
                    .accessibilityIdentifier(
                        "settings-standing-history-brief-error")
            }
        }
        .padding(.vertical, 3)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(
            "settings-standing-history-"
                + receipt.record.proposalID.uuidString.lowercased())
    }

    private func ruleBinding(
        _ item: StandingSkillRuleControlItem
    ) -> Binding<Bool> {
        Binding(
            get: {
                snapshot?.controls.rules.first(where: { $0.id == item.id })?
                    .rule.isEnabled ?? false
            },
            set: { enabled in
                Task {
                    await mutate {
                        try await services.setStandingPreMeetingBriefRule(
                            item.id,
                            isEnabled: enabled,
                            historyLimit: historyLimit)
                    }
                }
            })
    }

    private func cannotChangeRule(
        _ item: StandingSkillRuleControlItem
    ) -> Bool {
        item.compatibility == .staleDefinition && !item.rule.isEnabled
    }

    private func ruleStatus(
        _ item: StandingSkillRuleControlItem,
        controls: StandingSkillRuleControlSnapshot
    ) -> String {
        if item.compatibility == .staleDefinition {
            return L10n.text("Needs review after an app update")
        }
        if !item.rule.isEnabled { return L10n.text("Off") }
        if controls.isPaused { return L10n.text("Paused with all actions") }
        if !item.isEffectivelyEnabled {
            return L10n.text("Blocked by the Pre-meeting brief action setting")
        }
        return L10n.text("On — prepares briefs in the final two hours")
    }

    private func ruleStatusTint(
        _ item: StandingSkillRuleControlItem,
        controls: StandingSkillRuleControlSnapshot
    ) -> Color {
        let tone: PVStatus.Tone = item.isEffectivelyEnabled ? .done
            : controls.isPaused || item.rule.isEnabled ? .attention : .quiet
        return tone.tint
    }

    private func historyStatus(
        _ receipt: StandingSkillExecutionReceipt
    ) -> String {
        let record = receipt.record
        return switch record.state {
        case .confirmed:
            L10n.text("Waiting to prepare")
        case .executing:
            L10n.text("Needs attention after interruption — not retried")
        case .succeeded:
            L10n.format("Brief ready — attempt %d", record.attempt)
        case .failed where
            record.attempt
                < StandingSkillExecutionPolicy.maximumAutomaticAttempts:
            L10n.format(
                "Retry available — attempt %d of %d",
                record.attempt,
                StandingSkillExecutionPolicy.maximumAutomaticAttempts)
        case .failed:
            L10n.text("Needs attention — retry limit reached")
        case .dismissed:
            L10n.text("Cancelled before preparation")
        case .proposed, .previewed:
            L10n.text("Unavailable")
        }
    }

    @MainActor
    private func load() async {
        guard !isMutating else { return }
        // Loads overlap (policy revision, Refresh, Show more); only the newest
        // request may publish, so a slower earlier load cannot shrink the
        // history the user just expanded.
        let loadID = UUID()
        activeLoadID = loadID
        isLoading = true
        defer { if activeLoadID == loadID { isLoading = false } }
        do {
            let loaded = try await services.loadStandingSkillAutomationCenter(
                historyLimit: historyLimit)
            guard activeLoadID == loadID else { return }
            snapshot = loaded
            loadFailed = false
            mutationFailed = false
        } catch {
            guard activeLoadID == loadID, !Task.isCancelled else { return }
            snapshot = nil
            loadFailed = true
        }
    }

    @MainActor
    private func mutate(
        _ operation: () async throws -> StandingSkillAutomationCenterSnapshot
    ) async {
        guard !isBusy, !externalMutationInFlight, !mutationFailed else { return }
        isMutating = true
        externalMutationInFlight = true
        mutationFailed = false
        deleteConfirmationID = nil
        do {
            snapshot = try await operation()
            loadFailed = false
            isMutating = false
            externalMutationInFlight = false
            didChangeExecutionAuthority()
        } catch {
            let callerCancelled = Task.isCancelled
            isMutating = false
            externalMutationInFlight = false
            guard !callerCancelled else { return }
            if ProcessInfo.processInfo.arguments.contains("-use-temp-store") {
                Self.logger.error(
                    "Disposable standing mutation failed: \(String(reflecting: error), privacy: .public)")
            }
            mutationFailed = true
        }
    }

    @MainActor
    private func retry(_ proposalID: UUID) async {
        await mutate {
            try await services.retryStandingPreMeetingBrief(
                proposalID: proposalID,
                historyLimit: historyLimit)
        }
    }

    @MainActor
    private func loadBrief(_ proposalID: UUID) async {
        guard !isBusy, !externalMutationInFlight else { return }
        loadingBriefID = proposalID
        briefLoadFailedID = nil
        defer { loadingBriefID = nil }
        do {
            let brief = try await services.loadStandingPreMeetingBrief(
                proposalID: proposalID)
            guard !Task.isCancelled else { return }
            selectedBrief = StandingSkillBriefTarget(
                id: proposalID,
                brief: brief)
        } catch {
            guard !Task.isCancelled else { return }
            briefLoadFailedID = proposalID
        }
    }
}

private struct StandingSkillBriefSheet: View {
    @Environment(\.dismiss) private var dismiss
    let brief: MeetingBrief

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            PVStatusLabel("Prepared brief", status: .success)
                .font(.headline)
            ScrollView {
                MeetingBriefArtifactView(brief: brief, openMeeting: nil)
            }
            .frame(maxHeight: 360)
            Label(
                "This brief stays in Portavoz on this Mac. Nothing was sent or shared.",
                systemImage: PVSymbol.privacy)
                .font(.caption)
                .foregroundStyle(.ink3)
                .accessibilityIdentifier("standing-brief-privacy")
            HStack {
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .buttonStyle(.pvPrimary)
                    .accessibilityIdentifier("standing-brief-close")
            }
        }
        .padding(20)
        .frame(width: 520)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("standing-brief-sheet")
    }
}
