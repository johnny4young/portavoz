import ApplicationKit
import Foundation
import PortavozCore
import StorageKit
import XCTest

final class SpeakerNameProposalTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_784_337_600)

    func testReplacingSuggestionsNeverDisplacesAnAppliedName() async throws {
        let fixture = try await ProposalFixture.make(summary: nil)
        let (s1, s3) = (fixture.speakers[0], fixture.speakers[2])
        try await apply(proposal(s1, "Ana", .voice, .applied), in: fixture)

        try await fixture.store.replaceSpeakerNameSuggestions([
            proposal(s1, "Carla", .transcript, .suggested),
            proposal(s3, "Diego", .transcript, .suggested),
        ], for: fixture.meetingID)

        let stored = try await fixture.store.speakerNameProposals(for: fixture.meetingID)
            .sorted { $0.speakerLabel < $1.speakerLabel }
        XCTAssertEqual(stored.map(\.name), ["Ana", "Diego"])
        XCTAssertEqual(stored.map(\.state), [.applied, .suggested])
    }

    func testADismissedNameIsNeverSuggestedAgainInTheMeeting() async throws {
        let fixture = try await ProposalFixture.make(summary: nil)
        let (s2, s3) = (fixture.speakers[1], fixture.speakers[2])
        try await fixture.store.replaceSpeakerNameSuggestions(
            [proposal(s2, "Bruno", .transcript, .suggested)], for: fixture.meetingID)
        try await fixture.store.declineSpeakerNameProposal(proposal(s2, "Bruno", .transcript, .suggested))

        // A later pass first offers S2 someone else, then Bruno again, for any voice.
        try await fixture.store.replaceSpeakerNameSuggestions(
            [proposal(s2, "Carla", .transcript, .suggested)], for: fixture.meetingID)
        try await fixture.store.replaceSpeakerNameSuggestions([
            proposal(s2, "bruno", .transcript, .suggested),
            proposal(s3, "BRUNO", .calendar, .suggested),
        ], for: fixture.meetingID)

        let stored = try await fixture.store.speakerNameProposals(for: fixture.meetingID)
        XCTAssertTrue(stored.isEmpty, "\(stored.map(\.name))")
        let declined = try await fixture.store.declinedSpeakerNames(for: fixture.meetingID)
        XCTAssertEqual(declined, ["Bruno"])
    }

    func testANameOfferedWithoutARowIsDeclinedAndLeavesTheRowOfAnotherName() async throws {
        let fixture = try await ProposalFixture.make(summary: nil)
        let (s2, s3) = (fixture.speakers[1], fixture.speakers[2])
        try await fixture.store.replaceSpeakerNameSuggestions(
            [proposal(s2, "Carla", .transcript, .suggested)], for: fixture.meetingID)

        try await fixture.store.declineSpeakerNameProposal(proposal(s2, "Bruno", .calendar, .suggested))
        try await fixture.store.declineSpeakerNameProposal(proposal(s3, "Diego", .calendar, .suggested))

        let declined = try await fixture.store.declinedSpeakerNames(for: fixture.meetingID)
        XCTAssertEqual(Set(declined), ["Bruno", "Diego"])
        let stored = try await fixture.store.speakerNameProposals(for: fixture.meetingID)
        XCTAssertEqual(stored.map(\.name), ["Carla"])
        let applied = try await fixture.store.applyAutomaticSpeakerName(proposal(s2, "Bruno", .calendar, .applied))
        guard case .declined = applied else { return XCTFail("a later naming pass applied it: \(applied)") }
    }

    func testAnUndoneNameIsDeclinedForEveryVoiceInTheMeeting() async throws {
        let fixture = try await ProposalFixture.make(summary: nil)
        let s1 = fixture.speakers[0]
        try await apply(proposal(s1, "Ana", .voice, .applied), in: fixture)
        _ = try await fixture.store.undoAutomaticSpeakerName(meetingID: fixture.meetingID, speakerID: s1.id)
        // Re-diarization mints a new identity for the same voice.
        let rediarized = Speaker(meetingID: fixture.meetingID, label: "S4")
        try await fixture.store.save([rediarized])

        let write = try await fixture.store.applyAutomaticSpeakerName(proposal(rediarized, "ana", .voice, .applied))

        guard case .declined = write else { return XCTFail("\(write)") }
        let current = try await fixture.detail()
        XCTAssertNil(current.speakers.first { $0.id == rediarized.id }?.displayName)
    }

    func testANameAndItsUndoAreWrittenTogetherOrNotAtAll() async throws {
        let fixture = try await ProposalFixture.make(summary: nil)
        let s1 = fixture.speakers[0]
        let unstorable = String(repeating: "a", count: 201)

        do {
            _ = try await fixture.store.applyAutomaticSpeakerName(proposal(s1, unstorable, .voice, .applied))
            XCTFail("the Undo record rejects the name")
        } catch {}

        let current = try await fixture.detail()
        XCTAssertNil(current.speakers.first { $0.id == s1.id }?.displayName, "no name lands without its Undo")
    }

    func testAnAutomaticNameNeverClaimsANameTheUserAlreadySet() async throws {
        let fixture = try await ProposalFixture.make(summary: nil)
        var s1 = fixture.speakers[0]
        s1.displayName = "Ana"
        try await fixture.store.save([s1])

        let write = try await fixture.store.applyAutomaticSpeakerName(proposal(s1, "Ana", .voice, .applied))

        guard case .refused = write else { return XCTFail("\(write)") }
        let stored = try await fixture.store.speakerNameProposals(for: fixture.meetingID)
        XCTAssertTrue(stored.isEmpty, "a user name offers no Undo")
    }

    func testOnlyDeterministicEvidenceCanBeStoredAsApplied() async throws {
        let fixture = try await ProposalFixture.make(summary: nil)

        do {
            _ = try await fixture.store.applyAutomaticSpeakerName(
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
        try await apply(proposal(fixture.speakers[0], "Ana", .calendar, .applied), in: fixture)

        try await fixture.store.delete(fixture.meetingID)

        let stored = try await fixture.store.speakerNameProposals(for: fixture.meetingID)
        XCTAssertTrue(stored.isEmpty)
    }

    func testUndoRestoresTheLabelInTheTranscriptAndTheSummary() async throws {
        let fixture = try await ProposalFixture.make(summary: "S1 opened the budget review.")
        let s1 = fixture.speakers[0]
        try await apply(proposal(s1, "Ana", .calendar, .applied), in: fixture)
        _ = try await ApplySpeakerRenameToSummary(store: fixture.store)
            .execute(meetingID: fixture.meetingID, from: "S1", to: "Ana")
        let named = try await fixture.summary()
        XCTAssertEqual(named, "Ana opened the budget review.")

        let outcome = try await ResolveAutomaticSpeakerName.local(store: fixture.store).execute(.init(
            meetingID: fixture.meetingID, speakerID: s1.id, action: .undo))

        guard case .updated = outcome else { return XCTFail("\(outcome)") }
        let undone = try await fixture.detail()
        XCTAssertNil(undone.speakers.first { $0.id == s1.id }?.displayName)
        XCTAssertEqual(undone.summary?.markdown, "S1 opened the budget review.")
        let stored = try await fixture.store.speakerNameProposals(for: fixture.meetingID)
        XCTAssertTrue(stored.isEmpty)
        let declined = try await fixture.store.declinedSpeakerNames(for: fixture.meetingID)
        XCTAssertEqual(declined, ["Ana"])
    }

    func testUndoCarriesTheLabelIntoTheSummaryInItsOwnTransaction() async throws {
        let fixture = try await ProposalFixture.make(summary: "Ana opened the budget review.")
        let s1 = fixture.speakers[0]
        try await apply(proposal(s1, "Ana", .voice, .applied), in: fixture)

        // A separate summary write that never lands must not be what Undo relies on.
        let outcome = try await ResolveAutomaticSpeakerName(
            library: .local(store: fixture.store), proposals: fixture.store
        ).execute(.init(meetingID: fixture.meetingID, speakerID: s1.id, action: .undo))

        guard case .updated = outcome else { return XCTFail("\(outcome)") }
        let undone = try await fixture.detail()
        XCTAssertNil(undone.speakers.first { $0.id == s1.id }?.displayName)
        XCTAssertEqual(undone.summary?.markdown, "S1 opened the budget review.")
    }

    func testUndoReplacesTheNameNextToAnyWordButAKnownLongerName() async throws {
        let fixture = try await ProposalFixture.make(
            summary: "Según Ana, thanks Ana. Email Ana the deck. Ana PR #12. Ana Lucía agreed.")
        let (s1, s2) = (fixture.speakers[0], fixture.speakers[1])
        var other = s2
        other.displayName = "Ana Lucía"
        try await fixture.store.save([other])
        try await apply(proposal(s1, "Ana", .voice, .applied), in: fixture)

        // No regeneration here, so the summary text is rewritten around the longer name.
        let outcome = try await ResolveAutomaticSpeakerName.local(store: fixture.store).execute(.init(
            meetingID: fixture.meetingID, speakerID: s1.id, action: .undo))

        guard case .updated = outcome else { return XCTFail("\(outcome)") }
        let undone = try await fixture.summary()
        XCTAssertEqual(undone, "Según S1, thanks S1. Email S1 the deck. S1 PR #12. Ana Lucía agreed.")
    }

    func testUndoingANameInsideAnotherNameRewritesAtomicallyAndRequeuesSummary() async throws {
        let cases: [(other: String?, invitees: [String], original: String, expected: String)] = [
            ("Ana María", [], "Ana María and María agreed.", "Ana María and S1 agreed."),
            (nil, ["María López"], "María López and María agreed.", "María López and S1 agreed."),
        ]
        for testCase in cases {
            let fixture = try await ProposalFixture.make(summary: testCase.original)
            let (s1, s2) = (fixture.speakers[0], fixture.speakers[1])
            if let other = testCase.other {
                var named = s2
                named.displayName = other
                try await fixture.store.save([named])
            }
            try await apply(proposal(s1, "María", .calendar, .applied), in: fixture)
            let regeneration = RegenerationFake()

            let outcome = try await ResolveAutomaticSpeakerName(
                library: .local(store: fixture.store), proposals: fixture.store,
                candidates: InviteesFake(names: testCase.invitees), regeneration: regeneration
            ).execute(.init(meetingID: fixture.meetingID, speakerID: s1.id, action: .undo))

            XCTAssertEqual(outcome, .regenerating, "\(testCase.invitees)")
            let requeued = await regeneration.meetings
            XCTAssertEqual(requeued, [fixture.meetingID])
            let detail = try await fixture.detail()
            XCTAssertNil(detail.speakers.first { $0.id == s1.id }?.displayName)
            XCTAssertEqual(
                detail.summary?.markdown,
                testCase.expected,
                "undone name is removed atomically before replacement summary runs while sparing the longer name")
            let declined = try await fixture.store.declinedSpeakerNames(for: fixture.meetingID)
            XCTAssertEqual(declined, ["María"])
        }
    }

    func testUndoingANameInsideAnotherNameStillCleansSummaryWhenRequeueFailsOrDeclines() async throws {
        for mode in [RegenerationFake.Mode.declines, .throwsError] {
            let fixture = try await ProposalFixture.make(summary: "María López and María agreed.")
            let s1 = fixture.speakers[0]
            try await apply(proposal(s1, "María", .calendar, .applied), in: fixture)
            let regeneration = RegenerationFake(mode: mode)

            let outcome = try await ResolveAutomaticSpeakerName(
                library: .local(store: fixture.store), proposals: fixture.store,
                candidates: InviteesFake(names: ["María López"]), regeneration: regeneration
            ).execute(.init(meetingID: fixture.meetingID, speakerID: s1.id, action: .undo))

            let requeued = await regeneration.meetings
            XCTAssertEqual(requeued, [fixture.meetingID])
            guard case .updated = outcome else {
                XCTFail("expected .updated, got \(outcome)")
                continue
            }
            let detail = try await fixture.detail()
            XCTAssertNil(detail.speakers.first { $0.id == s1.id }?.displayName)
            XCTAssertEqual(detail.summary?.markdown, "María López and S1 agreed.")
            let declined = try await fixture.store.declinedSpeakerNames(for: fixture.meetingID)
            XCTAssertEqual(declined, ["María"])
        }
    }

    func testUndoRequeuesWhenTheSummarySpellsTheNameAnotherWay() async throws {
        let original = "Maria agreed. María López left."
        for (mode, expected) in [
            (RegenerationFake.Mode.queues, SpeakerRenameSummaryOutcome.regenerating),
            (.declines, .unchanged),
            (.throwsError, .failed),
        ] {
            let fixture = try await ProposalFixture.make(summary: original)
            let s1 = fixture.speakers[0]
            try await apply(proposal(s1, "María", .calendar, .applied), in: fixture)
            let regeneration = RegenerationFake(mode: mode)

            let outcome = try await ResolveAutomaticSpeakerName(
                library: .local(store: fixture.store), proposals: fixture.store,
                candidates: InviteesFake(names: ["María López"]), regeneration: regeneration
            ).execute(.init(meetingID: fixture.meetingID, speakerID: s1.id, action: .undo))

            XCTAssertEqual(outcome, expected, "\(mode)")
            let requeued = await regeneration.meetings
            XCTAssertEqual(requeued, [fixture.meetingID], "\(mode)")
            let summary = try await fixture.summary()
            XCTAssertEqual(summary, original)
        }
    }

    func testKeepRetiresTheUndoAndLeavesTheName() async throws {
        let fixture = try await ProposalFixture.make(summary: nil)
        let s1 = fixture.speakers[0]
        try await apply(proposal(s1, "Ana", .voice, .applied), in: fixture)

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
        try await apply(proposal(s1, "Ana", .voice, .applied), in: fixture)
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

    func testDiacriticMismatchSparesLongerNameAndScalarBoundsAndRecordingGuardHold() async throws {
        let fixture = try await ProposalFixture.make(summary: "María López and María agreed.")
        let s1 = fixture.speakers[0]
        try await apply(proposal(s1, "María", .calendar, .applied), in: fixture)

        // Calendar candidate without accents still spares accented prose in fallback rewrite.
        let outcome = try await ResolveAutomaticSpeakerName(
            library: .local(store: fixture.store), proposals: fixture.store,
            candidates: InviteesFake(names: ["Maria Lopez"])
        ).execute(.init(meetingID: fixture.meetingID, speakerID: s1.id, action: .undo))
        guard case .updated = outcome else { return XCTFail("\(outcome)") }
        let rewritten = try await fixture.summary()
        XCTAssertEqual(rewritten, "María López and S1 agreed.")

        // Multi-scalar emoji evidence > 2000 Unicode scalars truncates cleanly instead of failing CHECK.
        let emojiEvidence = String(repeating: "👩‍💻", count: 1_000)
        let s2 = fixture.speakers[1]
        try await fixture.store.replaceSpeakerNameSuggestions([
            SpeakerNameProposal(
                meetingID: fixture.meetingID, speakerID: s2.id, speakerLabel: s2.label,
                name: "Diego", source: .transcript, evidence: emojiEvidence,
                state: .suggested, createdAt: now),
        ], for: fixture.meetingID)
        let stored = try await fixture.store.speakerNameProposals(for: fixture.meetingID)
        XCTAssertEqual(stored.map(\.name), ["Diego"])
        XCTAssertTrue(
            SpeakerNameProposalPolicy.suggested(stored, speakers: fixture.speakers, ownerName: "diego").isEmpty,
            "an owner name configured after capture is filtered from suggestions")

        // Recording meetings reject requeueSummaryJob just like enqueueProcessingJobs.
        let recording = Meeting(title: "Live", startedAt: now, lifecycleState: .recording)
        try await fixture.store.save(recording)
        do {
            _ = try await fixture.store.requeueSummaryJob(
                for: recording.id,
                request: ProcessingJobRequest(kind: .summary, inputFingerprint: "live-summary"),
                at: now)
            XCTFail("a recording meeting must not admit a summary job")
        } catch StorageError.invalidProcessingJob {}
    }

    private func apply(_ proposal: SpeakerNameProposal, in fixture: ProposalFixture) async throws {
        let write = try await fixture.store.applyAutomaticSpeakerName(proposal)
        guard case .applied = write else { return XCTFail("\(write)") }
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

private actor RegenerationFake: SummaryRegenerationQueueing {
    enum Mode {
        case queues
        case declines
        case throwsError
    }

    private struct FakeError: Error {}

    private let mode: Mode
    private(set) var meetings: [MeetingID] = []

    init(mode: Mode = .queues) {
        self.mode = mode
    }

    func requeueSummary(for meetingID: MeetingID) throws -> Bool {
        meetings.append(meetingID)
        switch mode {
        case .queues:
            return true
        case .declines:
            return false
        case .throwsError:
            throw FakeError()
        }
    }
}

private struct InviteesFake: MeetingNameCandidateProviding {
    let names: [String]

    func candidates(for meetingID: MeetingID, around date: Date) async -> MeetingNameCandidates {
        MeetingNameCandidates(events: names.isEmpty ? [] : [names])
    }
}
