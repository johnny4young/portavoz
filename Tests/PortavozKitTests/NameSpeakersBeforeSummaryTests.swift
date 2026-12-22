import DiarizationKit
import EventKit
import Foundation
import IntegrationsKit
import IntelligenceKit
import PortavozCore
import TranscriptionKit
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

    func testMergingVoicesBeforeTheSummaryRunsKeepsItAndReadsThemAsOne() async throws {
        let fixture = try await NamingFixture.make(remote: [nil, nil])
        let provider = RecordingSummaryProvider(providerID: "spy")
        let worker = fixture.worker(provider)
        let queued = try await worker.requeueSummary(for: fixture.meeting.id)
        XCTAssertTrue(queued)

        try await fixture.merge("S2", into: "S1")
        _ = await worker.execute(.init(owner: "worker"))

        let jobs = try await fixture.store.postCaptureSummaryJobs(fixture.meeting.id)
        XCTAssertEqual(jobs.filter { $0.state == .succeeded }.count, 1)
        XCTAssertEqual(
            jobs.filter { $0.state == .cancelled }.map(\.errorCode), [MeetingStore.summarySpeakersChangedCode])
        let s1 = try await fixture.speaker("S1")
        let requests = await provider.requests()
        XCTAssertEqual(requests.map { $0.segments.map(\.speakerID) }, [[s1.id, s1.id]])
    }

    func testATaskBelongsToTheVoiceThatStillSpeaksAfterAMerge() async throws {
        for (silent, owner, isLinked) in [("Ana", "Ana", true), ("Bob", "Bob", false)] {
            let fixture = try await NamingFixture.make(remote: ["Ana", silent])
            let provider = RecordingSummaryProvider(providerID: "spy")
            let worker = fixture.worker(provider)
            let lines = try await fixture.lines()
            let s1 = try await fixture.speaker("S1")
            _ = try await fixture.store.appendTranscriptCorrection(TranscriptCorrectionEvent(
                meetingID: fixture.meeting.id, baseTranscriptRevision: fixture.meeting.transcriptRevision,
                targetSegmentIDs: [try XCTUnwrap(lines.last).id], kind: .changeSpeaker(s1.id),
                sourceDeviceID: UUID(), createdAt: Self.now))
            _ = try await worker.requeueSummary(for: fixture.meeting.id)

            _ = await worker.execute(.init(owner: "worker"))

            let requests = await provider.requests()
            let draft = StructuredSummary(
                overview: "Turno.", sections: [], actionItems: [.init(text: "Send the report", owner: owner)]
            ).draft(for: try XCTUnwrap(requests.first))
            XCTAssertEqual(draft.actionItems.map(\.ownerSpeakerID), [isLinked ? s1.id : nil], silent)
        }
    }

    /// An edited line cancels the first summary for good, as on every release; an Undo
    /// queues another, and merging voices must not end that one too.
    func testMergingVoicesKeepsASummaryQueuedAfterAnEditedLineCancelledTheFirst() async throws {
        let fixture = try await NamingFixture.make(remote: ["Ana", "Bob"])
        let provider = EditingSummaryProvider()
        let worker = fixture.worker(provider)
        _ = try await worker.requeueSummary(for: fixture.meeting.id)
        try await fixture.correct(line: 0, .replaceText(text: "Turno 1, corregido.", language: nil))
        _ = try await worker.requeueSummary(for: fixture.meeting.id)

        try await fixture.merge("S2", into: "S1")
        _ = await worker.execute(.init(owner: "worker"))

        let requests = await provider.requests
        XCTAssertEqual(requests.map { $0.speakers.map(\.label) }, [["Me", "S1"]])
        let summary = try await fixture.store.summary(fixture.meeting.id)
        XCTAssertNotNil(summary)
    }

    func testReassigningLinesWhileTheSummaryIsWrittenNeverEndsWithoutOne() async throws {
        for edits in [3, 4] {
            let fixture = try await NamingFixture.make(remote: ["Ana", "Bob", "Bob", "Bob", "Bob"])
            let s1 = try await fixture.speaker("S1").id
            let provider = EditingSummaryProvider { generation, _ in
                guard generation <= edits else { return }
                try await fixture.correct(line: generation, .changeSpeaker(s1))
            }
            let worker = fixture.worker(provider)
            _ = try await worker.requeueSummary(for: fixture.meeting.id)

            _ = await worker.execute(.init(owner: "worker"))

            let requests = await provider.requests
            XCTAssertEqual(requests.count, edits + 1)
            let source = try await fixture.summaryCorrectionSource()
            let current = try await fixture.correctionRevision()
            XCTAssertEqual(source, .revision(current), "\(edits) edits")
            let undone = try await worker.requeueSummary(for: fixture.meeting.id)
            XCTAssertTrue(undone, "an Undo still queues a summary after \(edits) edits")
        }
    }

    func testNamesThatKeepChangingStillStopAskingForSummariesOfACorrectedMeeting() async throws {
        let fixture = try await NamingFixture.make(remote: ["Ana", "Bob"])
        let store = fixture.store
        let s1 = try await fixture.speaker("S1")
        try await fixture.correct(line: 1, .changeSpeaker(s1.id))
        let provider = EditingSummaryProvider { generation, _ in
            var renamed = s1
            renamed.displayName = "Ana \(generation)"
            try await store.save([renamed])
        }
        let worker = fixture.worker(provider)
        _ = try await worker.requeueSummary(for: fixture.meeting.id)

        _ = await worker.execute(.init(owner: "worker"))

        let requests = await provider.requests
        XCTAssertEqual(requests.count, MeetingStore.maxSummaryNameReadmissions)
        let jobs = try await store.postCaptureSummaryJobs(fixture.meeting.id)
        XCTAssertTrue(jobs.allSatisfy { $0.state == .cancelled })
    }

    func testEachCorrectionStartsTheReadmissionCountOverOnce() async throws {
        let fixture = try await NamingFixture.make(remote: ["Ana", "Bob"])
        let s1 = try await fixture.speaker("S1").id
        func admitted(_ round: String) async throws -> Int {
            var count = 0
            for index in 0 ... MeetingStore.maxSummaryNameReadmissions {
                let job = try await fixture.store.requeueSummaryJob(
                    for: fixture.meeting.id,
                    request: ProcessingJobRequest(kind: .summary, inputFingerprint: "summary:\(round)-\(index)"))
                count += job == nil ? 0 : 1
            }
            return count
        }

        let first = try await admitted("first")
        try await fixture.correct(line: 1, .changeSpeaker(s1))
        let second = try await admitted("second")

        XCTAssertEqual([first, second], [3, 3])
    }

    func testATaskIsMatchedAgainWhenItsVoicesMergeWhileTheSummaryIsWritten() async throws {
        for (owner, isLinked) in [("Ana", true), ("S2", false)] {
            let fixture = try await NamingFixture.make(remote: ["Ana", "Ana"])
            let s1 = try await fixture.speaker("S1").id
            let provider = EditingSummaryProvider(taskOwner: owner) { generation, _ in
                if generation == 1 { try await fixture.merge("S2", into: "S1") }
            }
            let worker = fixture.worker(provider)
            _ = try await worker.requeueSummary(for: fixture.meeting.id)

            _ = await worker.execute(.init(owner: "worker"))

            let summary = try await fixture.store.summary(fixture.meeting.id)
            XCTAssertEqual(summary?.draft.actionItems.map(\.ownerSpeakerID), [isLinked ? s1 : nil], owner)
            let jobs = try await fixture.store.postCaptureSummaryJobs(fixture.meeting.id)
            XCTAssertEqual(jobs.map(\.state), [.succeeded])
        }
    }

    func testAMeetingWithEveryLineHiddenAsksForNoSummary() async throws {
        let fixture = try await NamingFixture.make(remote: ["Ana", "Bruno"])
        let provider = RecordingSummaryProvider(providerID: "spy")
        let worker = fixture.worker(provider)
        _ = try await fixture.store.appendTranscriptCorrections(try await fixture.lines().map { line in
            TranscriptCorrectionEvent(
                meetingID: fixture.meeting.id, baseTranscriptRevision: fixture.meeting.transcriptRevision,
                targetSegmentIDs: [line.id], kind: .suppress, sourceDeviceID: UUID(), createdAt: Self.now)
        })

        let queued = try await worker.requeueSummary(for: fixture.meeting.id)
        _ = await worker.execute(.init(owner: "worker"))

        XCTAssertFalse(queued)
        let requests = await provider.requests()
        XCTAssertTrue(requests.isEmpty)
    }

    /// Both halves of one split voice match Bruno; the half merged away is the closer one.
    func testAMergedVoiceTakesNoRememberedNameFromTheVoiceItJoined() async throws {
        for (autoNames, expected) in [(true, "Bruno"), (false, nil)] as [(Bool, String?)] {
            let fixture = try await NamingFixture.make(remote: [nil, nil])
            let s1 = try await fixture.speaker("S1")
            try await fixture.store.save([TranscriptSegment(
                meetingID: fixture.meeting.id, speakerID: s1.id, channel: .system, text: "Turno 3.",
                startTime: 30, endTime: 38, isFinal: true)])
            try await fixture.merge("S2", into: "S1")
            let memory = ManageMeetingVoiceMemory(
                library: .local(store: fixture.store), memory: OneRememberedVoice(name: "Bruno"),
                extractor: TwoCloseVoices())

            _ = await fixture.naming(voices: memory, autoNames: autoNames, events: [["Ana"]])
                .execute(fixture.meeting.id)

            let name = try await fixture.name(of: "S1")
            XCTAssertEqual(name, expected, "voice naming on: \(autoNames)")
        }
    }

    func testAMergedVoiceIsNeitherNamedNorCounted() async throws {
        let fixture = try await NamingFixture.make(remote: [nil, nil])
        try await fixture.merge("S2", into: "S1")
        let calendar = CalendarFake([["Ana"]])

        let suggested = try await SuggestMeetingSpeakerNames(
            library: .local(store: fixture.store), candidates: calendar, proposer: ProposerFake()
        ).execute(.init(meetingID: fixture.meeting.id, allowsModel: false))
        _ = await fixture.naming(calendar: calendar).execute(fixture.meeting.id)

        XCTAssertEqual(suggested.map(\.label), ["S1"])
        let names = [try await fixture.name(of: "S1"), try await fixture.name(of: "S2")]
        XCTAssertEqual(names, ["Ana", nil])
    }

    /// Every invite shape that ever read as a 1:1 by mistake, or stopped reading as
    /// one, from the calendar's entries to the name.
    func testOnlyTheNumberOfGuestsProvesAOneOnOne() async throws {
        typealias Guest = CalendarAttendeeGroups.Guest
        struct Case {
            let why: String
            let copies: [CalendarAttendeeGroups.Event]
            /// The name the user chose, and the Mac account's.
            var owner = "Morgan Lee"
            var account = "Morgan Lee"
            let guests: Int
            /// What a single unnamed voice is called.
            let name: String?
        }
        func guest(_ name: String?, _ mail: String?, _ type: EKParticipantType = .person) -> Guest? {
            Guest(address: mail.map { $0.contains("@") ? "mailto:\($0)" : $0 }, name: name, type: type)
        }
        func event(_ id: String?, _ guests: Guest?..., organizer: Guest? = nil) -> CalendarAttendeeGroups.Event {
            .init(
                externalID: id, start: Date(timeIntervalSince1970: 1_000), end: Date(timeIntervalSince1970: 2_800),
                attendees: guests.compactMap(\.self), organizer: organizer)
        }
        let me = Guest(address: "mailto:me@home.example", name: "Morgan Lee", type: .person, isCurrentUser: true)
        let work = Guest(address: "mailto:me@work.example", name: nil, type: .person, isCurrentUser: true)
        let ana = guest("Ana", "ana@a.example")
        let bob = guest("Bob", "bob@a.example")
        let bareBob = guest(nil, "bob@a.example")
        /// What EventKit gives everyone invited by name alone.
        let noMail = "invalid:nomail"
        let meByName = Guest(address: noMail, name: "Morgan Lee", type: .person, isCurrentUser: true)

        /// Exactly one other person, whom the calendar names Ana.
        func oneOnOne(_ why: String, _ copies: CalendarAttendeeGroups.Event...) -> Case {
            Case(why: why, copies: copies, guests: 1, name: "Ana")
        }
        /// More people than one voice, whatever their names look like.
        func group(_ why: String, _ guests: Int = 2, _ copies: CalendarAttendeeGroups.Event...) -> Case {
            Case(why: why, copies: copies, guests: guests, name: nil)
        }
        /// What the short name fits when no calendar marks the user.
        func unmarked(
            _ why: String, owner: String, account: String = "John Young", guests: Int, name: String?,
            _ copies: CalendarAttendeeGroups.Event...
        ) -> Case {
            Case(why: why, copies: copies, owner: owner, account: account, guests: guests, name: name)
        }
        let johnYoung = guest("John Young", "jy@a.example")
        let cases = [
            oneOnOne("one invitee", event("a", me, ana)),
            oneOnOne("the user isn't on the invite", event("a", ana)),
            oneOnOne("a room and a projector", event(
                "a", me, ana, guest("Room", "r@a.example", .room), guest("TV", "tv@a.example", .resource))),
            oneOnOne("the same invite in two calendars", event("a", me, ana), event("a", me, ana)),
            oneOnOne("two copies that share no identifier", event("a", me, ana), event("b", me, ana)),
            oneOnOne("each calendar marks its own address", event("a", me, guest(nil, "me@work.example"), ana),
                     event("a", guest("Morgan", "me@home.example"), work, ana)),
            oneOnOne("only one copy names her", event("a", me, guest(nil, "ANA@a.example", .unknown)),
                     event("a", me, ana)),
            oneOnOne("the user organizes", event("a", ana, organizer: me)),
            oneOnOne("the invitee organizes", event("a", me, organizer: ana)),
            oneOnOne("the invitee organizes under a principal", event("a", me, ana, organizer: guest("Ana", "/4/", .unknown))),
            oneOnOne("the user organizes under a principal", event(
                "a", me, ana, organizer: guest("Morgan Lee", "/1/", .unknown))),
            oneOnOne("a shared calendar organizes", event(
                "a", me, ana, organizer: guest("Team", "x@group.calendar.google.com"))),
            oneOnOne("everyone is invited by name alone", event("a", meByName, guest("Ana", noMail))),
            oneOnOne("no calendar marks the user", event("a", guest("morgan  lee", "me@home.example"), ana)),

            group("no event", 0),
            group("only the user", 0, event("a", me)),
            group("the only guest has no name", 1, event("a", me, bareBob)),
            group("the only guest shares the user's first name", 1, event("a", me, guest("Morgan Diaz", "m@a.example"))),

            group("a group call", 2, event("a", me, ana, bob)),
            group("a guest shares the user's first name", 2, event("a", me, ana, guest("Morgan Diaz", "m@a.example"))),
            group("a guest has the user's full name", 2, event("a", me, ana, guest("Morgan Lee", "m@a.example"))),
            group("two guests have it and nobody is marked", 3, event(
                "a", ana, guest("Morgan Lee", "m@a.example"), guest("Morgan Lee", "m@b.example"))),
            group("a guest is named like a glossary entry", 2, event("a", me, ana, guest("Acme", "acme@a.example"))),
            group("a guest's name is blank", 2, event("a", me, ana, guest("  ", "blank@a.example"))),
            group("two guests share a display name", 2, event(
                "a", me, guest("Ana", "ana@a.example"), guest("Ana", "ana@b.example"))),
            group("the organizer shares the invitee's name", 2, event(
                "a", me, ana, organizer: guest("Ana", "ana@b.example"))),
            group("another guest has no name", 2, event("a", me, ana, bareBob)),
            group("two nameless guests", 2, event("a", me, bareBob, guest(nil, "carla@a.example"))),
            group("a nameless guest without an address", 2, event("a", me, ana, guest(nil, nil))),
            group("a nameless guest shares the placeholder address", 2, event(
                "a", me, guest("Ana", noMail), guest(nil, noMail))),
            group("the user shares the placeholder address", 2, event(
                "a", meByName, guest("Ana", noMail), guest(nil, noMail))),
            group("two guests have an empty address", 2, event("a", me, guest("Ana", "mailto:"), guest(nil, "mailto:"))),
            group("an unlisted organizer", 2, event("a", me, ana, organizer: bob)),
            group("an invited group", 3, event("a", me, ana, guest("Team", "team@a.example", .group))),
            group("only a group", 2, event("a", me, guest("Team", "team@a.example", .group))),
            group("a second copy adds a guest", 2, event("a", me, ana), event("a", me, ana, bob)),
            group("two overlapping 1:1s", 2, event("a", me, ana), event("b", me, bob)),

            unmarked("the user chose another form of their name", owner: "Johnny", guests: 1, name: "Ana",
                     event("a", johnYoung, ana)),
            unmarked("in both calendars", owner: "Johnny", guests: 1, name: "Ana",
                     event("a", johnYoung, ana), event("a", johnYoung, ana)),
            unmarked("a guest shares the user's first name", owner: "Morgan Lee", guests: 1, name: "Ana",
                     event("a", guest("Morgan Diaz", "m@a.example"), ana)),
            unmarked("a guest has a short form of it", owner: "Johnny", guests: 1, name: "Ana",
                     event("a", guest("John", "j@a.example"), ana)),
            unmarked("it fits both guests", owner: "Johnny", guests: 2, name: nil,
                     event("a", guest("John", "j@a.example"), guest("Johnny", "johnny@a.example"))),
            unmarked("it fits neither guest", owner: "Kim", guests: 2, name: nil, event("a", johnYoung, ana)),
            unmarked("a third person is invited", owner: "Johnny", guests: 3, name: nil,
                     event("a", johnYoung, ana, bob)),
            unmarked("two bookings of one person each", owner: "Johnny", guests: 2, name: nil,
                     event("a", johnYoung), event("b", ana)),
            unmarked("the user chose one word and the Mac says which guest", owner: "Morgan", account: "Morgan Lee",
                     guests: 2, name: nil,
                     event("a", guest("Morgan Lee", "me@alias.example"), guest("Morgan Diaz", "m@a.example"), ana)),
        ]
        for testCase in cases {
            let matched = CalendarAttendeeGroups.matched(
                testCase.copies, ownerName: testCase.owner, accountName: testCase.account)
            let calendar = CalendarFake(.init(
                events: matched.events, guestCount: matched.guestCount, userNames: matched.userNames))
            XCTAssertEqual(matched.guestCount, testCase.guests, testCase.why)

            let single = try await NamingFixture.make(remote: [nil])
            var owner = try await single.speaker("Me")
            owner.displayName = "Morgan Lee"
            try await single.store.save([owner])
            let suggested = try await SuggestMeetingSpeakerNames(
                library: .local(store: single.store), candidates: calendar, proposer: ProposerFake()
            ).execute(.init(
                meetingID: single.meeting.id, ownerName: testCase.owner, allowsModel: false,
                excludedEntityNames: ["acme"]))
            _ = await single.naming(calendar: calendar, owner: testCase.owner, excluded: ["acme"])
                .execute(single.meeting.id)
            let applied = try await single.name(of: "S1")
            XCTAssertEqual(suggested.map(\.name), [testCase.name].compactMap(\.self), testCase.why)
            XCTAssertEqual(applied, testCase.name, testCase.why)
        }
    }

    func testARequeuedSummaryReadsTextAndStructureAsCorrected() async throws {
        for (correct, text) in [
            ({ .replaceText(text: $0.text + " Corregido.", language: nil) }, ["Turno 1. Corregido.", "Turno 2."]),
            ({ line in .split([
                .init(text: "Una", speakerID: line.speakerID, language: nil, startTime: 0, endTime: 4),
                .init(text: "Dos", speakerID: line.speakerID, language: nil, startTime: 4, endTime: 8),
            ]) }, ["Una", "Dos", "Turno 2."]),
            ({ _ in .suppress }, ["Turno 2."]),
        ] as [((TranscriptSegment) -> TranscriptCorrectionKind, [String])] {
            let fixture = try await NamingFixture.make(remote: ["Ana", "Bruno"])
            let provider = RecordingSummaryProvider(providerID: "spy", citesEveryLine: true)
            let worker = fixture.worker(provider)
            let lines = try await fixture.lines()
            let first = try XCTUnwrap(lines.first)
            _ = try await fixture.store.appendTranscriptCorrection(TranscriptCorrectionEvent(
                meetingID: fixture.meeting.id, baseTranscriptRevision: fixture.meeting.transcriptRevision,
                targetSegmentIDs: [first.id], kind: correct(first), sourceDeviceID: UUID(), createdAt: Self.now))

            let queued = try await worker.requeueSummary(for: fixture.meeting.id)
            _ = await worker.execute(.init(owner: "worker"))

            XCTAssertTrue(queued)
            let requests = await provider.requests()
            XCTAssertEqual(requests.map { $0.segments.map(\.text) }, [text])
            let source = try await fixture.summaryCorrectionSource()
            let current = try await fixture.correctionRevision()
            XCTAssertEqual(source, .revision(current))
            let summary = try await fixture.store.summary(fixture.meeting.id)
            let cited = Set(summary?.draft.claims.flatMap(\.evidenceSegmentIDs) ?? [])
            XCTAssertTrue(cited.isSubset(of: Set(lines.map(\.id))), "evidence stays on accepted lines")
            XCTAssertFalse(cited.isEmpty)
        }
    }

    func testAVoiceEditThatLeavesThePromptAloneKeepsTheFinishedSummary() async throws {
        for actions in [
            [{ .merge(voice: $1, into: $0) }],
            [{ .merge(voice: $1, into: $0) }, { .separate(voice: $1, from: $0) }],
        ] as [[@Sendable (SpeakerID, SpeakerID) -> MergeMeetingVoicesAction]] {
            let fixture = try await NamingFixture.make(remote: ["Ana", "Ana"])
            let s1 = try await fixture.speaker("S1")
            let s2 = try await fixture.speaker("S2")
            let store = fixture.store
            let provider = RecordingSummaryProvider(providerID: "spy") { request in
                let merge = MergeMeetingVoices(
                    library: .local(store: store), repository: StoreCorrectionRepo(store: store),
                    sourceDeviceID: UUID())
                for action in actions {
                    _ = try await merge.execute(.init(meetingID: request.meetingID, action: action(s1.id, s2.id)))
                }
            }
            let worker = fixture.worker(provider)
            _ = try await worker.requeueSummary(for: fixture.meeting.id)

            _ = await worker.execute(.init(owner: "worker"))

            let jobs = try await store.postCaptureSummaryJobs(fixture.meeting.id)
            XCTAssertEqual(jobs.map(\.state), [.succeeded])
            let requests = await provider.requests()
            XCTAssertEqual(requests.count, 1, "the same prompt is not paid for twice")
            let source = try await fixture.summaryCorrectionSource()
            let current = try await fixture.correctionRevision()
            XCTAssertEqual(source, .revision(current))
        }
    }

    func testSummaryPublicationFenceRejectsAcceptedSummaryWhenSpeakerEditLandsMidFlight() async throws {
        let store = try MeetingStore.inMemory()
        let meeting = Meeting(title: "Sync", startedAt: Date(timeIntervalSince1970: 1_000), lifecycleState: .ready)
        try await store.save(meeting)
        let s1 = Speaker(meetingID: meeting.id, label: "S1")
        let s2 = Speaker(meetingID: meeting.id, label: "S2")
        try await store.save([s1, s2])
        let seg1 = TranscriptSegment(
            meetingID: meeting.id, speakerID: s1.id, channel: .system,
            text: "First line.", startTime: 0, endTime: 10, isFinal: true)
        let seg2 = TranscriptSegment(
            meetingID: meeting.id, speakerID: s2.id, channel: .system,
            text: "Second line.", startTime: 11, endTime: 20, isFinal: true)
        let seg3 = TranscriptSegment(
            meetingID: meeting.id, speakerID: s2.id, channel: .system,
            text: "Third line.", startTime: 21, endTime: 30, isFinal: true)
        try await store.save([seg1, seg2, seg3])

        let summaryRequest = ProcessingJobRequest(kind: .summary, inputFingerprint: "summary:accepted-fp")
        _ = try await store.enqueueProcessingJobs(for: meeting.id, requests: [summaryRequest])
        let claimed = try await store.claimNextProcessingJob(kinds: [.summary], owner: "worker", leaseDuration: 60)
        let job = try XCTUnwrap(claimed)

        // Reassign ONLY seg2 from S2 to S1 mid-flight: both S1 and S2 still speak,
        // so speakerNames set {S1, S2} is unchanged, yet correctionRevision advanced.
        _ = try await store.appendTranscriptCorrection(TranscriptCorrectionEvent(
            meetingID: meeting.id,
            baseTranscriptRevision: meeting.transcriptRevision,
            targetSegmentIDs: [seg2.id],
            kind: .changeSpeaker(s1.id),
            sourceDeviceID: UUID(),
            createdAt: Self.now))

        let run = GenerationRun(
            id: GenerationRunID(),
            meetingID: meeting.id,
            kind: .summary,
            providerID: "spy",
            modelID: "spy-1",
            modelRevision: nil,
            inputFingerprint: "summary:accepted-fp",
            configJSON: #"{"sourceCorrectionRevision":"accepted","sourceTranscriptRevision":0}"#,
            outputLanguage: "en",
            startedAt: Self.now,
            finishedAt: Self.now.addingTimeInterval(0.5),
            outcome: .succeeded,
            metricsJSON: "{}")
        let artifact = SummaryArtifact(
            inputFingerprint: "summary:accepted-fp",
            sourceTranscriptRevision: meeting.transcriptRevision,
            draft: SummaryDraft(
                meetingID: meeting.id,
                recipeID: Recipe.general.id,
                language: "en",
                markdown: "# Summary",
                actionItems: [],
                fingerprint: "cache-fp"),
            generationRun: run,
            speakerNames: SummaryArtifact.speakerNames(of: [s1, s2], in: [seg1, seg2, seg3]))

        do {
            _ = try await store.completeSummaryJob(job.id, owner: "worker", artifact: artifact)
            XCTFail("expected summarySpeakersChanged fence when .changeSpeaker landed mid-flight")
        } catch StorageError.summarySpeakersChanged(let failedID) {
            XCTAssertEqual(failedID, job.id)
        }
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
        voices: (any MeetingVoiceMatching)? = nil,
        autoNames: Bool = true,
        events: [[String]] = [],
        calendar: CalendarFake? = nil,
        proposer: ProposerFake? = nil,
        owner: String? = nil,
        excluded: Set<String> = [],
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
            autoNameByVoiceEnabled: { autoNames },
            excludedEntityNames: { excluded },
            onReport: { _ in })
    }

    func worker(_ provider: any SummaryProvider) -> ProcessPostCaptureJobs {
        ProcessPostCaptureJobs(
            store: store, audio: InertPostCaptureAudio(), summaries: StaticSummaryConfig(provider: provider),
            actions: InertCompletionActions())
    }

    func correct(line index: Int, _ kind: TranscriptCorrectionKind) async throws {
        let line = try await lines()[index]
        _ = try await store.appendTranscriptCorrection(TranscriptCorrectionEvent(
            meetingID: meeting.id, baseTranscriptRevision: meeting.transcriptRevision,
            targetSegmentIDs: [line.id], kind: kind, sourceDeviceID: UUID(),
            createdAt: Date(timeIntervalSince1970: 1_784_337_600)))
    }

    func merge(_ voice: String, into other: String) async throws {
        let voices = [try await speaker(voice).id, try await speaker(other).id]
        _ = try await MergeMeetingVoices(
            library: .local(store: store), repository: StoreCorrectionRepo(store: store), sourceDeviceID: UUID()
        ).execute(.init(meetingID: meeting.id, action: .merge(voice: voices[0], into: voices[1])))
    }

    func lines() async throws -> [TranscriptSegment] {
        let detail = try await store.postCaptureDetail(meeting.id)
        return try XCTUnwrap(detail).segments
    }

    func correctionRevision() async throws -> TranscriptCorrectionRevision {
        try TranscriptCorrectionRevision.current(
            meetingID: meeting.id, baseTranscriptRevision: meeting.transcriptRevision,
            history: try await store.transcriptCorrectionHistory(for: meeting.id))
    }

    /// The corrections the stored summary says it was written from.
    func summaryCorrectionSource() async throws -> TranscriptCorrectionArtifactSource {
        let summary = try await store.summary(meeting.id)
        let run = try await store.generationRun(
            forSummary: meeting.id, recipeID: Recipe.general.id, version: try XCTUnwrap(summary).version)
        return try XCTUnwrap(run).transcriptCorrectionSource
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
    private let matched: MeetingNameCandidates
    private(set) var calls = 0

    init(_ events: [[String]]) {
        matched = MeetingNameCandidates(events: events)
    }

    init(_ matched: MeetingNameCandidates) {
        self.matched = matched
    }

    func candidates(around date: Date) async -> MeetingNameCandidates {
        calls += 1
        return matched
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

private struct OneRememberedVoice: RememberedVoiceMemory {
    let name: String

    func rememberedVoices() async throws -> [RememberedVoice] { [RememberedVoice(name: name, embedding: [1, 0])] }
    func rememberVoice(_ voice: RememberedVoice) async throws {}
}

private struct TwoCloseVoices: MeetingVoiceprintExtracting {
    func extractVoiceprints(
        from detail: MeetingLibraryDetail, speakerLabels: [String]
    ) async throws -> [String: Voiceprint] {
        ["S1": Voiceprint(embedding: [1, 0.1]), "S2": Voiceprint(embedding: [1, 0])]
            .filter { speakerLabels.contains($0.key) }
    }
}

/// Runs an edit inside every generation, and writes one task when it has an owner.
private actor EditingSummaryProvider: SummaryProvider {
    private let taskOwner: String?
    private let edit: @Sendable (Int, SummaryRequest) async throws -> Void
    private(set) var requests: [SummaryRequest] = []

    init(
        taskOwner: String? = nil,
        edit: @escaping @Sendable (Int, SummaryRequest) async throws -> Void = { _, _ in }
    ) {
        self.taskOwner = taskOwner
        self.edit = edit
    }

    func summarize(_ request: SummaryRequest) async throws -> SummaryDraft {
        requests.append(request)
        try await edit(requests.count, request)
        let written = StructuredSummary(
            overview: "Turno.", sections: [],
            actionItems: taskOwner.map { [.init(text: "Send the report", owner: $0)] } ?? []
        ).draft(for: request)
        return SummaryDraft(
            meetingID: written.meetingID, recipeID: written.recipeID, language: written.language,
            markdown: written.markdown, actionItems: written.actionItems,
            fingerprint: SummaryFingerprint.compute(request: request, providerID: "spy"))
    }
}

private enum NamingFakeError: Error {
    case galleryLocked
}

private struct StoreCorrectionRepo: TranscriptCorrectionRepository {
    let store: MeetingStore

    func transcriptCorrectionHistory(for meetingID: MeetingID) async throws -> [TranscriptCorrectionEvent] {
        try await store.transcriptCorrectionHistory(for: meetingID)
    }

    func appendTranscriptCorrections(_ events: [TranscriptCorrectionEvent]) async throws -> [TranscriptCorrectionEvent] {
        try await store.appendTranscriptCorrections(events)
    }
}

private struct StaticSummaryConfig: PostCaptureSummaryConfiguration {
    let provider: any SummaryProvider

    func postCaptureSummaryProvider() async -> PostCaptureSummaryProviderSelection? {
        PostCaptureSummaryProviderSelection(
            provider: provider,
            providerID: "spy",
            modelID: "spy-1",
            modelRevision: nil)
    }

    func postCaptureSummaryPreferences(spokenLanguage: String?) async -> PostCaptureSummaryPreferences {
        PostCaptureSummaryPreferences(outputLanguage: "en", vocabulary: [])
    }
}

private struct InertPostCaptureAudio: PostCaptureAudioProcessing {
    func transcribePostCaptureAudio(
        _ asset: AudioAsset, channel: AudioChannel, hints: TranscriptionHints
    ) async throws -> FileTranscription {
        FileTranscription(text: "", segments: [], audioDuration: 0, processingTime: 0)
    }

    func currentPostCaptureVoiceprint() async -> Voiceprint? { nil }

    func diarizePostCaptureAudio(_ asset: AudioAsset, voiceprint: Voiceprint?) async throws -> [SpeakerTurn] { [] }

    func schedulePostCaptureIdleRelease() async {}
}

private struct InertCompletionActions: PostCaptureCompletionActions {
    func runPostMeetingAction(for meetingID: MeetingID) async {}
}
