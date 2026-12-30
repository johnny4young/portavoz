import Foundation
import PortavozCore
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

    func testTheTranscriptIsAskedWhenTheOnlyInviteeIsRefusedOrUncertain() async throws {
        let detail = Self.oneOnOneDetail(line: "Hola, soy Nadia.")
        func suggest(
            certain: Bool = true, declined: [String] = [], model: String?, allowsModel: Bool = true
        ) async throws -> (names: [String], calls: Int) {
            let proposer = SpeakerNameProposer(proposals: model.map { [.init(label: "S1", name: $0)] } ?? [])
            let suggestions = try await SuggestMeetingSpeakerNames(
                library: QueryMeetingLibrary(reader: SpeakerNameLibraryReader(detail: detail)),
                candidates: SpeakerNameCandidates(events: [["Ana"]], guestsAreCertain: certain),
                proposer: proposer)
                .execute(.init(meetingID: detail.meeting.id, allowsModel: allowsModel, declinedNames: declined))
            return (suggestions.map(\.name), await proposer.calls.count)
        }
        let certain = try await suggest(model: "Nadia")
        XCTAssertEqual(certain.names, ["Ana"])
        XCTAssertEqual(certain.calls, 0)
        for (certain, declined) in [(true, ["ANA"]), (false, [])] {
            let said = try await suggest(certain: certain, declined: declined, model: "Nadia")
            XCTAssertEqual(said.names, ["Nadia"])
            XCTAssertEqual(said.calls, 1)
        }
        let silent = try await suggest(certain: false, model: nil)
        XCTAssertEqual(silent.names, ["Ana"], "the invitee is still worth a suggestion")
        let withoutModel = try await suggest(certain: false, model: "Nadia", allowsModel: false)
        XCTAssertEqual(withoutModel.names, ["Ana"])
        let refusedAgain = try await suggest(declined: ["Ana"], model: "Ana")
        XCTAssertEqual(refusedAgain.names, [])
    }

    func testAModelThatCannotAnswerLeavesTheUncertainInvitee() async throws {
        struct Deferred: PostCaptureDeferrableError { var postCaptureRetryDelay: TimeInterval? { 60 } }
        let detail = Self.oneOnOneDetail()
        func suggest(throwing error: any Error, declined: [String] = []) async throws -> [String] {
            try await SuggestMeetingSpeakerNames(
                library: QueryMeetingLibrary(reader: SpeakerNameLibraryReader(detail: detail)),
                candidates: SpeakerNameCandidates(events: [["Ana"]], guestsAreCertain: false),
                proposer: SpeakerNameProposer(proposals: [], error: error))
                .execute(.init(meetingID: detail.meeting.id, declinedNames: declined)).map(\.name)
        }
        let standIn = try await suggest(throwing: SpeakerNameTestError.generation)
        XCTAssertEqual(standIn, ["Ana"])
        for (error, declined) in [
            (SpeakerNameTestError.generation, ["Ana"]), (CancellationError(), []), (Deferred(), []),
        ] as [(any Error, [String])] {
            do {
                let names = try await suggest(throwing: error, declined: declined)
                XCTFail("\(error) must reach the caller, not \(names)")
            } catch {}
        }
    }

    private static func oneOnOneDetail(line: String = "Sounds good, let's share screen.") -> MeetingLibraryDetail {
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
                    text: line,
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
    let guestsAreCertain: Bool
    private(set) var requestedDates: [Date] = []

    /// One matched calendar event carrying `names`.
    init(names: [String]) {
        self.events = [names]
        guestsAreCertain = true
    }

    init(events: [[String]], guestsAreCertain: Bool = true) {
        self.events = events
        self.guestsAreCertain = guestsAreCertain
    }

    func candidates(for meetingID: MeetingID, around date: Date) async -> MeetingNameCandidates {
        requestedDates.append(date)
        return MeetingNameCandidates(events: events, guestsAreCertain: guestsAreCertain)
    }
}

private actor SpeakerNameProposer: MeetingSpeakerNameProposing {
    struct Call: Sendable {
        let segments: [TranscriptSegment]
        let speakers: [Speaker]
        let attendees: [String]
    }

    let proposals: [MeetingNameProposal]
    let error: (any Error)?
    private(set) var calls: [Call] = []

    init(
        proposals: [MeetingNameProposal],
        error: (any Error)? = nil
    ) {
        self.proposals = proposals
        self.error = error
    }

    func proposeNames(
        segments: [TranscriptSegment],
        speakers: [Speaker],
        attendeeCandidates: [String]
    ) async throws -> [MeetingNameProposal] {
        calls.append(Call(
            segments: segments,
            speakers: speakers,
            attendees: attendeeCandidates))
        if let error { throw error }
        return proposals
    }
}

private enum SpeakerNameTestError: Error {
    case generation
}
