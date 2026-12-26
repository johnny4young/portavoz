import Foundation
import GRDB
import PortavozCore
import SQLite3
import XCTest

@testable import StorageKit
@testable import PortavozTestSupport

final class MeetingStoreConfigurationTests: XCTestCase {
    func testFileStoreUsesWALModeBusyTimeoutAndZeroMemoryMap() async throws {
        let workspace = try temporaryWorkspace()
        defer { try? FileManager.default.removeItem(at: workspace) }
        let store = try MeetingStore(
            databaseURL: workspace.appendingPathComponent("portavoz.sqlite"))

        let writerBusy = try await store.database.write { database in
            try Int.fetchOne(database, sql: "PRAGMA busy_timeout")
        }
        let settings = try await store.database.read { database -> (journal: String?, busy: Int?, mmap: Int64?) in
            let journal = try String.fetchOne(database, sql: "PRAGMA journal_mode")
            let busy = try Int.fetchOne(database, sql: "PRAGMA busy_timeout")
            let mmap = try Int64.fetchOne(database, sql: "PRAGMA main.mmap_size")
            return (journal?.lowercased(), busy, mmap)
        }

        XCTAssertEqual(settings.journal, "wal")
        XCTAssertEqual(writerBusy, Int(MeetingStore.defaultBusyTimeout * 1_000))
        XCTAssertEqual(settings.busy, Int(MeetingStore.defaultBusyTimeout * 1_000))
        XCTAssertEqual(settings.mmap, 0)
        try store.database.close()
    }

    func testWALAllowsConcurrentExternalReaderAndInvalidatesSemanticCacheAcrossExternalWrite() async throws {
        let workspace = try temporaryWorkspace()
        defer { try? FileManager.default.removeItem(at: workspace) }
        let databaseURL = workspace.appendingPathComponent("portavoz.sqlite")
        let store = try await MeetingStore.open(databaseURL: databaseURL)

        let meeting = Meeting(title: "WAL concurrency", startedAt: Date())
        let firstSegment = TranscriptSegment(
            meetingID: meeting.id,
            channel: .system,
            text: "Initial roadmap item.",
            startTime: 0,
            endTime: 1,
            isFinal: true)
        try await store.save(meeting)
        try await store.save([firstSegment])
        let firstCandidates = try await store.segmentsNeedingEmbeddings()
        _ = try await store.storeEmbeddings([firstSegment.id: [1, 0]], for: firstCandidates)

        // Hold an external read transaction open while writing through MeetingStore.
        var readerConfig = Configuration()
        readerConfig.readonly = true
        readerConfig.allowsUnsafeTransactions = true
        let externalReader = try DatabaseQueue(path: databaseURL.path, configuration: readerConfig)
        try await externalReader.unsafeRead { db in
            try db.execute(sql: "BEGIN")
            _ = try Int.fetchOne(db, sql: "SELECT count(*) FROM segment")
        }
        let secondSegment = TranscriptSegment(
            meetingID: meeting.id,
            channel: .system,
            text: "Written while an external reader held a snapshot.",
            startTime: 2,
            endTime: 3,
            isFinal: true)
        try await store.save([secondSegment])
        let secondCandidates = try await store.segmentsNeedingEmbeddings()
        _ = try await store.storeEmbeddings([secondSegment.id: [0, 1]], for: secondCandidates)
        try await externalReader.unsafeRead { try $0.execute(sql: "ROLLBACK") }
        try externalReader.close()

        // Warm the packed Float16 cache, then mutate via a separate writer connection
        // (simulating portavoz-cli / MCP) and verify the cache invalidates automatically.
        let warmHits = try await store.searchSemantic([0, 1], limit: 2)
        XCTAssertEqual(warmHits.first?.segmentID, secondSegment.id)

        let externalStore = try MeetingStore(databaseURL: databaseURL)
        let thirdSegment = TranscriptSegment(
            meetingID: meeting.id,
            channel: .system,
            text: "Added by an external CLI writer.",
            startTime: 4,
            endTime: 5,
            isFinal: true)
        try await externalStore.save([thirdSegment])
        let thirdCandidates = try await externalStore.segmentsNeedingEmbeddings()
        _ = try await externalStore.storeEmbeddings([thirdSegment.id: [0.6, 0.8]], for: thirdCandidates)
        try externalStore.database.close()

        let refreshedHits = try await store.searchSemantic([0.6, 0.8], limit: 3)
        XCTAssertEqual(refreshedHits.first?.segmentID, thirdSegment.id)
        store.releaseSemanticSearchCache()
        let postEvictionHits = try await store.searchSemantic([0.6, 0.8], limit: 3)
        XCTAssertEqual(postEvictionHits.map(\.segmentID), refreshedHits.map(\.segmentID))
        XCTAssertEqual(postEvictionHits.map(\.semanticSimilarity), refreshedHits.map(\.semanticSimilarity))
        try store.database.close()
    }

    func testMappedFileStorePreservesSemanticRankingAcrossReopen() async throws {
        let workspace = try temporaryWorkspace()
        defer { try? FileManager.default.removeItem(at: workspace) }
        let databaseURL = workspace.appendingPathComponent("portavoz.sqlite")
        let meeting = Meeting(title: "Mapped semantic store", startedAt: Date())
        let segments = [
            TranscriptSegment(
                meetingID: meeting.id,
                channel: .system,
                text: "The release plan stays on Friday.",
                startTime: 0,
                endTime: 1,
                isFinal: true),
            TranscriptSegment(
                meetingID: meeting.id,
                channel: .system,
                text: "The archive remains available.",
                startTime: 2,
                endTime: 3,
                isFinal: true)
        ]

        let firstStore = try MeetingStore(databaseURL: databaseURL)
        try await firstStore.save(meeting)
        try await firstStore.save(segments)
        let candidates = try await firstStore.segmentsNeedingEmbeddings()
        _ = try await firstStore.storeEmbeddings(
            [
                segments[0].id: [1, 0],
                segments[1].id: [0, 1]
            ],
            for: candidates)
        let firstRanking = try await firstStore.searchSemantic([1, 0], limit: 2)
        try firstStore.database.close()

        let reopenedStore = try MeetingStore(databaseURL: databaseURL)
        let reopenedRanking = try await reopenedStore.searchSemantic([1, 0], limit: 2)

        XCTAssertEqual(firstRanking.map(\.segmentID), segments.map(\.id))
        XCTAssertEqual(reopenedRanking.map(\.segmentID), firstRanking.map(\.segmentID))
        XCTAssertEqual(
            reopenedRanking.map(\.semanticSimilarity),
            firstRanking.map(\.semanticSimilarity))
        try reopenedStore.database.close()
    }

    func testWriterSetsSecureDeleteOnJournalSizeLimitZeroAndTruncatesWALOnClose() async throws {
        let workspace = try temporaryWorkspace()
        defer { try? FileManager.default.removeItem(at: workspace) }
        let databaseURL = workspace.appendingPathComponent("portavoz.sqlite")

        weak var weakStore: MeetingStore?
        try await {
            let store = try MeetingStore(databaseURL: databaseURL)
            weakStore = store
            let pragmas = try await store.database.write { db -> (secureDelete: Int?, journalSizeLimit: Int64?) in
                let secureDelete = try Int.fetchOne(db, sql: "PRAGMA secure_delete")
                let journalSizeLimit = try Int64.fetchOne(db, sql: "PRAGMA journal_size_limit")
                return (secureDelete, journalSizeLimit)
            }
            XCTAssertEqual(pragmas.secureDelete, 1)
            XCTAssertEqual(pragmas.journalSizeLimit, 0)

            let meeting = Meeting(title: "Persistent WAL close test", startedAt: Date())
            let segment = TranscriptSegment(
                meetingID: meeting.id,
                channel: .system,
                text: "Verify WAL persists and truncates on close.",
                startTime: 0,
                endTime: 1,
                isFinal: true)
            try await store.save(meeting)
            try await store.save([segment])
            try store.database.close()
        }()
        XCTAssertNil(weakStore)

        let manager = FileManager.default
        let walPath = databaseURL.path + "-wal"
        let shmPath = databaseURL.path + "-shm"
        XCTAssertTrue(manager.fileExists(atPath: walPath), "PERSIST_WAL must keep -wal on close")
        XCTAssertTrue(manager.fileExists(atPath: shmPath), "PERSIST_WAL must keep -shm on close")
        let walAttrs = try manager.attributesOfItem(atPath: walPath)
        let shmAttrs = try manager.attributesOfItem(atPath: shmPath)
        let walMode = (walAttrs[.posixPermissions] as? NSNumber)?.intValue
        let shmMode = (shmAttrs[.posixPermissions] as? NSNumber)?.intValue
        XCTAssertEqual(walMode.map { $0 & 0o777 }, 0o600)
        XCTAssertEqual(shmMode.map { $0 & 0o777 }, 0o600)
        XCTAssertEqual((walAttrs[.size] as? NSNumber)?.uint64Value, 0)
    }

    func testReadOnlyAndInMemoryCheckpointReturnsFalseSafely() async throws {
        let inMemoryStore = try MeetingStore.inMemory()
        let memStart = ContinuousClock.now
        let memCleared = await inMemoryStore.checkpoint(
            maxAttempts: 3,
            attemptBusyTimeoutMilliseconds: 200,
            retryDelay: .seconds(5))
        let memElapsed = ContinuousClock.now - memStart
        XCTAssertFalse(memCleared)
        XCTAssertLessThan(
            memElapsed,
            .seconds(1),
            ":memory: checkpoint must exit immediately on non-WAL without sleeping")

        let workspace = try temporaryWorkspace()
        defer { try? FileManager.default.removeItem(at: workspace) }
        let databaseURL = workspace.appendingPathComponent("readonly-checkpoint.sqlite")
        let writer = try MeetingStore(databaseURL: databaseURL)
        try await writer.save(Meeting(title: "Readonly checkpoint test", startedAt: Date()))
        try writer.database.close()

        let reader = try MeetingStore(databaseURL: databaseURL, mode: .readOnly)
        defer { try? reader.database.close() }
        let readOnlyCleared = await reader.checkpoint()
        XCTAssertFalse(readOnlyCleared)
        let meetings = try await reader.meetings()
        XCTAssertEqual(meetings.count, 1)
    }

    @MainActor
    func testCheckpointDoesNotStallConcurrentWriteOrValueObservationAndRetriesAfterReaderReleases() async throws {
        let workspace = try temporaryWorkspace()
        defer { try? FileManager.default.removeItem(at: workspace) }
        let databaseURL = workspace.appendingPathComponent("checkpoint-contention.sqlite")

        let store = try MeetingStore(databaseURL: databaseURL)
        defer { try? store.database.close() }
        let seedMeeting = Meeting(title: "Seed", startedAt: Date())
        try await store.save(seedMeeting)

        // Hold an external read snapshot so checkpoint(.truncate) cannot reset WAL.
        var readerDB: OpaquePointer?
        XCTAssertEqual(
            sqlite3_open_v2(databaseURL.path, &readerDB, SQLITE_OPEN_READONLY, nil),
            SQLITE_OK)
        defer {
            if let readerDB {
                sqlite3_exec(readerDB, "ROLLBACK", nil, nil, nil)
                sqlite3_close(readerDB)
            }
        }
        XCTAssertEqual(sqlite3_exec(readerDB, "BEGIN; SELECT COUNT(*) FROM meeting;", nil, nil, nil), SQLITE_OK)

        let lock = NSLock()
        var observedIDs: Set<String> = []
        let observation = ValueObservation.tracking { db in
            try String.fetchAll(db, sql: "SELECT id FROM meeting")
        }
        let cancellable = observation.start(
            in: store.database,
            onError: { error in XCTFail("ValueObservation failed: \(error)") },
            onChange: { ids in
                lock.withLock { observedIDs = Set(ids) }
            })
        defer { cancellable.cancel() }

        let checkpointTask = Task.detached(priority: .utility) {
            await store.checkpoint(
                maxAttempts: 4,
                attemptBusyTimeoutMilliseconds: 150,
                retryDelay: .milliseconds(150))
        }

        // Issue several timed writes while the checkpoint loop is active.
        var expectedIDs: Set<String> = [seedMeeting.id.rawValue.uuidString]
        for index in 0..<3 {
            let meeting = Meeting(title: "Concurrent write \(index)", startedAt: Date())
            let writeStart = ContinuousClock.now
            try await store.save(meeting)
            let writeElapsed = ContinuousClock.now - writeStart
            XCTAssertLessThan(writeElapsed, .milliseconds(750), "Write \(index) stalled behind checkpoint")
            expectedIDs.insert(meeting.id.rawValue.uuidString)

            let obsDeadline = ContinuousClock.now + .milliseconds(750)
            while ContinuousClock.now < obsDeadline {
                let current = lock.withLock { observedIDs }
                if expectedIDs.isSubset(of: current) { break }
                try await Task.sleep(for: .milliseconds(10))
            }
            let current = lock.withLock { observedIDs }
            XCTAssertTrue(
                expectedIDs.isSubset(of: current),
                "ValueObservation did not deliver write \(index) within 750ms")
        }

        let blockedResult = await checkpointTask.value
        XCTAssertFalse(blockedResult, "Checkpoint must report false while external reader holds snapshot")

        // Release external reader and confirm a subsequent checkpoint succeeds and truncates -wal to 0.
        if let db = readerDB {
            XCTAssertEqual(sqlite3_exec(db, "ROLLBACK", nil, nil, nil), SQLITE_OK)
            XCTAssertEqual(sqlite3_close(db), SQLITE_OK)
            readerDB = nil
        }

        let cleared = await store.checkpoint()
        XCTAssertTrue(cleared)
        let walSize = (try FileManager.default.attributesOfItem(
            atPath: databaseURL.path + "-wal")[.size] as? NSNumber)?.uint64Value
        XCTAssertEqual(walSize, 0)
    }

    func testCheckpointRestoresBusyTimeoutWhenTaskCancelledMidCheckpoint() async throws {
        let workspace = try temporaryWorkspace()
        defer { try? FileManager.default.removeItem(at: workspace) }
        let databaseURL = workspace.appendingPathComponent("checkpoint-cancel-timeout.sqlite")

        let store = try MeetingStore(databaseURL: databaseURL)
        defer { try? store.database.close() }
        try await store.save(Meeting(title: "Cancel timeout seed", startedAt: Date()))

        var readerDB: OpaquePointer?
        XCTAssertEqual(
            sqlite3_open_v2(databaseURL.path, &readerDB, SQLITE_OPEN_READONLY, nil),
            SQLITE_OK)
        defer {
            if let readerDB {
                sqlite3_exec(readerDB, "ROLLBACK", nil, nil, nil)
                sqlite3_close(readerDB)
            }
        }
        XCTAssertEqual(sqlite3_exec(readerDB, "BEGIN; SELECT COUNT(*) FROM meeting;", nil, nil, nil), SQLITE_OK)

        let task = Task {
            await store.checkpoint(
                maxAttempts: 1,
                attemptBusyTimeoutMilliseconds: 500,
                retryDelay: .milliseconds(50))
        }
        try await Task.sleep(for: .milliseconds(100))
        task.cancel()
        let cleared = await task.value
        XCTAssertFalse(cleared)

        let restoredTimeout = try await store.database.write { db in
            try Int.fetchOne(db, sql: "PRAGMA busy_timeout")
        }
        XCTAssertEqual(
            restoredTimeout,
            Int(MeetingStore.defaultBusyTimeout * 1_000),
            "Cancelling checkpoint() mid-flight must restore writer busy_timeout to 5000ms")
    }

    func testCheckpointFailsFastOnClosedDatabaseAndPreCancelledTask() async throws {
        let workspace = try temporaryWorkspace()
        defer { try? FileManager.default.removeItem(at: workspace) }

        let closedURL = workspace.appendingPathComponent("checkpoint-closed.sqlite")
        let closedStore = try MeetingStore(databaseURL: closedURL)
        try closedStore.database.close()

        let closedStart = ContinuousClock.now
        let closedCleared = await closedStore.checkpoint(
            maxAttempts: 3,
            attemptBusyTimeoutMilliseconds: 200,
            retryDelay: .seconds(5))
        let closedElapsed = ContinuousClock.now - closedStart
        XCTAssertFalse(closedCleared)
        XCTAssertLessThan(
            closedElapsed,
            .seconds(1),
            "checkpoint() must not retry non-busy errors on a closed database")

        let liveURL = workspace.appendingPathComponent("checkpoint-precancelled.sqlite")
        let liveStore = try MeetingStore(databaseURL: liveURL)
        defer { try? liveStore.database.close() }
        try await liveStore.save(Meeting(title: "Pre-cancelled seed", startedAt: Date()))
        let walSizeBefore = (try FileManager.default.attributesOfItem(
            atPath: liveURL.path + "-wal")[.size] as? NSNumber)?.uint64Value ?? 0
        XCTAssertGreaterThan(walSizeBefore, 0)

        let preCancelStart = ContinuousClock.now
        let preCancelled = Task { () -> Bool in
            withUnsafeCurrentTask { $0?.cancel() }
            return await liveStore.checkpoint(
                maxAttempts: 3,
                attemptBusyTimeoutMilliseconds: 200,
                retryDelay: .seconds(5))
        }
        let preCancelledCleared = await preCancelled.value
        let preCancelElapsed = ContinuousClock.now - preCancelStart
        XCTAssertFalse(preCancelledCleared)
        XCTAssertLessThan(
            preCancelElapsed,
            .seconds(1),
            "checkpoint() must exit immediately when Task.isCancelled is already true")
        let walSizeAfter = (try FileManager.default.attributesOfItem(
            atPath: liveURL.path + "-wal")[.size] as? NSNumber)?.uint64Value ?? 0
        XCTAssertEqual(walSizeAfter, walSizeBefore, "Pre-cancelled checkpoint() must not run attempt 1")
    }

    private func temporaryWorkspace() throws -> URL {
        let workspace = FileManager.default.temporaryDirectory
            .appendingPathComponent("PortavozWALStore-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(
            at: workspace,
            withIntermediateDirectories: true)
        return workspace
    }
}
