import ApplicationKit
import Foundation
import PortavozCore
import StorageKit
import XCTest

final class SpeakerNameProposalTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_784_337_600)

    func testReplacingSuggestionsNeverDisplacesAnAppliedOrDeclinedName() async throws {
        let fixture = try await ProposalFixture.make(summary: nil)
        let (s1, s2, s3) = (fixture.speakers[0], fixture.speakers[1], fixture.speakers[2])
        try await fixture.store.saveAutomaticSpeakerName(proposal(s1, "Ana", .voice, .applied))
        try await fixture.store.replaceSpeakerNameSuggestions(
            [proposal(s2, "Bruno", .transcript, .suggested)], for: fixture.meetingID)
        try await fixture.store.declineSpeakerNameProposal(meetingID: fixture.meetingID, speakerID: s2.id)

        try await fixture.store.replaceSpeakerNameSuggestions([
            proposal(s1, "Carla", .transcript, .suggested),
            proposal(s2, "bruno", .transcript, .suggested),
            proposal(s3, "Diego", .transcript, .suggested),
        ], for: fixture.meetingID)

        let stored = try await fixture.store.speakerNameProposals(for: fixture.meetingID)
            .sorted { $0.speakerLabel < $1.speakerLabel }
        XCTAssertEqual(stored.map(\.name), ["Ana", "Bruno", "Diego"])
        XCTAssertEqual(stored.map(\.state), [.applied, .declined, .suggested])
    }

    func testOnlyDeterministicEvidenceCanBeStoredAsApplied() async throws {
        let fixture = try await ProposalFixture.make(summary: nil)

        do {
            try await fixture.store.saveAutomaticSpeakerName(
                proposal(fixture.speakers[0], "Ana", .transcript, .applied))
            XCTFail("a model guess is never applied without a tap")
        } catch {}
        let stored = try await fixture.store.speakerNameProposals(for: fixture.meetingID)
        XCTAssertTrue(stored.isEmpty)
    }

    func testStoredProposalsGoStaleWhenTheCastChanges() async throws {
        let fixture = try await ProposalFixture.make(summary: nil)
        var (s1, s2, s3) = (fixture.speakers[0], fixture.speakers[1], fixture.speakers[2])
        let applied = proposal(s1, "Ana", .voice, .applied)
        let suggestions = [
            proposal(s2, "Bruno", .transcript, .suggested),
            proposal(s3, "Diego", .transcript, .suggested),
        ]
        s1.displayName = "Ana"
        XCTAssertEqual(SpeakerNameProposalPolicy.applied([applied], speakers: [s1]).count, 1)
        XCTAssertEqual(SpeakerNameProposalPolicy.suggested(suggestions, speakers: [s1, s2, s3]).count, 2)

        s1.displayName = "Anabel"
        s2.displayName = "Bruno"
        s3.label = "S7"
        XCTAssertTrue(SpeakerNameProposalPolicy.applied([applied], speakers: [s1]).isEmpty, "a manual rename retires Undo")
        XCTAssertTrue(
            SpeakerNameProposalPolicy.suggested(suggestions, speakers: [s1, s2, s3]).isEmpty,
            "a named or relabeled speaker drops its suggestion")
        XCTAssertTrue(
            SpeakerNameProposalPolicy.suggested(suggestions, speakers: [s1]).isEmpty,
            "a speaker no longer in the cast drops its suggestion")
        s2.displayName = nil
        let taken = Speaker(meetingID: fixture.meetingID, label: "S9", displayName: "BRUNO")
        XCTAssertTrue(
            SpeakerNameProposalPolicy.suggested(suggestions, speakers: [s2, taken]).isEmpty,
            "a name someone else now carries is not suggested")
    }

    func testATombstonedMeetingHasNoProposals() async throws {
        let fixture = try await ProposalFixture.make(summary: nil)
        try await fixture.store.saveAutomaticSpeakerName(proposal(fixture.speakers[0], "Ana", .calendar, .applied))

        try await fixture.store.delete(fixture.meetingID)

        let stored = try await fixture.store.speakerNameProposals(for: fixture.meetingID)
        XCTAssertTrue(stored.isEmpty)
    }

    func testUndoRestoresTheLabelInTheTranscriptAndTheSummary() async throws {
        let fixture = try await ProposalFixture.make(summary: "S1 opened the budget review.")
        let s1 = fixture.speakers[0]
        _ = try await RenameMeetingSpeaker.local(store: fixture.store).execute(.init(
            meetingID: fixture.meetingID, speakerID: s1.id, expectedLabel: "S1",
            expectedDisplayName: nil, newName: "Ana", ownerName: nil))
        try await fixture.store.saveAutomaticSpeakerName(proposal(s1, "Ana", .calendar, .applied))
        let named = try await fixture.summary()
        XCTAssertEqual(named, "Ana opened the budget review.")

        let outcome = try await ResolveAutomaticSpeakerName.local(store: fixture.store).execute(.init(
            meetingID: fixture.meetingID, speakerID: s1.id, action: .undo))

        guard case .updated = outcome else { return XCTFail("\(outcome)") }
        let undone = try await fixture.detail()
        XCTAssertNil(undone.speakers.first { $0.id == s1.id }?.displayName)
        XCTAssertEqual(undone.summary?.markdown, "S1 opened the budget review.")
        let stored = try await fixture.store.speakerNameProposals(for: fixture.meetingID)
        XCTAssertEqual(stored.map(\.state), [.declined])
    }

    func testKeepRetiresTheUndoAndLeavesTheName() async throws {
        let fixture = try await ProposalFixture.make(summary: nil)
        let s1 = fixture.speakers[0]
        _ = try await RenameMeetingSpeaker.local(store: fixture.store).execute(.init(
            meetingID: fixture.meetingID, speakerID: s1.id, expectedLabel: "S1",
            expectedDisplayName: nil, newName: "Ana", ownerName: nil))
        try await fixture.store.saveAutomaticSpeakerName(proposal(s1, "Ana", .voice, .applied))

        let outcome = try await ResolveAutomaticSpeakerName.local(store: fixture.store).execute(.init(
            meetingID: fixture.meetingID, speakerID: s1.id, action: .keep))

        XCTAssertEqual(outcome, .unchanged)
        let kept = try await fixture.detail()
        XCTAssertEqual(kept.speakers.first { $0.id == s1.id }?.displayName, "Ana")
        let stored = try await fixture.store.speakerNameProposals(for: fixture.meetingID)
        XCTAssertTrue(stored.isEmpty)
    }

    func testUndoNeverClearsANameTheUserSetAfterwards() async throws {
        let fixture = try await ProposalFixture.make(summary: nil)
        var s1 = fixture.speakers[0]
        try await fixture.store.saveAutomaticSpeakerName(proposal(s1, "Ana", .voice, .applied))
        s1.displayName = "Carla"
        try await fixture.store.save([s1])

        do {
            _ = try await ResolveAutomaticSpeakerName.local(store: fixture.store).execute(.init(
                meetingID: fixture.meetingID, speakerID: s1.id, action: .undo))
            XCTFail("a stale Undo must not clear Carla")
        } catch {
            XCTAssertEqual(error as? ResolveAutomaticSpeakerNameError, .speakerChanged)
        }
        let current = try await fixture.detail()
        XCTAssertEqual(current.speakers.first { $0.id == s1.id }?.displayName, "Carla")
        let stored = try await fixture.store.speakerNameProposals(for: fixture.meetingID)
        XCTAssertTrue(stored.isEmpty)
    }

    private func proposal(
        _ speaker: Speaker,
        _ name: String,
        _ source: SpeakerNameSource,
        _ state: SpeakerNameProposalState
    ) -> SpeakerNameProposal {
        SpeakerNameProposal(
            meetingID: speaker.meetingID, speakerID: speaker.id, speakerLabel: speaker.label,
            name: name, source: source, evidence: name, state: state, createdAt: now)
    }
}

private struct ProposalFixture {
    let store: MeetingStore
    let meetingID: MeetingID
    /// Unnamed S1, S2 and S3.
    let speakers: [Speaker]

    static func make(summary: String?) async throws -> Self {
        let store = try MeetingStore.inMemory()
        let meeting = Meeting(title: "Budget", startedAt: Date(timeIntervalSince1970: 1_000))
        try await store.save(meeting)
        let speakers = (1...3).map { Speaker(meetingID: meeting.id, label: "S\($0)") }
        try await store.save([Speaker(meetingID: meeting.id, label: "Me", isMe: true)] + speakers)
        if let summary {
            try await store.saveSummary(SummaryDraft(
                meetingID: meeting.id, recipeID: Recipe.general.id, language: "en",
                markdown: summary, actionItems: []))
        }
        return Self(store: store, meetingID: meeting.id, speakers: speakers)
    }

    func detail() async throws -> MeetingLibraryDetail {
        let detail = try await QueryMeetingLibrary.local(store: store).detail(meetingID)
        return try XCTUnwrap(detail)
    }

    func summary() async throws -> String? {
        try await detail().summary?.markdown
    }
}
