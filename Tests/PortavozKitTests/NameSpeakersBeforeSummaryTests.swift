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

    func testFragmentedOneOnOneAutoMergesUnlocksCalendarNamingAndSeparatesCleanly() async throws {
        let fixture = try await NamingFixture.make(remote: [nil, nil])
        let angle = acos(Float(1 - 0.32))
        let merger = VoiceAutoMergerFake(
            store: fixture.store,
            prints: [
                "S1": Voiceprint(embedding: [1, 0]),
                "S2": Voiceprint(embedding: [cos(angle), sin(angle)]),
            ])

        let report = await fixture.naming(
            voiceMerger: merger,
            events: [["Ana Gómez"]]
        ).execute(fixture.meeting.id)

        XCTAssertEqual(report.autoMergedCount, 1)
        XCTAssertEqual(report.applied.map(\.name), ["Ana Gómez"])
        let s1 = try await fixture.speaker("S1")
        let s2 = try await fixture.speaker("S2")
        XCTAssertEqual(s1.displayName, "Ana Gómez")
        XCTAssertNil(s2.displayName)
        let autoMerged = try await fixture.store.autoMergedVoiceTargets(for: fixture.meeting.id)
        XCTAssertEqual(autoMerged, [s2.id: s1.id])

        // Separating restores S2's lines cleanly.
        let separated = try await MergeMeetingVoices(
            library: .local(store: fixture.store),
            repository: StoreCorrectionRepo(store: fixture.store),
            sourceDeviceID: UUID()
        ).execute(.init(meetingID: fixture.meeting.id, action: .separate(voice: s2.id, from: s1.id)))
        XCTAssertEqual(separated, 1)
        let fetchedDetail = try await QueryMeetingLibrary.local(store: fixture.store).detail(fixture.meeting.id)
        let detail = try XCTUnwrap(fetchedDetail)
        XCTAssertTrue(MeetingVoiceMerges.merged(
            segments: detail.segments,
            corrections: detail.corrections,
            meetingID: fixture.meeting.id,
            revision: detail.meeting.transcriptRevision,
            speakers: detail.speakers).isEmpty)
    }

    func testAutoMergeRunsBeforeVoiceMemorySoS2FoldsBeforeS1IsNamed() async throws {
        let fixture = try await NamingFixture.make(remote: [nil, nil])
        let angle = acos(Float(1 - 0.38))
        let merger = VoiceAutoMergerFake(
            store: fixture.store,
            prints: [
                "S1": Voiceprint(embedding: [1, 0]),
                "S2": Voiceprint(embedding: [cos(angle), sin(angle)]),
            ])
        let voices = VoiceMatchesFake([
            MeetingVoiceSuggestion(speakerLabel: "S1", name: "Alice", distance: 0.20, speechSeconds: 20)
        ])

        let report = await fixture.naming(
            voices: voices,
            voiceMerger: merger,
            events: [["Alice"]]
        ).execute(fixture.meeting.id)

        XCTAssertEqual(report.autoMergedCount, 1)
        XCTAssertEqual(report.applied.map(\.name), ["Alice"])
        XCTAssertEqual(report.applied.map(\.source), [.voice])
        let s1 = try await fixture.speaker("S1")
        XCTAssertEqual(s1.displayName, "Alice")
    }

    func testAutoMergeRespectsD706OptInGate() async throws {
        let fixture = try await NamingFixture.make(remote: [nil, nil])
        let angle = acos(Float(1 - 0.25))
        let merger = VoiceAutoMergerFake(
            store: fixture.store,
            prints: [
                "S1": Voiceprint(embedding: [1, 0]),
                "S2": Voiceprint(embedding: [cos(angle), sin(angle)]),
            ])

        let report = await fixture.naming(
            voiceMerger: merger,
            events: [["Ana Gómez"]],
            autoNameByVoiceEnabled: false
        ).execute(fixture.meeting.id)

        XCTAssertEqual(report.autoMergedCount, 0)
        XCTAssertTrue(report.applied.isEmpty)
    }

    func testAfterARefineOnlyTheUsersOwnSpeakerEditsStopTheAutomaticMerge() async throws {
        enum UserEdit { case none, separate, oneLine }
        let prints = ["S1", "S2"].reduce(into: [:]) { $0[$1] = Voiceprint(embedding: [1, 0]) }
        for (edit, folds) in [(UserEdit.none, 1), (.separate, 0), (.oneLine, 0)] {
            let fixture = try await NamingFixture.make(remote: [nil, nil])
            let store = fixture.store
            let naming = fixture.naming(
                voiceMerger: VoiceAutoMergerFake(store: store, prints: prints), events: [["Ana"]])
            let first = await naming.execute(fixture.meeting.id)
            XCTAssertEqual(first.autoMergedCount, 1)
            let s1 = try await fixture.speaker("S1")
            let s2 = try await fixture.speaker("S2")
            let repo = StoreCorrectionRepo(store: store)
            switch edit {
            case .none: break
            case .separate:
                _ = try await MergeMeetingVoices(
                    library: .local(store: store), repository: repo, sourceDeviceID: UUID()
                ).execute(.init(meetingID: fixture.meeting.id, action: .separate(voice: s2.id, from: s1.id)))
            case .oneLine:
                let stored = try await QueryMeetingLibrary.local(store: store).detail(fixture.meeting.id)
                let detail = try XCTUnwrap(stored)
                let line = try XCTUnwrap(detail.segments.first { $0.speakerID == s1.id })
                _ = try await store.appendTranscriptCorrections([TranscriptCorrectionEvent(
                    meetingID: fixture.meeting.id, baseTranscriptRevision: detail.meeting.transcriptRevision,
                    targetSegmentIDs: [line.id], kind: .changeSpeaker(s2.id),
                    sourceDeviceID: UUID(), createdAt: Self.now, updatedAt: Self.now)])
            }

            try await Self.installRefinedCast(["S1", "S2"], meetingID: fixture.meeting.id, in: store)
            // Purging the replaced speakers cascades their provenance, never these IDs.
            try await store.database.write {
                try $0.execute(sql: "DELETE FROM speaker WHERE deletedAt IS NOT NULL")
            }

            let second = await naming.execute(fixture.meeting.id)

            XCTAssertEqual(second.autoMergedCount, folds, "\(edit)")
        }
    }

    func testPriorSeparateCorrectionAcrossRevisionsBlocksReMergeAfterRefine() async throws {
        let fixture = try await NamingFixture.make(remote: [nil, nil])
        let s1 = try await fixture.speaker("S1")
        let s2 = try await fixture.speaker("S2")
        let repo = StoreCorrectionRepo(store: fixture.store)
        let voiceMerger = MergeMeetingVoices(
            library: .local(store: fixture.store),
            repository: repo,
            sourceDeviceID: UUID())
        _ = try await voiceMerger.execute(.init(meetingID: fixture.meeting.id, action: .merge(voice: s2.id, into: s1.id)))
        _ = try await voiceMerger.execute(.init(meetingID: fixture.meeting.id, action: .separate(voice: s2.id, from: s1.id)))

        var bumped = fixture.meeting
        bumped.transcriptRevision += 1
        try await fixture.store.save(bumped)

        let angle = acos(Float(1 - 0.20))
        let autoMerger = VoiceAutoMergerFake(
            store: fixture.store,
            prints: [
                "S1": Voiceprint(embedding: [1, 0]),
                "S2": Voiceprint(embedding: [cos(angle), sin(angle)]),
            ])
        let report = await fixture.naming(
            voiceMerger: autoMerger,
            events: [["Ana Gómez"]]
        ).execute(fixture.meeting.id)

        XCTAssertEqual(report.autoMergedCount, 0)
        XCTAssertTrue(report.applied.isEmpty)
    }

    func testAcousticDominancePathBMergesWithoutCalendarAndSummaryRequeuesAsInitialSpeakersNamed() async throws {
        let store = try MeetingStore.inMemory()
        let meeting = Meeting(title: "Sync", startedAt: Date(timeIntervalSince1970: 1_000), lifecycleState: .ready)
        try await store.save(meeting)
        let s1 = Speaker(meetingID: meeting.id, label: "S1")
        let s2 = Speaker(meetingID: meeting.id, label: "S2")
        try await store.save([s1, s2])
        let seg1 = TranscriptSegment(
            meetingID: meeting.id, speakerID: s1.id, channel: .system,
            text: "Main long turn.", startTime: 0, endTime: 90, isFinal: true)
        let seg2 = TranscriptSegment(
            meetingID: meeting.id, speakerID: s2.id, channel: .system,
            text: "Short tail.", startTime: 91, endTime: 100, isFinal: true)
        try await store.save([seg1, seg2])

        let summaryProvider = SummarySpyProvider()
        let summaryConfig = StaticSummaryConfig(provider: summaryProvider)
        let worker = ProcessPostCaptureJobs(
            store: store,
            audio: InertPostCaptureAudio(),
            summaries: summaryConfig,
            actions: InertCompletionActions())
        let queued = try await worker.requeueSummary(for: meeting.id)
        XCTAssertTrue(queued)

        // Path B merge-only pass (no calendar, no displayName change).
        let angle = acos(Float(1 - 0.30))
        let merger = VoiceAutoMergerFake(
            store: store,
            prints: [
                "S1": Voiceprint(embedding: [1, 0]),
                "S2": Voiceprint(embedding: [cos(angle), sin(angle)]),
            ])
        let report = await NameSpeakersBeforeSummary(
            library: .local(store: store),
            voices: nil,
            voiceMerger: merger,
            candidates: CalendarFake([]),
            proposer: nil,
            proposals: store,
            ownerName: { nil }
        ).execute(meeting.id)
        XCTAssertEqual(report.autoMergedCount, 1)

        // Running the post-capture worker cancels the stale pre-merge summary with
        // summarySpeakersChangedCode (.initialSpeakersNamed) and generates the summary
        // against the merged cast without consuming the generic supersession slot.
        _ = await worker.execute(.init(owner: "test-worker"))
        let jobs = try await store.postCaptureSummaryJobs(meeting.id)
        XCTAssertEqual(jobs.count, 2)
        XCTAssertEqual(jobs.first(where: { $0.state == .cancelled })?.errorCode, MeetingStore.summarySpeakersChangedCode)
        XCTAssertEqual(jobs.first(where: { $0.state == .succeeded })?.state, .succeeded)
        let summarizedSegments = await summaryProvider.lastSegments
        XCTAssertEqual(summarizedSegments.map(\.speakerID), [s1.id, s1.id])
    }

    func testMultiPartyCalendarWithOneNamedRemoteDoesNotTriggerOneOnOneCollapse() async throws {
        // 3-person calendar (Owner + Alice + Bob) with S1 already named "Alice" and S2 unnamed.
        // Distance 0.38 passes Path A (<= 0.40) ONLY if misclassified as 1:1, and fails Path B (<= 0.35).
        let fixture = try await NamingFixture.make(remote: ["Alice", nil])
        let angle = acos(Float(1 - 0.38))
        let merger = VoiceAutoMergerFake(
            store: fixture.store,
            prints: [
                "S1": Voiceprint(embedding: [1, 0]),
                "S2": Voiceprint(embedding: [cos(angle), sin(angle)]),
            ])

        let report = await fixture.naming(
            voiceMerger: merger,
            events: [["Alice", "Bob"]]
        ).execute(fixture.meeting.id)

        XCTAssertEqual(report.autoMergedCount, 0)
    }

    /// Every invite shape that ever read as a 1:1 by mistake, or stopped reading as
    /// one, from the calendar's entries to the fold and the name.
    func testOnlyTheNumberOfGuestsProvesAOneOnOne() async throws {
        typealias Guest = CalendarAttendeeGroups.Guest
        struct Case {
            let why: String
            let copies: [CalendarAttendeeGroups.Event]
            var remote: [String?] = [nil, nil]
            /// The name the user chose; the Mac account is always Morgan Lee.
            var owner = "Morgan Lee"
            let guests: Int
            /// Equal shares 0.38 apart need the calendar; a 90% share 0.33 apart does not.
            let calendarFolds: Int
            let acousticFolds: Int
            /// What a single unnamed voice is called.
            let name: String?
        }
        func guest(_ name: String?, _ mail: String?, _ type: EKParticipantType = .person) -> Guest? {
            Guest(address: mail.map { $0.hasPrefix("/") ? $0 : "mailto:\($0)" }, name: name, type: type)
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

        /// Exactly one other person, whom the calendar names Ana.
        func oneOnOne(_ why: String, _ copies: CalendarAttendeeGroups.Event...) -> Case {
            Case(why: why, copies: copies, guests: 1, calendarFolds: 1, acousticFolds: 1, name: "Ana")
        }
        /// More people than one voice, whatever their names look like.
        func group(_ why: String, _ guests: Int = 2, _ copies: CalendarAttendeeGroups.Event...) -> Case {
            Case(why: why, copies: copies, guests: guests, calendarFolds: 0, acousticFolds: 0, name: nil)
        }
        /// Says nothing the voices could contradict or lean on.
        func silent(_ why: String, _ guests: Int, _ copies: CalendarAttendeeGroups.Event...) -> Case {
            Case(why: why, copies: copies, guests: guests, calendarFolds: 0, acousticFolds: 1, name: nil)
        }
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
            oneOnOne("no calendar marks the user", event("a", guest("morgan  lee", "me@home.example"), ana)),

            silent("no event", 0),
            silent("only the user", 0, event("a", me)),
            silent("the only guest has no name", 1, event("a", me, bareBob)),
            silent("the only guest shares the user's first name", 1, event("a", me, guest("Morgan Diaz", "m@a.example"))),

            group("a group call", 2, event("a", me, ana, bob)),
            group("a guest shares the user's first name", 2, event("a", me, ana, guest("Morgan Diaz", "m@a.example"))),
            group("a guest shares it and nobody is marked", 2, event("a", ana, guest("Morgan Diaz", "m@a.example"))),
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
            group("an unlisted organizer", 2, event("a", me, ana, organizer: bob)),
            group("an invited group", 3, event("a", me, ana, guest("Team", "team@a.example", .group))),
            group("only a group", 2, event("a", me, guest("Team", "team@a.example", .group))),
            group("a second copy adds a guest", 2, event("a", me, ana), event("a", me, ana, bob)),
            group("two overlapping 1:1s", 2, event("a", me, ana), event("b", me, bob)),

            Case(why: "the user chose one word and nobody is marked",
                 copies: [event("a", guest("Morgan Lee", "me@alias.example"), ana)], owner: "Morgan",
                 guests: 1, calendarFolds: 1, acousticFolds: 1, name: "Ana"),
            Case(why: "the user chose one word that a guest starts with",
                 copies: [event("a", guest("Morgan Diaz", "m@a.example"), ana)], owner: "Morgan",
                 guests: 2, calendarFolds: 0, acousticFolds: 0, name: nil),
            Case(why: "the Mac account is someone else's",
                 copies: [event("a", guest("Morgan Lee", "m@a.example"), ana)], owner: "Kim",
                 guests: 2, calendarFolds: 0, acousticFolds: 0, name: nil),
            Case(why: "the named voice is the invitee", copies: [event("a", me, ana)], remote: ["ana", nil],
                 guests: 1, calendarFolds: 1, acousticFolds: 1, name: "Ana"),
            Case(why: "a voice carries someone else's name", copies: [event("a", me, ana)], remote: ["Bob", nil],
                 guests: 1, calendarFolds: 0, acousticFolds: 0, name: "Ana"),
        ]
        for testCase in cases {
            let matched = CalendarAttendeeGroups.matched(
                testCase.copies, ownerName: testCase.owner, accountName: "Morgan Lee")
            let calendar = CalendarFake(.init(events: matched.events, guestCount: matched.guestCount))
            XCTAssertEqual(matched.guestCount, testCase.guests, testCase.why)

            for (distance, firstSeconds, folds) in [
                (0.38, 8.0, testCase.calendarFolds), (0.33, 80.0, testCase.acousticFolds),
            ] {
                let fixture = try await NamingFixture.make(remote: testCase.remote, firstVoiceSeconds: firstSeconds)
                let angle = acos(Float(1 - distance))
                let merger = VoiceAutoMergerFake(
                    store: fixture.store,
                    prints: [
                        "S1": Voiceprint(embedding: [1, 0]),
                        "S2": Voiceprint(embedding: [cos(angle), sin(angle)]),
                    ])

                let report = await fixture.naming(
                    voiceMerger: merger, calendar: calendar, owner: testCase.owner, excluded: ["acme"]
                ).execute(fixture.meeting.id)

                XCTAssertEqual(report.autoMergedCount, folds, "\(testCase.why), \(distance)")
            }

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

    func testAnUnreadableCalendarNeverFoldsAndIsReportedOnce() async throws {
        // Path B would fold these voices with no calendar event at all. The second
        // fixture leaves one unnamed voice, so naming reads the calendar again.
        for remote in [[nil, nil], ["Ana", nil]] as [[String?]] {
            let fixture = try await NamingFixture.make(remote: remote, firstVoiceSeconds: 80)
            let clock = AskManualClock()
            let merger = VoiceAutoMergerFake(
                store: fixture.store,
                prints: ["S1", "S2"].reduce(into: [:]) { $0[$1] = Voiceprint(embedding: [1, 0]) })

            let report = await fixture.naming(
                voiceMerger: merger,
                calendar: CalendarFake([["Ana", "Bob", "Carla"]]) { clock.advance(by: .seconds(5)) },
                budget: .init(deterministic: .milliseconds(20), model: .seconds(1)),
                clock: clock
            ).execute(fixture.meeting.id)

            XCTAssertEqual(report.autoMergedCount, 0)
            XCTAssertEqual(report.skips, [.timedOut(.calendar)])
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

    func testARefineDuringVoiceprintExtractionDropsThePlanForTheOldCast() async throws {
        let fixture = try await NamingFixture.make(remote: [nil, nil])
        let store = fixture.store
        let meetingID = fixture.meeting.id
        let merger = VoiceAutoMergerFake(
            store: store,
            prints: ["S1", "S2"].reduce(into: [:]) { $0[$1] = Voiceprint(embedding: [1, 0]) },
            duringExtraction: { try await Self.installRefinedCast(["S1", "S2"], meetingID: meetingID, in: store) })

        let report = await fixture.naming(voiceMerger: merger, events: [["Ana"]]).execute(meetingID)

        XCTAssertEqual(report.autoMergedCount, 0)
        let history = try await store.transcriptCorrectionHistory(for: meetingID)
        XCTAssertEqual(history, [])
    }

    private static func installRefinedCast(
        _ labels: [String], meetingID: MeetingID, in store: MeetingStore
    ) async throws {
        let stored = try await QueryMeetingLibrary.local(store: store).detail(meetingID)
        let cast = labels.map { Speaker(meetingID: meetingID, label: $0) }
        try await store.applyRefinedCast(
            for: meetingID,
            expectedTranscriptRevision: try XCTUnwrap(stored).meeting.transcriptRevision,
            language: "es", speakers: cast,
            segments: cast.enumerated().map { index, speaker in
                TranscriptSegment(
                    meetingID: meetingID, speakerID: speaker.id, channel: .system,
                    text: "Refined line \(index).", startTime: Double(index * 30),
                    endTime: Double(index * 30 + 20), isFinal: true)
            })
    }

    func testAnInterruptedFoldLeavesNothingBehindAndTheNextPassFinishesIt() async throws {
        let fixture = try await NamingFixture.make(remote: [nil, nil, nil])
        let merger = VoiceAutoMergerFake(
            store: fixture.store,
            prints: ["S1", "S2", "S3"].reduce(into: [:]) { $0[$1] = Voiceprint(embedding: [1, 0]) })
        let naming = fixture.naming(voiceMerger: merger, events: [["Ana"]])
        try await fixture.store.database.write { db in
            try db.execute(sql: """
                CREATE TRIGGER failSecondFold BEFORE INSERT ON autoMergedVoice
                WHEN (SELECT COUNT(*) FROM autoMergedVoice) = 1
                BEGIN SELECT RAISE(ABORT, 'disk full'); END
                """)
        }

        let interrupted = await naming.execute(fixture.meeting.id)

        XCTAssertEqual(interrupted.autoMergedCount, 0)
        let history = try await fixture.store.transcriptCorrectionHistory(for: fixture.meeting.id)
        XCTAssertEqual(history, [])
        let unwritten = try await fixture.store.automaticMergeCorrectionIDs(for: fixture.meeting.id)
        XCTAssertEqual(unwritten, [])

        try await fixture.store.database.write { try $0.execute(sql: "DROP TRIGGER failSecondFold") }
        let resumed = await naming.execute(fixture.meeting.id)

        XCTAssertEqual(resumed.autoMergedCount, 2)
        XCTAssertEqual(resumed.applied.map(\.name), ["Ana"])
        let targets = try await fixture.store.autoMergedVoiceTargets(for: fixture.meeting.id)
        XCTAssertEqual(targets.count, 2)
    }

    func testAMultiPartyMeetingNeverPaysForOneOnOneVoiceprints() async throws {
        let fixture = try await NamingFixture.make(remote: [nil, nil])
        let merger = VoiceAutoMergerFake(store: fixture.store, prints: [:], extractionFails: true)
        let voices = VoiceMatchesFake([
            MeetingVoiceSuggestion(speakerLabel: "S1", name: "Ana", distance: 0.20, speechSeconds: 20)
        ])

        let report = await fixture.naming(
            voices: voices, voiceMerger: merger, events: [["Ana", "Bob", "Carla"]]
        ).execute(fixture.meeting.id)

        XCTAssertEqual(report.skips, [], "no 1:1 path is open, so no extraction runs")
        XCTAssertEqual(report.applied.map(\.name), ["Ana"], "Voice Memory still names the remembered voice")
    }

    func testAutoMergePreservesExistingDisplayNameEvenWhenNamedSpeakerHasLessSpeech() async throws {
        let store = try MeetingStore.inMemory()
        let meeting = Meeting(title: "Sync", startedAt: Date(timeIntervalSince1970: 1_000), lifecycleState: .ready)
        try await store.save(meeting)
        let s1 = Speaker(meetingID: meeting.id, label: "S1", displayName: "Alice")
        let s2 = Speaker(meetingID: meeting.id, label: "S2")
        try await store.save([s1, s2])
        try await store.save([
            TranscriptSegment(
                meetingID: meeting.id, speakerID: s1.id, channel: .system,
                text: "Short.", startTime: 0, endTime: 10, isFinal: true),
            TranscriptSegment(
                meetingID: meeting.id, speakerID: s2.id, channel: .system,
                text: "Much longer turn.", startTime: 11, endTime: 80, isFinal: true),
        ])

        let angle = acos(Float(1 - 0.38))
        let merger = VoiceAutoMergerFake(
            store: store,
            prints: [
                "S1": Voiceprint(embedding: [1, 0]),
                "S2": Voiceprint(embedding: [cos(angle), sin(angle)]),
            ])
        let report = await NameSpeakersBeforeSummary(
            library: .local(store: store),
            voices: nil,
            voiceMerger: merger,
            candidates: CalendarFake([["Alice"]]),
            proposer: nil,
            proposals: store,
            ownerName: { nil }
        ).execute(meeting.id)

        XCTAssertEqual(report.autoMergedCount, 1)
        let targets = try await store.autoMergedVoiceTargets(for: meeting.id)
        XCTAssertEqual(targets, [s2.id: s1.id])
        let fetched = try await QueryMeetingLibrary.local(store: store).detail(meeting.id)
        let detail = try XCTUnwrap(fetched)
        XCTAssertEqual(detail.speakers.first(where: { $0.id == s1.id })?.displayName, "Alice")
    }

    func testAutoMergedVoiceStorageRejectsSelfMergeAndCascadesOnSpeakerDelete() async throws {
        let store = try MeetingStore.inMemory()
        let meeting = Meeting(title: "Sync", startedAt: Date(timeIntervalSince1970: 1_000), lifecycleState: .ready)
        try await store.save(meeting)
        let s1 = Speaker(meetingID: meeting.id, label: "S1")
        let s2 = Speaker(meetingID: meeting.id, label: "S2")
        try await store.save([s1, s2])

        await assertThrowsAsync {
            try await store.database.write { [meeting] db in
                try MeetingStore.recordAutoMergedVoice(
                    meetingID: meeting.id, voiceID: s1.id, intoID: s1.id, at: Self.now, in: db)
            }
        }
        let emptyTargets = try await store.autoMergedVoiceTargets(for: meeting.id)
        XCTAssertTrue(emptyTargets.isEmpty)

        try await store.database.write { [meeting] db in
            try MeetingStore.recordAutoMergedVoice(
                meetingID: meeting.id, voiceID: s2.id, intoID: s1.id, at: Self.now, in: db)
        }
        let targets = try await store.autoMergedVoiceTargets(for: meeting.id)
        XCTAssertEqual(targets, [s2.id: s1.id])

        try await store.clearAutoMergedVoice(meetingID: meeting.id, voiceID: s2.id)
        let clearedTargets = try await store.autoMergedVoiceTargets(for: meeting.id)
        XCTAssertTrue(clearedTargets.isEmpty)

        try await store.database.write { [meeting] db in
            try MeetingStore.recordAutoMergedVoice(
                meetingID: meeting.id, voiceID: s2.id, intoID: s1.id, at: Self.now, in: db)
        }
        try await store.database.write { db in
            try db.execute(sql: "DELETE FROM speaker WHERE id = ?", arguments: [s1.id.rawValue.uuidString])
        }
        let cascadedTargets = try await store.autoMergedVoiceTargets(for: meeting.id)
        XCTAssertTrue(cascadedTargets.isEmpty)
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

    static func make(
        remote names: [String?], lines: [String: String] = [:], firstVoiceSeconds: Double = 8
    ) async throws -> Self {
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
                startTime: Double(index) * 100,
                endTime: Double(index) * 100 + (index == 0 ? firstVoiceSeconds : 8), isFinal: true)
        })
        return Self(store: store, meeting: meeting)
    }

    func naming(
        voices: VoiceMatchesFake? = nil,
        voiceMerger: VoiceAutoMergerFake? = nil,
        events: [[String]] = [],
        calendar: CalendarFake? = nil,
        proposer: ProposerFake? = nil,
        owner: String? = nil,
        excluded: Set<String> = [],
        budget: NameSpeakersBeforeSummary.Budget = .standard,
        clock: AskManualClock = AskManualClock(),
        isDeferred: @escaping @Sendable (AutomaticSpeakerNamingReport.Stage) async -> Bool = { _ in false },
        autoNameByVoiceEnabled: Bool = true
    ) -> NameSpeakersBeforeSummary {
        NameSpeakersBeforeSummary(
            library: .local(store: store),
            voices: voices,
            voiceMerger: voiceMerger,
            candidates: calendar ?? CalendarFake(events),
            proposer: proposer,
            proposals: store,
            ownerName: { owner },
            budget: budget,
            clock: clock.clock,
            now: { Date(timeIntervalSince1970: 1_784_337_600) },
            isDeferred: isDeferred,
            autoNameByVoiceEnabled: { autoNameByVoiceEnabled },
            excludedEntityNames: { excluded },
            onReport: { _ in })
    }

    func worker(_ provider: any SummaryProvider) -> ProcessPostCaptureJobs {
        ProcessPostCaptureJobs(
            store: store, audio: InertPostCaptureAudio(), summaries: StaticSummaryConfig(provider: provider),
            actions: InertCompletionActions())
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
    private let beforeReturning: @Sendable () -> Void
    private(set) var calls = 0

    init(_ events: [[String]], beforeReturning: @escaping @Sendable () -> Void = {}) {
        matched = MeetingNameCandidates(events: events)
        self.beforeReturning = beforeReturning
    }

    init(_ matched: MeetingNameCandidates) {
        self.matched = matched
        beforeReturning = {}
    }

    func candidates(around date: Date) async -> MeetingNameCandidates {
        calls += 1
        beforeReturning()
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

private enum NamingFakeError: Error {
    case galleryLocked
}

private func assertThrowsAsync(
    _ operation: () async throws -> Void, file: StaticString = #filePath, line: UInt = #line
) async {
    do {
        try await operation()
        XCTFail("expected an error", file: file, line: line)
    } catch {}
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

private struct VoiceAutoMergerFake: MeetingVoiceAutoMerging {
    let store: MeetingStore
    let prints: [String: Voiceprint]
    var extractionFails = false
    var duringExtraction: (@Sendable () async throws -> Void)?

    func extractVoiceprints(
        from detail: MeetingLibraryDetail,
        speakerLabels: [String]
    ) async throws -> [String: Voiceprint] {
        if extractionFails { throw NamingFakeError.galleryLocked }
        try await duringExtraction?()
        return prints.filter { speakerLabels.contains($0.key) }
    }

    func transcriptCorrectionHistory(for meetingID: MeetingID) async throws -> [TranscriptCorrectionEvent] {
        try await store.transcriptCorrectionHistory(for: meetingID)
    }

    func automaticMergeCorrectionIDs(for meetingID: MeetingID) async throws -> Set<UUID> {
        try await store.automaticMergeCorrectionIDs(for: meetingID)
    }

    func mergeVoices(_ voiceIDs: [SpeakerID], into intoID: SpeakerID, in meetingID: MeetingID) async throws -> Int {
        try await AutoMergeMeetingVoices(store: store, sourceDeviceID: UUID())
            .execute(voiceIDs, into: intoID, in: meetingID)
    }
}

private actor SummarySpyProvider: SummaryProvider {
    let name = "spy"
    var isAvailable: Bool { true }
    private(set) var lastSegments: [TranscriptSegment] = []

    func summarize(_ request: SummaryRequest) async throws -> SummaryDraft {
        lastSegments = request.segments
        return SummaryDraft(
            meetingID: request.meetingID,
            recipeID: request.recipe.id,
            language: request.targetLanguage,
            markdown: "Summary body",
            actionItems: [],
            fingerprint: SummaryFingerprint.compute(request: request, providerID: name))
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
