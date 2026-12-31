import Foundation
import GRDB
import PortavozCore
import XCTest

@testable import StorageKit

final class MeetingSyncStateTests: XCTestCase {
    func testV13MigrationAddsAnEmptyContentFreeJournalAndTransactionalTriggers() throws {
        let database = try DatabaseQueue()
        let migrator = StorageSchema.migrator()
        try migrator.migrate(database, upTo: "v13")
        let meeting = Meeting(
            title: "Legacy sync",
            startedAt: Date(timeIntervalSince1970: 1_784_282_400))
        let timestamp = Date(timeIntervalSince1970: 1_784_282_401)
        try database.write { db in
            try MeetingRecord(meeting, createdAt: timestamp, updatedAt: timestamp).insertPreCaptureReportFixture(db)
        }

        try migrator.migrate(database)

        try database.write { db in
            XCTAssertEqual(
                try Set(db.columns(in: "meetingSyncState").map(\.name)),
                [
                    "meetingID", "localGeneration", "acknowledgedGeneration",
                    "changedAt", "isDeleted", "stagedAt",
                    "hasCloudCopy", "zoneResetGeneration",
                ])
            XCTAssertTrue(
                try db.foreignKeys(on: "meetingSyncState").isEmpty,
                "purge-surviving sync tombstones must not reference meeting")
            XCTAssertEqual(
                try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM meetingSyncState"),
                0,
                "migration must not opt an existing offline library into sync")
            let triggers = try String.fetchAll(
                db,
                sql: """
                    SELECT name FROM sqlite_master
                     WHERE type = 'trigger' AND name LIKE '%_sync_%'
                     ORDER BY name
                    """)
            XCTAssertEqual(triggers.count, 60)
            XCTAssertTrue(triggers.contains("meeting_sync_au"))
            XCTAssertTrue(triggers.contains("companionCardEvidenceSegment_sync_au"))
            XCTAssertTrue(triggers.contains("summaryClaimFeedback_sync_au"))
            XCTAssertTrue(triggers.contains("summarySectionEvidence_sync_ai"))
            XCTAssertTrue(triggers.contains("summarySectionEvidenceSegment_sync_au"))
            XCTAssertTrue(triggers.contains("transcriptCorrection_sync_ai"))
            XCTAssertTrue(triggers.contains("transcriptCorrection_sync_au"))
            XCTAssertTrue(triggers.contains("transcriptCorrection_sync_ad"))

            try db.execute(
                sql: "UPDATE meeting SET title = ?, updatedAt = ? WHERE id = ?",
                arguments: ["Changed after migration", timestamp, meeting.id.rawValue.uuidString])
            let row = try XCTUnwrap(MeetingSyncStateRecord.fetchOne(
                db,
                key: meeting.id.rawValue.uuidString))
            XCTAssertEqual(row.localGeneration, 1)
            XCTAssertEqual(row.acknowledgedGeneration, 0)
            XCTAssertFalse(row.isDeleted)
        }
    }

    func testAcknowledgingAnInFlightGenerationNeverHidesANewerEdit() async throws {
        let store = try MeetingStore.inMemory()
        var meeting = Meeting(title: "Planning", startedAt: Date())
        try await store.save(meeting)
        let initialPending = try await store.pendingMeetingSyncChanges()
        let first = try XCTUnwrap(initialPending.first)

        meeting.title = "Planning renamed while sending"
        try await store.save(meeting)
        try await store.acknowledgeMeetingSync(first)

        let pending = try await store.pendingMeetingSyncChanges()
        let second = try XCTUnwrap(pending.first)
        XCTAssertEqual(pending.count, 1)
        XCTAssertEqual(second.meetingID, meeting.id)
        XCTAssertGreaterThan(second.generation, first.generation)

        try await store.acknowledgeMeetingSync(second)
        let remaining = try await store.pendingMeetingSyncChanges()
        XCTAssertTrue(remaining.isEmpty)
    }

    func testV76MigrationBackfillsHasCloudCopyFromPositiveAcknowledgedGeneration() throws {
        let database = try DatabaseQueue()
        let migrator = StorageSchema.migrator()
        try migrator.migrate(database, upTo: "v75")
        let syncedID = MeetingID().rawValue.uuidString
        let pendingID = MeetingID().rawValue.uuidString
        let timestamp = Date(timeIntervalSince1970: 1_784_282_400)
        try database.write { db in
            try MeetingSyncStateRecord(
                meetingID: syncedID, localGeneration: 2, acknowledgedGeneration: 1,
                changedAt: timestamp, isDeleted: false).insert(db)
            try MeetingSyncStateRecord(
                meetingID: pendingID, localGeneration: 1, acknowledgedGeneration: 0,
                changedAt: timestamp, isDeleted: false).insert(db)
        }

        try migrator.migrate(database)

        try database.read { db in
            let synced = try Bool.fetchOne(
                db,
                sql: "SELECT hasCloudCopy FROM meetingSyncState WHERE meetingID = ?",
                arguments: [syncedID])
            let pending = try Bool.fetchOne(
                db,
                sql: "SELECT hasCloudCopy FROM meetingSyncState WHERE meetingID = ?",
                arguments: [pendingID])
            let resetGen = try Int.fetchOne(
                db,
                sql: "SELECT zoneResetGeneration FROM meetingSyncState WHERE meetingID = ?",
                arguments: [syncedID])
            XCTAssertEqual(synced, true)
            XCTAssertEqual(pending, false)
            XCTAssertNil(resetGen)
        }
    }

    func testDeletedZoneResetRequeuesCloudCopiesPreservesEditsAndNeverResurrectsPurgedRows() async throws {
        let store = try MeetingStore.inMemory()
        let now = Date(timeIntervalSince1970: 1_784_282_500)
        let clean = Meeting(title: "Clean synced", startedAt: now)
        var dirty = Meeting(title: "Dirty synced", startedAt: now)
        let deleted = Meeting(title: "Tombstone synced", startedAt: now)
        let purged = Meeting(title: "Previously purged", startedAt: now)

        try await store.save(clean)
        try await store.save(dirty)
        try await store.save(deleted)
        try await store.save(purged)

        let initial = try await store.pendingMeetingSyncChanges()
        for change in initial {
            try await store.acknowledgeMeetingSync(change)
        }
        // Purge only one row by clearing its cloud copy directly.
        try await store.database.write { db in
            try db.execute(
                sql: "UPDATE meetingSyncState SET hasCloudCopy = 0 WHERE meetingID = ?",
                arguments: [purged.id.rawValue.uuidString])
        }
        // Make `dirty` have an unsent local edit before the zone deletion.
        dirty.title = "Dirty edited before reset"
        try await store.save(dirty)
        // Make `deleted` a synced tombstone.
        let deletedID = deleted.id
        let dirtyID = dirty.id
        try await store.delete(deletedID)
        if let tombstone = try await store.pendingMeetingSyncChange(for: deletedID) {
            try await store.acknowledgeMeetingSync(tombstone)
        }

        try await store.resetMeetingSyncForDeletedZone(at: now.addingTimeInterval(10))

        try await store.database.read { db in
            let cleanRow = try XCTUnwrap(Row.fetchOne(
                db,
                sql: "SELECT acknowledgedGeneration, hasCloudCopy, zoneResetGeneration, stagedAt FROM meetingSyncState WHERE meetingID = ?",
                arguments: [clean.id.rawValue.uuidString]))
            XCTAssertEqual(cleanRow["acknowledgedGeneration"] as Int, 0)
            XCTAssertEqual(cleanRow["hasCloudCopy"] as Int, 0)
            XCTAssertEqual(cleanRow["zoneResetGeneration"] as Int?, 1)
            XCTAssertNotNil(cleanRow["stagedAt"] as Date?)

            let dirtyRow = try XCTUnwrap(Row.fetchOne(
                db,
                sql: "SELECT acknowledgedGeneration, hasCloudCopy, zoneResetGeneration FROM meetingSyncState WHERE meetingID = ?",
                arguments: [dirtyID.rawValue.uuidString]))
            XCTAssertEqual(dirtyRow["acknowledgedGeneration"] as Int, 0)
            XCTAssertEqual(dirtyRow["hasCloudCopy"] as Int, 0)
            XCTAssertNil(dirtyRow["zoneResetGeneration"] as Int?)

            let deletedRow = try XCTUnwrap(Row.fetchOne(
                db,
                sql: "SELECT acknowledgedGeneration, hasCloudCopy, isDeleted, zoneResetGeneration FROM meetingSyncState WHERE meetingID = ?",
                arguments: [deletedID.rawValue.uuidString]))
            XCTAssertEqual(deletedRow["acknowledgedGeneration"] as Int, 0)
            XCTAssertEqual(deletedRow["isDeleted"] as Bool, true)
            XCTAssertNotNil(deletedRow["zoneResetGeneration"] as Int?)

            let purgedRow = try XCTUnwrap(Row.fetchOne(
                db,
                sql: "SELECT acknowledgedGeneration, hasCloudCopy FROM meetingSyncState WHERE meetingID = ?",
                arguments: [purged.id.rawValue.uuidString]))
            XCTAssertEqual(purgedRow["acknowledgedGeneration"] as Int, 1)
            XCTAssertEqual(purgedRow["hasCloudCopy"] as Int, 0)
        }

        // Requeued tombstone must ignore a remote upsert.
        let remoteUpsert = MeetingSyncEnvelope(
            meetingID: deleted.id,
            sourceDeviceID: UUID(),
            generation: 99,
            changedAt: now.addingTimeInterval(100),
            mutation: .upsert(MeetingSyncAggregate(
                meeting: MeetingSyncTimed(value: deleted, createdAt: now, updatedAt: now.addingTimeInterval(100)),
                speakers: [], segments: [], summaries: [], contextItems: [], companionCards: [])))
        let tombstoneResult = try await store.applyRemoteMeetingSyncEnvelope(remoteUpsert)
        guard case .localChangePending = tombstoneResult else {
            return XCTFail("expected tombstone to resist remote upsert, got \(tombstoneResult)")
        }

        // Older remote copy must defer; newer remote copy fast-applies over clean requeue-only row.
        let cleanPending = try await store.pendingMeetingSyncChange(for: clean.id)
        let cleanChangedAt = try XCTUnwrap(cleanPending?.changedAt)
        let remoteClean = Meeting(
            id: clean.id, title: "Remote newer title", startedAt: now)
        let olderRemoteEnvelope = MeetingSyncEnvelope(
            meetingID: clean.id,
            sourceDeviceID: UUID(),
            generation: 2,
            changedAt: cleanChangedAt.addingTimeInterval(-10),
            mutation: .upsert(MeetingSyncAggregate(
                meeting: MeetingSyncTimed(
                    value: remoteClean, createdAt: now, updatedAt: cleanChangedAt.addingTimeInterval(-10)),
                speakers: [], segments: [], summaries: [], contextItems: [], companionCards: [])))
        let olderApply = try await store.applyRemoteMeetingSyncEnvelope(olderRemoteEnvelope)
        guard case .localChangePending = olderApply else {
            return XCTFail("expected older remote copy to defer, got \(olderApply)")
        }

        let remoteCleanEnvelope = MeetingSyncEnvelope(
            meetingID: clean.id,
            sourceDeviceID: UUID(),
            generation: 3,
            changedAt: cleanChangedAt.addingTimeInterval(10),
            mutation: .upsert(MeetingSyncAggregate(
                meeting: MeetingSyncTimed(
                    value: remoteClean, createdAt: now, updatedAt: cleanChangedAt.addingTimeInterval(10)),
                speakers: [], segments: [], summaries: [], contextItems: [], companionCards: [])))
        let cleanApply = try await store.applyRemoteMeetingSyncEnvelope(remoteCleanEnvelope)
        XCTAssertEqual(cleanApply, .applied)
        let reloadedClean = try await store.detail(clean.id)?.meeting
        XCTAssertEqual(reloadedClean?.title, "Remote newer title")
        try await store.database.read { db in
            let settledCleanRow = try XCTUnwrap(Row.fetchOne(
                db,
                sql: "SELECT hasCloudCopy, zoneResetGeneration FROM meetingSyncState WHERE meetingID = ?",
                arguments: [clean.id.rawValue.uuidString]))
            XCTAssertEqual(settledCleanRow["hasCloudCopy"] as Int, 1)
            XCTAssertNil(settledCleanRow["zoneResetGeneration"] as Int?)
        }

        // Pre-reset dirty row must resist a newer remote upsert.
        let remoteDirty = Meeting(id: dirtyID, title: "Remote over dirty", startedAt: now)
        let dirtyApply = try await store.applyRemoteMeetingSyncEnvelope(MeetingSyncEnvelope(
            meetingID: dirtyID,
            sourceDeviceID: UUID(),
            generation: 5,
            changedAt: now.addingTimeInterval(300),
            mutation: .upsert(MeetingSyncAggregate(
                meeting: MeetingSyncTimed(
                    value: remoteDirty, createdAt: now, updatedAt: now.addingTimeInterval(300)),
                speakers: [], segments: [], summaries: [], contextItems: [], companionCards: []))))
        guard case .localChangePending = dirtyApply else {
            return XCTFail("expected pre-reset dirty edit to win, got \(dirtyApply)")
        }

        // Exact changedAt == state.changedAt boundary on a clean reset row applies remote copy.
        let equalBoundary = Meeting(title: "Equal boundary", startedAt: now)
        try await store.save(equalBoundary)
        if let ch = try await store.pendingMeetingSyncChange(for: equalBoundary.id) {
            try await store.acknowledgeMeetingSync(ch)
        }
        try await store.resetMeetingSyncForDeletedZone(at: now.addingTimeInterval(15))
        let boundaryPending = try await store.pendingMeetingSyncChange(for: equalBoundary.id)
        let boundaryChangedAt = try XCTUnwrap(boundaryPending?.changedAt)
        let remoteEqual = Meeting(
            id: equalBoundary.id, title: "Remote equal timestamp", startedAt: now)
        let equalApply = try await store.applyRemoteMeetingSyncEnvelope(MeetingSyncEnvelope(
            meetingID: equalBoundary.id,
            sourceDeviceID: UUID(),
            generation: 2,
            changedAt: boundaryChangedAt,
            mutation: .upsert(MeetingSyncAggregate(
                meeting: MeetingSyncTimed(
                    value: remoteEqual, createdAt: now, updatedAt: boundaryChangedAt),
                speakers: [], segments: [], summaries: [], contextItems: [], companionCards: []))))
        XCTAssertEqual(equalApply, .applied)

        // Post-reset local edit increments localGeneration, invalidating zoneResetGeneration.
        var fresh = Meeting(title: "Fresh synced", startedAt: now)
        try await store.save(fresh)
        if let ch = try await store.pendingMeetingSyncChange(for: fresh.id) {
            try await store.acknowledgeMeetingSync(ch)
        }
        try await store.resetMeetingSyncForDeletedZone(at: now.addingTimeInterval(20))
        fresh.title = "Edited after reset"
        try await store.save(fresh)
        let remoteFresh = Meeting(
            id: fresh.id, title: "Stale remote", startedAt: now)
        let freshApply = try await store.applyRemoteMeetingSyncEnvelope(MeetingSyncEnvelope(
            meetingID: fresh.id,
            sourceDeviceID: UUID(),
            generation: 3,
            changedAt: now.addingTimeInterval(200),
            mutation: .upsert(MeetingSyncAggregate(
                meeting: MeetingSyncTimed(value: remoteFresh, createdAt: now, updatedAt: now.addingTimeInterval(200)),
                speakers: [], segments: [], summaries: [], contextItems: [], companionCards: []))))
        guard case .localChangePending = freshApply else {
            return XCTFail("expected post-reset edit to win, got \(freshApply)")
        }
    }

    func testPurgedZoneResetPreservesMergeCustodyIdempotentlyAndBlocksSilentReupload() async throws {
        let store = try MeetingStore.inMemory()
        let now = Date(timeIntervalSince1970: 1_784_282_600)
        let synced = Meeting(title: "Synced", startedAt: now)
        let localOnly = Meeting(title: "Local only", startedAt: now)
        try await store.save(synced)
        try await store.save(localOnly)
        if let syncedChange = try await store.pendingMeetingSyncChange(for: synced.id) {
            try await store.acknowledgeMeetingSync(syncedChange)
        }

        // Replay twice to prove idempotency.
        try await store.resetMeetingSyncForPurgedZone(at: now.addingTimeInterval(10))
        try await store.resetMeetingSyncForPurgedZone(at: now.addingTimeInterval(20))

        let pendingAfterPurge = try await store.pendingMeetingSyncChanges()
        XCTAssertTrue(pendingAfterPurge.isEmpty)
        try await store.database.read { db in
            XCTAssertTrue(try MeetingStore.wasHandedToSync(synced.id.rawValue.uuidString, in: db))
            XCTAssertFalse(try MeetingStore.wasHandedToSync(localOnly.id.rawValue.uuidString, in: db))
            let syncedHasCopy = try Bool.fetchOne(
                db,
                sql: "SELECT hasCloudCopy FROM meetingSyncState WHERE meetingID = ?",
                arguments: [synced.id.rawValue.uuidString])
            XCTAssertEqual(syncedHasCopy, false)
        }
    }

    func testSyncVisibleChildrenQueueAggregateButDeviceLocalDerivationsDoNot() async throws {
        let store = try MeetingStore.inMemory()
        var meeting = Meeting(
            title: "Portable aggregate",
            startedAt: Date(),
            audioDirectory: "Audio/local-only")
        try await store.save(meeting)
        try await acknowledgeAll(in: store)

        meeting.audioDirectory = "Audio/another-local-path"
        try await store.save(meeting)
        var pending = try await store.pendingMeetingSyncChanges()
        XCTAssertTrue(pending.isEmpty)

        let speaker = Speaker(meetingID: meeting.id, label: "S1", displayName: "Ana")
        try await store.save([speaker])
        pending = try await store.pendingMeetingSyncChanges()
        XCTAssertEqual(pending.count, 1)
        try await acknowledgeAll(in: store)

        try await store.database.write { db in
            let now = Date()
            let person = Person(preferredName: "Ana")
            try PersonRecord(person, createdAt: now, updatedAt: now).insert(db)
            try db.execute(
                sql: "UPDATE speaker SET personID = ? WHERE id = ?",
                arguments: [person.id.rawValue.uuidString, speaker.id.rawValue.uuidString])
        }
        pending = try await store.pendingMeetingSyncChanges()
        XCTAssertTrue(
            pending.isEmpty,
            "canonical person links are device-local and must not schedule sync")

        let segment = TranscriptSegment(
            meetingID: meeting.id,
            speakerID: speaker.id,
            channel: .system,
            text: "The portable transcript changed.",
            startTime: 0,
            endTime: 3,
            isFinal: true)
        try await store.save([segment])
        try await acknowledgeAll(in: store)

        try await store.database.write { db in
            try db.execute(
                sql: """
                    UPDATE segment
                    SET embedding = ?, embeddingFingerprint = ?
                    WHERE id = ?
                    """,
                arguments: [
                    Data([0, 0, 0, 0]),
                    "local-semantic-profile",
                    segment.id.uuidString,
                ])
        }
        pending = try await store.pendingMeetingSyncChanges()
        XCTAssertTrue(
            pending.isEmpty,
            "derived embeddings are device-local and must not schedule sync")

        try await store.save([ContextItem(
            meetingID: meeting.id,
            kind: .note,
            content: "Ship the portable journal",
            timestamp: 2)])
        pending = try await store.pendingMeetingSyncChanges()
        XCTAssertEqual(pending.count, 1)
    }

    func testEvidenceOnlyReplacementQueuesItsOwningMeeting() async throws {
        let store = try MeetingStore.inMemory()
        let meeting = Meeting(title: "Evidence journal", startedAt: Date())
        try await store.save(meeting)
        let speaker = Speaker(meetingID: meeting.id, label: "S1")
        let segment = TranscriptSegment(
            meetingID: meeting.id,
            speakerID: speaker.id,
            channel: .system,
            text: "Ship the evidence.",
            startTime: 0,
            endTime: 2,
            isFinal: true)
        try await store.save([speaker])
        try await store.save([segment])
        let cardID = UUID()
        let card = CompanionCard(
            id: cardID,
            question: "What should ship?",
            answer: "The evidence.",
            kind: .context,
            source: "on-device",
            askedAt: 2,
            evidence: CompanionCardEvidence(
                cardID: cardID,
                questionSegmentIDs: [segment.id]))
        try await store.save([card], for: meeting.id)
        try await acknowledgeAll(in: store)

        try await store.save([card.withEvidence(nil)], for: meeting.id)

        let pending = try await store.pendingMeetingSyncChanges()
        XCTAssertEqual(pending.map(\.meetingID), [meeting.id])
        let cards = try await store.companionCards(for: meeting.id)
        XCTAssertNil(cards.first?.evidence)
    }

    func testJournalMutationRollsBackWithItsAggregateWrite() async throws {
        enum Expected: Error { case rollback }

        let store = try MeetingStore.inMemory()
        let meeting = Meeting(title: "Before transaction", startedAt: Date())
        try await store.save(meeting)
        try await acknowledgeAll(in: store)

        do {
            try await store.database.write { db in
                try db.execute(
                    sql: "UPDATE meeting SET title = ? WHERE id = ?",
                    arguments: ["Must roll back", meeting.id.rawValue.uuidString])
                throw Expected.rollback
            }
            XCTFail("Expected transaction rollback")
        } catch Expected.rollback {
            // Expected.
        }

        let pending = try await store.pendingMeetingSyncChanges()
        XCTAssertTrue(pending.isEmpty)
        let storedDetail = try await store.detail(meeting.id)
        let detail = try XCTUnwrap(storedDetail)
        XCTAssertEqual(detail.meeting.title, "Before transaction")
    }

    func testDeleteRestoreAndPurgeKeepAnExplicitSyncTombstone() async throws {
        let store = try MeetingStore.inMemory()
        let meeting = Meeting(title: "Deletion", startedAt: Date())
        try await store.save(meeting)
        try await acknowledgeAll(in: store)

        try await store.delete(meeting.id)
        var pending = try await store.pendingMeetingSyncChanges()
        let deletion = try XCTUnwrap(pending.first)
        XCTAssertTrue(deletion.isDeleted)
        try await store.acknowledgeMeetingSync(deletion)

        try await store.restore(meeting.id)
        pending = try await store.pendingMeetingSyncChanges()
        let restoration = try XCTUnwrap(pending.first)
        XCTAssertFalse(restoration.isDeleted)
        try await store.acknowledgeMeetingSync(restoration)

        try await store.delete(meeting.id)
        try await acknowledgeAll(in: store)
        try await store.purge(meeting.id)

        pending = try await store.pendingMeetingSyncChanges()
        let purge = try XCTUnwrap(pending.first)
        XCTAssertTrue(purge.isDeleted)
        let detail = try await store.detail(meeting.id)
        XCTAssertNil(detail)
        let durableState = try await store.database.read { db in
            try MeetingSyncStateRecord.fetchOne(db, key: meeting.id.rawValue.uuidString)
        }
        XCTAssertNotNil(durableState, "physical purge must retain cloud deletion evidence")
    }

    func testInitialSyncExplicitlySeedsLiveAndDeletedMeetings() async throws {
        let store = try MeetingStore.inMemory()
        let live = Meeting(title: "Live", startedAt: Date())
        let deleted = Meeting(title: "Deleted", startedAt: Date().addingTimeInterval(1))
        try await store.save(live)
        try await store.save(deleted)
        try await store.delete(deleted.id)
        try await acknowledgeAll(in: store)

        let first = try await store.markMeetingsForInitialSync(
            after: nil,
            limit: 1)
        let second = try await store.markMeetingsForInitialSync(
            after: try XCTUnwrap(first.lastMeetingID),
            limit: 1)
        let completed = try await store.markMeetingsForInitialSync(
            after: try XCTUnwrap(second.lastMeetingID),
            limit: 1)
        XCTAssertEqual(first.processedCount, 1)
        XCTAssertFalse(first.isComplete)
        XCTAssertEqual(second.processedCount, 1)
        XCTAssertFalse(second.isComplete)
        XCTAssertEqual(completed.processedCount, 0)
        XCTAssertTrue(completed.isComplete)
        let pending = try await store.pendingMeetingSyncChanges()
        XCTAssertEqual(Set(pending.map(\.meetingID)), [live.id, deleted.id])
        XCTAssertFalse(try XCTUnwrap(pending.first(where: { $0.meetingID == live.id })).isDeleted)
        XCTAssertTrue(try XCTUnwrap(pending.first(where: { $0.meetingID == deleted.id })).isDeleted)

        let generations = Dictionary(
            uniqueKeysWithValues: pending.map { ($0.meetingID, $0.generation) })
        _ = try await store.markMeetingsForInitialSync(after: nil, limit: 1)
        let replayed = try await store.pendingMeetingSyncChanges()
        XCTAssertEqual(
            Dictionary(uniqueKeysWithValues: replayed.map { ($0.meetingID, $0.generation) }),
            generations,
            "replaying a committed batch before cursor publication must be idempotent")
    }

    func testInvalidLimitsAndAcknowledgementsFailClosed() async throws {
        let store = try MeetingStore.inMemory()
        let meeting = Meeting(title: "Fence", startedAt: Date())
        try await store.save(meeting)
        let pending = try await store.pendingMeetingSyncChanges()
        let current = try XCTUnwrap(pending.first)

        await XCTAssertThrowsErrorAsync {
            _ = try await store.pendingMeetingSyncChanges(limit: 0)
        }
        await XCTAssertThrowsErrorAsync {
            _ = try await store.markMeetingsForInitialSync(after: nil, limit: 0)
        }
        await XCTAssertThrowsErrorAsync {
            try await store.acknowledgeMeetingSync(MeetingSyncChange(
                meetingID: meeting.id,
                generation: current.generation + 1,
                changedAt: current.changedAt,
                isDeleted: false))
        }
        await XCTAssertThrowsErrorAsync {
            try await store.acknowledgeMeetingSync(MeetingSyncChange(
                meetingID: MeetingID(),
                generation: 1,
                changedAt: current.changedAt,
                isDeleted: false))
        }
    }

    private func acknowledgeAll(in store: MeetingStore) async throws {
        for change in try await store.pendingMeetingSyncChanges() {
            try await store.acknowledgeMeetingSync(change)
        }
    }
}

private func XCTAssertThrowsErrorAsync(
    _ expression: () async throws -> Void,
    file: StaticString = #filePath,
    line: UInt = #line
) async {
    do {
        try await expression()
        XCTFail("Expected error", file: file, line: line)
    } catch {
        // Expected.
    }
}
