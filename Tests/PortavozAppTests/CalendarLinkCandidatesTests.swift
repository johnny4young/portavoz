import ApplicationKit
import Foundation
import IntegrationsKit
import PortavozCore
import StorageKit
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
            attendeesByEvent: { _ in MeetingNameCandidates(events: [["Elena"], ["Carlos", "Sofia"]]) })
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

    /// The name applied without a tap and the one offered as a chip for one
    /// unnamed voice, in a meeting linked to the event "linked".
    private func names(
        fromLinkedCopies copies: [CalendarAttendeeSource.Copy]
    ) async throws -> (applied: String?, offered: [String]) {
        let store = try MeetingStore.inMemory()
        let meeting = Meeting(
            title: "Sync", startedAt: Self.start, endedAt: Self.start.addingTimeInterval(600), lifecycleState: .ready)
        try await store.save(meeting)
        try await store.save([Speaker(meetingID: meeting.id, label: "S1")])
        try await store.setCalendarEventID("linked", for: meeting.id)
        let provider = AppCalendarMeetingNameCandidates(
            hasAccess: { true },
            linkedEventID: { try await store.calendarEventID(for: $0) },
            linkedEvent: { CalendarAttendeeSource.linkedEvent($0, in: copies, near: $1) },
            attendeesByEvent: { _ in MeetingNameCandidates(events: []) })
        let chips = try await SuggestMeetingSpeakerNames(
            library: .local(store: store), candidates: provider, proposer: NobodyProposer())
            .execute(.init(meetingID: meeting.id, allowsModel: false))
        _ = await NameSpeakersBeforeSummary(
            library: .local(store: store), voices: nil, candidates: provider, proposer: nil,
            proposals: store, ownerName: { "Morgan Lee" })
            .execute(meeting.id)
        let applied = try await store.detail(meeting.id)?.speakers.first?.displayName
        return (applied, chips.map(\.name))
    }

    func testAGroupSyncedToThreeCalendarsNeverNamesAGuestByItself() async throws {
        func copy(
            _ id: String, _ guests: [String], _ invite: String, certain: Bool = true
        ) -> CalendarAttendeeSource.Copy {
            (UpcomingEvent(
                id: id, title: "Sync", startDate: Self.start, attendees: guests,
                endDate: Self.start.addingTimeInterval(1_800), guestsAreCertain: certain), invite)
        }
        let agreeing = try await names(fromLinkedCopies: [
            copy("linked", ["Ana"], "1"), copy("b", ["ana"], "2"), copy("c", [], "3"),
        ])
        XCTAssertEqual(agreeing.applied, "Ana", "a real one-to-one is still named")

        let disagreeing = try await names(fromLinkedCopies: [
            copy("linked", ["Ana"], "1"), copy("b", ["Ana"], "2"), copy("c", ["Ana", "Luis"], "3"),
        ])
        XCTAssertNil(disagreeing.applied, "one copy knows a guest the others omit")
        XCTAssertEqual(disagreeing.offered, ["Ana"])

        let partial = try await names(fromLinkedCopies: [
            copy("linked", ["Ana"], "1"), copy("b", [], "2", certain: false), copy("c", ["Ana"], "3"),
        ])
        XCTAssertNil(partial.applied, "one copy shows a guest without a name")
        XCTAssertEqual(partial.offered, ["Ana"])

        let sharedInvite = try await names(fromLinkedCopies: [
            copy("linked", ["Ana"], "1"), copy("b", ["Ana", "Luis"], "1"), copy("c", ["Ana"], "2"),
        ])
        XCTAssertNil(sharedInvite.applied)
        XCTAssertEqual(sharedInvite.offered, [], "the invite itself names two guests")
    }
}

private struct NobodyProposer: MeetingSpeakerNameProposing {
    func proposeNames(
        segments: [TranscriptSegment], speakers: [Speaker], attendeeCandidates: [String]
    ) async throws -> [MeetingNameProposal] { [] }
}

struct MeetingDetailCalendarFake {
    var link = MeetingDetailCalendarLink()
    var error: (any Error)?
    var readError: (any Error)?
    var linkedEvents: [String?] = []
    var beforeNameSuggestions: (@MainActor () async -> Void)?
    var beforeStoredNames: (@MainActor () async -> Void)?
    var beforeCalendarNames: (@MainActor () async -> Void)?
    var beforeMetadata: (@MainActor () async -> Void)?
}

extension MeetingDetailModelClientFake {
    func meetingDetailCalendarLink(
        _ meetingID: MeetingID, near date: Date
    ) async throws -> MeetingDetailCalendarLink {
        if let error = calendar.readError { throw error }
        return calendar.link
    }

    func meetingDetailSpeakerNameProposals(_ meetingID: MeetingID) async throws -> [SpeakerNameProposal] {
        let stored = speakerNameProposalsResult
        await calendar.beforeStoredNames?()
        return stored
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

    private func openModel(
        _ client: MeetingDetailModelClientFake, voice: [MeetingVoiceSuggestion] = []
    ) async -> MeetingDetailModel {
        client.voiceSuggestionsResult = voice
        client.calendar.link = MeetingDetailCalendarLink(eventID: "old", title: "Old", canLink: true)
        client.deterministicNameSuggestionsResult = [suggestion("Carlos")]
        let model = MeetingDetailModel(meetingID: fixture.meeting.id, client: client)
        await model.observe()
        await MeetingDetailCoordinator.loadPresentationSuggestions(into: model)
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

    func testRejectingTheOldEventsGuestStillOffersTheNewOne() async {
        for undoesFirst in [true, false] {
            let client = MeetingDetailModelClientFake(updates: [.core(fixture.core)])
            client.speakerNameProposalsResult = [fixture.proposal(name: "Ana", source: .calendar, state: .applied)]
            let model = await openModel(client)
            client.deterministicNameSuggestionsResult = [suggestion("Ana")]
            XCTAssertEqual(model.state.automaticNames.map(\.name), ["Ana"])
            let undo = {
                _ = await model.send(.undoAutomaticName(self.fixture.speaker.id))
                client.speakerNameProposalsResult = []
            }
            let link = {
                client.deterministicNameSuggestionsResult = [self.suggestion("Elena")]
                _ = await model.linkCalendarEvent(self.review)
            }
            if undoesFirst {
                await undo()
                XCTAssertTrue(model.state.nameSuggestions.isEmpty, "the undone name is not offered again")
                client.updates = [.core(fixture.unnamedCore)]
                await model.observe()
                await link()
            } else {
                await link()
                await undo()
            }
            XCTAssertEqual(model.state.nameSuggestions.map(\.name), ["Elena"], "undo first: \(undoesFirst)")
        }
    }

    func testADismissedGuestStaysAwayAfterALinkChangeAndTheNextOneIsOffered() async {
        let client = MeetingDetailModelClientFake(updates: [.core(fixture.unnamedCore)])
        let model = await openModel(client)
        await model.dismissNameSuggestion(label: "S1")
        XCTAssertEqual(client.declinedProposals.map(\.name), ["Carlos"], "the rejection outlives the open meeting")
        XCTAssertEqual(client.declinedProposals.map(\.speakerID), [fixture.speaker.id])
        _ = await model.linkCalendarEvent(nil)
        XCTAssertTrue(model.state.nameSuggestions.isEmpty, "the same guest was already rejected")

        client.deterministicNameSuggestionsResult = [suggestion("Elena")]
        _ = await model.linkCalendarEvent(review)
        XCTAssertEqual(model.state.nameSuggestions.map(\.name), ["Elena"])
    }

    func testARefusedNameFromAnotherSourceDoesNotSilenceTheLinkedEventsGuest() async {
        enum Refusal: CaseIterable { case transcriptChip, voiceChip, undoneVoiceName }
        for refusal in Refusal.allCases {
            let client = MeetingDetailModelClientFake(updates: [
                .core(refusal == .undoneVoiceName ? fixture.core : fixture.unnamedCore),
            ])
            client.nameSuggestionsResult = [
                MeetingNameSuggestion(label: "S1", name: "Ana", evidence: .transcript("Gracias, Ana.")),
            ]
            if refusal == .undoneVoiceName {
                client.speakerNameProposalsResult = [fixture.proposal(name: "Ana", source: .voice, state: .applied)]
            }
            let model = await openModel(client, voice: refusal == .voiceChip ? [
                MeetingVoiceSuggestion(speakerLabel: "S1", name: "Ana", distance: 0.2, speechSeconds: 12),
            ] : [])
            switch refusal {
            case .transcriptChip:
                await model.send(.loadNameSuggestions)
                XCTAssertEqual(model.state.nameSuggestions.map(\.name), ["Ana"])
                await model.dismissNameSuggestion(label: "S1")
            case .voiceChip:
                XCTAssertEqual(model.state.voiceSuggestions.map(\.name), ["Ana"])
                await model.dismissVoiceSuggestion(speakerLabel: "S1")
                XCTAssertEqual(client.declinedProposals.map(\.name), ["Ana"], "a later pass must not apply it")
                XCTAssertEqual(client.declinedProposals.map(\.speakerID), [fixture.speaker.id])
                await model.send(.loadNameSuggestions)
                XCTAssertTrue(model.state.nameSuggestions.isEmpty, "asking again does not bring it back")
            case .undoneVoiceName:
                _ = await model.send(.undoAutomaticName(fixture.speaker.id))
                client.speakerNameProposalsResult = []
                client.updates = [.core(fixture.unnamedCore)]
                await model.observe()
            }

            client.deterministicNameSuggestionsResult = [suggestion("Ana")]
            _ = await model.linkCalendarEvent(nil)
            XCTAssertTrue(model.state.nameSuggestions.isEmpty, "\(refusal): the refused name stays away")

            client.deterministicNameSuggestionsResult = [suggestion("Elena")]
            _ = await model.linkCalendarEvent(review)
            XCTAssertEqual(model.state.nameSuggestions.map(\.name), ["Elena"], "\(refusal)")
        }
    }

    private func core(_ lifecycle: MeetingLifecycleState) -> MeetingReviewCore {
        var meeting = fixture.meeting
        meeting.lifecycleState = lifecycle
        return MeetingReviewCore(meeting: meeting, speakers: [fixture.unnamedSpeaker], segments: [fixture.segment])
    }

    func testAMeetingThatNeedsAttentionStillGetsTheNewEventsGuest() async {
        let client = MeetingDetailModelClientFake(updates: [.core(core(.needsAttention))])
        let model = await openModel(client)
        XCTAssertEqual(model.state.nameSuggestions.map(\.name), ["Carlos"])

        client.deterministicNameSuggestionsResult = [suggestion("Elena")]
        _ = await model.linkCalendarEvent(review)
        XCTAssertEqual(model.state.nameSuggestions.map(\.name), ["Elena"])
    }

    func testALinkChangedWhileProcessingOffersItsGuestOnceItEnds() async {
        let client = MeetingDetailModelClientFake(updates: [.core(fixture.unnamedCore)])
        let model = await openModel(client)
        client.updates = [.core(core(.processing))]
        await model.observe()
        client.deterministicNameSuggestionsResult = [suggestion("Elena")]
        _ = await model.linkCalendarEvent(review)
        XCTAssertTrue(model.state.nameSuggestions.isEmpty, "the cast may still change")

        client.updates = [.core(fixture.unnamedCore)]
        await model.observe()
        await model.send(.loadVoiceSuggestions)
        XCTAssertEqual(model.state.nameSuggestions.map(\.name), ["Elena"])
    }

    func testAMergeThatAdoptsALinkReplacesTheNamesShown() async {
        let client = MeetingDetailModelClientFake(updates: [.core(fixture.unnamedCore)])
        let model = await openModel(client)
        client.meetingMergeResult = MeetingMergeResult(
            targetMeetingID: fixture.meeting.id, sourceMeetingID: MeetingID(), offsetSeconds: 60,
            mergedAudioDuration: nil, newAudioDirectory: nil, copiedSegmentCount: 0, copiedContextItemCount: 0,
            copiedCompanionCardCount: 0, newTranscriptRevision: 1)
        client.calendar.link = MeetingDetailCalendarLink(eventID: "review", title: "Review", canLink: true)
        client.deterministicNameSuggestionsResult = [suggestion("Elena")]

        _ = await model.mergeWithMeeting(MeetingID())

        XCTAssertEqual(model.state.calendarLink.link.eventID, "review")
        XCTAssertEqual(model.state.nameSuggestions.map(\.name), ["Elena"])
    }

    func testStoredNamesReadBeforeALinkChangeDoNotComeBackAfterIt() async {
        let client = MeetingDetailModelClientFake(updates: [.core(fixture.unnamedCore)])
        let model = await openModel(client)
        client.deterministicNameSuggestionsResult = []
        client.speakerNameProposalsResult = [fixture.proposal(name: "Carlos", source: .calendar, state: .suggested)]
        client.calendar.beforeStoredNames = {
            client.calendar.beforeStoredNames = nil
            _ = await model.linkCalendarEvent(self.review)
            client.speakerNameProposalsResult = []
        }

        await model.send(.loadVoiceSuggestions)

        XCTAssertTrue(model.state.nameSuggestions.isEmpty, "the new event has nobody to offer")
    }

    func testCalendarNamesReadBeforeASecondLinkChangeAreReadAgain() async {
        let client = MeetingDetailModelClientFake(updates: [.core(fixture.unnamedCore)])
        let model = await openModel(client)
        client.nameSuggestionsResult = []
        client.calendar.beforeNameSuggestions = {
            _ = await model.linkCalendarEvent(self.review)
            client.calendar.beforeCalendarNames = {
                client.calendar.beforeCalendarNames = nil
                client.deterministicNameSuggestionsResult = []
                _ = await model.linkCalendarEvent(nil)
            }
        }

        await model.send(.loadNameSuggestions)

        XCTAssertTrue(model.state.nameSuggestions.isEmpty, "the first event's guest does not come back")
    }

    func testPickingTheLinkedEventAgainKeepsItsSuggestions() async {
        let client = MeetingDetailModelClientFake(updates: [.core(fixture.unnamedCore)])
        let model = await openModel(client)
        client.deterministicNameSuggestionsResult = []
        _ = await model.linkCalendarEvent(
            UpcomingEvent(id: "old", title: "Old", startDate: .distantPast, attendees: []))
        XCTAssertEqual(model.state.nameSuggestions.map(\.name), ["Carlos"])
        XCTAssertTrue(client.calendar.linkedEvents.isEmpty)
    }

    func testTheLinkShowsWhileTheMetadataSuggestionsAreStillWritten() async {
        let client = MeetingDetailModelClientFake(updates: [
            .core(fixture.unnamedCore), .summary(fixture.summary), .companionCards([]),
            .privacyReceipt(fixture.receipt), .processingJobs([]), .notes(MeetingReviewNotes()),
            .commitmentReviewStates([]), .translations([]),
        ])
        client.calendar.link = MeetingDetailCalendarLink(eventID: "old", title: "Old", canLink: true)
        let model = MeetingDetailModel(meetingID: fixture.meeting.id, client: client)
        await model.observe()
        var metadataReads = 0
        var shown: String?
        client.calendar.beforeMetadata = {
            metadataReads += 1
            for _ in 0..<1_000 where shown == nil {
                try? await Task.sleep(for: .milliseconds(1))
                shown = model.state.calendarLink.link.title
            }
        }
        await MeetingDetailCoordinator.loadPresentationSuggestions(into: model)
        XCTAssertEqual(metadataReads, 1)
        XCTAssertEqual(shown, "Old")
    }

    func testAFailedLinkReadKeepsTheLinkShown() async {
        let client = MeetingDetailModelClientFake(updates: [.core(fixture.unnamedCore)])
        let model = await openModel(client)
        client.calendar.readError = CancellationError()
        await model.loadCalendarLink()
        XCTAssertEqual(model.state.calendarLink.link.eventID, "old")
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
