import ApplicationKit
import Foundation
import PortavozCore
import StorageKit
import XCTest

final class RenameMeetingSpeakerTests: XCTestCase {
    private let meetingID = MeetingID()

    func testNamesAnUnnamedSpeakerAndCarriesTheNameIntoTheSummary() async throws {
        let fixture = try await makeFixture(summary: "S1 opened the budget review.")

        let result = try await RenameMeetingSpeaker.local(store: fixture.store)
            .execute(request(fixture.unnamed, name: "  Elena  "))

        XCTAssertEqual(result.speaker.displayName, "Elena")
        guard case .updated = result.summary else {
            return XCTFail("the summary should now name Elena: \(result.summary)")
        }
        let detail = try await QueryMeetingLibrary.local(store: fixture.store).detail(meetingID)
        XCTAssertEqual(detail?.speakers.first { $0.id == fixture.unnamed.id }?.displayName, "Elena")
        XCTAssertEqual(detail?.summary?.markdown, "Elena opened the budget review.")
    }

    func testStaleRowNeverOverwritesANameSetElsewhere() async throws {
        let fixture = try await makeFixture(summary: "S1 opened the budget review.")
        var renamedInDetail = fixture.unnamed
        renamedInDetail.displayName = "Ana"
        try await fixture.store.save([renamedInDetail])

        do {
            _ = try await RenameMeetingSpeaker.local(store: fixture.store)
                .execute(request(fixture.unnamed, name: "Elena"))
            XCTFail("a Today row that still showed S1 must not overwrite Ana")
        } catch {
            XCTAssertEqual(error as? RenameMeetingSpeakerError, .alreadyNamed("Ana"))
        }
        let detail = try await QueryMeetingLibrary.local(store: fixture.store).detail(meetingID)
        XCTAssertEqual(detail?.speakers.first { $0.id == fixture.unnamed.id }?.displayName, "Ana")
        XCTAssertEqual(detail?.summary?.markdown, "S1 opened the budget review.", "the summary is untouched")
    }

    func testNamingASpeakerWhatItIsAlreadyCalledSucceeds() async throws {
        let fixture = try await makeFixture(summary: nil)
        var renamedInDetail = fixture.unnamed
        renamedInDetail.displayName = "Elena"
        try await fixture.store.save([renamedInDetail])

        let result = try await RenameMeetingSpeaker.local(store: fixture.store)
            .execute(request(fixture.unnamed, name: " elena "))

        XCTAssertEqual(result.speaker.displayName, "Elena")
    }

    func testTheWriteItselfRefusesANameAnotherSpeakerHas() async throws {
        let fixture = try await makeFixture(summary: nil)

        let write = try await fixture.store.renameSpeaker(
            fixture.unnamed.id, in: meetingID,
            expectedLabel: fixture.unnamed.label, expectedDisplayName: nil, to: "CARLOS")

        guard case .nameInUse("Carlos") = write else { return XCTFail("\(write)") }
        let detail = try await QueryMeetingLibrary.local(store: fixture.store).detail(meetingID)
        XCTAssertNil(detail?.speakers.first { $0.id == fixture.unnamed.id }?.displayName)
    }

    func testMissingMeetingOrSpeakerIsAnErrorNotASilentSuccess() async throws {
        let fixture = try await makeFixture(summary: nil)
        let useCase = RenameMeetingSpeaker.local(store: fixture.store)

        let ghost = Speaker(meetingID: meetingID, label: "S9")
        await assertThrows(.speakerNotFound) { try await useCase.execute(self.request(ghost, name: "Elena")) }

        try await fixture.store.delete(meetingID)
        await assertThrows(.meetingNotFound) {
            try await useCase.execute(self.request(fixture.unnamed, name: "Elena"))
        }
    }

    func testFreeTextIsValidatedLikeTheCandidates() async throws {
        let fixture = try await makeFixture(summary: nil)
        let useCase = RenameMeetingSpeaker.local(store: fixture.store)

        await assertThrows(.nameInUse("Carlos")) {
            try await useCase.execute(self.request(fixture.unnamed, name: "carlos"))
        }
        await assertThrows(.ownerName) {
            try await useCase.execute(self.request(fixture.unnamed, name: "Marta Rios", owner: "Marta Ríos"))
        }
        await assertThrows(.emptyName) {
            try await useCase.execute(self.request(fixture.unnamed, name: "   "))
        }
    }

    func testSummaryRewriteFailureIsReportedAfterTheNameIsSaved() async throws {
        let fixture = try await makeFixture(summary: nil)
        let useCase = RenameMeetingSpeaker(
            library: .local(store: fixture.store),
            speakers: fixture.store,
            summaries: FailingSummaryRewriteStore())

        let result = try await useCase.execute(request(fixture.unnamed, name: "Elena"))

        XCTAssertEqual(result.speaker.displayName, "Elena")
        XCTAssertEqual(result.summary, .failed)
    }

    // MARK: - Fixture

    private struct Fixture {
        let store: MeetingStore
        let unnamed: Speaker
    }

    private func makeFixture(summary: String?) async throws -> Fixture {
        let store = try MeetingStore.inMemory()
        try await store.save(Meeting(id: meetingID, title: "Budget", startedAt: Date(timeIntervalSince1970: 1_000)))
        let me = Speaker(meetingID: meetingID, label: "Me", isMe: true)
        let unnamed = Speaker(meetingID: meetingID, label: "S1")
        let carlos = Speaker(meetingID: meetingID, label: "S2", displayName: "Carlos")
        try await store.save([me, unnamed, carlos])
        if let summary {
            try await store.saveSummary(SummaryDraft(
                meetingID: meetingID, recipeID: Recipe.general.id, language: "en",
                markdown: summary, actionItems: []))
        }
        return Fixture(store: store, unnamed: unnamed)
    }

    private func request(
        _ speaker: Speaker,
        name: String,
        owner: String? = nil
    ) -> RenameMeetingSpeakerRequest {
        RenameMeetingSpeakerRequest(
            meetingID: meetingID,
            speakerID: speaker.id,
            expectedLabel: speaker.label,
            expectedDisplayName: nil,
            newName: name,
            ownerName: owner)
    }

    private func assertThrows(
        _ expected: RenameMeetingSpeakerError,
        file: StaticString = #filePath,
        line: UInt = #line,
        _ body: () async throws -> RenameMeetingSpeakerResult
    ) async {
        do {
            _ = try await body()
            XCTFail("expected \(expected)", file: file, line: line)
        } catch {
            XCTAssertEqual(error as? RenameMeetingSpeakerError, expected, file: file, line: line)
        }
    }
}

private struct FailingSummaryRewriteStore: SummaryRewriteStore {
    struct Failure: Error {}

    func rewriteCurrentSummary(
        meetingID: MeetingID,
        _ rewrite: @escaping @Sendable (SummaryDraft) -> SummaryDraft?
    ) async throws -> Int? {
        throw Failure()
    }
}
