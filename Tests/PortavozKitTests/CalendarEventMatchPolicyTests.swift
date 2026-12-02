import Foundation
import PortavozCore
import XCTest

final class CalendarEventMatchPolicyTests: XCTestCase {
    private let base = Date(timeIntervalSince1970: 1_790_000_000)

    func testBackToBackMeetingsNeverLeakPreviousAttendeesIntoCurrentCall() {
        let previous = CalendarEventMatchPolicy.Candidate(
            startDate: base.addingTimeInterval(-30 * 60),
            endDate: base,
            value: "Alice")
        let current = CalendarEventMatchPolicy.Candidate(
            startDate: base,
            endDate: base.addingTimeInterval(30 * 60),
            value: "Bob")

        // At exact handoff (10:30:00) and one minute in (10:31:00), only Bob matches.
        XCTAssertEqual(
            CalendarEventMatchPolicy.matchingValues(in: [previous, current], at: base),
            ["Bob"])
        XCTAssertEqual(
            CalendarEventMatchPolicy.matchingValues(
                in: [previous, current],
                at: base.addingTimeInterval(60)),
            ["Bob"])
    }

    func testAdHocCallDoesNotInheritPastOrDistantFutureMeetings() {
        let endedTenMinutesAgo = CalendarEventMatchPolicy.Candidate(
            startDate: base.addingTimeInterval(-40 * 60),
            endDate: base.addingTimeInterval(-10 * 60),
            value: "Alice")
        let startsInEightMinutes = CalendarEventMatchPolicy.Candidate(
            startDate: base.addingTimeInterval(8 * 60),
            endDate: base.addingTimeInterval(38 * 60),
            value: "Bob")
        let allDay = CalendarEventMatchPolicy.Candidate(
            startDate: base.addingTimeInterval(-6 * 3_600),
            endDate: base.addingTimeInterval(18 * 3_600),
            isAllDay: true,
            value: "Team Offsite")

        XCTAssertTrue(CalendarEventMatchPolicy.matchingValues(
            in: [endedTenMinutesAgo, startsInEightMinutes, allDay],
            at: base
        ).isEmpty)
    }

    func testEarlyJoinWithinLeadGraceMatchesSoonestUpcomingEvent() {
        let soon = CalendarEventMatchPolicy.Candidate(
            startDate: base.addingTimeInterval(4 * 60),
            endDate: base.addingTimeInterval(34 * 60),
            value: "Carlos")
        let later = CalendarEventMatchPolicy.Candidate(
            startDate: base.addingTimeInterval(5 * 60),
            endDate: base.addingTimeInterval(35 * 60),
            value: "Diana")

        XCTAssertEqual(
            CalendarEventMatchPolicy.matchingValues(in: [later, soon], at: base),
            ["Carlos"])
    }

    func testLateWrapUpMatchesOnlyWithinShortTrailGrace() {
        let justEnded = CalendarEventMatchPolicy.Candidate(
            startDate: base.addingTimeInterval(-31 * 60),
            endDate: base.addingTimeInterval(-60),
            value: "Elena")

        XCTAssertEqual(
            CalendarEventMatchPolicy.matchingValues(in: [justEnded], at: base),
            ["Elena"])
        XCTAssertTrue(CalendarEventMatchPolicy.matchingValues(
            in: [justEnded],
            at: base,
            trailGrace: 0
        ).isEmpty)
    }
}
