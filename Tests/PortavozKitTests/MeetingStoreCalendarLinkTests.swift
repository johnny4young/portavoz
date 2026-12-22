import ApplicationKit
import Foundation
import GRDB
import PortavozCore
import XCTest

@testable import StorageKit

final class MeetingStoreCalendarLinkTests: XCTestCase {
    private static let now = Date(timeIntervalSince1970: 1_790_000_000)

    func testCalendarEventIDReadSetChangeClearNoOpInvalidAndTombstone() async throws {
        let store = try MeetingStore.inMemory()
        let meeting = Meeting(title: "Sync", startedAt: Self.now, lifecycleState: .ready)
        try await store.save(meeting)

        let missingID = try await store.calendarEventID(for: MeetingID())
        XCTAssertNil(missingID)
        let missingUpdate = try await store.setCalendarEventID("event-1", for: MeetingID())
        XCTAssertFalse(missingUpdate)

        let initial = try await store.calendarEventID(for: meeting.id)
        XCTAssertNil(initial)

        let linked = try await store.setCalendarEventID("event-1", for: meeting.id)
        XCTAssertTrue(linked)
        let afterLink = try await store.calendarEventID(for: meeting.id)
        XCTAssertEqual(afterLink, "event-1")

        // No-op re-link returns true without error.
        let noop = try await store.setCalendarEventID("event-1", for: meeting.id)
        XCTAssertTrue(noop)

        // Changing and unlinking succeed cleanly.
        let changed = try await store.setCalendarEventID("event-2", for: meeting.id)
        XCTAssertTrue(changed)
        let afterChange = try await store.calendarEventID(for: meeting.id)
        XCTAssertEqual(afterChange, "event-2")

        let cleared = try await store.setCalendarEventID(nil, for: meeting.id)
        XCTAssertTrue(cleared)
        let afterClear = try await store.calendarEventID(for: meeting.id)
        XCTAssertNil(afterClear)

        // Invalid identity fails closed with StorageError.invalidCalendarEventID.
        do {
            _ = try await store.setCalendarEventID("   ", for: meeting.id)
            XCTFail("expected invalidCalendarEventID for whitespace identity")
        } catch StorageError.invalidCalendarEventID {
            // expected
        }

        // Tombstoned meeting refuses reads and updates.
        try await store.delete(meeting.id)
        let tombstonedRead = try await store.calendarEventID(for: meeting.id)
        XCTAssertNil(tombstonedRead)
        let tombstonedWrite = try await store.setCalendarEventID("event-3", for: meeting.id)
        XCTAssertFalse(tombstonedWrite)
    }

    func testV75TriggerInvalidatesOldAndNewBriefCachesAndPreservesNoOpAndUnrelated() async throws {
        let store = try MeetingStore.inMemory()
        let meetingA = Meeting(title: "Sync A", startedAt: Self.now, lifecycleState: .ready)
        let meetingB = Meeting(title: "Sync B", startedAt: Self.now.addingTimeInterval(3600), lifecycleState: .ready)
        let unrelatedMeeting = Meeting(
            title: "Other", startedAt: Self.now.addingTimeInterval(7200), lifecycleState: .ready)
        try await store.save(meetingA)
        try await store.save(meetingB)
        try await store.save(unrelatedMeeting)
        _ = try await store.setCalendarEventID("ev-old", for: meetingA.id)

        // Seed cached meetingBriefSource + meetingBriefLine rows for ev-old (from meetingA),
        // a sibling ev-old cache row authored by meetingB, ev-new (from meetingB),
        // and ev-unrelated (from unrelatedMeeting).
        let oldSourceID = try await seedBriefCache(
            in: store, eventID: "ev-old", startAt: Self.now, sourceMeetingID: meetingA.id)
        let oldSiblingSourceID = try await seedBriefCache(
            in: store, eventID: "ev-old", startAt: Self.now.addingTimeInterval(86_400), sourceMeetingID: meetingB.id)
        let newSourceID = try await seedBriefCache(
            in: store, eventID: "ev-new", startAt: Self.now.addingTimeInterval(3600), sourceMeetingID: meetingB.id)
        let unrelatedSourceID = try await seedBriefCache(
            in: store, eventID: "ev-unrelated", startAt: Self.now.addingTimeInterval(7200),
            sourceMeetingID: unrelatedMeeting.id)

        // No-op re-link to "ev-old" MUST NOT fire trigger or wipe cached brief lines.
        _ = try await store.setCalendarEventID("ev-old", for: meetingA.id)
        let afterNoOp = try await briefSourceIDs(in: store)
        XCTAssertEqual(afterNoOp, Set([oldSourceID, oldSiblingSourceID, newSourceID, unrelatedSourceID]))

        // Re-linking meetingA from "ev-old" -> "ev-new" clears ev-old (both meetingA and sibling),
        // and ev-new (eventID = NEW.calendarEventID), leaving ev-unrelated intact.
        _ = try await store.setCalendarEventID("ev-new", for: meetingA.id)
        let afterRelink = try await briefSourceIDs(in: store)
        XCTAssertEqual(afterRelink, Set([unrelatedSourceID]))
        let remainingLines = try await briefLineCount(in: store)
        XCTAssertEqual(remainingLines, 1)

        // Unlinking meetingA also clears a sibling cache row under OLD.calendarEventID ("ev-new").
        _ = try await seedBriefCache(
            in: store, eventID: "ev-new", startAt: Self.now.addingTimeInterval(86_400), sourceMeetingID: meetingB.id)
        _ = try await store.setCalendarEventID(nil, for: meetingA.id)
        let afterUnlink = try await briefSourceIDs(in: store)
        XCTAssertEqual(afterUnlink, Set([unrelatedSourceID]))
    }

    func testUpdateMeetingCalendarLinkUseCaseMapsErrorsAndUpdatesStore() async throws {
        let store = try MeetingStore.inMemory()
        let meeting = Meeting(title: "Sync", startedAt: Self.now, lifecycleState: .ready)
        try await store.save(meeting)
        let useCase = UpdateMeetingCalendarLink(store: store)

        let linked = try await useCase.execute(.init(meetingID: meeting.id, eventID: "ev-1"))
        XCTAssertEqual(linked, "ev-1")
        let stored = try await store.calendarEventID(for: meeting.id)
        XCTAssertEqual(stored, "ev-1")

        let unlinked = try await useCase.execute(.init(meetingID: meeting.id, eventID: nil))
        XCTAssertNil(unlinked)

        do {
            _ = try await useCase.execute(.init(meetingID: meeting.id, eventID: ""))
            XCTFail("expected invalidEventID")
        } catch let error as UpdateMeetingCalendarLinkError {
            XCTAssertEqual(error, .invalidEventID)
        }

        do {
            _ = try await useCase.execute(.init(meetingID: MeetingID(), eventID: "ev-1"))
            XCTFail("expected meetingNotFound")
        } catch let error as UpdateMeetingCalendarLinkError {
            XCTAssertEqual(error, .meetingNotFound)
        }
    }

    private func seedBriefCache(
        in store: MeetingStore,
        eventID: String,
        startAt: Date,
        sourceMeetingID: MeetingID
    ) async throws -> Int64 {
        try await store.database.write { db in
            try db.execute(
                sql: """
                    INSERT INTO meetingBriefSource (eventID, eventStartAt, sourceMeetingID, preparedAt, linesBuiltAt)
                    VALUES (?, ?, ?, ?, ?)
                    """,
                arguments: [eventID, startAt, sourceMeetingID.rawValue.uuidString, Self.now, Self.now])
            let sourceID = db.lastInsertedRowID
            try db.execute(
                sql: """
                    INSERT INTO meetingBriefLine (sourceID, ordinal, speakerID, kind, text, time, status)
                    VALUES (?, 0, 'S1', 'quote', 'Key point', 1.0, 'said')
                    """,
                arguments: [sourceID])
            return sourceID
        }
    }

    private func briefSourceIDs(in store: MeetingStore) async throws -> Set<Int64> {
        try await store.database.read { db in
            Set(try Int64.fetchAll(db, sql: "SELECT id FROM meetingBriefSource"))
        }
    }

    private func briefLineCount(in store: MeetingStore) async throws -> Int {
        try await store.database.read { db in
            try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM meetingBriefLine") ?? 0
        }
    }
}
