import ApplicationKit
import Foundation
import PortavozCore
import XCTest

@testable import portavoz_app
import PortavozFeatureKit

@MainActor
final class CommitmentRadarModelTests: XCTestCase {
    func testLoadPublishesConfirmedPageAndMapsIndependentFilters() async throws {
        let page = Self.page(title: "Send the rollout brief")
        let client = CommitmentRadarModelClientFake(responses: [
            .success(page),
            .success(CommitmentRadarPage(items: [], totalCount: 0)),
            .success(page),
            .success(page),
        ], mutationResponses: [])
        let model = CommitmentRadarModel(client: client)

        await model.send(.load)
        XCTAssertEqual(model.state.phase, .loaded)
        XCTAssertEqual(model.state.page, page)

        await model.send(.ownerChanged(.mine))
        XCTAssertEqual(model.state.phase, .empty)
        await model.send(.dueChanged(.overdue))
        await model.send(.activityChanged(.reopened))

        XCTAssertEqual(client.requests.count, 4)
        XCTAssertEqual(client.requests[0], LoadCommitmentRadarRequest())
        XCTAssertEqual(client.requests[1].owner, .mine)
        XCTAssertEqual(client.requests[2].due, .overdue)
        XCTAssertEqual(client.requests[3].activity, .activity(.reopened))
    }

    func testExportedIssuesLoadLocallyAndOnlyRefreshOnExplicitCheck() async throws {
        let page = Self.page(title: "Ship telemetry guard")
        let commitmentID = page.items[0].id
        let link = ExportedIssueLink(
            meetingID: MeetingID(),
            actionItemID: UUID(),
            commitmentID: commitmentID,
            provider: .github,
            externalRef: "acme/app#42",
            issueURL: try XCTUnwrap(URL(string: "https://github.com/acme/app/issues/42")),
            remoteState: .open,
            remoteStateCheckedAt: nil,
            exportedAt: Date(timeIntervalSince1970: 1_785_000_000))
        let closedLink = ExportedIssueLink(
            id: link.id,
            meetingID: link.meetingID,
            actionItemID: link.actionItemID,
            commitmentID: commitmentID,
            provider: .github,
            externalRef: link.externalRef,
            issueURL: link.issueURL,
            remoteState: .closed,
            remoteStateCheckedAt: Date(timeIntervalSince1970: 1_785_000_600),
            exportedAt: link.exportedAt,
            updatedAt: Date(timeIntervalSince1970: 1_785_000_600))
        let client = CommitmentRadarModelClientFake(
            responses: [.success(page)],
            mutationResponses: [])
        client.exportedIssuesByCommitment = [commitmentID: [link]]
        client.refreshResponses = [
            .success(RefreshExportedIssueStatusesResult(
                checkedCount: 1,
                remotelyClosedCount: 1,
                updatedLinks: [commitmentID: [closedLink]],
                problems: [],
                checkedAt: Date(timeIntervalSince1970: 1_785_000_600)))
        ]
        let model = CommitmentRadarModel(client: client)

        await model.send(.load)
        XCTAssertEqual(model.state.exportedIssues[commitmentID]?.first?.remoteState, .open)
        XCTAssertTrue(client.refreshRequests.isEmpty, "load must never auto-poll remote issue trackers")

        await model.send(.checkIssueStatuses)
        XCTAssertEqual(client.refreshRequests, [[commitmentID]])
        XCTAssertEqual(model.state.exportedIssues[commitmentID]?.first?.remoteState, .closed)
        XCTAssertEqual(model.state.issueStatusResult?.remotelyClosedCount, 1)
        XCTAssertFalse(model.state.isCheckingIssueStatus)
    }

    func testGroupingIsPresentationOnlyAndDoesNotReloadStorage() async {
        let client = CommitmentRadarModelClientFake(
            responses: [],
            mutationResponses: [])
        let model = CommitmentRadarModel(client: client)

        await model.send(.groupingChanged(.meeting))

        XCTAssertEqual(model.state.grouping, .meeting)
        XCTAssertTrue(client.requests.isEmpty)
        XCTAssertEqual(model.state.phase, .idle)
    }

    func testAppEntityFocusMapsToExactBoundedRadarRequestsAndClears() async {
        let page = Self.page(title: "Send the rollout brief")
        let client = CommitmentRadarModelClientFake(
            responses: [
                .success(page),
                .success(page),
                .success(page),
                .success(page),
                .success(page),
                .success(page),
            ],
            mutationResponses: [])
        let model = CommitmentRadarModel(client: client)
        let personID = PersonID()
        let commitmentID = page.items[0].id

        await model.send(.ownerChanged(.mine))
        await model.send(.dueChanged(.overdue))
        await model.send(.activityChanged(.reopened))
        await model.send(.routeFocusChanged(.person(personID)))
        await model.send(.routeFocusChanged(.commitment(commitmentID)))
        await model.send(.clearRouteFocus)

        let personRequest = client.requests[3]
        XCTAssertEqual(personRequest.owner, .person(personID))
        XCTAssertNil(personRequest.commitmentID)
        XCTAssertEqual(personRequest.due, .all)
        XCTAssertEqual(personRequest.activity, .all)

        let commitmentRequest = client.requests[4]
        XCTAssertEqual(commitmentRequest.owner, .all)
        XCTAssertEqual(commitmentRequest.commitmentID, commitmentID)
        XCTAssertEqual(commitmentRequest.due, .all)
        XCTAssertEqual(commitmentRequest.activity, .all)

        XCTAssertEqual(client.requests[5], LoadCommitmentRadarRequest(
            owner: .mine,
            due: .overdue,
            activity: .activity(.reopened)))
        XCTAssertNil(model.state.routeFocus)
    }

    func testChangingModeClearsExternalRouteFocus() async {
        let page = Self.page(title: "Send the rollout brief")
        let client = CommitmentRadarModelClientFake(
            responses: [.success(page)],
            mutationResponses: [],
            reviewResponses: [
                .success(CommitmentReviewQueuePage(items: [], totalCount: 0)),
            ],
            reviewMutationResponses: [])
        let model = CommitmentRadarModel(client: client)
        let personID = PersonID()

        await model.send(.routeFocusChanged(.person(personID)))
        XCTAssertEqual(model.state.routeFocus, .person(personID))

        await model.send(.modeChanged(.review))

        XCTAssertNil(model.state.routeFocus)
        XCTAssertEqual(model.state.mode, .review)
        XCTAssertEqual(client.reviewRequests.count, 1)
    }

    func testFailureClearsStalePageAndRetryCanRecover() async {
        let page = Self.page(title: "Recheck the launch checklist")
        let client = CommitmentRadarModelClientFake(responses: [
            .success(page),
            .failure(.unavailable),
            .success(page),
        ], mutationResponses: [])
        let model = CommitmentRadarModel(client: client)

        await model.send(.load)
        XCTAssertEqual(model.state.page, page)
        await model.send(.load)
        XCTAssertEqual(model.state.phase, .failed)
        XCTAssertNil(model.state.page)
        await model.send(.load)
        XCTAssertEqual(model.state.phase, .loaded)
        XCTAssertEqual(model.state.page, page)
    }

    func testCompleteMutatesDurableTruthAndReloadsWithoutDiscardingThePage() async {
        let open = Self.page(title: "Send the rollout brief")
        let completed = Self.page(
            title: "Send the rollout brief",
            status: .done,
            activity: .completed)
        let client = CommitmentRadarModelClientFake(
            responses: [.success(open), .success(completed)],
            mutationResponses: [.success(())])
        let model = CommitmentRadarModel(client: client)

        await model.send(.load)
        let commitmentID = open.items[0].id
        await model.send(.complete(commitmentID))

        XCTAssertEqual(client.mutations, [ManageCommitmentRadarRequest(
            commitmentID: commitmentID,
            mutation: .complete)])
        XCTAssertEqual(model.state.phase, .loaded)
        XCTAssertEqual(model.state.page, completed)
        XCTAssertNil(model.state.mutatingCommitmentID)
        XCTAssertFalse(model.state.mutationFailed)
        XCTAssertEqual(client.searchReindexRequests, 1)
    }

    func testMutationFailurePreservesVisiblePageAndCanBeDismissed() async {
        let page = Self.page(title: "Recheck the launch checklist")
        let client = CommitmentRadarModelClientFake(
            responses: [.success(page)],
            mutationResponses: [.failure(.unavailable)])
        let model = CommitmentRadarModel(client: client)

        await model.send(.load)
        await model.send(.reopen(page.items[0].id))

        XCTAssertEqual(model.state.page, page)
        XCTAssertEqual(model.state.phase, .loaded)
        XCTAssertTrue(model.state.mutationFailed)
        XCTAssertEqual(client.searchReindexRequests, 0)
        await model.send(.dismissMutationFailure)
        XCTAssertFalse(model.state.mutationFailed)
    }

    func testReviewModeLoadsItsOwnPageWithoutReplacingConfirmedState() async {
        let confirmed = Self.page(title: "Send the rollout brief")
        let review = Self.reviewPage(title: "Send the launch checklist")
        let client = CommitmentRadarModelClientFake(
            responses: [.success(confirmed)],
            mutationResponses: [],
            reviewResponses: [.success(review)],
            reviewMutationResponses: [])
        let model = CommitmentRadarModel(client: client)

        await model.send(.load)
        await model.send(.modeChanged(.review))

        XCTAssertEqual(model.state.mode, .review)
        XCTAssertEqual(model.state.phase, .loaded)
        XCTAssertEqual(model.state.page?.items.first?.commitment.title,
                       "Send the rollout brief")
        XCTAssertEqual(model.state.reviewPhase, .loaded)
        XCTAssertEqual(model.state.reviewPage?.items.map(\.id),
                       review.items.map(\.id))
        XCTAssertEqual(client.requests.count, 1)
        XCTAssertEqual(client.reviewRequests, [LoadCommitmentReviewQueueRequest()])
    }

    func testReviewDismissUsesExistingBoundaryAndReloadsOnlyReviewQueue() async throws {
        let review = Self.reviewPage(title: "Send the launch checklist")
        let client = CommitmentRadarModelClientFake(
            responses: [],
            mutationResponses: [],
            reviewResponses: [
                .success(review),
                .success(CommitmentReviewQueuePage(items: [], totalCount: 0)),
            ],
            reviewMutationResponses: [.success(())])
        let model = CommitmentRadarModel(client: client)
        let item = try XCTUnwrap(review.items.first)

        await model.send(.modeChanged(.review))
        await model.send(.dismissReview(
            meetingID: item.meetingID,
            actionItemID: item.id))

        XCTAssertEqual(client.reviewMutations, [.dismiss(
            meetingID: item.meetingID,
            actionItemID: item.id)])
        XCTAssertEqual(model.state.reviewPhase, .empty)
        XCTAssertEqual(model.state.reviewPage?.items.count, 0)
        XCTAssertNil(model.state.reviewingActionItemID)
        XCTAssertTrue(client.mutations.isEmpty)
    }

    func testConfirmFromReviewUsesTheConfirmationBoundaryAndReloadsTheQueue() async throws {
        let review = Self.reviewPage(title: "Send the launch checklist")
        let item = try XCTUnwrap(review.items.first)
        let personID = PersonID()
        let voices = CommitmentReviewVoices(
            items: [item.id: .init(voice: nil, moments: [0.005])], strips: [])
        let client = CommitmentRadarModelClientFake(
            responses: [],
            mutationResponses: [],
            reviewResponses: [
                .success(review),
                .success(CommitmentReviewQueuePage(items: [], totalCount: 0)),
            ])
        client.voicesResponses = [.success(voices), .failure(.unavailable)]
        client.confirmResponses = [.success(())]
        let model = CommitmentRadarModel(client: client)

        await model.send(.modeChanged(.review))
        XCTAssertEqual(model.state.reviewVoices, voices, "voices land after the page")
        let dueAt = Date(timeIntervalSince1970: 1_900_000_000)
        let confirmed = await model.confirmReview(
            item, title: "Send the checklist", assignee: .person(personID), dueAt: dueAt)

        XCTAssertTrue(confirmed)
        XCTAssertEqual(client.confirmations, [ConfirmMeetingCommitmentRequest(
            meetingID: item.meetingID,
            actionItemID: item.id,
            title: "Send the checklist",
            assignee: .person(personID),
            dueAt: dueAt)])
        XCTAssertEqual(
            client.events,
            ["load-review", "load-voices", "record-presentation", "confirm", "load-review"],
            "an empty page reads no voices")
        XCTAssertEqual(model.state.reviewPhase, .empty)
        XCTAssertNil(model.state.reviewingActionItemID)
        XCTAssertTrue(client.reviewMutations.isEmpty)
    }

    func testReloadAfterAMutationReadsVoicesOnlyForUnreadRows() async throws {
        let first = try XCTUnwrap(Self.reviewPage(title: "Send the checklist").items.first)
        let second = try XCTUnwrap(Self.reviewPage(title: "Book the room").items.first)
        let client = CommitmentRadarModelClientFake(
            responses: [],
            mutationResponses: [],
            reviewResponses: [
                .success(CommitmentReviewQueuePage(items: [first, second], totalCount: 2)),
                .success(CommitmentReviewQueuePage(items: [second], totalCount: 1))
            ],
            reviewMutationResponses: [.success(())])
        client.voicesResponses = [.success(CommitmentReviewVoices(
            items: [first.id: .init(voice: nil, moments: []), second.id: .init(voice: nil, moments: [0.5])],
            strips: []))]
        let model = CommitmentRadarModel(client: client)

        await model.send(.modeChanged(.review))
        await model.send(.dismissReview(meetingID: first.meetingID, actionItemID: first.id))

        XCTAssertEqual(client.voicesRequests, [[first.id, second.id]])
        XCTAssertEqual(model.state.reviewVoices.items.keys.sorted(), [second.id])
        XCTAssertEqual(model.state.reviewRows.map(\.id), [second.id])
        XCTAssertEqual(model.state.reviewRows.first?.moments, [0.5])
    }

    func testFreshLoadRereadsWhoSaidEachSuggestion() async throws {
        let review = Self.reviewPage(title: "Send the launch checklist")
        let item = try XCTUnwrap(review.items.first)
        let client = CommitmentRadarModelClientFake(
            responses: [],
            mutationResponses: [],
            reviewResponses: [.success(review), .success(review)])
        client.voicesResponses = [
            .success(CommitmentReviewVoices(items: [item.id: .init(voice: nil, moments: [0.1])], strips: [])),
            .success(CommitmentReviewVoices(items: [item.id: .init(voice: nil, moments: [0.2])], strips: []))
        ]
        let model = CommitmentRadarModel(client: client)

        await model.send(.modeChanged(.review))
        await model.send(.load)

        XCTAssertEqual(client.voicesRequests, [[item.id], [item.id]], "a renamed voice shows on the next load")
        XCTAssertEqual(model.state.reviewRows.first?.moments, [0.2])
    }

    func testDecisionsAreFreeWhileANewRowsVoicesLoad() async throws {
        let first = try XCTUnwrap(Self.reviewPage(title: "Send the checklist").items.first)
        let second = try XCTUnwrap(Self.reviewPage(title: "Book the room").items.first)
        let client = CommitmentRadarModelClientFake(
            responses: [],
            mutationResponses: [],
            reviewResponses: [
                .success(CommitmentReviewQueuePage(items: [first], totalCount: 2)),
                .success(CommitmentReviewQueuePage(items: [second], totalCount: 1))
            ],
            reviewMutationResponses: [.success(())])
        let model = CommitmentRadarModel(client: client)
        var busyDuringReads: [UUID?] = []
        client.onLoadVoices = { busyDuringReads.append(model.state.reviewingActionItemID) }

        await model.send(.modeChanged(.review))
        await model.send(.dismissReview(meetingID: first.meetingID, actionItemID: first.id))

        XCTAssertEqual(client.voicesRequests, [[first.id], [second.id]])
        XCTAssertEqual(busyDuringReads, [nil, nil])
    }

    func testFailedConfirmKeepsTheSuggestionAndReportsIt() async throws {
        let review = Self.reviewPage(title: "Send the launch checklist")
        let item = try XCTUnwrap(review.items.first)
        let client = CommitmentRadarModelClientFake(
            responses: [],
            mutationResponses: [],
            reviewResponses: [.success(review)])
        client.confirmResponses = [.failure(.unavailable)]
        let model = CommitmentRadarModel(client: client)

        await model.send(.modeChanged(.review))
        let confirmed = await model.confirmReview(
            item, title: item.actionItem.text, assignee: .unassigned, dueAt: nil)

        XCTAssertFalse(confirmed, "the editor stays open")
        XCTAssertTrue(model.state.reviewMutationFailed)
        XCTAssertEqual(model.state.reviewPage?.items.map(\.id), [item.id])
    }

    func testConfirmWaitsWhileAnotherDecisionIsWritten() async throws {
        let first = try XCTUnwrap(Self.reviewPage(title: "Send the checklist").items.first)
        let second = try XCTUnwrap(Self.reviewPage(title: "Book the room").items.first)
        let client = CommitmentRadarModelClientFake(
            responses: [],
            mutationResponses: [],
            reviewResponses: [
                .success(CommitmentReviewQueuePage(items: [first, second], totalCount: 2)),
                .success(CommitmentReviewQueuePage(items: [second], totalCount: 1))
            ],
            reviewMutationResponses: [.success(())],
            presentationResponseDelay: .milliseconds(200))
        client.confirmResponses = [.success(())]
        let model = CommitmentRadarModel(client: client)
        await model.send(.modeChanged(.review))
        XCTAssertFalse(model.state.isReviewBusy)

        let dismissal = Task {
            await model.send(.dismissReview(meetingID: first.meetingID, actionItemID: first.id))
        }
        for _ in 0..<100 where !model.state.isReviewBusy { await Task.yield() }
        XCTAssertTrue(model.state.isReviewBusy)
        let confirmed = await model.confirmReview(
            second, title: second.actionItem.text, assignee: .unassigned, dueAt: nil)
        await dismissal.value

        XCTAssertFalse(confirmed, "the model refuses a second write while one is in flight")
        XCTAssertTrue(client.confirmations.isEmpty)
        XCTAssertFalse(model.state.reviewMutationFailed)
        XCTAssertFalse(model.state.isReviewBusy)
    }

    func testReviewFailureDoesNotReplaceConfirmedFailureState() async throws {
        let review = Self.reviewPage(title: "Send the launch checklist")
        let client = CommitmentRadarModelClientFake(
            responses: [],
            mutationResponses: [],
            reviewResponses: [.success(review)],
            reviewMutationResponses: [.failure(.unavailable)])
        let model = CommitmentRadarModel(client: client)
        let item = try XCTUnwrap(review.items.first)

        await model.send(.modeChanged(.review))
        await model.send(.deferReview(
            meetingID: item.meetingID,
            actionItemID: item.id,
            revisitAt: Date(timeIntervalSince1970: 1_900_000_000)))

        XCTAssertTrue(model.state.reviewMutationFailed)
        XCTAssertFalse(model.state.mutationFailed)
        XCTAssertEqual(model.state.reviewPage?.items.map(\.id), [item.id])
        await model.send(.dismissReviewMutationFailure)
        XCTAssertFalse(model.state.reviewMutationFailed)
    }

    func testQualityModeLoadsAnIndependentAdvisoryScorecard() async throws {
        let confirmed = Self.page(title: "Send the rollout brief")
        let scorecard = try Self.qualityScorecard()
        let client = CommitmentRadarModelClientFake(
            responses: [.success(confirmed)],
            mutationResponses: [],
            qualityResponses: [.success(scorecard)])
        let model = CommitmentRadarModel(client: client)

        await model.send(.load)
        await model.send(.modeChanged(.quality))

        XCTAssertEqual(model.state.mode, .quality)
        XCTAssertEqual(model.state.phase, .loaded)
        XCTAssertEqual(model.state.page, confirmed)
        XCTAssertEqual(model.state.qualityPhase, .loaded)
        XCTAssertEqual(model.state.qualityScorecard, scorecard)
        XCTAssertEqual(client.qualityRequestCount, 1)
    }

    func testVisibleCandidateRecordsOnlyItsFirstSuccessfulPresentation() async throws {
        let review = Self.reviewPage(title: "Send the launch checklist")
        let item = try XCTUnwrap(review.items.first)
        let client = CommitmentRadarModelClientFake(
            responses: [],
            mutationResponses: [],
            reviewResponses: [.success(review)],
            presentationResponses: [.success(())])
        let model = CommitmentRadarModel(client: client)

        await model.send(.modeChanged(.review))
        await model.send(.reviewCandidatePresented(
            meetingID: item.meetingID,
            actionItemID: item.id))
        await model.send(.reviewCandidatePresented(
            meetingID: item.meetingID,
            actionItemID: item.id))

        XCTAssertEqual(client.presentationRequests, [
            RecordCommitmentFieldPresentationRequest(
                meetingID: item.meetingID,
                actionItemID: item.id),
        ])
        XCTAssertEqual(model.state.recordedPresentationIDs, [item.id])
    }

    func testReviewRetriesObservationFirstWithoutBlockingTheUserOnFailure() async throws {
        let review = Self.reviewPage(title: "Send the launch checklist")
        let item = try XCTUnwrap(review.items.first)
        let client = CommitmentRadarModelClientFake(
            responses: [],
            mutationResponses: [],
            reviewResponses: [
                .success(review),
                .success(CommitmentReviewQueuePage(items: [], totalCount: 0)),
            ],
            reviewMutationResponses: [.success(())],
            presentationResponses: [.failure(.unavailable)])
        let model = CommitmentRadarModel(client: client)

        await model.send(.modeChanged(.review))
        await model.send(.dismissReview(
            meetingID: item.meetingID,
            actionItemID: item.id))

        XCTAssertEqual(client.events, [
            "load-review",
            "load-voices",
            "record-presentation",
            "review",
            "load-review",
        ])
        XCTAssertEqual(model.state.reviewPhase, .empty)
        XCTAssertFalse(model.state.reviewMutationFailed)
        XCTAssertTrue(model.state.recordedPresentationIDs.isEmpty)
    }

    func testConcurrentAppearanceAndReviewShareOnePresentationWrite() async throws {
        let review = Self.reviewPage(title: "Send the launch checklist")
        let item = try XCTUnwrap(review.items.first)
        let client = CommitmentRadarModelClientFake(
            responses: [],
            mutationResponses: [],
            reviewResponses: [
                .success(review),
                .success(CommitmentReviewQueuePage(items: [], totalCount: 0)),
            ],
            reviewMutationResponses: [.success(())],
            presentationResponses: [.success(())],
            presentationResponseDelay: .milliseconds(30))
        let model = CommitmentRadarModel(client: client)

        await model.send(.modeChanged(.review))
        async let appearance: Void = model.send(.reviewCandidatePresented(
            meetingID: item.meetingID,
            actionItemID: item.id))
        try await Task.sleep(for: .milliseconds(5))
        async let reviewAction: Void = model.send(.dismissReview(
            meetingID: item.meetingID,
            actionItemID: item.id))
        _ = await (appearance, reviewAction)

        XCTAssertEqual(client.presentationRequests.count, 1)
        XCTAssertEqual(client.events, [
            "load-review",
            "load-voices",
            "record-presentation",
            "review",
            "load-review",
        ])
        XCTAssertTrue(model.state.recordedPresentationIDs.isEmpty)
        XCTAssertEqual(model.state.reviewPhase, .empty)
    }

    func testLateQualityResponseCannotPublishAfterLeavingQualityMode() async throws {
        let scorecard = try Self.qualityScorecard()
        let confirmed = Self.page(title: "Send the rollout brief")
        let client = CommitmentRadarModelClientFake(
            responses: [.success(confirmed)],
            mutationResponses: [],
            qualityResponses: [.success(scorecard)],
            holdsQualityResponses: true)
        let model = CommitmentRadarModel(client: client)
        let qualityRequestStarted = expectation(
            description: "quality request reached the client")
        client.onQualityRequestStarted = { qualityRequestStarted.fulfill() }

        async let qualityLoad: Void = model.send(.modeChanged(.quality))
        await fulfillment(of: [qualityRequestStarted], timeout: 30)
        XCTAssertEqual(model.state.mode, .quality)
        await model.send(.modeChanged(.confirmed))
        client.releaseHeldQualityResponses()
        await qualityLoad

        XCTAssertEqual(client.qualityRequestCount, 1)
        XCTAssertEqual(model.state.mode, .confirmed)
        XCTAssertEqual(model.state.phase, .loaded)
        XCTAssertEqual(model.state.page, confirmed)
        XCTAssertNil(model.state.qualityScorecard)
        XCTAssertNotEqual(model.state.qualityPhase, .loaded)
    }

    func testReviewModeBuildsTheDueBoardAndDecisionsRefreshIt() async throws {
        let calendar = Self.utcCalendar
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let review = Self.reviewPage(title: "Send the launch checklist")
        let item = try XCTUnwrap(review.items.first)
        let dated = Self.page(title: "Ship the brief", dueAt: now.addingTimeInterval(-86_400))
        let client = CommitmentRadarModelClientFake(
            responses: [.success(Self.page(title: "Send the rollout brief"))],
            mutationResponses: [],
            reviewResponses: [.success(review), .success(review), .success(review)],
            reviewMutationResponses: [.success(()), .success(())])
        client.dueBoardResponses = [.success(CommitmentDueBoard.Work(overdue: dated)), .failure(.unavailable)]
        let model = CommitmentRadarModel(client: client, now: { now }, calendar: calendar)

        await model.send(.modeChanged(.review))
        let overdue = try XCTUnwrap(model.state.dueBoard.lanes.first)
        XCTAssertEqual(overdue.column, .overdue)
        XCTAssertEqual(overdue.chips.map(\.task), ["Ship the brief"])
        XCTAssertEqual(model.state.phase, .idle, "the board never touches the confirmed page")

        await model.send(.deferReview(
            meetingID: item.meetingID, actionItemID: item.id, revisitAt: now.addingTimeInterval(86_400)))
        XCTAssertEqual(client.dueBoardReads, 2, "a decision re-reads the board")
        XCTAssertEqual(model.state.dueBoard.lanes.first?.chips.count, 1, "a failed read keeps the last board")

        await model.send(.dismissReview(meetingID: item.meetingID, actionItemID: item.id))
        XCTAssertEqual(client.dueBoardReads, 3, "every decision re-reads the board")

        await model.send(.dayChanged)
        XCTAssertEqual(client.dueBoardReads, 4, "a new day moves the columns")
        await model.send(.modeChanged(.confirmed))
        await model.send(.dayChanged)
        XCTAssertEqual(client.dueBoardReads, 4, "only To review draws the board")
    }

    func testConfirmedModeNeverReadsTheDueBoard() async {
        let client = CommitmentRadarModelClientFake(
            responses: [.success(Self.page(title: "Send the rollout brief"))],
            mutationResponses: [])
        let model = CommitmentRadarModel(client: client)

        await model.send(.load)

        XCTAssertEqual(client.dueBoardReads, 0)
        XCTAssertTrue(model.state.dueBoard.isEmpty)
    }

    private static var utcCalendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }

    private static func page(
        title: String,
        status: CommitmentStatus = .confirmed,
        activity: CommitmentRadarActivity = .new,
        dueAt: Date? = nil
    ) -> CommitmentRadarPage {
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        let item = CommitmentRadarItem(
            commitment: Commitment(
                title: title,
                status: status,
                assignee: .me,
                dueAt: dueAt,
                createdAt: date),
            assigneeDisplayName: nil,
            activity: activity,
            sources: [],
            sourceCount: 0,
            history: [],
            historyCount: 0)
        return CommitmentRadarPage(items: [item], totalCount: 1)
    }

    private static func reviewPage(title: String) -> CommitmentReviewQueuePage {
        let meetingID = MeetingID()
        let speaker = Speaker(meetingID: meetingID, label: "S1")
        let segment = TranscriptSegment(
            meetingID: meetingID,
            speakerID: speaker.id,
            channel: .system,
            text: "I will send the launch checklist.",
            startTime: 3,
            endTime: 6,
            isFinal: true)
        let item = CommitmentReviewQueueItem(
            meetingID: meetingID,
            meetingTitle: "Launch review",
            meetingStartedAt: Date(timeIntervalSince1970: 1_800_000_000),
            meetingEndedAt: Date(timeIntervalSince1970: 1_800_000_600),
            actionItem: ActionItem(text: title, ownerSpeakerID: speaker.id),
            evidence: TranscriptEvidenceResolution(
                status: .current,
                segments: [segment]),
            evidenceCount: 1,
            suggestedOwner: nil,
            reason: .newAfterMeeting)
        return CommitmentReviewQueuePage(items: [item], totalCount: 1)
    }

    private static func qualityScorecard() throws -> CommitmentFieldQualityScorecard {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        return try CommitmentFieldQualityEvaluator.evaluate([
            CommitmentFieldQualityObservation(
                language: .english,
                firstPresentedAt: now.addingTimeInterval(-120),
                outcome: .dismissed,
                reviewedAt: now.addingTimeInterval(-60)),
        ], endingAt: now)
    }
}

@MainActor
private final class CommitmentRadarModelClientFake: CommitmentRadarModelClient {
    enum Failure: Error {
        case unavailable
    }

    var responses: [Result<CommitmentRadarPage, Failure>]
    var mutationResponses: [Result<Void, Failure>]
    var reviewResponses: [Result<CommitmentReviewQueuePage, Failure>]
    var reviewMutationResponses: [Result<Void, Failure>]
    var qualityResponses: [Result<CommitmentFieldQualityScorecard, Failure>]
    var presentationResponses: [Result<Void, Failure>]
    var exportedIssuesByCommitment: [CommitmentID: [ExportedIssueLink]] = [:]
    var refreshResponses: [Result<RefreshExportedIssueStatusesResult, Failure>] = []
    var refreshRequests: [[CommitmentID]] = []
    var confirmResponses: [Result<Void, Failure>] = []
    var voicesResponses: [Result<CommitmentReviewVoices, Failure>] = []
    /// The due board's reads stay off `events`; an empty board when unset.
    var dueBoardResponses: [Result<CommitmentDueBoard.Work, Failure>] = []
    var dueBoardReads = 0
    var confirmations: [ConfirmMeetingCommitmentRequest] = []
    var voicesRequests: [[UUID]] = []
    var onLoadVoices: (@MainActor () -> Void)?
    var requests: [LoadCommitmentRadarRequest] = []
    var mutations: [ManageCommitmentRadarRequest] = []
    var reviewRequests: [LoadCommitmentReviewQueueRequest] = []
    var reviewMutations: [ReviewMeetingCommitmentRequest] = []
    var qualityRequestCount = 0
    var searchReindexRequests = 0
    var presentationRequests: [RecordCommitmentFieldPresentationRequest] = []
    var events: [String] = []
    let presentationResponseDelay: Duration
    /// When true, quality responses suspend until `releaseHeldQualityResponses()`,
    /// so a test can prove a response arrived strictly after a mode change
    /// without wall-clock choreography.
    let holdsQualityResponses: Bool
    var onQualityRequestStarted: (() -> Void)?
    private var qualityResponsesReleased = false
    private var heldQualityResponses: [CheckedContinuation<Void, Never>] = []

    init(
        responses: [Result<CommitmentRadarPage, Failure>],
        mutationResponses: [Result<Void, Failure>],
        reviewResponses: [Result<CommitmentReviewQueuePage, Failure>] = [],
        reviewMutationResponses: [Result<Void, Failure>] = [],
        qualityResponses: [Result<CommitmentFieldQualityScorecard, Failure>] = [],
        presentationResponses: [Result<Void, Failure>] = [],
        presentationResponseDelay: Duration = .zero,
        holdsQualityResponses: Bool = false
    ) {
        self.responses = responses
        self.mutationResponses = mutationResponses
        self.reviewResponses = reviewResponses
        self.reviewMutationResponses = reviewMutationResponses
        self.qualityResponses = qualityResponses
        self.presentationResponses = presentationResponses
        self.presentationResponseDelay = presentationResponseDelay
        self.holdsQualityResponses = holdsQualityResponses
    }

    func releaseHeldQualityResponses() {
        qualityResponsesReleased = true
        let held = heldQualityResponses
        heldQualityResponses = []
        for continuation in held {
            continuation.resume()
        }
    }

    func loadCommitmentRadar(
        _ request: LoadCommitmentRadarRequest
    ) async throws -> CommitmentRadarPage {
        requests.append(request)
        return try responses.removeFirst().get()
    }

    func loadCommitmentDueBoardWork() async throws -> CommitmentDueBoard.Work {
        dueBoardReads += 1
        guard !dueBoardResponses.isEmpty else { return CommitmentDueBoard.Work() }
        return try dueBoardResponses.removeFirst().get()
    }

    func mutateCommitmentRadar(
        _ request: ManageCommitmentRadarRequest
    ) async throws {
        mutations.append(request)
        return try mutationResponses.removeFirst().get()
    }

    func requestCommitmentRadarSearchReindex() {
        searchReindexRequests += 1
    }

    func loadCommitmentReviewQueue(
        _ request: LoadCommitmentReviewQueueRequest
    ) async throws -> CommitmentReviewQueuePage {
        reviewRequests.append(request)
        events.append("load-review")
        return try reviewResponses.removeFirst().get()
    }

    func reviewMeetingCommitment(
        _ request: ReviewMeetingCommitmentRequest
    ) async throws {
        reviewMutations.append(request)
        events.append("review")
        return try reviewMutationResponses.removeFirst().get()
    }

    func confirmReviewedCommitment(
        _ request: ConfirmMeetingCommitmentRequest
    ) async throws {
        confirmations.append(request)
        events.append("confirm")
        return try confirmResponses.removeFirst().get()
    }

    func loadCommitmentReviewVoices(
        _ items: [CommitmentReviewQueueItem]
    ) async throws -> CommitmentReviewVoices {
        voicesRequests.append(items.map(\.id))
        events.append("load-voices")
        onLoadVoices?()
        guard !voicesResponses.isEmpty else { return .empty }
        return try voicesResponses.removeFirst().get()
    }

    func recordCommitmentFieldPresentation(
        _ request: RecordCommitmentFieldPresentationRequest
    ) async throws {
        presentationRequests.append(request)
        events.append("record-presentation")
        if presentationResponseDelay > .zero {
            try await Task.sleep(for: presentationResponseDelay)
        }
        guard !presentationResponses.isEmpty else { return }
        return try presentationResponses.removeFirst().get()
    }

    func loadCommitmentFieldQuality() async throws -> CommitmentFieldQualityScorecard {
        qualityRequestCount += 1
        onQualityRequestStarted?()
        if holdsQualityResponses, !qualityResponsesReleased {
            await withCheckedContinuation { heldQualityResponses.append($0) }
        }
        return try qualityResponses.removeFirst().get()
    }

    func loadCommitmentExportedIssues(
        _ commitmentIDs: [CommitmentID]
    ) async throws -> [CommitmentID: [ExportedIssueLink]] {
        exportedIssuesByCommitment.filter { commitmentIDs.contains($0.key) }
    }

    func refreshCommitmentExportedIssues(
        _ commitmentIDs: [CommitmentID]
    ) async throws -> RefreshExportedIssueStatusesResult {
        refreshRequests.append(commitmentIDs)
        guard !refreshResponses.isEmpty else {
            return RefreshExportedIssueStatusesResult(
                checkedCount: 0,
                remotelyClosedCount: 0,
                updatedLinks: exportedIssuesByCommitment,
                problems: [],
                checkedAt: Date())
        }
        return try refreshResponses.removeFirst().get()
    }
}
