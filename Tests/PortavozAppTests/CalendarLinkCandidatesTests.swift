import ApplicationKit
import Foundation
import PortavozCore
import XCTest

@testable import portavoz_app

final class CalendarLinkCandidatesTests: XCTestCase {
    private struct ReadFailure: Error {}
    private static let start = Date(timeIntervalSince1970: 1_790_000_000)

    private func names(
        hasAccess: Bool = true,
        linkedEventID: @escaping @Sendable (MeetingID) async throws -> String?
    ) async -> [[String]] {
        let provider = AppCalendarMeetingNameCandidates(
            hasAccess: { hasAccess },
            linkedEventID: linkedEventID,
            linkedEvent: { id, date in
                let attendees = ["one-to-one": ["Elena"], "focus": []][id]
                return attendees.map { UpcomingEvent(id: id, title: id, startDate: date, attendees: $0) }
            },
            attendeesByEvent: { _ in [["Elena"], ["Carlos", "Sofia"]] })
        return await provider.candidates(for: MeetingID(), around: Self.start).events
    }

    func testTheLinkedEventAnswersAlone() async {
        let linked = await names { _ in "one-to-one" }
        let withoutGuests = await names { _ in "focus" }
        XCTAssertEqual(linked, [["Elena"]])
        XCTAssertEqual(withoutGuests, [], "another event's guests never stand in")
    }

    func testEventsAroundTheStartAnswerWithoutALinkOrOnceTheEventIsGone() async {
        let unlinked = await names { _ in nil }
        let gone = await names { _ in "deleted" }
        XCTAssertEqual(unlinked, [["Elena"], ["Carlos", "Sofia"]])
        XCTAssertEqual(gone, unlinked)
    }

    func testNoAccessOrAnUnreadableLinkNamesNobody() async {
        let denied = await names(hasAccess: false) { _ in "one-to-one" }
        let unreadable = await names { _ in throw ReadFailure() }
        XCTAssertEqual(denied, [])
        XCTAssertEqual(unreadable, [])
    }
}

struct MeetingDetailCalendarFake {
    var link = MeetingDetailCalendarLink()
    var error: (any Error)?
    var linkedEvents: [String?] = []
    var beforeNameSuggestions: (@MainActor () async -> Void)?
}

extension MeetingDetailModelClientFake {
    func meetingDetailCalendarLink(_ meetingID: MeetingID, near date: Date) async -> MeetingDetailCalendarLink {
        calendar.link
    }

    func linkMeetingDetailCalendarEvent(_ eventID: String?, to meetingID: MeetingID) async throws {
        if let error = calendar.error { throw error }
        calendar.linkedEvents.append(eventID)
    }
}

@MainActor
final class MeetingDetailCalendarLinkTests: XCTestCase {
    private let fixture = MeetingDetailModelFixture()
    private let review = UpcomingEvent(id: "review", title: "Review", startDate: .distantPast, attendees: ["Elena"])

    private func suggestion(_ name: String) -> MeetingNameSuggestion {
        MeetingNameSuggestion(label: "S1", name: name, evidence: .calendarCandidate(name))
    }

    private func openModel(_ client: MeetingDetailModelClientFake) async -> MeetingDetailModel {
        client.voiceSuggestionsResult = []
        client.calendar.link = MeetingDetailCalendarLink(eventID: "old", title: "Old", canLink: true)
        client.deterministicNameSuggestionsResult = [suggestion("Carlos")]
        let model = MeetingDetailModel(meetingID: fixture.meeting.id, client: client)
        await model.observe()
        await model.send(.loadVoiceSuggestions)
        return model
    }

    func testLinkingReplacesTheOldEventsNamesAndRenamesNobody() async {
        let client = MeetingDetailModelClientFake(updates: [.core(fixture.unnamedCore)])
        let model = await openModel(client)
        XCTAssertEqual(model.state.calendarLink.link.title, "Old")
        XCTAssertEqual(model.state.nameSuggestions.map(\.name), ["Carlos"])

        client.deterministicNameSuggestionsResult = [suggestion("Elena")]
        _ = await model.linkCalendarEvent(review)
        XCTAssertEqual(model.state.calendarLink.link, .init(eventID: "review", title: "Review", canLink: true))
        XCTAssertEqual(model.state.nameSuggestions.map(\.name), ["Elena"])

        client.deterministicNameSuggestionsResult = []
        _ = await model.linkCalendarEvent(nil)
        XCTAssertNil(model.state.calendarLink.link.eventID)
        XCTAssertTrue(model.state.nameSuggestions.isEmpty)
        XCTAssertEqual(client.calendar.linkedEvents, ["review", nil])
        XCTAssertFalse(client.calls.contains { if case .renameSpeaker = $0 { true } else { false } })
    }

    func testAFailedLinkKeepsTheOldOneAndItsNames() async {
        let client = MeetingDetailModelClientFake(updates: [.core(fixture.unnamedCore)])
        let model = await openModel(client)
        client.calendar.error = CocoaError(.fileWriteUnknown)

        guard case .operationFailed = await model.linkCalendarEvent(review) else {
            return XCTFail("the failure must be shown")
        }
        XCTAssertEqual(model.state.calendarLink.link.eventID, "old")
        XCTAssertFalse(model.state.calendarLink.isUpdating)
        XCTAssertEqual(model.state.nameSuggestions.map(\.name), ["Carlos"])
    }

    func testNamesAskedForBeforeALinkChangeDoNotComeBackAfterIt() async {
        let client = MeetingDetailModelClientFake(updates: [.core(fixture.unnamedCore)])
        let model = await openModel(client)
        client.nameSuggestionsResult = [suggestion("Carlos")]
        client.calendar.beforeNameSuggestions = {
            client.deterministicNameSuggestionsResult = [self.suggestion("Elena")]
            _ = await model.linkCalendarEvent(self.review)
        }

        await model.send(.loadNameSuggestions)

        XCTAssertEqual(model.state.nameSuggestions.map(\.name), ["Elena"])
    }

    func testAReadThatBeganBeforeAnEditIsDropped() async {
        var state = MeetingDetailCalendarLinkState()
        state.linked(to: review)
        state.receive(MeetingDetailCalendarLink(eventID: "old", title: "Old", canLink: true), readAt: 0)
        XCTAssertEqual(state.link.eventID, "review")
    }

    func testDeniedAccessHidesTheControlAndAnswersFillAMissingTitle() async {
        var state = MeetingDetailCalendarLinkState()
        state.receive(MeetingDetailCalendarLink(eventID: "review", canLink: true), readAt: 0)
        state.receiveNearbyEvents([review])
        XCTAssertEqual(state.link.title, "Review")
        state.receiveNearbyEvents(nil)
        XCTAssertFalse(state.link.canLink)
        XCTAssertEqual(state.nearbyEvents, [])
    }
}
