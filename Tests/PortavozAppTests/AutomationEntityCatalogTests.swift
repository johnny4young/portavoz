import ApplicationKit
import Foundation
import GRDB
import PortavozCore
import XCTest

@testable import StorageKit
@testable import portavoz_app

final class AutomationEntityCatalogTests: XCTestCase {
    func testLookupRejectsUnboundedOrOversizedInputs() {
        XCTAssertThrowsError(try AutomationEntityLookup<MeetingID>(limit: 0)) {
            XCTAssertEqual($0 as? AutomationEntityLookupError, .invalidLimit)
        }
        XCTAssertThrowsError(try AutomationEntityLookup<MeetingID>(
            identifiers: (0...50).map { _ in MeetingID() })) {
            XCTAssertEqual(
                $0 as? AutomationEntityLookupError,
                .tooManyIdentifiers)
        }
        XCTAssertThrowsError(try AutomationEntityLookup<MeetingID>(
            matching: String(repeating: "a", count: 121))) {
            XCTAssertEqual($0 as? AutomationEntityLookupError, .queryTooLong)
        }
        // Refused before normalization, so padding cannot buy unbounded work.
        XCTAssertThrowsError(try AutomationEntityLookup<MeetingID>(
            matching: "a" + String(repeating: " ", count: 200) + "b")) {
            XCTAssertEqual($0 as? AutomationEntityLookupError, .queryTooLong)
        }
        XCTAssertThrowsError(try AutomationEntityLookup<MeetingID>(
            identifiers: [MeetingID()],
            matching: "ambiguous")) {
            XCTAssertEqual(
                $0 as? AutomationEntityLookupError,
                .conflictingSelectors)
        }
    }

    func testCatalogIsBoundedLiteralAndPreservesExactIdentifierOrder() async throws {
        let store = try MeetingStore.inMemory()
        let older = Meeting(
            title: "Budget 100%_review",
            startedAt: Date(timeIntervalSince1970: 100))
        let newer = Meeting(
            title: "Other meeting",
            startedAt: Date(timeIntervalSince1970: 200))
        let deleted = Meeting(
            title: "Budget 100%_deleted",
            startedAt: Date(timeIntervalSince1970: 300))
        try await store.save(older)
        try await store.save(newer)
        try await store.save(deleted)
        try await store.delete(deleted.id)

        let loader = LoadAutomationEntities(catalog: store)
        let literal = try await loader.meetings(AutomationEntityLookup(
            matching: "100%_",
            limit: 20))
        XCTAssertEqual(literal.map(\.id), [older.id])

        let exact = try await loader.meetings(AutomationEntityLookup(
            identifiers: [older.id, newer.id, older.id, deleted.id],
            limit: 4))
        XCTAssertEqual(exact.map(\.id), [older.id, newer.id])

        let suggested = try await loader.meetings(AutomationEntityLookup(limit: 1))
        XCTAssertEqual(suggested.map(\.id), [newer.id])
    }

    func testCatalogExposesOnlyCanonicalPeopleAndConfirmedCommitments() async throws {
        let store = try MeetingStore.inMemory()
        let meeting = Meeting(title: "Entity source", startedAt: Date())
        let first = Speaker(meetingID: meeting.id, label: "S1")
        let second = Speaker(meetingID: meeting.id, label: "S2")
        try await store.save(meeting)
        try await store.save([first, second])
        let ana = try await store.createPersonAndLink(
            speakerID: first.id,
            preferredName: "Ana 100%_QA",
            source: .manualName).person
        _ = try await store.createPersonAndLink(
            speakerID: second.id,
            preferredName: "Bea",
            source: .manualName)

        let visible = try await confirm(
            title: "Send 100%_brief",
            meetingID: meeting.id,
            store: store)
        let dismissed = try await confirm(
            title: "Send 100%_discarded",
            meetingID: meeting.id,
            store: store)
        _ = try await store.applyCommitmentTransition(
            .dismiss,
            to: dismissed.id,
            at: Date().addingTimeInterval(1))

        let loader = LoadAutomationEntities(catalog: store)
        let people = try await loader.people(AutomationEntityLookup(
            matching: "100%_",
            limit: 20))
        XCTAssertEqual(people.map(\.id), [ana.id])

        let commitments = try await loader.commitments(AutomationEntityLookup(
            matching: "100%_",
            limit: 20))
        XCTAssertEqual(commitments.map(\.id), [visible.id])
        XCTAssertFalse(commitments.contains { $0.id == dismissed.id })
    }

    func testExcludedMeetingStaysPrivateToTheSystemButNotToPortavoz() async throws {
        let store = try MeetingStore.inMemory()
        let shared = Meeting(title: "Planning", startedAt: Date(timeIntervalSince1970: 100))
        let sensitive = Meeting(title: "HR review", startedAt: Date(timeIntervalSince1970: 200))
        let retired = Speaker(meetingID: shared.id, label: "S1")
        let present = Speaker(meetingID: sensitive.id, label: "S1")
        try await store.save(shared)
        try await store.save(sensitive)
        try await store.save([retired, present])
        let ana = try await store.createPersonAndLink(
            speakerID: present.id, preferredName: "Ana", source: .manualName).person
        // A cast row that Refine replaced must not count as an appearance.
        try await store.database.write { db in
            try db.execute(
                sql: "UPDATE speaker SET personID = ?, deletedAt = ? WHERE id = ?",
                arguments: [ana.id.rawValue.uuidString, Date(), retired.id.rawValue.uuidString])
        }
        _ = try await confirm(title: "Prepare exit package", meetingID: sensitive.id, store: store)
        try await store.setExcludeFromSystemIndex(true, for: sensitive.id)

        let app = LoadAutomationEntities(catalog: store)
        let appMeetings = try await app.meetings(AutomationEntityLookup())
        let appPeople = try await app.people(AutomationEntityLookup())
        let appCommitments = try await app.commitments(AutomationEntityLookup())
        XCTAssertEqual(appMeetings.map(\.id), [sensitive.id, shared.id])
        XCTAssertEqual(appPeople.map(\.id), [ana.id])
        XCTAssertEqual(appCommitments.count, 1)

        try await assertPrivate(in: store, meetings: [shared.id], "excluded")
        try await store.delete(sensitive.id)
        try await assertPrivate(in: store, meetings: [shared.id], "in the trash")
        try await store.purge(sensitive.id)
        try await assertPrivate(in: store, meetings: [shared.id], "purged")
    }

    func testPurgingAnOrdinaryMeetingKeepsItsPeopleAndCommitmentsSearchable() async throws {
        let store = try MeetingStore.inMemory()
        let meeting = Meeting(title: "Planning", startedAt: Date())
        let speaker = Speaker(meetingID: meeting.id, label: "S1")
        try await store.save(meeting)
        try await store.save([speaker])
        _ = try await store.createPersonAndLink(
            speakerID: speaker.id, preferredName: "Ana", source: .manualName)
        _ = try await confirm(title: "Send the brief", meetingID: meeting.id, store: store)
        try await store.delete(meeting.id)
        try await store.purge(meeting.id)

        let snapshot = try await store.spotlightIndexSnapshot(level: .titleAndSummary)
        XCTAssertEqual(snapshot.people.map(\.preferredName), ["Ana"])
        XCTAssertEqual(snapshot.commitments.map(\.title), ["Send the brief"])
    }

    func testTitleAndDateLevelSharesNoNamesOrCommitmentsWithSiri() async throws {
        let store = try MeetingStore.inMemory()
        let meeting = Meeting(title: "Planning", startedAt: Date())
        let speaker = Speaker(meetingID: meeting.id, label: "S1")
        try await store.save(meeting)
        try await store.save([speaker])
        _ = try await store.createPersonAndLink(
            speakerID: speaker.id, preferredName: "Ana", source: .manualName)
        _ = try await confirm(title: "Send the brief", meetingID: meeting.id, store: store)

        for (level, derived) in [(SpotlightIndexingLevel.titleAndDate, 0), (.titleAndSummary, 1)] {
            let catalog = AppAutomationEntityCatalog(store: store, level: { level })
            let meetings = try await catalog.meetings(identifiers: nil, matching: nil, limit: 5)
            let people = try await catalog.people(identifiers: nil, matching: nil, limit: 5)
            let commitments = try await catalog.commitments(identifiers: nil, matching: nil, limit: 5)
            XCTAssertEqual(meetings.count, 1)
            XCTAssertEqual(people.count, derived, "\(level)")
            XCTAssertEqual(commitments.count, derived, "\(level)")
        }
    }

    private func assertPrivate(
        in store: MeetingStore, meetings expected: [MeetingID], _ stage: String
    ) async throws {
        let system = LoadAutomationEntities(catalog: store) { .system(.summaryAndTranscript) }
        let meetings = try await system.meetings(AutomationEntityLookup())
        let people = try await system.people(AutomationEntityLookup())
        let commitments = try await system.commitments(AutomationEntityLookup())
        let snapshot = try await store.spotlightIndexSnapshot(level: .summaryAndTranscript)
        XCTAssertEqual(meetings.map(\.id), expected, stage)
        XCTAssertEqual(snapshot.meetings.map(\.meetingID), expected, stage)
        XCTAssertTrue(people.isEmpty && snapshot.people.isEmpty, stage)
        XCTAssertTrue(commitments.isEmpty && snapshot.commitments.isEmpty, stage)
    }

    @MainActor
    func testAppAdapterDropsForgedIdentifiersAndMapsStableEntityValues() async throws {
        let store = try MeetingStore.inMemory()
        let meeting = Meeting(
            title: "Launch review",
            startedAt: Date(timeIntervalSince1970: 1_800_000_000))
        try await store.save(meeting)
        let catalog = AppAutomationEntityCatalog(store: store)

        let entities = try await catalog.meetings(
            identifiers: ["not-a-uuid", meeting.id.rawValue.uuidString],
            matching: nil,
            limit: 2)

        XCTAssertEqual(entities.map(\.id), [meeting.id.rawValue.uuidString])
        XCTAssertEqual(entities.map(\.title), [meeting.title])
        XCTAssertFalse(entities[0].dateDescription.isEmpty)
        XCTAssertEqual(entities[0].startedAt, meeting.startedAt)
    }

    private func confirm(
        title: String,
        meetingID: MeetingID,
        store: MeetingStore
    ) async throws -> Commitment {
        try await store.confirmCommitment(
            CommitmentConfirmation(
                title: title,
                origin: .manual(meetingID: meetingID)),
            at: Date()).commitment
    }
}
