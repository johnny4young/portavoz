import Foundation
import PortavozCore
import StorageKit
import XCTest

final class MeetingStoreCalendarLinkTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_790_000_000)
    private var store: MeetingStore!

    override func setUpWithError() throws {
        store = try MeetingStore.inMemory()
    }

    private func meeting(_ title: String, daysLater: Double = 0) async throws -> Meeting {
        let startedAt = start.addingTimeInterval(daysLater * 86_400)
        let meeting = Meeting(
            title: title, startedAt: startedAt, endedAt: startedAt.addingTimeInterval(600), lifecycleState: .ready)
        try await store.save(meeting)
        return meeting
    }

    private func recordBrief(_ event: String, daysLater: Double, source: Meeting) async throws {
        try await store.recordMeetingBriefSource(
            eventID: event, eventStartAt: start.addingTimeInterval(daysLater * 86_400),
            sourceMeetingID: source.id, at: start)
    }

    private func briefSource(_ event: String, daysLater: Double) async throws -> MeetingID? {
        try await store.meetingBriefLines(for: MeetingBriefLines.Occurrence(
            eventID: event, startAt: start.addingTimeInterval(daysLater * 86_400)))?.sourceMeetingID
    }

    func testALinkCanBeSetChangedAndCleared() async throws {
        let meeting = try await meeting("Sync")
        for event in ["event-1", "event-2", nil] {
            try await store.setCalendarEventID(event, for: meeting.id)
            let stored = try await store.calendarEventID(for: meeting.id)
            XCTAssertEqual(stored, event)
        }
    }

    func testInvalidIdentifiersAndDeletedMeetingsAreRefused() async throws {
        let meeting = try await meeting("Sync")
        try await store.setCalendarEventID("event-1", for: meeting.id)
        for invalid in ["", " ", String(repeating: "x", count: 2_001)] {
            do {
                try await store.setCalendarEventID(invalid, for: meeting.id)
                XCTFail("an invalid identifier must be refused")
            } catch StorageError.invalidPersistedValue {}
        }
        let kept = try await store.calendarEventID(for: meeting.id)
        XCTAssertEqual(kept, "event-1")

        try await store.delete(meeting.id)
        do {
            try await store.setCalendarEventID("event-2", for: meeting.id)
            XCTFail("a deleted meeting must be refused")
        } catch StorageError.meetingNotFound {}
    }

    func testRelinkingForgetsOnlyTheBriefSourcesItChanges() async throws {
        let older = try await meeting("Older", daysLater: -7)
        let relinked = try await meeting("Sync")
        try await store.setCalendarEventID("event-old", for: relinked.id)
        try await recordBrief("event-old", daysLater: 7, source: relinked)
        try await recordBrief("event-new", daysLater: 0, source: older)
        try await recordBrief("event-new", daysLater: 7, source: older)
        try await recordBrief("event-other", daysLater: 7, source: older)
        try await recordBrief("event-related", daysLater: 7, source: relinked)

        try await store.setCalendarEventID("event-old", for: relinked.id)
        let untouched = try await briefSource("event-old", daysLater: 7)
        XCTAssertEqual(untouched, relinked.id, "the same link clears nothing")

        try await store.setCalendarEventID("event-new", for: relinked.id)
        let oldEvent = try await briefSource("event-old", daysLater: 7)
        let ownOccurrence = try await briefSource("event-new", daysLater: 0)
        let nextOccurrence = try await briefSource("event-new", daysLater: 7)
        let otherEvent = try await briefSource("event-other", daysLater: 7)
        XCTAssertNil(oldEvent)
        XCTAssertEqual(ownOccurrence, older.id, "the meeting is not the source of its own occurrence")
        XCTAssertNil(nextOccurrence, "the relinked meeting is now the previous occurrence")
        XCTAssertEqual(otherEvent, older.id)
        let related = try await briefSource("event-related", daysLater: 7)
        XCTAssertEqual(related, relinked.id, "a source chosen by relevance does not depend on the link")
    }

    func testStartingARecordingKeepsTheBriefOfItsEvent() async throws {
        let previous = try await meeting("Older", daysLater: -7)
        try await recordBrief("event-1", daysLater: 0, source: previous)
        let directory = "Audio/sync"
        let recording = Meeting(
            title: "Sync", startedAt: start, audioDirectory: directory, lifecycleState: .recording)
        let asset = AudioAsset.pendingCapture(
            meetingID: recording.id, channel: .microphone,
            relativePath: AudioCapturePath.stagingRelativePath(directory: directory, channel: .microphone), at: start)
        try await store.beginRecording(recording, assets: [asset], calendarEventID: "event-1")

        let linked = try await store.calendarEventID(for: recording.id)
        let brief = try await briefSource("event-1", daysLater: 0)
        XCTAssertEqual(linked, "event-1")
        XCTAssertEqual(brief, previous.id)
    }

    func testRelinkingForgetsSuggestedCalendarNamesAndKeepsTheRest() async throws {
        let meeting = try await meeting("Sync")
        let speakers = ["S1", "S2", "S3"].map { Speaker(meetingID: meeting.id, label: $0) }
        try await store.save(speakers)
        func proposal(
            _ index: Int, _ name: String, _ source: SpeakerNameSource, _ state: SpeakerNameProposalState
        ) -> SpeakerNameProposal {
            SpeakerNameProposal(
                meetingID: meeting.id, speakerID: speakers[index].id, speakerLabel: speakers[index].label,
                name: name, source: source, evidence: nil, state: state, createdAt: start)
        }
        _ = try await store.applyAutomaticSpeakerName(proposal(0, "Ana", .calendar, .applied))
        try await store.replaceSpeakerNameSuggestions(
            [proposal(1, "Carlos", .calendar, .suggested), proposal(2, "Nadia", .transcript, .suggested)],
            for: meeting.id)

        try await store.setCalendarEventID("event-2", for: meeting.id)

        let left = try await store.speakerNameProposals(for: meeting.id)
        XCTAssertEqual(Set(left.map(\.name)), ["Ana", "Nadia"], "an applied name keeps its Undo")

        try await store.replaceSpeakerNameSuggestions(
            [proposal(1, "Carlos", .calendar, .suggested), proposal(2, "Nadia", .transcript, .suggested)],
            for: meeting.id, linkedEventID: "event-1")
        let late = try await store.speakerNameProposals(for: meeting.id)
        XCTAssertEqual(Set(late.map(\.name)), ["Ana", "Nadia"], "names read with the old link arrive too late")
    }
}
