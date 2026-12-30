import EventKit
import Foundation
import PortavozCore
import XCTest

@testable import IntegrationsKit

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

    func testASeriesResolvesToItsOccurrenceNearestTheRecording() {
        func occurrence(_ id: String, hours: Double, guest: String) -> UpcomingEvent {
            UpcomingEvent(
                id: id, title: id, startDate: base.addingTimeInterval(hours * 3_600), attendees: [guest])
        }
        let copies: [CalendarAttendeeSource.Copy] = [
            occurrence("standup", hours: -8, guest: "Morning"),
            occurrence("review", hours: 1, guest: "Ana"),
            occurrence("standup", hours: 0.1, guest: "Evening"),
        ].map { ($0, "invite-" + $0.id) }
        XCTAssertEqual(CalendarAttendeeSource.pickerEvents(copies, near: base).map(\.id), ["standup", "review"])
        let linked = CalendarAttendeeSource.linkedEvent("standup", in: copies, near: base)
        XCTAssertEqual(linked?.attendees, ["Evening"], "another day's guests share the invite, not the slot")
        XCTAssertNil(CalendarAttendeeSource.linkedEvent("gone", in: copies, near: base))
    }

    private func copy(
        _ id: String, _ guests: [String], invite: String? = nil, title: String = "1:1",
        platform: MeetingPlatform? = nil, declined: Bool = false
    ) -> CalendarAttendeeSource.Copy {
        (UpcomingEvent(
            id: id, title: title, startDate: base, attendees: guests,
            endDate: base.addingTimeInterval(1_800), platform: platform, isDeclinedByUser: declined), invite)
    }

    func testALinkedCopyWithoutGuestsTakesThoseOfItsSyncedCopies() {
        func guests(_ copies: CalendarAttendeeSource.Copy...) -> [String]? {
            CalendarAttendeeSource.linkedEvent("linked", in: copies, near: base)?.attendees
        }
        let bare = copy("linked", [], platform: .googleMeet)
        XCTAssertEqual(guests(bare, copy("other", ["Ana"])), ["Ana"])
        XCTAssertEqual(
            guests(copy("linked", [], invite: "1", title: "Busy"), copy("other", ["Ana"], invite: "1")), ["Ana"])
        XCTAssertEqual(
            guests(copy("linked", ["Ana"], invite: "1"), copy("other", ["Ana", "Luis"], invite: "1")),
            ["Ana", "Luis"], "a copy that omits a guest does not make a one-to-one")
        XCTAssertEqual(guests(bare, copy("other", [])), [])
    }

    func testALinkedCopyNeverTakesTheGuestsOfAnotherMeeting() {
        func guests(_ copies: CalendarAttendeeSource.Copy...) -> [String]? {
            CalendarAttendeeSource.linkedEvent("linked", in: copies, near: base)?.attendees
        }
        XCTAssertEqual(guests(copy("linked", []), copy("other", ["Ana"], title: "Review")), [])
        XCTAssertEqual(guests(copy("linked", ["Ana"], invite: "1"), copy("other", ["Luis"], invite: "2")), ["Ana"])
        XCTAssertEqual(
            guests(copy("linked", []), copy("a", ["Ana"], invite: "1"), copy("b", ["Luis"], invite: "2")), [],
            "two meetings could claim the slot")
        XCTAssertEqual(guests(copy("linked", []), copy("other", ["Ana"], declined: true)), [])
        XCTAssertEqual(guests(copy("linked", ["Ana"], declined: true)), ["Ana"], "the linked copy itself still counts")
        XCTAssertEqual(
            guests(copy("a", ["Ana"], invite: "1"), copy("linked", [], invite: "2"), copy("b", ["Luis"], invite: "2")),
            ["Luis"])
    }

    func testCopiesThatDisagreeLeaveTheGuestListOpen() {
        func isOpen(_ copies: CalendarAttendeeSource.Copy...) -> Bool? {
            CalendarAttendeeSource.linkedEvent("linked", in: copies, near: base)?.mayHaveMoreGuests
        }
        let linked = copy("linked", ["Ana"], invite: "1")
        XCTAssertEqual(isOpen(linked, copy("b", ["ANA"], invite: "2"), copy("c", [], invite: "3")), false)
        XCTAssertEqual(isOpen(linked, copy("b", ["Luis"], invite: "2", title: "Review")), false, "another meeting")
        XCTAssertEqual(isOpen(linked, copy("b", ["Ana", "Luis"], invite: "2")), true)
        XCTAssertEqual(isOpen(linked, copy("b", ["Ana", "Luis"], invite: "2", declined: true)), true)
        XCTAssertEqual(
            isOpen(
                linked, copy("c", ["Ana", "Luis"], invite: "2", title: "Busy"),
                copy("b", ["Ana"], invite: "2", title: "Hold")),
            true, "tied to the linked copy only through a third one")
    }

    func testAnUnlinkedMeetingReadsItsOtherCopiesBeforeItCountsAsAOneToOne() {
        func matched(_ copies: CalendarAttendeeSource.Copy...) -> CalendarAttendeeSource.MatchedGuests {
            CalendarAttendeeSource.matchedGuests([copies[0]], among: copies)
        }
        let one = copy("a", ["Ana"], invite: "1")
        let longer: CalendarAttendeeSource.Copy = (UpcomingEvent(
            id: "b", title: "1:1", startDate: base, attendees: ["Ana", "Luis"],
            endDate: base.addingTimeInterval(3_600)), "1")
        XCTAssertEqual(matched(one), .init(events: [["Ana"]], mayHaveMoreGuests: false))
        XCTAssertEqual(matched(one, longer), .init(events: [["Ana"]], mayHaveMoreGuests: true))
    }

    func testAGuestWithoutANameStillCounts() {
        struct Participant: CalendarParticipant {
            var name: String?
            var isCurrentUser = false
            var participantType = EKParticipantType.person
        }
        let ana = Participant(name: "Ana"), user = Participant(name: "user@example.com", isCurrentUser: true)
        let alone = CalendarAttendeeSource.guests(
            among: [ana, user, Participant(name: "Room 4", participantType: .room)])
        XCTAssertEqual(alone.names, ["Ana"])
        XCTAssertFalse(alone.hasUnnamed)
        for guest in [
            Participant(name: "luis@example.com"), Participant(name: nil),
            Participant(name: "Design team", participantType: .group),
        ] {
            let group = CalendarAttendeeSource.guests(among: [ana, user, guest])
            XCTAssertEqual(group.names, ["Ana"])
            XCTAssertTrue(group.hasUnnamed)
        }
    }

    func testThePickerListsASyncedMeetingOnce() {
        let copies = [
            copy("guests", ["Ana"]), copy("link", [], platform: .googleMeet),
            copy("review", ["Luis"], title: "Review"),
        ]
        XCTAssertEqual(CalendarAttendeeSource.pickerEvents(copies, near: base).map(\.id), ["link", "review"])
        XCTAssertEqual(
            CalendarAttendeeSource.pickerEvents(copies, near: base, linkedID: "guests").map(\.id),
            ["guests", "review"], "the linked copy stands for its meeting, so its row is marked")
    }
}
