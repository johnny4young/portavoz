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
