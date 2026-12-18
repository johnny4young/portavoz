import Foundation
import PortavozCore

/// `-seed-radar-due-board` (with `-seed-commitment-radar`): work due today and
/// a suggestion put off to tomorrow, so Radar's board has every chip style.
extension AppServices {
    static let seedDueTodayCommitmentID = CommitmentID(rawValue: UUID(
        uuidString: "B5D50000-0000-4000-8000-000000000001")!)
    static let seedPutOffActionItemID = UUID(
        uuidString: "B5E00000-0000-4000-8000-000000000005")!
    static let seedGitHubIssueLinkID = ExportedIssueLinkID(rawValue: UUID(
        uuidString: "B5D60000-0000-4000-8000-000000000001")!)
    static let seedLinearIssueLinkID = ExportedIssueLinkID(rawValue: UUID(
        uuidString: "B5D60000-0000-4000-8000-000000000002")!)

    static var seedsDueBoard: Bool {
        ProcessInfo.processInfo.arguments.contains("-seed-radar-due-board")
    }

    static var seedsExportedIssues: Bool {
        ProcessInfo.processInfo.arguments.contains("-seed-exported-issues")
    }

    static func seedPutOffSuggestion(
        ownerID: SpeakerID,
        citedSegmentID: UUID
    ) -> (item: ActionItem, evidence: SummaryActionItemEvidence)? {
        guard seedsDueBoard else { return nil }
        return (
            ActionItem(id: seedPutOffActionItemID, text: "Share the pilot notes", ownerSpeakerID: ownerID),
            SummaryActionItemEvidence(actionItemID: seedPutOffActionItemID, evidenceSegmentIDs: [citedSegmentID]))
    }

    func seedDueBoardIfRequested(meetingID: MeetingID, now: Date) async throws {
        guard Self.seedsDueBoard else { return }
        let today = Calendar.autoupdatingCurrent.startOfDay(for: now)
        _ = try await store.confirmCommitment(
            CommitmentConfirmation(
                commitmentID: Self.seedDueTodayCommitmentID,
                title: "Ask infra for the permissions",
                assignee: .me,
                dueAt: today.addingTimeInterval(18 * 3_600),
                origin: .manual(meetingID: meetingID)),
            at: now.addingTimeInterval(-600))
        try await store.setCommitmentReviewDecision(
            .deferred,
            for: Self.seedPutOffActionItemID,
            meetingID: meetingID,
            revisitAt: today.addingTimeInterval(33 * 3_600),
            at: now)
    }

    /// `-seed-exported-issues` (with `-seed-commitment-radar`): links exported
    /// GitHub and Linear issues to the seeded confirmed commitments so UI tests
    /// can exercise on-demand status sync and Pre-Meeting Brief follow-ups.
    func seedExportedIssuesIfRequested(
        meetingID: MeetingID,
        firstCommitmentID: CommitmentID,
        secondCommitmentID: CommitmentID,
        now: Date
    ) async throws {
        guard Self.seedsExportedIssues else { return }
        _ = try await store.recordExportedIssueLink(ExportedIssueLink(
            id: Self.seedGitHubIssueLinkID,
            meetingID: meetingID,
            actionItemID: Self.seedActionItemID,
            commitmentID: firstCommitmentID,
            provider: .github,
            externalRef: "portavoz/demo#42",
            issueURL: URL(string: "https://github.com/portavoz/demo/issues/42")!,
            remoteState: .open,
            remoteStateCheckedAt: nil,
            exportedAt: now.addingTimeInterval(-3_000)))
        _ = try await store.recordExportedIssueLink(ExportedIssueLink(
            id: Self.seedLinearIssueLinkID,
            meetingID: meetingID,
            actionItemID: UUID(uuidString: "B5E00000-0000-4000-8000-000000000006")!,
            commitmentID: secondCommitmentID,
            provider: .linear,
            externalRef: "LIN-18",
            issueURL: URL(string: "https://linear.app/portavoz/issue/LIN-18")!,
            remoteState: .open,
            remoteStateCheckedAt: nil,
            exportedAt: now.addingTimeInterval(-2_400)))
    }
}
