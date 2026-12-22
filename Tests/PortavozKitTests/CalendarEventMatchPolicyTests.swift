import Foundation
import IntegrationsKit
import PortavozCore
import XCTest

final class CalendarEventMatchPolicyTests: XCTestCase {
    private typealias Policy = CalendarEventMatchPolicy
    private let base = Date(timeIntervalSince1970: 1_790_000_000)

    private func event(
        _ value: String,
        from startMinutes: Double,
        to endMinutes: Double?,
        isAllDay: Bool = false,
        declined: Bool = false,
        identifier: String? = nil
    ) -> Policy.Candidate<String> {
        Policy.Candidate(
            identifier: identifier ?? value,
            startDate: base.addingTimeInterval(startMinutes * 60),
            endDate: endMinutes.map { base.addingTimeInterval($0 * 60) },
            isAllDay: isAllDay,
            isDeclinedByUser: declined,
            value: value)
    }

    private func match(
        _ candidates: [Policy.Candidate<String>],
        atMinute minute: Double,
        _ window: Policy.Window
    ) -> [String] {
        Policy.matchingValues(in: candidates, at: base.addingTimeInterval(minute * 60), window: window)
    }

    // Back-to-back: A 10:30–11:00, B 11:00–11:30, with base = 11:00.
    private var backToBack: [Policy.Candidate<String>] {
        [event("A", from: -30, to: 0), event("B", from: 0, to: 30)]
    }

    func testBackToBackHandsOffToTheNextMeetingInsideTheHandoffGrace() {
        for window in [Policy.activeCallNudge, Policy.attendeeLookup] {
            let handoffMinutes = window.handoffGrace / 60
            XCTAssertEqual(match(backToBack, atMinute: -2, window), ["B"], "2 min before handoff")
            XCTAssertEqual(match(backToBack, atMinute: -handoffMinutes, window), ["B"], "at the grace edge")
            XCTAssertEqual(match(backToBack, atMinute: -(handoffMinutes + 1), window), ["A"], "outside the grace")
            XCTAssertEqual(match(backToBack, atMinute: 0, window), ["B"], "exactly at handoff")
            XCTAssertEqual(match(backToBack, atMinute: 1, window), ["B"])
        }
    }

    func testOngoingMeetingKeepsItsSlotWhenNothingFollows() {
        let alone = [event("A", from: -30, to: 0)]
        XCTAssertEqual(match(alone, atMinute: -2, Policy.activeCallNudge), ["A"])
        XCTAssertEqual(match(alone, atMinute: -2, Policy.attendeeLookup), ["A"])
    }

    func testAttendeeLookupCoversWaitingRoomsAndOverrunsThatTheNudgeIgnores() {
        let meeting = [event("A", from: 0, to: 30)]
        let leadMinutes = Policy.attendeeLookup.leadGrace / 60
        let trailMinutes = Policy.attendeeLookup.trailGrace / 60

        XCTAssertEqual(match(meeting, atMinute: -leadMinutes, Policy.attendeeLookup), ["A"])
        XCTAssertTrue(match(meeting, atMinute: -(leadMinutes + 1), Policy.attendeeLookup).isEmpty)
        XCTAssertEqual(match(meeting, atMinute: 30 + trailMinutes, Policy.attendeeLookup), ["A"])
        XCTAssertTrue(match(meeting, atMinute: 30 + trailMinutes + 1, Policy.attendeeLookup).isEmpty)

        XCTAssertTrue(
            match(meeting, atMinute: -(Policy.activeCallNudge.leadGrace / 60 + 1), Policy.activeCallNudge)
                .isEmpty)
        XCTAssertTrue(match(meeting, atMinute: 30, Policy.activeCallNudge).isEmpty, "the nudge never names an ended meeting")
    }

    func testBetweenMeetingsTheNearerBoundaryWins() {
        // A ended at 0, B starts at 12; both inside the attendee windows.
        let gap = [event("A", from: -30, to: 0), event("B", from: 12, to: 42)]
        XCTAssertEqual(match(gap, atMinute: 3, Policy.attendeeLookup), ["A"], "an overrun 3 min after A")
        XCTAssertEqual(match(gap, atMinute: 9, Policy.attendeeLookup), ["B"], "an early join 3 min before B")
        XCTAssertEqual(match(gap, atMinute: 6, Policy.attendeeLookup), ["B"], "a tie goes to the upcoming meeting")
    }

    func testOverlappingEventsPreferTheMostRecentlyStarted() {
        let focusBlock = event("Focus", from: -60, to: 120)
        let review = event("Review", from: -15, to: 15)
        XCTAssertEqual(match([focusBlock, review], atMinute: 0, Policy.attendeeLookup), ["Review"])
        XCTAssertEqual(match([review, focusBlock], atMinute: 0, Policy.attendeeLookup), ["Review"])
        XCTAssertEqual(match([focusBlock, review], atMinute: 20, Policy.attendeeLookup), ["Focus"], "an ongoing event beats one that just ended")
    }

    func testIdenticalStartsBreakTiesDeterministically() {
        let short = event("Short", from: 0, to: 15, identifier: "b")
        let long = event("Long", from: 0, to: 45, identifier: "a")
        let twin = event("Twin", from: 0, to: 45, identifier: "c")
        XCTAssertEqual(match([short, long], atMinute: 5, Policy.attendeeLookup), ["Long"], "the later end wins")
        XCTAssertEqual(match([long, short], atMinute: 5, Policy.attendeeLookup), ["Long"])
        XCTAssertEqual(match([twin, short, long], atMinute: 5, Policy.attendeeLookup), ["Long", "Twin"], "same slot: identifier order")
    }

    func testSameEventInTwoCalendarsReturnsBothCopies() {
        let work = event("Ana, Luis", from: 0, to: 30, identifier: "work-calendar")
        let personal = event("Ana", from: 0, to: 30, identifier: "personal-calendar")
        XCTAssertEqual(match([work, personal], atMinute: 5, Policy.attendeeLookup), ["Ana", "Ana, Luis"])
        XCTAssertEqual(match([personal, work], atMinute: 5, Policy.attendeeLookup), ["Ana", "Ana, Luis"])
    }

    func testMissingEndUsesTheDefaultDurationAndZeroLengthNeverMatches() {
        let defaultMinutes = Policy.defaultEventDuration / 60
        let open = event("Open", from: -10, to: nil)
        XCTAssertEqual(open.endDate.timeIntervalSince(open.startDate), Policy.defaultEventDuration)
        for window in [Policy.activeCallNudge, Policy.attendeeLookup] {
            XCTAssertEqual(match([open], atMinute: 0, window), ["Open"])
        }
        XCTAssertTrue(match([open], atMinute: defaultMinutes - 10, Policy.activeCallNudge).isEmpty)

        let zero = event("Zero", from: -10, to: -10)
        let inverted = event("Inverted", from: -10, to: -20)
        let soonZero = event("SoonZero", from: 2, to: 2)
        for window in [Policy.activeCallNudge, Policy.attendeeLookup] {
            XCTAssertTrue(match([zero, inverted, soonZero], atMinute: 0, window).isEmpty)
        }
    }

    func testDeclinedMeetingsNeverMatchOrBlockTheNextOne() {
        let declined = event("Declined", from: -10, to: 50, declined: true)
        let accepted = event("Accepted", from: -30, to: 30)
        for window in [Policy.activeCallNudge, Policy.attendeeLookup] {
            XCTAssertEqual(match([declined, accepted], atMinute: 0, window), ["Accepted"])
            XCTAssertTrue(match([declined], atMinute: 0, window).isEmpty)
        }
        // A declined meeting right after does not steal the back-to-back handoff.
        let declinedNext = event("DeclinedNext", from: 0, to: 30, declined: true)
        XCTAssertEqual(
            match([event("A", from: -30, to: 0), declinedNext], atMinute: -2, Policy.attendeeLookup),
            ["A"])
    }

    func testAdHocCallDoesNotInheritPastDistantOrAllDayEvents() {
        let candidates = [
            event("Ended", from: -60, to: -30),
            event("Later", from: 30, to: 60),
            event("Offsite", from: -360, to: 1_080, isAllDay: true),
            event("Day-long", from: -360, to: 1_080)
        ]
        XCTAssertTrue(match(candidates, atMinute: 0, Policy.attendeeLookup).isEmpty)
        XCTAssertTrue(match(candidates, atMinute: 0, Policy.activeCallNudge).isEmpty)
    }

    func testWindowClampsNegativeGraces() {
        let window = Policy.Window(leadGrace: -1, trailGrace: -1, handoffGrace: -1)
        XCTAssertEqual(window, Policy.Window(leadGrace: 0, trailGrace: 0, handoffGrace: 0))
        XCTAssertTrue(match([event("A", from: 1, to: 30)], atMinute: 0, window).isEmpty)
    }

    func testRecurringEventLookupSelectsOccurrenceClosestToMeetingAndMatchesCalendarItemID() {
        let first = UpcomingEvent(
            id: "rec-id",
            title: "Weekly 1:1",
            startDate: base.addingTimeInterval(-7 * 86_400),
            attendees: ["Old Guest"],
            endDate: base.addingTimeInterval(-7 * 86_400 + 1800))
        let current = UpcomingEvent(
            id: "rec-id",
            title: "Weekly 1:1",
            startDate: base.addingTimeInterval(120),
            attendees: ["Current Guest"],
            endDate: base.addingTimeInterval(1920))
        let candidates = [
            CalendarAttendeeSource.MatchingOccurrenceCandidate(
                eventIdentifier: "rec-id", calendarItemIdentifier: "item-1", upcoming: first),
            CalendarAttendeeSource.MatchingOccurrenceCandidate(
                eventIdentifier: "rec-id", calendarItemIdentifier: "item-2", upcoming: current),
        ]

        let resolvedByEventID = CalendarAttendeeSource.selectMatchingOccurrence(
            identifier: "rec-id", around: base, from: candidates)
        XCTAssertEqual(resolvedByEventID?.attendees, ["Current Guest"])

        let resolvedByItemID = CalendarAttendeeSource.selectMatchingOccurrence(
            identifier: "item-2", around: base, from: candidates)
        XCTAssertEqual(resolvedByItemID?.attendees, ["Current Guest"])

        // Exact eventIdentifier match wins over a closer calendarItemIdentifier collision.
        let exact = UpcomingEvent(
            id: "shared-id", title: "Exact", startDate: base.addingTimeInterval(600),
            attendees: ["Exact Guest"], endDate: base.addingTimeInterval(2400))
        let itemCollision = UpcomingEvent(
            id: "other-id", title: "Collision", startDate: base.addingTimeInterval(60),
            attendees: ["Wrong Guest"], endDate: base.addingTimeInterval(1860))
        let collisionCandidates = [
            CalendarAttendeeSource.MatchingOccurrenceCandidate(
                eventIdentifier: "other-id", calendarItemIdentifier: "shared-id", upcoming: itemCollision),
            CalendarAttendeeSource.MatchingOccurrenceCandidate(
                eventIdentifier: "shared-id", calendarItemIdentifier: "item-x", upcoming: exact)
        ]
        let preferred = CalendarAttendeeSource.selectMatchingOccurrence(
            identifier: "shared-id", around: base, from: collisionCandidates)
        XCTAssertEqual(preferred?.attendees, ["Exact Guest"])
    }

    func testNearbyEventsFilterDeclinedDeduplicateAndOrderByProximity() {
        let farRecurring = UpcomingEvent(
            id: "ev-close", title: "Standup Far", startDate: base.addingTimeInterval(10 * 3600),
            attendees: ["B"], endDate: base.addingTimeInterval(10 * 3600 + 1800))
        let far = UpcomingEvent(
            id: "ev-far", title: "Far", startDate: base.addingTimeInterval(3600),
            attendees: ["A"], endDate: base.addingTimeInterval(5400))
        let close = UpcomingEvent(
            id: "ev-close", title: "Standup Close", startDate: base.addingTimeInterval(-300),
            attendees: ["B"], endDate: base.addingTimeInterval(1500))
        let declined = UpcomingEvent(
            id: "ev-declined", title: "Declined", startDate: base,
            attendees: ["C"], endDate: base.addingTimeInterval(1800), isDeclinedByUser: true)

        let ordered = CalendarAttendeeSource.orderNearbyEvents([farRecurring, far, close, declined], around: base)
        XCTAssertEqual(ordered.map(\.id), ["ev-close", "ev-far"])
        XCTAssertEqual(ordered.first?.title, "Standup Close", "recurring dedupe must keep the closest occurrence")
    }
}
