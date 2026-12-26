import ApplicationKit
import Foundation
import GRDB
import PortavozCore
@testable import StorageKit
import XCTest

@testable import portavoz_app

@MainActor
final class DatabaseBackupsModelTests: XCTestCase {
    func testLoadsSummaryCoalescesRefreshAndDeletesCleanly() async throws {
        let firstLoadStarted = expectation(description: "first load started")
        let releaseFirstLoad = AsyncStream<Void>.makeStream()
        let firstDate = Date(timeIntervalSince1970: 1_700_000_000)
        let firstSummary = PreMigrationBackupSummary(backups: [
            PreMigrationBackupInfo(id: "portavoz-v0074-a.sqlite", createdAt: firstDate, byteCount: 4_096),
            PreMigrationBackupInfo(id: "portavoz-v0073-b.sqlite", createdAt: nil, byteCount: 2_048)
        ])
        let updatedSummary = PreMigrationBackupSummary(backups: [
            PreMigrationBackupInfo(id: "portavoz-v0074-a.sqlite", createdAt: firstDate, byteCount: 4_096)
        ])

        let client = StubDatabaseBackupsClient(
            summaries: [firstSummary, updatedSummary, .empty],
            deleteResult: PreMigrationBackupDeletionResult(removedCount: 1, failedCount: 0),
            onFirstLoadStart: { firstLoadStarted.fulfill() },
            holdFirstLoad: releaseFirstLoad.stream)
        let model = DatabaseBackupsModel(client: client)

        model.requestRefresh()
        await fulfillment(of: [firstLoadStarted], timeout: 5)
        // Requesting another refresh mid-load coalesces into one trailing reload.
        model.requestRefresh()
        model.requestRefresh()
        releaseFirstLoad.continuation.finish()
        await model.waitForPendingRefresh()

        let loadCountBeforeDelete = await client.loadCallCount()
        XCTAssertEqual(loadCountBeforeDelete, 2)
        XCTAssertEqual(model.summary, updatedSummary)
        XCTAssertTrue(model.hasLoadedOnce)
        XCTAssertFalse(model.isLoading)
        XCTAssertNil(model.statusMessage)

        await model.deleteBackups()
        XCTAssertTrue(model.summary.isEmpty)
        XCTAssertFalse(model.statusIsError)
        XCTAssertEqual(model.statusMessage, L10n.text("Database backups removed."))
    }

    func testPartialDeleteFailureShowsErrorAndReloadsRemainingFiles() async {
        let remaining = PreMigrationBackupSummary(
            backups: [PreMigrationBackupInfo(id: "portavoz-v0074-a.sqlite", createdAt: Date(), byteCount: 1_024)],
            leftoverFileCount: 1,
            leftoverBytes: 512)
        let client = StubDatabaseBackupsClient(
            summaries: [remaining],
            deleteResult: PreMigrationBackupDeletionResult(removedCount: 0, failedCount: 2))
        let model = DatabaseBackupsModel(client: client)

        await model.deleteBackups()
        XCTAssertEqual(model.summary, remaining)
        XCTAssertTrue(model.statusIsError)
        XCTAssertEqual(model.statusMessage, L10n.text("Some database backups could not be removed."))
    }

    func testRecordPurgeFailurePreservesErrorUntilSummaryIsEmpty() async {
        let nonEmpty = PreMigrationBackupSummary(backups: [], leftoverFileCount: 1, leftoverBytes: 256)
        let unreadable = PreMigrationBackupSummary(backups: [], isReadable: false)
        let client = StubDatabaseBackupsClient(
            summaries: [nonEmpty, unreadable, .empty],
            deleteResult: .none)
        let model = DatabaseBackupsModel(client: client)

        model.recordPurgeFailure()
        await model.waitForPendingRefresh()
        XCTAssertTrue(model.statusIsError)
        XCTAssertNotNil(model.statusMessage)
        XCTAssertFalse(model.summary.isEmpty)

        // Unreadable folder also preserves the error across refresh.
        model.requestRefresh()
        await model.waitForPendingRefresh()
        XCTAssertTrue(model.statusIsError)
        XCTAssertFalse(model.summary.isReadable)
        XCTAssertFalse(model.summary.isEmpty)

        // Once a refresh confirms no managed files remain, the stale error clears.
        model.requestRefresh()
        await model.waitForPendingRefresh()
        XCTAssertTrue(model.summary.isEmpty)
        XCTAssertFalse(model.statusIsError)
        XCTAssertNil(model.statusMessage)
    }

    func testAppServicesPurgeMeetingThrowsAndRefreshesWhenBackupRemovalFails() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("portavoz-db-backups-manual-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let dbURL = root.appendingPathComponent("portavoz.sqlite")
        let backupDir = MeetingStore.preMigrationBackupDirectory(for: dbURL)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: backupDir.path)
            try? FileManager.default.removeItem(at: root)
        }

        let services = try AppServices(
            arguments: ["-use-temp-store"],
            environment: ["PORTAVOZ_UI_TEST_DATABASE_PATH": dbURL.path])
        let meeting = Meeting(title: "Sensitive", startedAt: Date())
        try await services.store.save(meeting)
        try await services.store.delete(meeting.id)

        try FileManager.default.createDirectory(at: backupDir, withIntermediateDirectories: true)
        let lockedBackup = backupDir.appendingPathComponent("portavoz-v0074-2026-12-24T00-00-00Z-AAAAAAAA.sqlite")
        try Data("backup".utf8).write(to: lockedBackup)
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: backupDir.path)

        do {
            try await services.purgeMeeting(meetingID: meeting.id)
            XCTFail("expected preMigrationBackupsRemain when backup deletion fails")
        } catch let error as AudioImportQueueError {
            XCTAssertEqual(error, .preMigrationBackupsRemain)
        }

        await services.databaseBackups.waitForPendingRefresh()
        XCTAssertEqual(services.databaseBackups.summary.count, 1)
    }

    func testAppServicesPurgeExpiredTrashRecordsFailureOnDatabaseBackupsModel() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("portavoz-db-backups-expired-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let dbURL = root.appendingPathComponent("portavoz.sqlite")
        let backupDir = MeetingStore.preMigrationBackupDirectory(for: dbURL)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: backupDir.path)
            try? FileManager.default.removeItem(at: root)
        }

        let services = try AppServices(
            arguments: ["-use-temp-store"],
            environment: ["PORTAVOZ_UI_TEST_DATABASE_PATH": dbURL.path])
        let meeting = Meeting(title: "Expired", startedAt: Date())
        try await services.store.save(meeting)
        try await services.store.delete(meeting.id)
        let expiredAt = Date().addingTimeInterval(-35 * 86_400)
        try await services.store.database.write { db in
            try db.execute(
                sql: "UPDATE meeting SET deletedAt = ? WHERE id = ?",
                arguments: [expiredAt, meeting.id.rawValue.uuidString])
        }

        try FileManager.default.createDirectory(at: backupDir, withIntermediateDirectories: true)
        let lockedBackup = backupDir.appendingPathComponent("portavoz-v0074-2026-12-24T00-00-00Z-BBBBBBBB.sqlite")
        try Data("backup".utf8).write(to: lockedBackup)
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: backupDir.path)

        await services.purgeExpiredTrash()
        await services.databaseBackups.waitForPendingRefresh()

        XCTAssertTrue(services.databaseBackups.statusIsError)
        XCTAssertNotNil(services.databaseBackups.statusMessage)
        XCTAssertEqual(services.databaseBackups.summary.count, 1)
    }

    func testRequestRefreshDuringDeleteCoalescesInsteadOfRunningConcurrently() async {
        let deleteStarted = expectation(description: "delete started")
        let releaseDelete = AsyncStream<Void>.makeStream()
        defer { releaseDelete.continuation.finish() }

        let finalSummary = PreMigrationBackupSummary(backups: [
            PreMigrationBackupInfo(
                id: "portavoz-v0075-coalesced.sqlite",
                createdAt: Date(timeIntervalSince1970: 1_750_000_000),
                byteCount: 4_096)
        ])

        let client = SequencedDatabaseBackupsClient(
            loadHandlers: [
                { .empty },
                { finalSummary }
            ],
            deleteHandler: {
                deleteStarted.fulfill()
                for await _ in releaseDelete.stream { break }
                return PreMigrationBackupDeletionResult(removedCount: 1, failedCount: 0)
            })
        let model = DatabaseBackupsModel(client: client)

        let deleteTask = Task { await model.deleteBackups() }
        await fulfillment(of: [deleteStarted], timeout: 5)

        // A refresh requested mid-delete must coalesce instead of running concurrently with delete.
        model.requestRefresh()
        for _ in 0..<5 { await Task.yield() }
        let loadsDuringDelete = await client.loadCallCount()
        XCTAssertEqual(loadsDuringDelete, 0, "requestRefresh during deleteBackups must not start a concurrent load")

        // Once delete finishes, isDeleting must be cleared before launching the trailing refresh.
        releaseDelete.continuation.finish()
        await deleteTask.value
        await model.waitForPendingRefresh()

        let totalLoads = await client.loadCallCount()
        XCTAssertEqual(totalLoads, 2, "post-delete summary plus coalesced trailing refresh should both run")
        XCTAssertEqual(model.summary, finalSummary)
        XCTAssertFalse(model.isDeleting)
        XCTAssertFalse(model.isLoading)
    }

    func testCancelledRefreshReturningAfterDeleteDoesNotClobberNewRefresh() async {
        let loadAStarted = expectation(description: "load A started")
        let releaseLoadA = AsyncStream<Void>.makeStream()
        let loadBStarted = expectation(description: "load B started")
        let releaseLoadB = AsyncStream<Void>.makeStream()
        defer {
            releaseLoadA.continuation.finish()
            releaseLoadB.continuation.finish()
        }

        let finalSummary = PreMigrationBackupSummary(backups: [
            PreMigrationBackupInfo(
                id: "portavoz-v0075-c.sqlite",
                createdAt: Date(timeIntervalSince1970: 1_750_000_000),
                byteCount: 8_192)
        ])

        let client = SequencedDatabaseBackupsClient(
            loadHandlers: [
                {
                    // Mimic Task.detached inside MeetingStore: survives parent task cancellation.
                    loadAStarted.fulfill()
                    await Task.detached {
                        for await _ in releaseLoadA.stream { break }
                    }.value
                    return .empty
                },
                {
                    // Post-delete summary inside deleteBackups().
                    return .empty
                },
                {
                    // Task B started after deleteBackups() completes.
                    loadBStarted.fulfill()
                    for await _ in releaseLoadB.stream { break }
                    return finalSummary
                }
            ],
            deleteHandler: {
                PreMigrationBackupDeletionResult(removedCount: 1, failedCount: 0)
            })
        let model = DatabaseBackupsModel(client: client)

        // Start Task A and hold it suspended in detached loadSummary().
        model.requestRefresh()
        await fulfillment(of: [loadAStarted], timeout: 5)

        // deleteBackups() cancels Task A while Task A stays suspended in its detached work.
        await model.deleteBackups()

        // Launch Task B while cancelled Task A is still suspended.
        model.requestRefresh()
        await fulfillment(of: [loadBStarted], timeout: 5)
        XCTAssertTrue(model.isLoading)

        // Let cancelled Task A unwind its defer while Task B is still active.
        releaseLoadA.continuation.finish()
        for _ in 0..<10 { await Task.yield() }

        XCTAssertTrue(model.isLoading, "cancelled Task A must not clear isLoading while Task B is active")

        var waitCompleted = false
        let waitTask = Task {
            await model.waitForPendingRefresh()
            waitCompleted = true
        }
        for _ in 0..<10 { await Task.yield() }
        XCTAssertFalse(waitCompleted, "waitForPendingRefresh must still wait for Task B")

        releaseLoadB.continuation.finish()
        await waitTask.value

        XCTAssertEqual(model.summary, finalSummary)
        XCTAssertFalse(model.isLoading)
    }

    func testRecordPurgeFailureDuringDeleteIsNotSilencedBySuccessfulDelete() async {
        let postDeleteLoadStarted = expectation(description: "post-delete load started")
        let releasePostDeleteLoad = AsyncStream<Void>.makeStream()
        defer { releasePostDeleteLoad.continuation.finish() }

        let remaining = PreMigrationBackupSummary(backups: [
            PreMigrationBackupInfo(
                id: "portavoz-v0075-d.sqlite",
                createdAt: Date(timeIntervalSince1970: 1_750_000_000),
                byteCount: 2_048)
        ])

        let client = SequencedDatabaseBackupsClient(
            loadHandlers: [
                {
                    postDeleteLoadStarted.fulfill()
                    for await _ in releasePostDeleteLoad.stream { break }
                    return .empty
                },
                {
                    return remaining
                }
            ],
            deleteHandler: {
                PreMigrationBackupDeletionResult(removedCount: 1, failedCount: 0)
            })
        let model = DatabaseBackupsModel(client: client)

        let deleteTask = Task { await model.deleteBackups() }
        await fulfillment(of: [postDeleteLoadStarted], timeout: 5)

        // Background trash-expiry purge fails while deleteBackups() is reloading summary.
        model.recordPurgeFailure()

        releasePostDeleteLoad.continuation.finish()
        await deleteTask.value
        await model.waitForPendingRefresh()

        XCTAssertTrue(model.statusIsError, "purge failure arriving during deleteBackups must not be silenced")
        XCTAssertEqual(
            model.statusMessage,
            L10n.text(
                "Older database backups could not be removed after permanent deletion. Try deleting them below."))
        XCTAssertEqual(model.summary, remaining)
    }

    func testBackupSectionDateFormattingRespectsAppLanguageLocale() {
        let defaults = UserDefaults.standard
        let previous = defaults.object(forKey: AppLanguage.storageKey)
        defer {
            if let previous {
                defaults.set(previous, forKey: AppLanguage.storageKey)
            } else {
                defaults.removeObject(forKey: AppLanguage.storageKey)
            }
        }

        let sampleDate = Date(timeIntervalSince1970: 1_786_804_200) // 2026-08-15T14:30:00Z
        let backup = PreMigrationBackupInfo(
            id: "portavoz-v0074-locale.sqlite",
            createdAt: sampleDate,
            byteCount: 1_024)
        let model = DatabaseBackupsModel(
            client: StubDatabaseBackupsClient(summaries: [.empty], deleteResult: .none))
        let section = DatabaseBackupsSection(model: model)

        defaults.set(AppLanguage.english.rawValue, forKey: AppLanguage.storageKey)
        let englishText = section.dateText(for: backup)

        defaults.set(AppLanguage.spanish.rawValue, forKey: AppLanguage.storageKey)
        let spanishText = section.dateText(for: backup)

        XCTAssertNotEqual(
            englishText,
            spanishText,
            "backup timestamp must change when switching AppLanguage between English and Spanish")
        XCTAssertTrue(englishText.localizedCaseInsensitiveContains("Aug"))
        XCTAssertTrue(spanishText.localizedCaseInsensitiveContains("ago"))
    }
}

private actor SequencedDatabaseBackupsClient: DatabaseBackupsClient {
    private var loadHandlers: [@Sendable () async -> PreMigrationBackupSummary]
    private let deleteHandler: @Sendable () async -> PreMigrationBackupDeletionResult
    private var loads = 0

    init(
        loadHandlers: [@Sendable () async -> PreMigrationBackupSummary],
        deleteHandler: @escaping @Sendable () async -> PreMigrationBackupDeletionResult
    ) {
        self.loadHandlers = loadHandlers
        self.deleteHandler = deleteHandler
    }

    func loadSummary() async -> PreMigrationBackupSummary {
        loads += 1
        if !loadHandlers.isEmpty {
            let handler = loadHandlers.removeFirst()
            return await handler()
        }
        return .empty
    }

    func deleteBackups() async -> PreMigrationBackupDeletionResult {
        await deleteHandler()
    }

    func loadCallCount() -> Int {
        loads
    }
}

private actor StubDatabaseBackupsClient: DatabaseBackupsClient {
    private var summaries: [PreMigrationBackupSummary]
    private let deleteResult: PreMigrationBackupDeletionResult
    private let onFirstLoadStart: (@Sendable () -> Void)?
    private let holdFirstLoad: AsyncStream<Void>?
    private var loads = 0

    init(
        summaries: [PreMigrationBackupSummary],
        deleteResult: PreMigrationBackupDeletionResult,
        onFirstLoadStart: (@Sendable () -> Void)? = nil,
        holdFirstLoad: AsyncStream<Void>? = nil
    ) {
        self.summaries = summaries
        self.deleteResult = deleteResult
        self.onFirstLoadStart = onFirstLoadStart
        self.holdFirstLoad = holdFirstLoad
    }

    func loadSummary() async -> PreMigrationBackupSummary {
        loads += 1
        if loads == 1, let onFirstLoadStart, let holdFirstLoad {
            onFirstLoadStart()
            for await _ in holdFirstLoad { break }
        }
        if summaries.count > 1 {
            return summaries.removeFirst()
        }
        return summaries.first ?? .empty
    }

    func deleteBackups() async -> PreMigrationBackupDeletionResult {
        deleteResult
    }

    func loadCallCount() -> Int {
        loads
    }
}
