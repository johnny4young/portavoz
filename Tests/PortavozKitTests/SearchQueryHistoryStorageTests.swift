import ApplicationKit
import Foundation
import GRDB
import PortavozCore
import XCTest

@testable import StorageKit

final class SearchQueryHistoryStorageTests: XCTestCase {
    func testDeduplicatesNormalizesOrdersMostRecentFirstAndIsolatesScopes() async throws {
        let store = try MeetingStore.inMemory()
        let base = Date(timeIntervalSince1970: 1_700_000_000)

        let initialSettings = try await store.searchQueryHistorySettingsState()
        XCTAssertTrue(initialSettings.isPersistenceEnabled)
        XCTAssertEqual(initialSettings.totalCount, 0)

        let blankOutcome = try await store.recordSearchQuery("   ", scope: .library, at: base)
        XCTAssertEqual(blankOutcome, .ignored)

        let cafeOutcome = try await store.recordSearchQuery("  Café   Budget ", scope: .library, at: base)
        XCTAssertEqual(cafeOutcome, .recorded)

        let roadmapOutcome = try await store.recordSearchQuery(
            "roadmap", scope: .library, at: base.addingTimeInterval(1))
        XCTAssertEqual(roadmapOutcome, .recorded)

        // Deduplicates across case/diacritics/whitespace and promotes recency even on equal timestamp.
        let dedupOutcome = try await store.recordSearchQuery(
            "cafe budget", scope: .library, at: base.addingTimeInterval(1))
        XCTAssertEqual(dedupOutcome, .recorded)

        // Command Palette keeps an independent partition and limit.
        let paletteOutcome = try await store.recordSearchQuery(
            "roadmap", scope: .commandPalette, at: base.addingTimeInterval(2))
        XCTAssertEqual(paletteOutcome, .recorded)

        let library = try await store.searchQueryHistoryState(scope: .library)
        XCTAssertEqual(library.entries.map(\.query), ["cafe budget", "roadmap"])

        let palette = try await store.searchQueryHistoryState(scope: .commandPalette)
        XCTAssertEqual(palette.entries.map(\.query), ["roadmap"])

        let settings = try await store.searchQueryHistorySettingsState()
        XCTAssertEqual(settings.totalCount, 3)
    }

    func testNewestWriteLeadsAndSurvivesTheCapWhenTheClockMovesBack() async throws {
        let store = try MeetingStore.inMemory()
        let base = Date(timeIntervalSince1970: 1_700_000_000)
        try await store.recordSearchQuery("before skew", scope: .library, at: base, maxEntries: 2)
        try await store.recordSearchQuery("older", scope: .library, at: base.addingTimeInterval(-60), maxEntries: 2)
        try await store.recordSearchQuery("after skew", scope: .library, at: base.addingTimeInterval(-120), maxEntries: 2)

        let library = try await store.searchQueryHistoryState(scope: .library)
        XCTAssertEqual(library.entries.map(\.query), ["after skew", "older"])
    }

    func testEnforcesBoundRemovalsClearAndGenerationFenceAcrossReopen() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("portavoz-history-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let dbURL = root.appendingPathComponent("library.sqlite")

        let cap = MeetingStore.maximumStoredSearchQueries
        let overflow = 4
        let base = Date(timeIntervalSince1970: 1_700_000_000)

        var openedStore: MeetingStore? = try MeetingStore(databaseURL: dbURL)
        let storeRef = try XCTUnwrap(openedStore)
        let manager = ManageSearchQueryHistory.local(store: storeRef)

        for index in 1...(cap + overflow) {
            let outcome = try await storeRef.recordSearchQuery(
                "query-\(index)",
                scope: .library,
                at: base.addingTimeInterval(TimeInterval(index)),
                maxEntries: cap)
            XCTAssertEqual(outcome, .recorded)
        }
        try await storeRef.recordSearchQuery(
            "palette query",
            scope: .commandPalette,
            at: base.addingTimeInterval(100))

        let capped = try await manager.loadHistory(scope: .library)
        XCTAssertEqual(capped.entries.count, cap)
        XCTAssertEqual(capped.entries.first?.query, "query-\(cap + overflow)")
        XCTAssertEqual(capped.entries.last?.query, "query-\(overflow + 1)")

        let removed = try XCTUnwrap(capped.entries.first)
        try await manager.remove(id: removed.id)
        let afterRemove = try await manager.loadHistory(scope: .library)
        XCTAssertEqual(afterRemove.entries.count, cap - 1)
        XCTAssertFalse(afterRemove.entries.contains { $0.id == removed.id })

        // Reopen on disk to verify true persistence.
        openedStore = nil
        let reopened = try MeetingStore(databaseURL: dbURL)
        let reopenedManager = ManageSearchQueryHistory.local(store: reopened)
        let persisted = try await reopenedManager.loadHistory(scope: .library)
        XCTAssertEqual(persisted.entries.count, cap - 1)
        XCTAssertEqual(persisted.entries.first?.query, "query-\(cap + overflow - 1)")

        let initialGen = persisted.generation
        // Disabling persistence bumps generation and blocks future or stale-generation writes.
        let disabledState = try await reopenedManager.setPersistenceEnabled(false)
        XCTAssertFalse(disabledState.isPersistenceEnabled)
        XCTAssertGreaterThan(disabledState.generation, initialGen)
        let blockedOutcome = try await reopenedManager.record("blocked query", scope: .library)
        XCTAssertEqual(blockedOutcome, .disabled)

        let reenabled = try await reopenedManager.setPersistenceEnabled(true)
        XCTAssertTrue(reenabled.isPersistenceEnabled)
        let staleOutcome = try await reopenedManager.record(
            "stale write",
            scope: .library,
            expectedGeneration: initialGen)
        XCTAssertEqual(staleOutcome, .staleGeneration)
        let freshOutcome = try await reopenedManager.record(
            "fresh write",
            scope: .library,
            expectedGeneration: reenabled.generation)
        XCTAssertEqual(freshOutcome, .recorded)

        let clearedAll = try await reopenedManager.clear(scope: nil)
        XCTAssertEqual(clearedAll.totalCount, 0)
        XCTAssertGreaterThan(clearedAll.generation, reenabled.generation)
        let libraryAfterClear = try await reopenedManager.loadHistory(scope: .library)
        let paletteAfterClear = try await reopenedManager.loadHistory(scope: .commandPalette)
        XCTAssertTrue(libraryAfterClear.entries.isEmpty)
        XCTAssertTrue(paletteAfterClear.entries.isEmpty)
    }

    func testSchemaV71MigratesToV72WithIndexAndPolicyDefaults() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("portavoz-history-upgrade-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let dbURL = root.appendingPathComponent("library.sqlite")

        var v71DB: DatabaseQueue? = try DatabaseQueue(path: dbURL.path)
        let legacyDB = try XCTUnwrap(v71DB)
        try StorageSchema.migrator().migrate(legacyDB, upTo: "v71")
        let seededMeeting = Meeting(
            title: "Pre-v72 Meeting",
            startedAt: Date(timeIntervalSince1970: 1_700_000_000),
            endedAt: Date(timeIntervalSince1970: 1_700_000_600),
            language: "en",
            audioDirectory: "meetings/pre-v72",
            retention: .deleteAfter(days: 7))
        try await legacyDB.write { db in
            try MeetingRecord(
                seededMeeting,
                createdAt: seededMeeting.startedAt,
                updatedAt: seededMeeting.startedAt)
                .insert(db)
            try SegmentRecord(
                TranscriptSegment(
                    meetingID: seededMeeting.id,
                    channel: .microphone,
                    text: "upgrade verification evidence",
                    startTime: 0,
                    endTime: 3,
                    isFinal: true),
                createdAt: seededMeeting.startedAt,
                updatedAt: seededMeeting.startedAt)
                .insertPreRawTextFixture(db)
        }
        v71DB = nil

        let upgraded = try MeetingStore(databaseURL: dbURL)
        try await upgraded.database.read { db in
            let policy = try Row.fetchOne(db, sql: "SELECT id, isEnabled, generation FROM searchQueryHistoryPolicy")
            XCTAssertEqual(policy?["id"] as Int?, 1)
            XCTAssertEqual(policy?["isEnabled"] as Int?, 1)
            XCTAssertEqual(policy?["generation"] as Int?, 0)

            let indexes = try Row.fetchAll(db, sql: "PRAGMA index_list(searchQueryHistory)")
                .map { $0["name"] as String }
            XCTAssertTrue(indexes.contains("searchQueryHistory_on_scope_recency"))
        }
        let hits = try await upgraded.search("upgrade verification")
        XCTAssertEqual(hits.count, 1)
        XCTAssertEqual(hits.first?.meetingID, seededMeeting.id)
    }

    func testSearchHistoryNeverLeaksIntoSyncExportDiagnosticsOrSpotlight() async throws {
        let store = try MeetingStore.inMemory()
        let secretLibraryQuery = "confidential acquisition target alpha"
        let secretPaletteQuery = "private salary layoff list"

        try await store.recordSearchQuery(secretLibraryQuery, scope: .library)
        try await store.recordSearchQuery(secretPaletteQuery, scope: .commandPalette)

        let meeting = Meeting(
            title: "Weekly Standup",
            startedAt: Date(timeIntervalSince1970: 1_700_000_000),
            endedAt: Date(timeIntervalSince1970: 1_700_001_200),
            language: "en",
            audioDirectory: "meetings/weekly-standup",
            retention: .deleteAfter(days: 7))
        try await store.save(meeting)
        let speaker = Speaker(meetingID: meeting.id, label: "Me", isMe: true)
        try await store.save([speaker])
        try await store.save([TranscriptSegment(
            meetingID: meeting.id,
            speakerID: speaker.id,
            channel: .microphone,
            text: "Discussed sprint priorities and release blockers.",
            startTime: 0,
            endTime: 10,
            isFinal: true)])

        let deviceID = UUID()
        let pendingSync = try await store.pendingMeetingSyncChanges()
        let syncChange = try XCTUnwrap(pendingSync.first)
        let envelope = try await store.meetingSyncEnvelope(for: syncChange, sourceDeviceID: deviceID)
        let syncData = try JSONEncoder().encode(envelope)
        let syncText = String(decoding: syncData, as: UTF8.self)
        XCTAssertFalse(syncText.contains(secretLibraryQuery))
        XCTAssertFalse(syncText.contains(secretPaletteQuery))

        let bundleContent = try await store.meetingBundleExportContent(for: meeting.id)
        let bundleText = String(describing: bundleContent)
        XCTAssertFalse(bundleText.contains(secretLibraryQuery))
        XCTAssertFalse(bundleText.contains(secretPaletteQuery))

        let diagnosticsUseCase = ExportSupportDiagnostics(store: store)
        let diagnosticsData = try await diagnosticsUseCase.execute(ExportSupportDiagnosticsRequest(
            environment: SupportDiagnosticsEnvironment(
                appVersion: "1.0.0",
                buildVersion: "1",
                operatingSystem: "15.0",
                models: []),
            generatedAt: Date()))
        let diagnosticsText = String(decoding: diagnosticsData, as: UTF8.self)
        XCTAssertFalse(diagnosticsText.contains(secretLibraryQuery))
        XCTAssertFalse(diagnosticsText.contains(secretPaletteQuery))

        let spotlight = try await store.spotlightIndexSnapshot()
        let spotlightText = String(describing: spotlight)
        XCTAssertFalse(spotlightText.contains(secretLibraryQuery))
        XCTAssertFalse(spotlightText.contains(secretPaletteQuery))
    }

    func testWritableConnectionEnablesSecureDeleteOn() async throws {
        let (root, dbURL) = try makeTemporaryDatabaseURL(prefix: "portavoz-secure-delete-pragma")
        defer { try? FileManager.default.removeItem(at: root) }

        let store = try MeetingStore(databaseURL: dbURL)
        let secureDeleteMode = try await store.database.write { db in
            try Int.fetchOne(db, sql: "PRAGMA secure_delete")
        }
        XCTAssertEqual(secureDeleteMode, 1, "writable SQLite connections must enable PRAGMA secure_delete = ON")

        // Read-only connections must still open and read cleanly without attempting a write pragma.
        let readOnly = try MeetingStore(databaseURL: dbURL, mode: .readOnly)
        let settings = try await readOnly.searchQueryHistorySettingsState()
        XCTAssertTrue(settings.isPersistenceEnabled)
    }

    func testClearSearchHistoryErasesTextFromDatabaseAndWALOnDisk() async throws {
        let (root, dbURL) = try makeTemporaryDatabaseURL(prefix: "portavoz-history-secure-clear")
        defer { try? FileManager.default.removeItem(at: root) }

        let shortSentinel = "sentinel-short-zxq91"
        let multiPageSentinel = "sentinel-multipage-kqv82"
        let walOnlySentinel = "sentinel-walonly-mnb73"
        let base = Date(timeIntervalSince1970: 1_700_000_000)

        var store: MeetingStore? = try MeetingStore(databaseURL: dbURL)
        do {
            let opened = try XCTUnwrap(store)
            try await opened.recordSearchQuery(shortSentinel, scope: .library, at: base)
            // Populate enough rows to span multiple B-tree pages before checkpointing into `.sqlite`.
            for index in 1...45 {
                let padded = "\(multiPageSentinel)-\(index)-\(String(repeating: "x", count: 160))"
                try await opened.recordSearchQuery(
                    padded,
                    scope: .library,
                    at: base.addingTimeInterval(TimeInterval(index)),
                    maxEntries: 50)
            }
            if let pool = opened.database as? DatabasePool {
                try await pool.barrierWriteWithoutTransaction { db in
                    _ = try db.checkpoint(.truncate)
                }
            }
            // Add one fresh WAL-only row right before clearing.
            try await opened.recordSearchQuery(
                walOnlySentinel,
                scope: .commandPalette,
                at: base.addingTimeInterval(200))

            _ = try await opened.clearSearchQueryHistory(scope: nil, at: base.addingTimeInterval(300))

            // While the store is still open, none of the cleared sentinels may remain in .sqlite or -wal.
            for sentinel in [shortSentinel, multiPageSentinel, walOnlySentinel] {
                XCTAssertFalse(
                    try databaseFilesContain(sentinel, at: dbURL),
                    "sentinel '\(sentinel)' remained on disk while store was open after clear")
            }
        }
        store = nil

        for sentinel in [shortSentinel, multiPageSentinel, walOnlySentinel] {
            XCTAssertFalse(
                try databaseFilesContain(sentinel, at: dbURL),
                "sentinel '\(sentinel)' remained on disk after closing store")
        }
    }

    func testRemoveSingleSearchQueryErasesTextFromDisk() async throws {
        let (root, dbURL) = try makeTemporaryDatabaseURL(prefix: "portavoz-history-secure-remove")
        defer { try? FileManager.default.removeItem(at: root) }

        let removedSentinel = "sentinel-single-remove-plm44"
        let keptSentinel = "sentinel-single-keep-qaz55"
        let base = Date(timeIntervalSince1970: 1_700_000_000)

        var store: MeetingStore? = try MeetingStore(databaseURL: dbURL)
        do {
            let opened = try XCTUnwrap(store)
            try await opened.recordSearchQuery(removedSentinel, scope: .library, at: base)
            try await opened.recordSearchQuery(keptSentinel, scope: .library, at: base.addingTimeInterval(1))
            let state = try await opened.searchQueryHistoryState(scope: .library)
            let removedEntry = try XCTUnwrap(state.entries.first { $0.query == removedSentinel })

            try await opened.removeSearchQuery(id: removedEntry.id)

            XCTAssertFalse(
                try databaseFilesContain(removedSentinel, at: dbURL),
                "removed single query remained on disk while store was open")
            let remaining = try await opened.searchQueryHistoryState(scope: .library)
            XCTAssertEqual(remaining.entries.map(\.query), [keptSentinel])
        }
        store = nil

        XCTAssertFalse(
            try databaseFilesContain(removedSentinel, at: dbURL),
            "removed single query remained on disk after closing store")
    }

    func testPurgeMeetingErasesBaseTableAndWALBytesOnDisk() async throws {
        let (root, dbURL) = try makeTemporaryDatabaseURL(prefix: "portavoz-purge-secure-delete")
        defer { try? FileManager.default.removeItem(at: root) }

        let titleSentinel = "sentinel-purge-title-wxy61"
        let summarySentinel = "sentinel-purge-summary-rst72"
        let actionSentinel = "sentinel-purge-action-uvw83"
        let base = Date(timeIntervalSince1970: 1_700_000_000)

        var store: MeetingStore? = try MeetingStore(databaseURL: dbURL)
        do {
            let opened = try XCTUnwrap(store)
            let meeting = Meeting(
                title: titleSentinel,
                startedAt: base,
                endedAt: base.addingTimeInterval(600),
                language: "en",
                retention: .deleteAfter(days: 7))
            try await opened.save(meeting)
            let action = ActionItem(text: actionSentinel)
            let draft = SummaryDraft(
                meetingID: meeting.id,
                recipeID: Recipe.general.id,
                language: "en",
                markdown: "## Overview\n\(summarySentinel)",
                actionItems: [action])
            _ = try await opened.saveSummary(draft)
            try await opened.delete(meeting.id)
            try await opened.purge(meeting.id)

            for sentinel in [titleSentinel, summarySentinel, actionSentinel] {
                XCTAssertFalse(
                    try databaseFilesContain(sentinel, at: dbURL),
                    "purged meeting base-table sentinel '\(sentinel)' remained on disk while open")
            }
        }
        store = nil

        for sentinel in [titleSentinel, summarySentinel, actionSentinel] {
            XCTAssertFalse(
                try databaseFilesContain(sentinel, at: dbURL),
                "purged meeting base-table sentinel '\(sentinel)' remained on disk after close")
        }
    }

    func testClearWhileAnotherConnectionReadsSucceedsAndTruncatesTheWALLater() async throws {
        let (root, dbURL) = try makeTemporaryDatabaseURL(prefix: "portavoz-history-busy-wal")
        defer { try? FileManager.default.removeItem(at: root) }

        let sentinel = "sentinel-busy-reader-jkl98"
        let store = try MeetingStore(databaseURL: dbURL)
        try await store.recordSearchQuery(sentinel, scope: .library)

        // An open read transaction elsewhere, such as the CLI, keeps SQLite from truncating the log.
        var configuration = Configuration()
        configuration.readonly = true
        configuration.allowsUnsafeTransactions = true
        let reader = try DatabaseQueue(path: dbURL.path, configuration: configuration)
        try await reader.writeWithoutTransaction { db in
            try db.beginTransaction(.deferred)
            _ = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM searchQueryHistory")
        }

        let started = ContinuousClock.now
        let cleared = try await store.clearSearchQueryHistory(scope: nil)
        XCTAssertLessThan(ContinuousClock.now - started, .seconds(2), "clear must not wait out the busy timeout")
        XCTAssertEqual(cleared.totalCount, 0)
        XCTAssertTrue(store.hasPendingErasureWALCheckpoint)
        XCTAssertTrue(try databaseFilesContain(sentinel, at: dbURL))

        let truncated = await store.checkpointWALForErasureIfPossible(retryAfter: .milliseconds(200))
        XCTAssertFalse(truncated)
        try await reader.writeWithoutTransaction { try $0.commit() }

        // Shorter than the 5 s retry that the clear scheduled, so only the 200 ms one can finish it.
        let deadline = ContinuousClock.now + .seconds(3)
        while store.hasPendingErasureWALCheckpoint, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertFalse(store.hasPendingErasureWALCheckpoint)
        XCTAssertFalse(try databaseFilesContain(sentinel, at: dbURL))
    }

    func testCancelledCallerStillCheckpointsAndRestoresTheBusyTimeout() async throws {
        let (root, dbURL) = try makeTemporaryDatabaseURL(prefix: "portavoz-cancel-busy-timeout")
        defer { try? FileManager.default.removeItem(at: root) }

        let store = try MeetingStore(databaseURL: dbURL)
        let truncated = await Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return await store.checkpointWALForErasureIfPossible()
        }.value
        XCTAssertTrue(truncated)

        let busyTimeout = try await store.database.write { db in
            try Int.fetchOne(db, sql: "PRAGMA busy_timeout")
        }
        XCTAssertEqual(busyTimeout, 5_000)
    }

    func testSetPersistenceDisabledWithClearExistingIsAtomicAndErasesDisk() async throws {
        let (root, dbURL) = try makeTemporaryDatabaseURL(prefix: "portavoz-disable-and-clear")
        defer { try? FileManager.default.removeItem(at: root) }

        let sentinel = "sentinel-disable-clear-fgh42"
        let base = Date(timeIntervalSince1970: 1_700_000_000)

        var store: MeetingStore? = try MeetingStore(databaseURL: dbURL)
        do {
            let opened = try XCTUnwrap(store)
            try await opened.recordSearchQuery(sentinel, scope: .library, at: base)
            let before = try await opened.searchQueryHistorySettingsState()
            XCTAssertTrue(before.isPersistenceEnabled)
            XCTAssertEqual(before.totalCount, 1)

            let after = try await opened.setSearchQueryPersistenceEnabled(
                false,
                clearExisting: true,
                at: base.addingTimeInterval(10))
            XCTAssertFalse(after.isPersistenceEnabled)
            XCTAssertEqual(after.totalCount, 0)
            XCTAssertEqual(after.generation, before.generation + 1)
            XCTAssertFalse(
                try databaseFilesContain(sentinel, at: dbURL),
                "disable-and-clear sentinel remained on disk while store was open")
        }
        store = nil

        XCTAssertFalse(
            try databaseFilesContain(sentinel, at: dbURL),
            "disable-and-clear sentinel remained on disk after closing store")
    }

    func testClearDoesNotHoldUpReadsWhileAnotherReadIsRunning() async throws {
        let (root, dbURL) = try makeTemporaryDatabaseURL(prefix: "portavoz-history-pool-reader")
        defer { try? FileManager.default.removeItem(at: root) }

        let store = try MeetingStore(databaseURL: dbURL)
        try await store.recordSearchQuery("budget", scope: .library)

        // Stands in for the whole-file copy a Markdown backup makes from the same pool.
        let reading = expectation(description: "a long read holds its snapshot")
        let release = DispatchSemaphore(value: 0)
        let longRead = Task.detached {
            try store.database.read { db in
                _ = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM searchQueryHistory")
                reading.fulfill()
                _ = release.wait(timeout: .now() + 4)
            }
        }
        await fulfillment(of: [reading], timeout: 5)

        let started = ContinuousClock.now
        async let cleared = store.clearSearchQueryHistory(scope: nil)
        try await Task.sleep(for: .milliseconds(50))
        _ = try await store.searchQueryHistorySettingsState()
        let readElapsed = ContinuousClock.now - started
        let count = try await cleared.totalCount
        let clearElapsed = ContinuousClock.now - started
        release.signal()
        try await longRead.value

        XCTAssertEqual(count, 0)
        XCTAssertLessThan(readElapsed, .seconds(2))
        XCTAssertLessThan(clearElapsed, .seconds(2))
    }

    func testClearingOneScopeLeavesNoStaleCopyInPagesStillInUse() async throws {
        let (root, dbURL) = try makeTemporaryDatabaseURL(prefix: "portavoz-history-stale-cells")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try MeetingStore(databaseURL: dbURL)

        // This seed makes SQLite 3.54 rebalance pages so that a plain scoped DELETE leaves text behind.
        var state = UInt64(234) &* 0x9E37_79B9_7F4A_7C15 &+ 1
        func random(below limit: UInt64) -> Int {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Int((state >> 33) % limit)
        }
        var cleared: [String] = []
        var keptCount = 0
        for index in 0..<(20 + random(below: 60)) {
            let scope: SearchQueryScope = random(below: 2) == 0 ? .library : .commandPalette
            let marker = "r234n\(index)zq"
            try await store.recordSearchQuery(
                marker + String(repeating: "y", count: 5 + random(below: 180)), scope: scope)
            if scope == .library { cleared.append(marker) } else { keptCount += 1 }
        }
        let keptBefore = try await store.searchQueryHistoryState(scope: .commandPalette)

        let settings = try await store.clearSearchQueryHistory(scope: .library)

        XCTAssertEqual(settings.totalCount, keptCount)
        let keptAfter = try await store.searchQueryHistoryState(scope: .commandPalette)
        XCTAssertEqual(keptAfter.entries, keptBefore.entries)
        for marker in cleared {
            XCTAssertFalse(try databaseFilesContain(marker, at: dbURL), "\(marker) survived the clear")
        }
    }

    private func makeTemporaryDatabaseURL(prefix: String) throws -> (root: URL, dbURL: URL) {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return (root, root.appendingPathComponent("library.sqlite"))
    }
}

/// Whether `text` survives anywhere in the main database file or its write-ahead log.
func databaseFilesContain(_ text: String, at databaseURL: URL) throws -> Bool {
    try [databaseURL.path, databaseURL.path + "-wal"]
        .filter { FileManager.default.fileExists(atPath: $0) }
        .contains { try Data(contentsOf: URL(fileURLWithPath: $0)).range(of: Data(text.utf8)) != nil }
}
