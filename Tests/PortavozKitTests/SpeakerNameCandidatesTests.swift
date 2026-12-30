import ApplicationKit
import Foundation
import PortavozCore
import StorageKit
import XCTest

final class SpeakerNameCandidatesTests: XCTestCase {
    func testMergeKeepsOneSpellingPerNameFromTheMostLikelySourceAndNeverTheOwner() {
        let known = KnownSpeakerNames(
            meetingStartedAt: Date(),
            previousCast: ["Ana Gómez"],
            people: ["ana gomez", "Luis"],
            recent: ["Luis", "Johnny Young", "Marta"])

        let merged = SpeakerNameCandidates.merge(
            invitees: ["Marta  Ruiz"], rememberedVoices: ["Nora", "LUIS"], known: known, ownerName: "johnny young")

        XCTAssertEqual(merged.map(\.name), ["Marta Ruiz", "Ana Gómez", "Nora", "LUIS", "Marta"])
        XCTAssertEqual(merged.map(\.source), [.invitee, .previousCast, .rememberedVoice, .rememberedVoice, .recent])
    }

    func testMatchingPrefersNamesThenWordsThatStartWithWhatWasTyped() {
        let candidates = names(["Pablo Andrés", "Andrea", "Sandra", "Luis"])

        XCTAssertEqual(
            SpeakerNameCandidates.matching(candidates, query: "and").map(\.name),
            ["Andrea", "Pablo Andrés", "Sandra"])
        XCTAssertEqual(SpeakerNameCandidates.matching(candidates, query: "  ", limit: 2).map(\.name),
                       ["Pablo Andrés", "Andrea"], "an empty query lists the most likely names")
        XCTAssertTrue(SpeakerNameCandidates.matching(candidates, query: "zz").isEmpty)
    }

    func testCloseMatchCatchesATypoOfAKnownName() {
        let candidates = names(["Alejandro Gonzalez", "Ana", "Marta"])

        XCTAssertEqual(
            SpeakerNameCandidates.closeMatch(for: "Alejandro Gonzales", in: candidates)?.name,
            "Alejandro Gonzalez")
        XCTAssertEqual(SpeakerNameCandidates.closeMatch(for: "Mrata", in: candidates)?.name, nil,
                       "a transposition in a short name is two edits")
        XCTAssertEqual(SpeakerNameCandidates.closeMatch(for: "Martha", in: candidates)?.name, "Marta")
        XCTAssertNil(SpeakerNameCandidates.closeMatch(for: "alejandro gonzalez", in: candidates),
                     "the same name in another case is not a typo")
        XCTAssertNil(SpeakerNameCandidates.closeMatch(for: "Ann", in: candidates), "too short to guess")
    }

    func testCloseMatchTreatsATakenNameAsExactAndNeverOffersIt() {
        let candidates = names(["Marta", "Marti", "Carla"])
        let taken: Set<String> = ["marta"]

        XCTAssertNil(
            SpeakerNameCandidates.closeMatch(for: "Marta", in: candidates, excluding: taken),
            "typing a name another voice carries is an exact match, not a typo of Marti")
        XCTAssertEqual(
            SpeakerNameCandidates.closeMatch(for: "Martu", in: candidates, excluding: taken)?.name, "Marti",
            "a taken name is skipped as a suggestion")
        XCTAssertNil(SpeakerNameCandidates.closeMatch(for: "Marto", in: candidates, excluding: ["marti", "marta"]))
    }

    func testStoreListsTheCastBeforeRefinePeopleAndRecentNames() async throws {
        let store = try MeetingStore.inMemory()
        let earlier = Meeting(title: "Earlier", startedAt: Date(timeIntervalSince1970: 1_000))
        let later = Meeting(title: "Later", startedAt: Date(timeIntervalSince1970: 2_000))
        let current = Meeting(title: "Current", startedAt: Date(timeIntervalSince1970: 3_000))
        for meeting in [earlier, later, current] { try await store.save(meeting) }
        try await store.save([
            Speaker(meetingID: earlier.id, label: "S1", displayName: "Marta"),
            Speaker(meetingID: later.id, label: "S1", displayName: "Luis"),
            Speaker(meetingID: later.id, label: "Me", displayName: "Owner", isMe: true)
        ])
        let replaced = Speaker(meetingID: current.id, label: "S1", displayName: "Ana")
        try await store.save([replaced])
        let segment = TranscriptSegment(
            meetingID: current.id, speakerID: replaced.id, channel: .system,
            text: "Hola a todos.", startTime: 0, endTime: 4, isFinal: true)
        try await store.save([segment])
        let fresh = Speaker(meetingID: current.id, label: "S1")
        try await store.applyRefinedCast(
            for: current.id, expectedTranscriptRevision: 0, language: "es",
            speakers: [fresh],
            segments: [TranscriptSegment(
                meetingID: current.id, speakerID: fresh.id, channel: .system,
                text: "Hola a todos.", startTime: 0, endTime: 4, isFinal: true)])

        let known = try await store.knownSpeakerNames(for: current.id, recentLimit: 10)

        XCTAssertEqual(known?.meetingStartedAt, current.startedAt)
        XCTAssertEqual(known?.previousCast, ["Ana"])
        XCTAssertEqual(known?.recent, ["Luis", "Marta"], "most recent meeting first, never the owner's voice")
        let missing = try await store.knownSpeakerNames(for: MeetingID(), recentLimit: 10)
        XCTAssertNil(missing)
    }

    func testUseCaseAddsInviteesAndDropsTheOwner() async throws {
        let store = try MeetingStore.inMemory()
        let meeting = Meeting(title: "Sync", startedAt: Date(timeIntervalSince1970: 5_000))
        try await store.save(meeting)
        let calendar = FixedCalendar(names: ["Owner Name", "Nora"])

        let candidates = try await ListSpeakerNameCandidates(
            names: store, calendar: calendar, rememberedVoices: { ["Ilse"] }, ownerName: { "owner name" }
        )(meeting.id)

        XCTAssertEqual(candidates.map(\.name), ["Nora", "Ilse"])
        let asked = await calendar.askedAround
        XCTAssertEqual(asked, [meeting.startedAt])
    }

    private func names(_ values: [String]) -> [SpeakerNameCandidate] {
        values.compactMap { SpeakerNameCandidate(name: $0, source: .recent) }
    }
}

private actor FixedCalendar: MeetingNameCandidateProviding {
    let names: [String]
    private(set) var askedAround: [Date] = []

    init(names: [String]) { self.names = names }

    func candidates(for meetingID: MeetingID, around date: Date) async -> MeetingNameCandidates {
        askedAround.append(date)
        return MeetingNameCandidates(events: [names])
    }
}
