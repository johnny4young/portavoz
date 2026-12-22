import Foundation
import IntelligenceKit
import PortavozCore
import StorageKit
import XCTest

@testable import ApplicationKit

final class SuggestMeetingSpeakerNamesTests: XCTestCase {
    func testCoordinatesOneMeetingSnapshotAndVerifiesEveryProposal() async throws {
        let fixture = SpeakerNameFixture()
        let reader = SpeakerNameLibraryReader(detail: fixture.detail)
        let candidates = SpeakerNameCandidates(names: ["Pedro Gómez"])
        let proposer = SpeakerNameProposer(proposals: [
            .init(label: "S1", name: "Carolina"),
            .init(label: "S2", name: "Pedro"),
            .init(label: "S3", name: "Ignored"),
            .init(label: "Me", name: "Carolina"),
            .init(label: "S9", name: "Fabricated"),
        ])
        let useCase = SuggestMeetingSpeakerNames(
            library: QueryMeetingLibrary(reader: reader),
            candidates: candidates,
            proposer: proposer)

        let suggestions = try await useCase.execute(.init(meetingID: fixture.meeting.id))

        XCTAssertEqual(suggestions.map(\.label), ["S1", "S2"])
        XCTAssertEqual(suggestions.map(\.name), ["Carolina", "Pedro"])
        XCTAssertEqual(suggestions.map(\.evidence), [
            .transcript("Hola, soy Carolina."),
            .calendarCandidate("Pedro Gómez"),
        ])
        let detailRequests = await reader.detailRequests
        let requestedDates = await candidates.requestedDates
        XCTAssertEqual(detailRequests, [fixture.meeting.id])
        XCTAssertEqual(requestedDates, [fixture.meeting.startedAt])
        let calls = await proposer.calls
        XCTAssertEqual(calls.count, 1)
        XCTAssertEqual(calls.first?.attendees, ["Pedro Gómez"])
        XCTAssertEqual(calls.first?.speakers.map(\.label), ["Me", "S1", "S2", "S3"])
        XCTAssertEqual(calls.first?.segments.map(\.text), ["Hola, soy Carolina."])
    }

    func testTheNoModelPassReadsTheCalendarButNeverCallsAModel() async throws {
        let fixture = SpeakerNameFixture()
        let candidates = SpeakerNameCandidates(names: ["Pedro Gómez"])
        let proposer = SpeakerNameProposer(proposals: [.init(label: "S1", name: "Carolina")])
        let useCase = SuggestMeetingSpeakerNames(
            library: QueryMeetingLibrary(reader: SpeakerNameLibraryReader(detail: fixture.detail)),
            candidates: candidates,
            proposer: proposer)

        // Two unnamed voices: the 1:1 rule cannot pick, and no model may guess.
        let suggestions = try await useCase.execute(.init(meetingID: fixture.meeting.id, allowsModel: false))

        XCTAssertTrue(suggestions.isEmpty)
        let requestedDates = await candidates.requestedDates
        let calls = await proposer.calls
        XCTAssertEqual(requestedDates, [fixture.meeting.startedAt])
        XCTAssertTrue(calls.isEmpty)
    }

    func testNoUnnamedRemoteSpeakerSkipsCalendarAndGeneration() async throws {
        let fixture = SpeakerNameFixture(allRemoteSpeakersNamed: true)
        let candidates = SpeakerNameCandidates(names: ["Pedro"])
        let proposer = SpeakerNameProposer(proposals: [])
        let useCase = SuggestMeetingSpeakerNames(
            library: QueryMeetingLibrary(reader: SpeakerNameLibraryReader(detail: fixture.detail)),
            candidates: candidates,
            proposer: proposer)

        let suggestions = try await useCase.execute(.init(meetingID: fixture.meeting.id))

        XCTAssertTrue(suggestions.isEmpty)
        let requestedDates = await candidates.requestedDates
        let calls = await proposer.calls
        XCTAssertTrue(requestedDates.isEmpty)
        XCTAssertTrue(calls.isEmpty)
    }

    func testMissingMeetingIsTypedAndSkipsCapabilities() async {
        let candidates = SpeakerNameCandidates(names: [])
        let proposer = SpeakerNameProposer(proposals: [])
        let useCase = SuggestMeetingSpeakerNames(
            library: QueryMeetingLibrary(reader: SpeakerNameLibraryReader(detail: nil)),
            candidates: candidates,
            proposer: proposer)

        do {
            _ = try await useCase.execute(.init(meetingID: MeetingID()))
            XCTFail("a missing meeting must stop before calendar or generation")
        } catch {
            XCTAssertEqual(error as? SuggestMeetingSpeakerNamesError, .meetingNotFound)
        }
        let requestedDates = await candidates.requestedDates
        let calls = await proposer.calls
        XCTAssertTrue(requestedDates.isEmpty)
        XCTAssertTrue(calls.isEmpty)
    }

    func testGenerationFailurePropagatesWithoutReturningUnverifiedNames() async {
        let fixture = SpeakerNameFixture()
        let proposer = SpeakerNameProposer(
            proposals: [.init(label: "S1", name: "Carolina")],
            error: SpeakerNameTestError.generation)
        let useCase = SuggestMeetingSpeakerNames(
            library: QueryMeetingLibrary(reader: SpeakerNameLibraryReader(detail: fixture.detail)),
            candidates: SpeakerNameCandidates(names: []),
            proposer: proposer)

        do {
            _ = try await useCase.execute(.init(meetingID: fixture.meeting.id))
            XCTFail("generation failure must stay visible")
        } catch {
            XCTAssertEqual(error as? SpeakerNameTestError, .generation)
        }
    }

    func testVerificationNormalizesNamesRejectsSubstringsAndDeduplicatesLabels() {
        let proposals = [
            MeetingNameProposal(label: " S1 ", name: "  ANA  "),
            MeetingNameProposal(label: "S2", name: "Gómez"),
            MeetingNameProposal(label: "S2", name: "Pedro"),
            MeetingNameProposal(label: "S3", name: "Lysis"),
            MeetingNameProposal(label: "S4", name: "Ped"),
        ]

        let verified = SuggestMeetingSpeakerNames.verified(
            proposals,
            transcriptLines: ["Ana confirmó el plan.", "The analysis is complete."],
            unnamedLabels: ["S1", "S2", "S3", "S4"],
            attendeeCandidates: ["Pedro Gómez"])

        XCTAssertEqual(verified.map(\.label), ["S1", "S2"])
        XCTAssertEqual(verified.map(\.name), ["ANA", "Gómez"])
        XCTAssertEqual(verified.map(\.evidence), [
            .transcript("Ana confirmó el plan."),
            .calendarCandidate("Pedro Gómez"),
        ])
    }

    /// Field failure 2026-07-22: "John" suggested for four speakers at once —
    /// every mention of the owner's name is "evidence" for anyone.
    func testTheSameNameOnSeveralSpeakersIsEvidenceForNone() {
        let proposals = [
            MeetingNameProposal(label: "S2", name: "John"),
            MeetingNameProposal(label: "S5", name: "John"),
            MeetingNameProposal(label: "S8", name: "john"),
            MeetingNameProposal(label: "S4", name: "Reinaldo"),
        ]
        let verified = SuggestMeetingSpeakerNames.verified(
            proposals,
            transcriptLines: ["John, what do you think?", "Reinaldo presentó el demo."],
            unnamedLabels: ["S2", "S4", "S5", "S8"],
            attendeeCandidates: [])
        XCTAssertEqual(verified.map(\.name), ["Reinaldo"],
            "an ambiguous name must drop every one of its instances")
    }

    func testOwnerNameAndItsShortFormsAreNeverSuggested() {
        XCTAssertTrue(SuggestMeetingSpeakerNames.isOwnerAddressed("John", owner: "Johnny"))
        XCTAssertTrue(SuggestMeetingSpeakerNames.isOwnerAddressed("Johnny", owner: "Johnny Young"))
        XCTAssertTrue(SuggestMeetingSpeakerNames.isOwnerAddressed("johnny young", owner: "Johnny Young"))
        XCTAssertFalse(SuggestMeetingSpeakerNames.isOwnerAddressed("Jon", owner: "Johnny"),
            "three letters is too weak to claim a short form")
        XCTAssertFalse(SuggestMeetingSpeakerNames.isOwnerAddressed("Daniel", owner: "Johnny"))
        XCTAssertFalse(SuggestMeetingSpeakerNames.isOwnerAddressed("Ana", owner: nil))

        let verified = SuggestMeetingSpeakerNames.verified(
            [MeetingNameProposal(label: "S2", name: "John")],
            transcriptLines: ["John, ¿qué opinas del release?"],
            unnamedLabels: ["S2"],
            attendeeCandidates: [],
            ownerName: "Johnny")
        XCTAssertTrue(verified.isEmpty,
            "people addressing the owner must not baptize other speakers")
    }

    func testNamesAlreadyAssignedToTheCastAreNotReproposed() {
        let verified = SuggestMeetingSpeakerNames.verified(
            [MeetingNameProposal(label: "S2", name: "José")],
            transcriptLines: ["Jose cerró el trato."],
            unnamedLabels: ["S2"],
            attendeeCandidates: [],
            takenNames: ["Jose"])
        XCTAssertTrue(verified.isEmpty,
            "a name a named speaker already carries is taken, accents aside")
    }

    func testOneOnOneCalendarShortcutSuggestsWithoutCallingProposer() async throws {
        let meeting = Meeting(title: "1:1", startedAt: Date(timeIntervalSince1970: 1_760_000_000))
        let me = Speaker(meetingID: meeting.id, label: "Me", isMe: true)
        let s1 = Speaker(meetingID: meeting.id, label: "S1")
        let detail = MeetingLibraryDetail(
            meeting: meeting,
            speakers: [me, s1],
            segments: [
                TranscriptSegment(
                    meetingID: meeting.id,
                    speakerID: s1.id,
                    channel: .system,
                    text: "Sounds good, let's share screen.",
                    startTime: 0,
                    endTime: 4,
                    isFinal: true)
            ],
            summary: nil,
            summaryVersion: nil)
        let proposer = SpeakerNameProposer(proposals: [], error: SpeakerNameTestError.generation)
        let useCase = SuggestMeetingSpeakerNames(
            library: QueryMeetingLibrary(reader: SpeakerNameLibraryReader(detail: detail)),
            candidates: SpeakerNameCandidates(names: ["Johnny Young", "Reinaldo"]),
            proposer: proposer)

        let suggestions = try await useCase.execute(
            .init(meetingID: meeting.id, ownerName: "Johnny Young"))

        XCTAssertEqual(suggestions, [
            MeetingNameSuggestion(
                label: "S1",
                name: "Reinaldo",
                evidence: .calendarCandidate("Reinaldo"))
        ])
        let calls = await proposer.calls
        XCTAssertTrue(calls.isEmpty, "deterministic 1:1 match must not invoke any LLM")
    }

    func testOverlappingCalendarEventsNeverTakeTheOneOnOneShortcut() async throws {
        let detail = Self.oneOnOneDetail()
        let proposer = SpeakerNameProposer(proposals: [])
        // Merged, the second booking adds no eligible name, so a flattened
        // list would still read as a 1:1 with Reinaldo.
        let useCase = SuggestMeetingSpeakerNames(
            library: QueryMeetingLibrary(reader: SpeakerNameLibraryReader(detail: detail)),
            candidates: SpeakerNameCandidates(events: [["Johnny Young", "Reinaldo"], ["Johnny Young"]]),
            proposer: proposer)

        let suggestions = try await useCase.execute(
            .init(meetingID: detail.meeting.id, ownerName: "Johnny Young"))

        XCTAssertTrue(suggestions.isEmpty)
        let calls = await proposer.calls
        XCTAssertEqual(calls.count, 1, "a double booking can't say which invitee joined; the model decides")
        XCTAssertEqual(calls.first?.attendees, ["Johnny Young", "Reinaldo"])
    }

    func testOneOnOneShortcutWithoutOwnerNameAndDuplicateAttendees() async throws {
        let detail = Self.oneOnOneDetail()
        let proposer = SpeakerNameProposer(proposals: [], error: SpeakerNameTestError.generation)
        let useCase = SuggestMeetingSpeakerNames(
            library: QueryMeetingLibrary(reader: SpeakerNameLibraryReader(detail: detail)),
            candidates: SpeakerNameCandidates(events: [["Reinaldo", "reinaldo ", " Reinaldo"]]),
            proposer: proposer)

        let suggestions = try await useCase.execute(.init(meetingID: detail.meeting.id, ownerName: nil))

        XCTAssertEqual(suggestions, [
            MeetingNameSuggestion(label: "S1", name: "Reinaldo", evidence: .calendarCandidate("Reinaldo"))
        ])
        XCTAssertNil(
            SuggestMeetingSpeakerNames.deterministicOneOnOneSuggestion(
                unnamedLabels: ["S1"],
                attendeeCandidates: ["Johnny Young", "Reinaldo"],
                ownerName: nil),
            "without an owner name the owner's own invite entry keeps the event ambiguous")
    }

    private static func oneOnOneDetail() -> MeetingLibraryDetail {
        let meeting = Meeting(title: "1:1", startedAt: Date(timeIntervalSince1970: 1_760_000_000))
        let me = Speaker(meetingID: meeting.id, label: "Me", isMe: true)
        let s1 = Speaker(meetingID: meeting.id, label: "S1")
        let detail = MeetingLibraryDetail(
            meeting: meeting,
            speakers: [me, s1],
            segments: [
                TranscriptSegment(
                    meetingID: meeting.id,
                    speakerID: s1.id,
                    channel: .system,
                    text: "Sounds good, let's share screen.",
                    startTime: 0,
                    endTime: 4,
                    isFinal: true)
            ],
            summary: nil,
            summaryVersion: nil)
        return detail
    }

    func testOneOnOneShortcutDeclinesWhenMultipleCandidatesOrSpeakersRemain() {
        XCTAssertNil(
            SuggestMeetingSpeakerNames.deterministicOneOnOneSuggestion(
                unnamedLabels: ["S1"],
                attendeeCandidates: ["Ana", "Carlos"],
                ownerName: "Johnny"))
        XCTAssertNil(
            SuggestMeetingSpeakerNames.deterministicOneOnOneSuggestion(
                unnamedLabels: ["S1", "S2"],
                attendeeCandidates: ["Ana"],
                ownerName: "Johnny"))
        XCTAssertNil(
            SuggestMeetingSpeakerNames.deterministicOneOnOneSuggestion(
                unnamedLabels: ["S1"],
                attendeeCandidates: ["Ana"],
                ownerName: "Johnny",
                takenNames: ["Ana"]))
    }

    func testLinkedEventBreaksOverlappingBookingTieAcrossAllFiveCallSites() async throws {
        let store = try MeetingStore.inMemory()
        let meeting = Meeting(title: "Sync", startedAt: Date(timeIntervalSince1970: 1_000), lifecycleState: .ready)
        try await store.save(meeting)
        let s1 = Speaker(meetingID: meeting.id, label: "S1")
        try await store.save([s1])
        try await store.save([
            TranscriptSegment(
                meetingID: meeting.id, speakerID: s1.id, channel: .system,
                text: "Let us review the architecture.", startTime: 0, endTime: 5, isFinal: true)
        ])

        let calendar = MeetingScopedCalendarFake(
            byMeeting: [meeting.id: MeetingNameCandidates(events: [["Elena Vargas"]])],
            fallback: MeetingNameCandidates(events: [["Elena Vargas"], ["Carlos Mendez", "Sofia Ruiz"]]))

        // 1. SuggestMeetingSpeakerNames
        let proposer = SpeakerNameProposer(proposals: [])
        let suggestions = try await SuggestMeetingSpeakerNames(
            library: .local(store: store),
            candidates: calendar,
            proposer: proposer
        ).execute(.init(meetingID: meeting.id, allowsModel: false))
        XCTAssertEqual(suggestions.map(\.name), ["Elena Vargas"])

        // 2. ListSpeakerNameCandidates
        let listed = try await ListSpeakerNameCandidates(
            names: store,
            calendar: calendar,
            ownerName: { nil }
        ).execute(meeting.id)
        XCTAssertEqual(listed.map(\.name), ["Elena Vargas"])

        // 3. SummarySpeakerRename.knownNames
        let fetched = try await QueryMeetingLibrary.local(store: store).detail(meeting.id)
        let detail = try XCTUnwrap(fetched)
        let summaryKnown = await SummarySpeakerRename.knownNames(
            in: detail, candidates: calendar, ownerName: nil)
        XCTAssertEqual(summaryKnown, ["Elena Vargas"])

        // 4. NameSpeakersBeforeSummary
        let report = await NameSpeakersBeforeSummary(
            library: .local(store: store),
            voices: nil,
            candidates: calendar,
            proposer: nil,
            proposals: store,
            ownerName: { nil }
        ).execute(meeting.id)
        XCTAssertEqual(report.applied.map(\.name), ["Elena Vargas"])

        // 5. ResolveAutomaticSpeakerName (longerNames uses candidates(for:around:))
        _ = try await ResolveAutomaticSpeakerName(
            library: .local(store: store),
            proposals: store,
            candidates: calendar,
            ownerName: { nil }
        ).execute(.init(meetingID: meeting.id, speakerID: s1.id, action: .undo))

        let requestedIDs = await calendar.requestedMeetingIDs
        XCTAssertEqual(requestedIDs.filter { $0 == meeting.id }.count, 5)
    }

    func testKnownPeoplePreFilterCapsAtTwelveAndNeverBypassesTranscriptEvidence() async throws {
        let meeting = Meeting(title: "Design", startedAt: Date(timeIntervalSince1970: 1_000))
        let me = Speaker(meetingID: meeting.id, label: "Me", isMe: true)
        let s1 = Speaker(meetingID: meeting.id, label: "S1")
        let s2 = Speaker(meetingID: meeting.id, label: "S2")
        // Mention 15 distinct known names in the transcript + 200 unmentioned names.
        let mentionedNames = (1...15).map { "Person\($0) Alvarez" }
        let unmentionedNames = (16...220).map { "Unmentioned\($0) Gomez" }
        let transcriptLine = mentionedNames.map { "Thanks \($0)." }.joined(separator: " ")
        let segment = TranscriptSegment(
            meetingID: meeting.id, speakerID: s1.id, channel: .system,
            text: transcriptLine, startTime: 0, endTime: 10, isFinal: true)
        let detail = MeetingLibraryDetail(
            meeting: meeting, speakers: [me, s1, s2], segments: [segment], summary: nil, summaryVersion: nil)

        let knownStore = KnownNamesFake(
            startedAt: meeting.startedAt,
            people: unmentionedNames + mentionedNames)
        let proposer = SpeakerNameProposer(proposals: [
            // S1 matches a known hint that IS in the transcript -> admitted as .transcript.
            .init(label: "S1", name: "Person1 Alvarez"),
            // S2 matches a known person NOT in the transcript -> MUST NOT be admitted via .calendarCandidate.
            .init(label: "S2", name: "Unmentioned20 Gomez"),
        ])

        let suggestions = try await SuggestMeetingSpeakerNames(
            library: QueryMeetingLibrary(reader: SpeakerNameLibraryReader(detail: detail)),
            candidates: SpeakerNameCandidates(names: []),
            proposer: proposer,
            knownNames: knownStore,
            rememberedVoiceNames: { ["UnmentionedVoice"] }
        ).execute(.init(meetingID: meeting.id))

        let calls = await proposer.calls
        XCTAssertEqual(calls.count, 1)
        XCTAssertEqual(calls[0].knownNameHints.count, 12, "hints must stay capped at 12 for 4096-token budget")
        XCTAssertEqual(calls[0].knownNameHints, Array(mentionedNames.prefix(12)))

        // Never-trust boundary: S1 verified via .transcript; S2 rejected (never admitted via .calendarCandidate).
        XCTAssertEqual(suggestions.map(\.label), ["S1"])
        XCTAssertEqual(suggestions.map(\.name), ["Person1 Alvarez"])
        if case .transcript = suggestions.first?.evidence {
            // expected
        } else {
            XCTFail("known person hint must require transcript evidence, never calendarCandidate")
        }

        // Verify prompt codec renders known hints in a separate transcript-evidence-only section.
        let prompt = SpeakerNamePromptCodec.prompt(
            segments: [segment],
            speakers: [me, s1, s2],
            attendeeCandidates: [],
            knownNameHints: calls[0].knownNameHints)
        XCTAssertTrue(prompt.user.contains("Known people mentioned in transcript"))
        XCTAssertTrue(prompt.user.contains("Person1 Alvarez"))
        XCTAssertFalse(prompt.user.contains("Calendar attendees"))
    }

    func testKnownNameHintsExcludeCommonParticlesAndMatchHyphenatedNamesInExcerpt() {
        let meeting = Meeting(title: "Sync", startedAt: Date(timeIntervalSince1970: 1_000))
        let s1 = Speaker(meetingID: meeting.id, label: "S1")
        let spanishLine = TranscriptSegment(
            meetingID: meeting.id, speakerID: s1.id, channel: .system,
            text: "Los temas del proyecto con las metas por cerrar van bien.",
            startTime: 0, endTime: 5, isFinal: true)
        let hyphenLine = TranscriptSegment(
            meetingID: meeting.id, speakerID: s1.id, channel: .system,
            text: "Thanks Jean for reviewing the patch.",
            startTime: 60, endTime: 65, isFinal: true)

        let filtered = SuggestMeetingSpeakerNames.filteredKnownNameHints(
            ["Carlos del Río", "María de los Ángeles", "Lukas van der Berg", "Jean-Luc Picard"],
            in: [spanishLine, hyphenLine])
        XCTAssertEqual(filtered, ["Jean-Luc Picard"])

        let excerpt = NamingExcerpt.build(
            segments: [spanishLine, hyphenLine],
            speakers: [s1],
            attendeeCandidates: [],
            knownNameHints: ["Jean-Luc Picard"],
            perSpeaker: 1)
        XCTAssertTrue(excerpt.contains("Thanks Jean for reviewing the patch."))

        // Prompt codec sanitizes control characters and respects the 240-char hint budget.
        let longHints = (1...12).map { "VeryLongGivenName\($0)\nVeryLongFamilyName\($0)" }
        let prompt = SpeakerNamePromptCodec.prompt(
            segments: [hyphenLine],
            speakers: [s1],
            knownNameHints: longHints)
        XCTAssertFalse(prompt.user.contains("VeryLongGivenName1\n"))
        XCTAssertFalse(prompt.user.contains("VeryLongGivenName12"))
    }
}

private struct SpeakerNameFixture {
    let meeting: Meeting
    let detail: MeetingLibraryDetail

    init(allRemoteSpeakersNamed: Bool = false) {
        let meeting = Meeting(title: "Planning", startedAt: Date(timeIntervalSince1970: 1_000))
        let me = Speaker(meetingID: meeting.id, label: "Me", isMe: true)
        let carolina = Speaker(
            meetingID: meeting.id,
            label: "S1",
            displayName: allRemoteSpeakersNamed ? "Carolina" : nil)
        let pedro = Speaker(
            meetingID: meeting.id,
            label: "S2",
            displayName: allRemoteSpeakersNamed ? "Pedro" : nil)
        let named = Speaker(meetingID: meeting.id, label: "S3", displayName: "Named")
        let segment = TranscriptSegment(
            meetingID: meeting.id,
            speakerID: carolina.id,
            channel: .system,
            text: "Hola, soy Carolina.",
            startTime: 0,
            endTime: 2,
            isFinal: true)
        self.meeting = meeting
        detail = MeetingLibraryDetail(
            meeting: meeting,
            speakers: [me, carolina, pedro, named],
            segments: [segment],
            summary: nil,
            summaryVersion: nil)
    }
}

private actor SpeakerNameLibraryReader: MeetingLibraryQueryReading {
    let detail: MeetingLibraryDetail?
    private(set) var detailRequests: [MeetingID] = []

    init(detail: MeetingLibraryDetail?) {
        self.detail = detail
    }

    func meetingLibraryMeetings(limit: Int?) async throws -> [Meeting] { [] }

    func meetingLibraryDetail(_ id: MeetingID) async throws -> MeetingLibraryDetail? {
        detailRequests.append(id)
        return detail
    }

    func meetingLibrarySearch(
        _ query: String,
        limit: Int
    ) async throws -> [LibrarySearchHit] { [] }

    func meetingLibraryOpenItems(limit: Int) async throws -> [LibraryOpenItem] { [] }
}

private actor SpeakerNameCandidates: MeetingNameCandidateProviding {
    let events: [[String]]
    private(set) var requestedDates: [Date] = []

    /// One matched calendar event carrying `names`.
    init(names: [String]) {
        self.events = [names]
    }

    init(events: [[String]]) {
        self.events = events
    }

    func candidates(around date: Date) async -> MeetingNameCandidates {
        requestedDates.append(date)
        return MeetingNameCandidates(events: events)
    }
}

private actor SpeakerNameProposer: MeetingSpeakerNameProposing {
    struct Call: Sendable {
        let segments: [TranscriptSegment]
        let speakers: [Speaker]
        let attendees: [String]
        let knownNameHints: [String]
    }

    let proposals: [MeetingNameProposal]
    let error: SpeakerNameTestError?
    private(set) var calls: [Call] = []

    init(
        proposals: [MeetingNameProposal],
        error: SpeakerNameTestError? = nil
    ) {
        self.proposals = proposals
        self.error = error
    }

    func proposeNames(
        segments: [TranscriptSegment],
        speakers: [Speaker],
        attendeeCandidates: [String]
    ) async throws -> [MeetingNameProposal] {
        try await proposeNames(
            segments: segments,
            speakers: speakers,
            attendeeCandidates: attendeeCandidates,
            knownNameHints: [])
    }

    func proposeNames(
        segments: [TranscriptSegment],
        speakers: [Speaker],
        attendeeCandidates: [String],
        knownNameHints: [String]
    ) async throws -> [MeetingNameProposal] {
        calls.append(Call(
            segments: segments,
            speakers: speakers,
            attendees: attendeeCandidates,
            knownNameHints: knownNameHints))
        if let error { throw error }
        return proposals
    }
}

private actor MeetingScopedCalendarFake: MeetingNameCandidateProviding {
    let byMeeting: [MeetingID: MeetingNameCandidates]
    let fallback: MeetingNameCandidates
    private(set) var requestedMeetingIDs: [MeetingID] = []

    init(byMeeting: [MeetingID: MeetingNameCandidates], fallback: MeetingNameCandidates) {
        self.byMeeting = byMeeting
        self.fallback = fallback
    }

    func candidates(around date: Date) async -> MeetingNameCandidates {
        fallback
    }

    func candidates(for meetingID: MeetingID, around date: Date) async -> MeetingNameCandidates {
        requestedMeetingIDs.append(meetingID)
        return byMeeting[meetingID] ?? fallback
    }
}

private struct KnownNamesFake: KnownSpeakerNameReading {
    let startedAt: Date
    let people: [String]

    func knownSpeakerNames(for meetingID: MeetingID, recentLimit: Int) async throws -> KnownSpeakerNames? {
        KnownSpeakerNames(meetingStartedAt: startedAt, previousCast: [], people: people, recent: [])
    }
}

private enum SpeakerNameTestError: Error {
    case generation
}
