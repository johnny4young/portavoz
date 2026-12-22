import ApplicationKit
import Foundation
import PortavozCore
import XCTest

@testable import portavoz_app

final class CalendarLinkCandidatesTests: XCTestCase {
    private static let now = Date(timeIntervalSince1970: 1_790_000_000)

    func testPromptsForAccessRunsBeforeResolvingLinkedEventAndBreaksOverlappingTies() async {
        let meetingID = MeetingID()
        let accessBox = AccessTracker()
        let linkedEvent = UpcomingEvent(
            id: "ev-linked",
            title: "1:1 with Elena",
            startDate: Self.now,
            attendees: ["Elena Vargas"],
            endDate: Self.now.addingTimeInterval(1800))

        let provider = AppCalendarMeetingNameCandidates(
            promptsForAccess: true,
            calendarEventID: { _ in "ev-linked" },
            requestAccess: {
                await accessBox.markRequested()
                return true
            },
            hasAccess: { false },
            resolveLinkedEvent: { id, _ in
                XCTAssertEqual(id, "ev-linked")
                return linkedEvent
            },
            lookupByTime: { _ in
                [["Elena Vargas"], ["Carlos Mendez", "Sofia Ruiz"]]
            })

        let result = await provider.candidates(for: meetingID, around: Self.now)
        let requested = await accessBox.requested
        XCTAssertTrue(requested, "promptsForAccess must request access before resolving linked event")
        XCTAssertEqual(result.events, [["Elena Vargas"]], "linked event breaks overlapping-booking ties")
    }

    func testStaleOrMissingLinkedEventFallsBackToTimeWindowLookup() async {
        let provider = AppCalendarMeetingNameCandidates(
            promptsForAccess: false,
            calendarEventID: { _ in "ev-deleted" },
            requestAccess: { false },
            hasAccess: { true },
            resolveLinkedEvent: { _, _ in nil },
            lookupByTime: { _ in [["Carlos Mendez"]] })

        let result = await provider.candidates(for: MeetingID(), around: Self.now)
        XCTAssertEqual(result.events, [["Carlos Mendez"]])
    }

    func testStoreFailureReadingCalendarEventIDDoesNotFallBackToOverlappingTimeWindow() async {
        struct ReadFailure: Error {}
        let provider = AppCalendarMeetingNameCandidates(
            promptsForAccess: false,
            calendarEventID: { _ in throw ReadFailure() },
            requestAccess: { false },
            hasAccess: { true },
            resolveLinkedEvent: { _, _ in nil },
            lookupByTime: { _ in [["Wrong Overlapping Guest"]] })

        let result = await provider.candidates(for: MeetingID(), around: Self.now)
        XCTAssertTrue(result.events.isEmpty)
    }

    func testCalendarLinkStateHandlesGenerationRacesAccessDeniedAndTitleBackfill() {
        var state = MeetingDetailCalendarLinkState()
        state.receiveInitial(
            MeetingDetailCalendarLinkInfo(eventID: "ev-1", title: nil, canLink: true),
            generation: 0)

        let gen1 = state.beginNearbyLoad()
        let gen2 = state.beginNearbyLoad()
        let freshEvent = UpcomingEvent(
            id: "ev-1", title: "Design Review", startDate: Self.now,
            attendees: ["Ana"], endDate: Self.now.addingTimeInterval(1800))

        // Stale generation must not clear isLoadingNearby or overwrite newer state.
        state.finishNearbyLoad(.accessDenied, generation: gen1)
        XCTAssertTrue(state.isLoadingNearby)
        XCTAssertTrue(state.canLink)

        // Newer generation loads events and backfills the previously nil linked title.
        state.finishNearbyLoad(.loaded([freshEvent]), generation: gen2)
        XCTAssertFalse(state.isLoadingNearby)
        XCTAssertEqual(state.linkedEventTitle, "Design Review")
        XCTAssertEqual(state.nearbyEvents, [freshEvent])

        // Explicit access denial hides the link control for unlinked meetings.
        let gen3 = state.beginNearbyLoad()
        state.finishNearbyLoad(.accessDenied, generation: gen3)
        XCTAssertFalse(state.canLink)
        XCTAssertTrue(state.nearbyEvents.isEmpty)
    }
}

private actor AccessTracker {
    private(set) var requested = false
    func markRequested() { requested = true }
}
