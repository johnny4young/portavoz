import Foundation
import PortavozCore
import XCTest

@testable import ApplicationKit
@testable import StorageKit

final class NameSpeakersBeforeSummaryTests: XCTestCase {
    private static let now = Date(timeIntervalSince1970: 1_784_337_600)
    private static let clearMatch = MeetingVoiceSuggestion(
        speakerLabel: "S1", name: "Ana", distance: 0.2, speechSeconds: 12)

    func testAClearVoiceMatchIsAppliedAndRecordedAsUndoable() async throws {
        let fixture = try await NamingFixture.make(remote: [nil])

        let report = await fixture.naming(voices: VoiceMatchesFake([Self.clearMatch])).execute(fixture.meeting.id)

        let s1Name = try await fixture.name(of: "S1")
        XCTAssertEqual(s1Name, "Ana")
        XCTAssertEqual(report.applied.map(\.source), [.voice])
        let stored = try await fixture.store.speakerNameProposals(for: fixture.meeting.id)
        XCTAssertEqual(stored.map(\.state), [.applied])
        XCTAssertEqual(stored.map(\.source), [.voice])
        XCTAssertEqual(stored.map(\.speakerLabel), ["S1"])
    }

    func testAVoiceMatchBelowTheBarIsNeverApplied() async throws {
        let fixture = try await NamingFixture.make(remote: [nil])
        let weak = MeetingVoiceSuggestion(speakerLabel: "S1", name: "Ana", distance: 0.2, speechSeconds: 4)

        let report = await fixture.naming(voices: VoiceMatchesFake([weak])).execute(fixture.meeting.id)

        let s1Name = try await fixture.name(of: "S1")
        XCTAssertNil(s1Name)
        XCTAssertTrue(report.applied.isEmpty)
    }

    func testTheCalendarNamesTheOnlyUnnamedVoiceFromAOneOnOne() async throws {
        let fixture = try await NamingFixture.make(remote: [nil])

        let report = await fixture.naming(events: [["Ana"]]).execute(fixture.meeting.id)

        let s1Name = try await fixture.name(of: "S1")
        XCTAssertEqual(s1Name, "Ana")
        XCTAssertEqual(report.applied.map(\.source), [.calendar])
        XCTAssertEqual(report.applied.map(\.evidence), ["Ana"])
    }

    func testTheCalendarRuleNeedsOneEventOneInviteeAndOneUnnamedVoice() async throws {
        struct Case {
            let why: String
            let remote: [String?]
            let events: [[String]]
            let owner: String?
            let expected: String?
        }
        let cases = [
            Case(why: "two invitees", remote: [nil], events: [["Ana", "Bruno"]], owner: nil, expected: nil),
            Case(why: "two unnamed voices", remote: [nil, nil], events: [["Ana"]], owner: nil, expected: nil),
            Case(why: "the owner drops out", remote: [nil], events: [["Morgan Lee", "Ana"]],
                 owner: "Morgan Lee", expected: "Ana"),
            Case(why: "only the owner", remote: [nil], events: [["Morgan Lee"]], owner: "Morgan Lee", expected: nil),
            Case(why: "a taken name drops out", remote: [nil, "Bruno"], events: [["Bruno", "Ana"]],
                 owner: nil, expected: "Ana"),
            Case(why: "calendar unavailable or denied", remote: [nil], events: [], owner: nil, expected: nil),
            Case(why: "overlapping bookings", remote: [nil], events: [["Ana"], ["Bruno"]], owner: nil, expected: nil),
        ]
        for testCase in cases {
            let fixture = try await NamingFixture.make(remote: testCase.remote)

            _ = await fixture.naming(events: testCase.events, owner: testCase.owner).execute(fixture.meeting.id)

            let name = try await fixture.name(of: "S1")
            XCTAssertEqual(name, testCase.expected, testCase.why)
        }
    }

    func testANameTheUserSetIsNeverOverwritten() async throws {
        let fixture = try await NamingFixture.make(remote: ["Carla"])

        let report = await fixture.naming(voices: VoiceMatchesFake([Self.clearMatch]), events: [["Ana"]])
            .execute(fixture.meeting.id)

        let s1Name = try await fixture.name(of: "S1")
        XCTAssertEqual(s1Name, "Carla")
        XCTAssertTrue(report.hadNothingToName)
        let stored = try await fixture.store.speakerNameProposals(for: fixture.meeting.id)
        XCTAssertTrue(stored.isEmpty)
    }

    func testARenameMadeWhileMatchingWinsOverTheVoice() async throws {
        let fixture = try await NamingFixture.make(remote: [nil])
        let speaker = try await fixture.speaker("S1")
        // The user names S1 after the pass read the cast but before it writes.
        let voices = VoiceMatchesFake([Self.clearMatch]) {
            var named = speaker
            named.displayName = "Carla"
            try await fixture.store.save([named])
        }

        let report = await fixture.naming(voices: voices).execute(fixture.meeting.id)

        let s1Name = try await fixture.name(of: "S1")
        XCTAssertEqual(s1Name, "Carla")
        XCTAssertEqual(report.skips, [.refused(.voice)])
        XCTAssertTrue(report.applied.isEmpty)
    }

    func testRunningTwiceAppliesOnce() async throws {
        let fixture = try await NamingFixture.make(remote: [nil])
        let naming = fixture.naming(voices: VoiceMatchesFake([Self.clearMatch]), events: [["Ana"]])

        let first = await naming.execute(fixture.meeting.id)
        let second = await naming.execute(fixture.meeting.id)

        XCTAssertEqual(first.applied.count, 1)
        XCTAssertTrue(second.applied.isEmpty)
        XCTAssertTrue(second.hadNothingToName)
        let s1Name = try await fixture.name(of: "S1")
        XCTAssertEqual(s1Name, "Ana")
        let stored = try await fixture.store.speakerNameProposals(for: fixture.meeting.id)
        XCTAssertEqual(stored.map(\.state), [.applied])
    }

    func testAnUndoneNameIsNeverReapplied() async throws {
        let fixture = try await NamingFixture.make(remote: [nil])
        let naming = fixture.naming(voices: VoiceMatchesFake([Self.clearMatch]))
        _ = await naming.execute(fixture.meeting.id)
        let speaker = try await fixture.speaker("S1")
        _ = try await ResolveAutomaticSpeakerName.local(store: fixture.store).execute(.init(
            meetingID: fixture.meeting.id, speakerID: speaker.id, action: .undo))

        let again = await naming.execute(fixture.meeting.id)

        let s1Name = try await fixture.name(of: "S1")
        XCTAssertNil(s1Name)
        XCTAssertEqual(again.skips, [.refused(.voice)])
    }

    func testAnUndoneNameSurvivesReDiarization() async throws {
        let fixture = try await NamingFixture.make(remote: [nil])
        _ = await fixture.naming(voices: VoiceMatchesFake([Self.clearMatch])).execute(fixture.meeting.id)
        let first = try await fixture.speaker("S1")
        _ = try await ResolveAutomaticSpeakerName.local(store: fixture.store).execute(.init(
            meetingID: fixture.meeting.id, speakerID: first.id, action: .undo))
        // Re-diarization mints a new speaker for the same voice.
        try await fixture.store.save([Speaker(meetingID: fixture.meeting.id, label: "S2")])
        let rematch = MeetingVoiceSuggestion(speakerLabel: "S2", name: "Ana", distance: 0.2, speechSeconds: 12)

        let again = await fixture.naming(voices: VoiceMatchesFake([rematch])).execute(fixture.meeting.id)

        let s2Name = try await fixture.name(of: "S2")
        XCTAssertNil(s2Name)
        XCTAssertTrue(again.applied.isEmpty)
    }

    func testAMeetingFromBeforeNamingIsNeverNamedByAResume() async throws {
        let fixture = try await NamingFixture.make(remote: [nil])
        let voices = VoiceMatchesFake([Self.clearMatch])

        // No diarization since naming existed left a marker, as for any older meeting.
        await fixture.naming(voices: voices, events: [["Ana"]]).resumeSpeakerNamingIfPending(fixture.meeting.id)

        let calls = await voices.calls
        XCTAssertEqual(calls, 0)
        let s1Name = try await fixture.name(of: "S1")
        XCTAssertNil(s1Name, "an older meeting gets chips, never an automatic name")
    }

    func testAPassTheGovernorHeldBackStaysOwedForAFewTries() async throws {
        let fixture = try await NamingFixture.make(remote: [nil])
        try await fixture.owePass()
        let clock = AskManualClock()
        let held = VoiceMatchesFake([Self.clearMatch]) { clock.advance(by: .seconds(5)) }
        let naming = fixture.naming(
            voices: held,
            budget: .init(deterministic: .milliseconds(20), model: .seconds(1)),
            clock: clock,
            isDeferred: { $0 == .voice })

        for attempt in 1...NameSpeakersBeforeSummary.maxDeferredPasses {
            let report = await naming.execute(fixture.meeting.id)
            XCTAssertEqual(report.skips, [.deferred(.voice)])
            let owed = try await fixture.store.pendingSpeakerNamingRevision(for: fixture.meeting.id)
            if attempt < NameSpeakersBeforeSummary.maxDeferredPasses {
                XCTAssertNotNil(owed, "a deferred pass is retried by the summary's resume")
            } else {
                XCTAssertNil(owed, "after the last try the pass settles and the rest stay chips")
            }
        }
        let s1Name = try await fixture.name(of: "S1")
        XCTAssertNil(s1Name)
    }

    func testAPassHeldBackByHostPressureStaysOwedUntilTheModelRuns() async throws {
        let fixture = try await NamingFixture.make(
            remote: [nil, nil], lines: ["S1": "Hola, soy Carolina."])
        try await fixture.owePass()
        let pressured = LockedFlag(true)
        let proposer = ProposerFake(.init(label: "S1", name: "Carolina")) {
            if pressured.get() { throw SpeakerNamingDeferral(postCaptureRetryDelay: 60) }
        }
        let naming = fixture.naming(proposer: proposer)

        for _ in 0...NameSpeakersBeforeSummary.maxDeferredPasses {
            let deferral = await naming.resumeSpeakerNamingIfPending(fixture.meeting.id)
            XCTAssertEqual(deferral?.postCaptureRetryDelay, 60)
        }

        pressured.set(false)
        let deferral = await naming.resumeSpeakerNamingIfPending(fixture.meeting.id)
        XCTAssertNil(deferral)
        let stored = try await fixture.store.speakerNameProposals(for: fixture.meeting.id)
        XCTAssertEqual(stored.map(\.name), ["Carolina"])
        let owed = try await fixture.store.pendingSpeakerNamingRevision(for: fixture.meeting.id)
        XCTAssertNil(owed)
    }

    func testAPassThatTimedOutOnItsOwnWorkIsNotRetried() async throws {
        let fixture = try await NamingFixture.make(remote: [nil])
        try await fixture.owePass()
        let clock = AskManualClock()
        let slow = VoiceMatchesFake([Self.clearMatch]) { clock.advance(by: .seconds(5)) }

        let report = await fixture.naming(
            voices: slow, budget: .init(deterministic: .milliseconds(20), model: .seconds(1)), clock: clock
        ).execute(fixture.meeting.id)

        XCTAssertEqual(report.skips, [.timedOut(.voice)])
        let owed = try await fixture.store.pendingSpeakerNamingRevision(for: fixture.meeting.id)
        XCTAssertNil(owed)
    }

    func testModelSuggestionsForWhoRemainsAreStoredButNeverApplied() async throws {
        let fixture = try await NamingFixture.make(
            remote: [nil, nil], lines: ["S1": "Hola, soy Carolina."])
        let proposer = ProposerFake(.init(label: "S1", name: "Carolina"))

        let report = await fixture.naming(events: [["Ana"]], proposer: proposer).execute(fixture.meeting.id)

        let s1Name = try await fixture.name(of: "S1")
        XCTAssertNil(s1Name, "a model guess waits for a tap")
        XCTAssertEqual(report.suggestedCount, 1)
        let stored = try await fixture.store.speakerNameProposals(for: fixture.meeting.id)
        XCTAssertEqual(stored.map(\.state), [.suggested])
        XCTAssertEqual(stored.map(\.source), [.transcript])
        XCTAssertEqual(stored.map(\.evidence), ["Hola, soy Carolina."])
    }

    func testNothingToNameNeverReachesTheGalleryCalendarOrModel() async throws {
        let fixture = try await NamingFixture.make(remote: ["Ana", "Bruno"])
        let voices = VoiceMatchesFake([Self.clearMatch])
        let proposer = ProposerFake(.init(label: "S1", name: "Carolina"))
        let calendar = CalendarFake([["Ana"]])

        let report = await fixture.naming(voices: voices, calendar: calendar, proposer: proposer)
            .execute(fixture.meeting.id)

        XCTAssertTrue(report.hadNothingToName)
        let voiceCalls = await voices.calls
        let modelCalls = await proposer.calls
        let calendarCalls = await calendar.calls
        XCTAssertEqual(voiceCalls + modelCalls + calendarCalls, 0)
    }

    func testALockedGalleryAndASlowModelAreSkippedNotFatal() async throws {
        let fixture = try await NamingFixture.make(remote: [nil, nil])
        let clock = AskManualClock()
        let proposer = ProposerFake(.init(label: "S1", name: "Carolina")) { clock.advance(by: .seconds(60)) }

        let report = await fixture.naming(
            voices: VoiceMatchesFake(failing: true),
            proposer: proposer,
            budget: .init(deterministic: .seconds(5), model: .milliseconds(50)),
            clock: clock
        ).execute(fixture.meeting.id)

        XCTAssertEqual(report.skips, [.failed(.voice), .timedOut(.model)])
        XCTAssertTrue(report.applied.isEmpty)
        let s1Name = try await fixture.name(of: "S1")
        XCTAssertNil(s1Name)
    }

    func testTheVoiceWaitGrowsWithTheVoicesToMatch() async throws {
        let fixture = try await NamingFixture.make(remote: [nil, nil, nil])
        let clock = AskManualClock()
        let slow = VoiceMatchesFake([Self.clearMatch]) { clock.advance(by: .milliseconds(200)) }
        let budget = NameSpeakersBeforeSummary.Budget(
            deterministic: .milliseconds(50), voicePerSpeaker: .milliseconds(150),
            voiceCap: .seconds(1), model: .seconds(1))

        let report = await fixture.naming(voices: slow, budget: budget, clock: clock).execute(fixture.meeting.id)

        XCTAssertEqual(report.applied.map(\.name), ["Ana"], "three voices get 50 + 3 × 150 ms")
        XCTAssertEqual(budget.voice(unnamedVoices: 100), .seconds(1))
    }

    func testSuggestionsLeftOverAreClearedOnceEveryoneIsNamed() async throws {
        let fixture = try await NamingFixture.make(remote: [nil])
        let speaker = try await fixture.speaker("S1")
        try await fixture.store.replaceSpeakerNameSuggestions([SpeakerNameProposal(
            meetingID: fixture.meeting.id, speakerID: speaker.id, speakerLabel: "S1", name: "Carolina",
            source: .transcript, evidence: "Hola", state: .suggested, createdAt: Self.now)],
            for: fixture.meeting.id)

        _ = await fixture.naming(voices: VoiceMatchesFake([Self.clearMatch]), proposer: ProposerFake())
            .execute(fixture.meeting.id)

        let stored = try await fixture.store.speakerNameProposals(for: fixture.meeting.id)
        XCTAssertEqual(stored.map(\.state), [.applied])
    }
}

private struct NamingFixture {
    let store: MeetingStore
    let meeting: Meeting

    static func make(remote names: [String?], lines: [String: String] = [:]) async throws -> Self {
        let store = try MeetingStore.inMemory()
        let meeting = Meeting(title: "Sync", startedAt: Date(timeIntervalSince1970: 1_000), lifecycleState: .ready)
        try await store.save(meeting)
        let me = Speaker(meetingID: meeting.id, label: "Me", isMe: true)
        let remote = names.enumerated().map { index, name in
            Speaker(meetingID: meeting.id, label: "S\(index + 1)", displayName: name)
        }
        try await store.save([me] + remote)
        try await store.save(remote.enumerated().map { index, speaker in
            TranscriptSegment(
                meetingID: meeting.id, speakerID: speaker.id, channel: .system,
                text: lines[speaker.label] ?? "Turno \(index + 1).",
                startTime: Double(index) * 10, endTime: Double(index) * 10 + 8, isFinal: true)
        })
        return Self(store: store, meeting: meeting)
    }

    func naming(
        voices: VoiceMatchesFake? = nil,
        events: [[String]] = [],
        calendar: CalendarFake? = nil,
        proposer: ProposerFake? = nil,
        owner: String? = nil,
        budget: NameSpeakersBeforeSummary.Budget = .standard,
        clock: AskManualClock = AskManualClock(),
        isDeferred: @escaping @Sendable (AutomaticSpeakerNamingReport.Stage) async -> Bool = { _ in false }
    ) -> NameSpeakersBeforeSummary {
        NameSpeakersBeforeSummary(
            library: .local(store: store),
            voices: voices,
            candidates: calendar ?? CalendarFake(events),
            proposer: proposer,
            proposals: store,
            ownerName: { owner },
            budget: budget,
            clock: clock.clock,
            now: { Date(timeIntervalSince1970: 1_784_337_600) },
            isDeferred: isDeferred,
            onReport: { _ in })
    }

    /// The marker a diarization publication leaves for its naming pass.
    func owePass() async throws {
        try await store.database.write { [meeting] db in
            try MeetingStore.markSpeakerNamingPending(
                meeting.id, transcriptRevision: meeting.transcriptRevision, at: meeting.startedAt, in: db)
        }
    }

    func speaker(_ label: String) async throws -> Speaker {
        let detail = try await QueryMeetingLibrary.local(store: store).detail(meeting.id)
        return try XCTUnwrap(detail?.speakers.first { $0.label == label })
    }

    func name(of label: String) async throws -> String? {
        try await speaker(label).displayName
    }
}

private actor VoiceMatchesFake: MeetingVoiceMatching {
    private let matches: [MeetingVoiceSuggestion]
    private let failing: Bool
    private let beforeReturning: (@Sendable () async throws -> Void)?
    private(set) var calls = 0

    init(
        _ matches: [MeetingVoiceSuggestion] = [],
        failing: Bool = false,
        beforeReturning: (@Sendable () async throws -> Void)? = nil
    ) {
        self.matches = matches
        self.failing = failing
        self.beforeReturning = beforeReturning
    }

    func voiceMatches(for meetingID: MeetingID) async throws -> [MeetingVoiceSuggestion] {
        calls += 1
        if failing { throw NamingFakeError.galleryLocked }
        try await beforeReturning?()
        return matches
    }
}

private actor CalendarFake: MeetingNameCandidateProviding {
    private let events: [[String]]
    private(set) var calls = 0

    init(_ events: [[String]]) {
        self.events = events
    }

    func candidates(around date: Date) async -> MeetingNameCandidates {
        calls += 1
        return MeetingNameCandidates(events: events)
    }
}

private actor ProposerFake: MeetingSpeakerNameProposing {
    private let proposals: [MeetingNameProposal]
    private let beforeReturning: (@Sendable () async throws -> Void)?
    private(set) var calls = 0

    init(_ proposals: MeetingNameProposal..., beforeReturning: (@Sendable () async throws -> Void)? = nil) {
        self.proposals = proposals
        self.beforeReturning = beforeReturning
    }

    func proposeNames(
        segments: [TranscriptSegment],
        speakers: [Speaker],
        attendeeCandidates: [String]
    ) async throws -> [MeetingNameProposal] {
        calls += 1
        try await beforeReturning?()
        return proposals
    }
}

private enum NamingFakeError: Error {
    case galleryLocked
}
