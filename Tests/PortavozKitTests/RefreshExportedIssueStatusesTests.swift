import ApplicationKit
import Foundation
import PortavozCore
import StorageKit
import XCTest

final class RefreshExportedIssueStatusesTests: XCTestCase {
    func testNoExportedLinksPerformsZeroNetworkCalls() async throws {
        let store = try MeetingStore.inMemory()
        let fetcher = StubIssueStatusFetcher(outcomes: [:])
        let useCase = RefreshExportedIssueStatuses(
            repository: store,
            fetcher: fetcher,
            now: { Date(timeIntervalSince1970: 1_785_000_000) })

        let result = try await useCase.execute(
            RefreshExportedIssueStatusesRequest(commitmentIDs: [CommitmentID()]))

        XCTAssertEqual(result.checkedCount, 0)
        XCTAssertEqual(result.remotelyClosedCount, 0)
        XCTAssertTrue(result.updatedLinks.isEmpty)
        XCTAssertTrue(result.problems.isEmpty)
        let requested = await fetcher.requestedLinkIDs
        XCTAssertTrue(requested.isEmpty)
    }

    func testRefreshUpdatesCachedRemoteStateWithoutMutatingLocalCommitmentStatus() async throws {
        let store = try MeetingStore.inMemory()
        let t0 = Date(timeIntervalSince1970: 1_785_000_000)
        let checkedAt = t0.addingTimeInterval(600)
        let (c1, ghLink) = try await seedConfirmedExportedCommitment(
            in: store,
            title: "Ship telemetry guard",
            provider: .github,
            externalRef: "acme/app#42",
            issueURL: "https://github.com/acme/app/issues/42",
            at: t0)
        let (c2, linLink) = try await seedConfirmedExportedCommitment(
            in: store,
            title: "Audit key rotation",
            provider: .linear,
            externalRef: "POR-19",
            issueURL: "https://linear.app/acme/issue/POR-19",
            at: t0.addingTimeInterval(10))

        let fetcher = StubIssueStatusFetcher(outcomes: [
            ghLink.id: .checked(.closed),
            linLink.id: .checked(.open),
        ])
        let useCase = RefreshExportedIssueStatuses(
            repository: store,
            fetcher: fetcher,
            now: { checkedAt })

        let result = try await useCase.execute(
            RefreshExportedIssueStatusesRequest(commitmentIDs: [c1, c2]))

        XCTAssertEqual(result.checkedCount, 2)
        XCTAssertEqual(result.remotelyClosedCount, 1)
        XCTAssertTrue(result.problems.isEmpty)
        XCTAssertEqual(result.updatedLinks[c1]?.first?.remoteState, .closed)
        XCTAssertEqual(result.updatedLinks[c1]?.first?.remoteStateCheckedAt, checkedAt)
        XCTAssertEqual(result.updatedLinks[c2]?.first?.remoteState, .open)

        // Local confirmed truth must remain untouched until user explicitly marks done.
        let radar = try await store.commitmentRadar(CommitmentRadarQuery(
            dayStart: t0,
            dueSoonEnd: t0.addingTimeInterval(7 * 86_400),
            newSince: t0.addingTimeInterval(-7 * 86_400)))
        XCTAssertEqual(radar.items.count, 2)
        XCTAssertTrue(radar.items.allSatisfy { $0.commitment.status == .confirmed })
    }

    func testMissingTokenShortCircuitsSameProviderWhileCheckingOtherProvider() async throws {
        let store = try MeetingStore.inMemory()
        let t0 = Date(timeIntervalSince1970: 1_785_000_000)
        let (c1, gh1) = try await seedConfirmedExportedCommitment(
            in: store,
            title: "First GH issue",
            provider: .github,
            externalRef: "acme/app#1",
            issueURL: "https://github.com/acme/app/issues/1",
            at: t0)
        let (c2, gh2) = try await seedConfirmedExportedCommitment(
            in: store,
            title: "Second GH issue",
            provider: .github,
            externalRef: "acme/app#2",
            issueURL: "https://github.com/acme/app/issues/2",
            at: t0.addingTimeInterval(10))
        let (c3, lin1) = try await seedConfirmedExportedCommitment(
            in: store,
            title: "Linear issue",
            provider: .linear,
            externalRef: "POR-9",
            issueURL: "https://linear.app/acme/issue/POR-9",
            at: t0.addingTimeInterval(20))

        let fetcher = StubIssueStatusFetcher(outcomes: [
            gh1.id: .missingToken(.github),
            gh2.id: .missingToken(.github),
            lin1.id: .checked(.completed),
        ])
        let result = try await RefreshExportedIssueStatuses(
            repository: store,
            fetcher: fetcher,
            now: { t0.addingTimeInterval(300) }
        ).execute(RefreshExportedIssueStatusesRequest(commitmentIDs: [c1, c2, c3]))

        XCTAssertEqual(result.checkedCount, 1)
        XCTAssertEqual(result.remotelyClosedCount, 1)
        XCTAssertEqual(result.problems, [.missingToken(.github)])
        XCTAssertEqual(result.updatedLinks[c3]?.first?.remoteState, .completed)

        let requested = await fetcher.requestedLinkIDs
        // Only ONE GitHub call was attempted before short-circuiting the second.
        let ghCalls = requested.filter { $0 == gh1.id || $0 == gh2.id }
        XCTAssertEqual(ghCalls.count, 1)
        XCTAssertTrue(requested.contains(lin1.id))
    }

    private func seedConfirmedExportedCommitment(
        in store: MeetingStore,
        title: String,
        provider: ExportedIssueProvider,
        externalRef: String,
        issueURL: String,
        at date: Date
    ) async throws -> (CommitmentID, ExportedIssueLink) {
        let meeting = Meeting(title: "Sync \(title)", startedAt: date, language: "en")
        let speaker = Speaker(meetingID: meeting.id, label: "S1", displayName: "Ana")
        let segment = TranscriptSegment(
            meetingID: meeting.id,
            speakerID: speaker.id,
            channel: .system,
            text: title,
            startTime: 10,
            endTime: 14,
            isFinal: true)
        let item = ActionItem(text: title, ownerSpeakerID: speaker.id)
        try await store.save(meeting)
        try await store.save([speaker])
        try await store.save([segment])
        _ = try await store.saveSummary(SummaryDraft(
            meetingID: meeting.id,
            recipeID: "general",
            language: "en",
            markdown: "## Action items",
            actionItems: [item],
            actionItemEvidence: [SummaryActionItemEvidence(
                actionItemID: item.id,
                sourceTranscriptRevision: meeting.transcriptRevision,
                evidenceSegmentIDs: [segment.id])]))
        let envelope = try await store.confirmCommitment(
            CommitmentConfirmation(
                title: title,
                assignee: .me,
                origin: .generatedActionItem(item.id)),
            at: date)
        let link = try await store.recordExportedIssueLink(ExportedIssueLink(
            meetingID: meeting.id,
            actionItemID: item.id,
            commitmentID: envelope.commitment.id,
            provider: provider,
            externalRef: externalRef,
            issueURL: try XCTUnwrap(URL(string: issueURL)),
            exportedAt: date))
        return (envelope.commitment.id, link)
    }
}

private actor StubIssueStatusFetcher: ExportedIssueRemoteStatusFetching {
    private let outcomes: [ExportedIssueLinkID: ExportedIssueStatusFetchOutcome]
    private(set) var requestedLinkIDs: [ExportedIssueLinkID] = []

    init(outcomes: [ExportedIssueLinkID: ExportedIssueStatusFetchOutcome]) {
        self.outcomes = outcomes
    }

    func fetchRemoteStatus(
        for link: ExportedIssueLink
    ) async throws -> ExportedIssueStatusFetchOutcome {
        requestedLinkIDs.append(link.id)
        return outcomes[link.id] ?? .networkFailed
    }
}
