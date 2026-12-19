import ApplicationKit
import PortavozCore
import SwiftUI
import PortavozDesignKit
import PortavozFeatureKit

/// Item-scoped controls and exact evidence stay separate from the generated
/// document shell so adding a reviewed effect cannot grow that owner without
/// bound.
struct MeetingActionItemsView: View {
    let values: MeetingGeneratedDocumentValues
    let actions: MeetingGeneratedDocumentActions

    @State private var editingCandidate: CommitmentInboxCandidate?
    @State private var processingID: UUID?

    private var evidenceByItem: [UUID: [SummaryActionItemEvidence]] {
        Dictionary(
            grouping: values.summary.draft.actionItemEvidence,
            by: \.actionItemID)
    }

    private var pendingCandidateByItem: [UUID: CommitmentInboxCandidate] {
        let pending = (values.commitmentInbox?.candidates ?? []).filter {
            if case .pending = $0.status { return true }
            return false
        }
        return Dictionary(pending.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(values.summary.draft.actionItems) { item in
                let pending = pendingCandidateByItem[item.id]
                VStack(alignment: .leading, spacing: 6) {
                    actionRow(item, pending: pending)
                    evidence(for: item)
                }
            }
        }
        .sheet(item: $editingCandidate) { candidate in
            if let inbox = values.commitmentInbox, let commitmentActions = actions.commitmentActions {
                MeetingCommitmentConfirmationSheet(
                    candidate: candidate,
                    ownerChoices: inbox.ownerChoices,
                    cancel: { editingCandidate = nil },
                    confirm: { title, assignee, dueAt in
                        await commitmentActions.confirm(candidate, title, assignee, dueAt)
                    })
                    .pvSheetSurface()
            }
        }
    }

    private func actionRow(_ item: ActionItem, pending: CommitmentInboxCandidate?) -> some View {
        let hasPending = pending != nil && actions.commitmentActions != nil
        let hasGitHub = canCreateGitHubIssue(item)
        let owner = values.speakerDisplayName(for: item.ownerSpeakerID) ?? item.ownerHint
        let dueLabel = values.dueLabel(for: item)
        let hasChips = (owner != nil && !(owner?.isEmpty ?? true)) || dueLabel != nil
        return VStack(alignment: .leading, spacing: 6) {
            Toggle(isOn: actionItemBinding(item)) {
                Text(item.text).strikethrough(item.isDone)
            }
            .toggleStyle(.pvCheckbox)
            .accessibilityIdentifier("action-item-\(item.id.uuidString)")
            if hasChips || hasPending || hasGitHub {
                FlowLayout(spacing: 6, rowSpacing: 6) {
                    if let owner, !owner.isEmpty {
                        Text(owner)
                            .lineLimit(1)
                            .pvNeutralChip()
                            .accessibilityLabel("\(L10n.text("Owner")): \(owner)")
                            .accessibilityIdentifier("summary-todo-owner-\(item.id.uuidString)")
                    }
                    if let dueLabel {
                        Label(dueLabel, systemImage: "calendar")
                            .lineLimit(1)
                            .pvNeutralChip()
                            .help(item.deadlineText ?? dueLabel)
                            .accessibilityLabel("\(L10n.text("Due")): \(dueLabel)")
                            .accessibilityIdentifier("summary-todo-due-\(item.id.uuidString)")
                    }
                    if let pending, let commitmentActions = actions.commitmentActions {
                        pendingControls(pending, commitmentActions: commitmentActions)
                    }
                    if hasGitHub {
                        Button("Create GitHub issue") {
                            actions.createGitHubIssue(item)
                        }
                        .controlSize(.small)
                        .fixedSize()
                        .accessibilityIdentifier(
                            "action-item-\(item.id.uuidString)-github")
                        .help(
                            // Keep this as one literal so localization validation sees it.
                            "Review the repository, the issue body and its sources before sending.")
                        Button("Create Linear issue") {
                            actions.createLinearIssue(item)
                        }
                        .controlSize(.small)
                        .fixedSize()
                        .accessibilityIdentifier(
                            "action-item-\(item.id.uuidString)-linear")
                        .help(
                            // Keep this as one literal so localization validation sees it.
                            "Review the team ID, the issue description and its sources before sending.")
                    }
                }
                .padding(.leading, 22)
            }
        }
    }

    @ViewBuilder
    private func pendingControls(
        _ candidate: CommitmentInboxCandidate,
        commitmentActions: MeetingCommitmentInboxActions
    ) -> some View {
        let canConfirm = candidate.evidence.status == .current && !candidate.evidence.segments.isEmpty
        Text("Suggested")
            .pvNeutralChip()
            .fixedSize()
        Button("Review and confirm…") {
            editingCandidate = candidate
        }
        .buttonStyle(.pvPrimary)
        .controlSize(.mini)
        .fixedSize()
        .disabled(!canConfirm || processingID != nil)
        .help(canConfirm
            ? L10n.text("Review the wording, owner, deadline, and source before confirming.")
            : L10n.text("Regenerate the summary before confirming this stale source."))
        .accessibilityIdentifier("action-item-\(candidate.id.uuidString)-confirm")
        CommitmentReviewLaterMenu(
            style: .titled("Review later"),
            identifier: { "action-item-\(candidate.id.uuidString)-\($0)" },
            reviewLater: { later in
                perform(candidate) { await commitmentActions.reviewLater(candidate, later) }
            })
        .controlSize(.mini)
        .fixedSize()
        .disabled(processingID == candidate.id)
        Button("Dismiss", role: .destructive) {
            perform(candidate) { await commitmentActions.dismiss(candidate) }
        }
        .controlSize(.mini)
        .fixedSize()
        .disabled(processingID == candidate.id)
        .accessibilityIdentifier("action-item-\(candidate.id.uuidString)-dismiss")
    }

    /// Failures surface through the detail model's action error.
    private func perform(
        _ candidate: CommitmentInboxCandidate,
        operation: @escaping @MainActor () async -> Bool
    ) {
        processingID = candidate.id
        Task { @MainActor in
            _ = await operation()
            processingID = nil
        }
    }

    @ViewBuilder
    private func evidence(for item: ActionItem) -> some View {
        if let evidence = evidenceByItem[item.id]?.only {
            let resolution = currentResolution(evidence.resolveEvidence(
                currentTranscriptRevision: values.transcriptRevision,
                segments: values.segments))
            MeetingEvidenceSources(
                resolution: resolution,
                sourceIdentifier:
                    "summary-action-item-\(item.id.uuidString)-evidence",
                staleIdentifier:
                    "summary-action-item-\(item.id.uuidString)-stale",
                unavailableIdentifier:
                    "summary-action-item-\(item.id.uuidString)-unavailable",
                clock: { values.presentation.clock($0) },
                speakerName: { values.speakerDisplayName(for: $0.speakerID) },
                focus: actions.focusEvidence)
        }
    }

    private func canCreateGitHubIssue(_ item: ActionItem) -> Bool {
        guard !item.isDone,
              values.freshness == .current,
              let evidence = evidenceByItem[item.id]?.only
        else { return false }
        return evidence.resolveEvidence(
            currentTranscriptRevision: values.transcriptRevision,
            segments: values.segments).status == .current
    }

    private func actionItemBinding(_ item: ActionItem) -> Binding<Bool> {
        Binding(
            get: { item.isDone },
            set: { actions.setActionItem(item, $0) })
    }

    private func currentResolution(
        _ resolution: TranscriptEvidenceResolution
    ) -> TranscriptEvidenceResolution {
        values.freshness == .current
            ? resolution
            : TranscriptEvidenceResolution(status: .stale)
    }
}

private extension Collection {
    var only: Element? { count == 1 ? first : nil }
}
