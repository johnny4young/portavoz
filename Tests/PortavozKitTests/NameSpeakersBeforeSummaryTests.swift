import DiarizationKit
import Foundation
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

    func testAPassNeverWritesTheGuestsOfAnEventUnlinkedMeanwhile() async throws {
        let one = try await NamingFixture.make(remote: [nil])
        try await one.store.setCalendarEventID("old", for: one.meeting.id)
        let relinking = CalendarFake([["Carlos"]]) {
            try? await one.store.setCalendarEventID("new", for: one.meeting.id)
        }
        let report = await one.naming(calendar: relinking).execute(one.meeting.id)
        let name = try await one.name(of: "S1")
        XCTAssertNil(name)
        XCTAssertEqual(report.skips, [.refused(.calendar)])

        let two = try await NamingFixture.make(remote: [nil, nil], lines: ["S2": "Hola, soy Nadia."])
        try await two.store.setCalendarEventID("old", for: two.meeting.id)
        let proposer = ProposerFake(
            MeetingNameProposal(label: "S1", name: "Carlos"),
            MeetingNameProposal(label: "S2", name: "Nadia"),
            beforeReturning: { try await two.store.setCalendarEventID("new", for: two.meeting.id) })
        _ = await two.naming(events: [["Carlos", "Elena"]], proposer: proposer).execute(two.meeting.id)
        let stored = try await two.store.speakerNameProposals(for: two.meeting.id)
        XCTAssertEqual(stored.map(\.name), ["Nadia"], "a name said in the transcript does not depend on the link")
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

    func testAGuestSkippedOnAGuessLeavesTheOtherOneAsASuggestion() async throws {
        for (why, guests, expected) in [
            ("shares the owner's first name", ["John Smith", "Ana"], nil),
            ("matches a glossary term", ["Portavoz", "Ana"], nil),
            ("is the owner", ["johnny young", "Ana"], "Ana"),
        ] as [(String, [String], String?)] {
            let fixture = try await NamingFixture.make(remote: [nil])
            _ = await fixture.naming(
                events: [guests], proposer: ProposerFake(), owner: "Johnny Young", excluded: ["portavoz"])
                .execute(fixture.meeting.id)
            let name = try await fixture.name(of: "S1")
            let stored = try await fixture.store.speakerNameProposals(for: fixture.meeting.id)
            XCTAssertEqual(name, expected, why)
            XCTAssertEqual(stored.map(\.name), ["Ana"], why)
            XCTAssertEqual(stored.map(\.state), [expected == nil ? .suggested : .applied], why)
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

    func testTheUserKeepsTheirTaskWhenTheirOnlyLineWasSomeoneElses() async throws {
        for whileWriting in [false, true] {
            let fixture = try await NamingFixture.make(remote: ["Ana"])
            var me = try await fixture.speaker("Me")
            me.displayName = "Johnny"
            try await fixture.store.save([me])
            try await fixture.store.save([TranscriptSegment(
                meetingID: fixture.meeting.id, speakerID: me.id, channel: .microphone,
                text: "Johnny, send the report.", startTime: 60, endTime: 68, isFinal: true)])
            let s1 = try await fixture.speaker("S1").id
            let provider = EditingSummaryProvider(taskOwner: "Johnny") { generation, _ in
                if whileWriting, generation == 1 { try await fixture.correct(line: 1, .changeSpeaker(s1)) }
            }
            let worker = fixture.worker(provider)
            _ = try await worker.requeueSummary(for: fixture.meeting.id)
            if !whileWriting { try await fixture.correct(line: 1, .changeSpeaker(s1)) }

            _ = await worker.execute(.init(owner: "worker"))

            let summary = try await fixture.store.summary(fixture.meeting.id)
            XCTAssertEqual(summary?.draft.actionItems.map(\.ownerSpeakerID), [me.id], "while writing: \(whileWriting)")
            let source = try await fixture.summaryCorrectionSource()
            let current = try await fixture.correctionRevision()
            XCTAssertEqual(source, .revision(current))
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

    /// The one-to-one rule reads the whole cast: a voice merged into S1 still counts as
    /// unnamed, keeps its name taken, and takes the remembered name it matches best.
    func testTheCalendarStillCountsAVoiceMergedAway() async throws {
        struct Case {
            let remote: [String?]
            let invite: [String]
            var remembered: String?
            let suggested: [String]
            let names: [String?]
        }
        for testCase in [
            Case(remote: [nil, nil], invite: ["Ana"], suggested: [], names: [nil, nil]),
            Case(remote: [nil, "Ana"], invite: ["Ana"], suggested: [], names: [nil, "Ana"]),
            Case(remote: ["Bob", nil], invite: ["Bob", "Ana"], suggested: ["S2"], names: ["Bob", "Ana"]),
            Case(remote: [nil, nil], invite: ["Ana"], remembered: "Bruno", suggested: [], names: ["Ana", "Bruno"]),
        ] {
            let fixture = try await NamingFixture.make(remote: testCase.remote)
            // Enough speech for a remembered voice to be applied.
            try await fixture.store.save([TranscriptSegment(
                meetingID: fixture.meeting.id, speakerID: try await fixture.speaker("S2").id, channel: .system,
                text: "Turno 3.", startTime: 30, endTime: 38, isFinal: true)])
            try await fixture.merge("S2", into: "S1")
            let library = QueryMeetingLibrary.local(store: fixture.store)
            let voices = testCase.remembered.map {
                ManageMeetingVoiceMemory(
                    library: library, memory: OneRememberedVoice(name: $0), extractor: TwoCloseVoices())
            }

            let suggested = try await SuggestMeetingSpeakerNames(
                library: library, candidates: CalendarFake([testCase.invite]), proposer: ProposerFake()
            ).execute(.init(meetingID: fixture.meeting.id, allowsModel: false))
            _ = await fixture.naming(voices: voices, events: [testCase.invite]).execute(fixture.meeting.id)

            XCTAssertEqual(suggested.map(\.label), testCase.suggested, "\(testCase)")
            let names = [try await fixture.name(of: "S1"), try await fixture.name(of: "S2")]
            XCTAssertEqual(names, testCase.names, "\(testCase)")
        }
    }

    /// Meeting Detail drops a suggestion whose name anyone in the cast carries.
    func testTheModelCannotSuggestTheNameOfAVoiceMergedAway() async throws {
        for (name, isSuggested) in [("Ana", false), ("Bob", true)] {
            let fixture = try await NamingFixture.make(remote: [nil, "Ana"])
            try await fixture.merge("S2", into: "S1")

            let suggested = try await SuggestMeetingSpeakerNames(
                library: .local(store: fixture.store), candidates: CalendarFake([["Ana"], ["Bob"]]),
                proposer: ProposerFake(MeetingNameProposal(label: "S1", name: name))
            ).execute(.init(meetingID: fixture.meeting.id))

            XCTAssertEqual(suggested.map(\.name), isSuggested ? [name] : [])
        }
    }

    func testSuggestNamesAsksTheModelOnlyAboutWhoStillSpeaks() async throws {
        let fixture = try await NamingFixture.make(remote: [nil, nil])
        try await fixture.merge("S2", into: "S1")
        let proposer = ProposerFake()

        _ = try await SuggestMeetingSpeakerNames(
            library: .local(store: fixture.store), candidates: CalendarFake([]), proposer: proposer
        ).execute(.init(meetingID: fixture.meeting.id))

        let asked = await proposer.askedAbout
        XCTAssertEqual(asked, [["Me", "S1"]])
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

    /// A corrected row is cited by its latest correction, which the next edit replaces.
    func testAFinishedSummaryKeepsItsCitationsWhenACorrectedLineChangesAgain() async throws {
        for (why, startsMerged, owner, generations) in [
            ("merge", false, nil, 1), ("separate", true, nil, 1), ("merge with a task", false, "Ana", 2),
        ] as [(String, Bool, String?, Int)] {
            let fixture = try await NamingFixture.make(remote: ["Ana", "Ana"])
            let s1 = try await fixture.speaker("S1").id
            let s2 = try await fixture.speaker("S2").id
            if startsMerged {
                try await fixture.merge("S2", into: "S1")
            } else {
                try await fixture.correct(line: 1, .replaceText(text: "Turno 2, corregido.", language: nil))
            }
            let provider = EditingSummaryProvider(taskOwner: owner) { generation, _ in
                guard generation == 1 else { return }
                try await fixture.editVoices(startsMerged ? .separate(voice: s2, from: s1) : .merge(voice: s2, into: s1))
            }
            let worker = fixture.worker(provider)
            _ = try await worker.requeueSummary(for: fixture.meeting.id)

            _ = await worker.execute(.init(owner: "worker"))

            let jobs = try await fixture.store.postCaptureSummaryJobs(fixture.meeting.id)
            XCTAssertEqual(jobs.map(\.state), [.succeeded], why)
            let requests = await provider.requests
            XCTAssertEqual(requests.count, generations, why)
            let summary = try await fixture.store.summary(fixture.meeting.id)
            let accepted = try await fixture.lines().map(\.id)
            XCTAssertNotEqual(requests.first?.segments.map(\.id), accepted, why)
            XCTAssertEqual(summary?.draft.claims.map(\.evidenceSegmentIDs), [accepted], why)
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
        try await editVoices(.merge(voice: try await speaker(voice).id, into: try await speaker(other).id))
    }

    func editVoices(_ action: MergeMeetingVoicesAction) async throws {
        _ = try await MergeMeetingVoices(
            library: .local(store: store), repository: StoreCorrectionRepo(store: store), sourceDeviceID: UUID()
        ).execute(.init(meetingID: meeting.id, action: action))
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

    private let beforeReturning: (@Sendable () async -> Void)?

    init(_ events: [[String]], beforeReturning: (@Sendable () async -> Void)? = nil) {
        matched = MeetingNameCandidates(events: events)
        self.beforeReturning = beforeReturning
    }

    func candidates(for meetingID: MeetingID, around date: Date) async -> MeetingNameCandidates {
        calls += 1
        await beforeReturning?()
        return matched
    }
}

private actor ProposerFake: MeetingSpeakerNameProposing {
    private let proposals: [MeetingNameProposal]
    private let beforeReturning: (@Sendable () async throws -> Void)?
    private(set) var calls = 0
    private(set) var askedAbout: [[String]] = []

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
        askedAbout.append(speakers.map(\.label))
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

/// Runs an edit inside every generation, cites every line it read, and writes one task
/// when it has an owner.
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
            fingerprint: SummaryFingerprint.compute(request: request, providerID: "spy"),
            claims: [SummaryClaim(kind: .overview, evidenceSegmentIDs: request.segments.map(\.id))])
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
