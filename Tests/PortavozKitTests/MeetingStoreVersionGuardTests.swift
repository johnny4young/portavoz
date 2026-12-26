import ApplicationKit
import CryptoKit
import Foundation
import GRDB
@testable import PortavozCLIKit
import PortavozCore
@testable import StorageKit
import XCTest

final class MeetingStoreVersionGuardTests: XCTestCase {
    private var directory: URL!

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("portavoz-db-guard-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: directory)
    }

    func testOpeningNewerSchemaThrowsWithoutModifyingFileBytes() throws {
        let dbURL = directory.appendingPathComponent("future.sqlite")
        var futureMigrator = StorageSchema.migrator()
        futureMigrator.registerMigration("v999_future_test") { db in
            try db.execute(sql: "CREATE TABLE futureSentinel (id TEXT PRIMARY KEY)")
        }
        do {
            _ = try MeetingStore(
                databaseURL: dbURL,
                ownsParentDirectory: false,
                mode: .readWrite(backupBeforeMigration: false),
                migrator: futureMigrator)
        }
        let hashBefore = try sha256(of: dbURL)

        XCTAssertThrowsError(try MeetingStore(databaseURL: dbURL)) { error in
            XCTAssertEqual(error as? MeetingStoreOpenError, .schemaNewerThanApp)
            let evidence = MeetingStore.openFailureEvidence(for: error)
            XCTAssertEqual(evidence.kind, .schemaNewerThanApp)
        }

        let hashAfter = try sha256(of: dbURL)
        XCTAssertEqual(hashAfter, hashBefore, "refusing a newer schema must never modify the database file")
    }

    func testPendingMigrationCreatesPreMigrationBackupAndPrunesOldCopies() throws {
        let dbURL = directory.appendingPathComponent("upgrading.sqlite")
        var baseMigrator = DatabaseMigrator()
        baseMigrator.registerMigration("v1_seed") { db in
            try db.execute(sql: "CREATE TABLE seedRow (id TEXT PRIMARY KEY)")
            try db.execute(sql: "INSERT INTO seedRow (id) VALUES ('kept')")
        }
        _ = try MeetingStore(
            databaseURL: dbURL,
            ownsParentDirectory: false,
            mode: .readWrite(backupBeforeMigration: false),
            migrator: baseMigrator)

        var upgradedMigrator = baseMigrator
        upgradedMigrator.registerMigration("v2_add_col") { db in
            try db.execute(sql: "ALTER TABLE seedRow ADD COLUMN note TEXT")
        }
        _ = try MeetingStore(
            databaseURL: dbURL,
            ownsParentDirectory: false,
            mode: .readWrite(backupBeforeMigration: true, maxPreMigrationBackups: 2),
            migrator: upgradedMigrator)

        let backupDir = MeetingStore.preMigrationBackupDirectory(for: dbURL)
        let dirMode = (try FileManager.default.attributesOfItem(atPath: backupDir.path)[.posixPermissions] as? NSNumber)?.intValue
        XCTAssertEqual(dirMode.map { $0 & 0o777 }, 0o700)
        let backups = try FileManager.default.contentsOfDirectory(
            at: backupDir,
            includingPropertiesForKeys: nil
        ).filter { $0.pathExtension == "sqlite" }
        XCTAssertEqual(backups.count, 1)
        let fileMode = (try FileManager.default.attributesOfItem(atPath: backups[0].path)[.posixPermissions] as? NSNumber)?.intValue
        XCTAssertEqual(fileMode.map { $0 & 0o777 }, 0o600)

        // Verify the backup holds the pre-migration schema without v2_add_col.
        let backupQueue = try DatabaseQueue(path: backups[0].path)
        let (appliedInBackup, keptRows) = try backupQueue.read { db in
            (
                try upgradedMigrator.appliedMigrations(db),
                try String.fetchAll(db, sql: "SELECT id FROM seedRow")
            )
        }
        XCTAssertEqual(appliedInBackup, ["v1_seed"])
        XCTAssertEqual(keptRows, ["kept"])

        // Trigger two more migrations to prove retention caps at maxPreMigrationBackups (2)
        // and keeps the newest versions (v0002 and v0003).
        for step in 3...4 {
            upgradedMigrator.registerMigration("v\(step)_step") { db in
                try db.execute(sql: "CREATE TABLE step_\(step) (id TEXT PRIMARY KEY)")
            }
            _ = try MeetingStore(
                databaseURL: dbURL,
                ownsParentDirectory: false,
                mode: .readWrite(backupBeforeMigration: true, maxPreMigrationBackups: 2),
                migrator: upgradedMigrator)
        }
        let retained = try FileManager.default.contentsOfDirectory(
            at: backupDir,
            includingPropertiesForKeys: nil
        ).filter { $0.pathExtension == "sqlite" }
        XCTAssertEqual(retained.count, 2)
        XCTAssertTrue(retained.contains { $0.lastPathComponent.contains("-v0003-") })
        XCTAssertFalse(retained.contains { $0.lastPathComponent.contains("-v0001-") })
    }

    func testReadOnlyOpenOnMissingDatabaseThrowsNotFoundWithoutCreatingFile() throws {
        let missingURL = directory.appendingPathComponent("never-created.sqlite")
        XCTAssertThrowsError(try MeetingStore(databaseURL: missingURL, mode: .readOnly)) { error in
            XCTAssertEqual(error as? MeetingStoreOpenError, .databaseNotFound)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: missingURL.path))
    }

    func testPreMigrationBackupFailsClosedWhenDiskSpaceIsInsufficient() throws {
        let dbURL = directory.appendingPathComponent("lowspace.sqlite")
        var baseMigrator = DatabaseMigrator()
        baseMigrator.registerMigration("v1_seed") { db in
            try db.execute(sql: "CREATE TABLE seedRow (id TEXT PRIMARY KEY)")
        }
        _ = try MeetingStore(
            databaseURL: dbURL,
            ownsParentDirectory: false,
            mode: .readWrite(backupBeforeMigration: false),
            migrator: baseMigrator)

        var upgradedMigrator = baseMigrator
        upgradedMigrator.registerMigration("v2_next") { db in
            try db.execute(sql: "CREATE TABLE nextRow (id TEXT PRIMARY KEY)")
        }

        XCTAssertThrowsError(
            try MeetingStore(
                databaseURL: dbURL,
                ownsParentDirectory: false,
                mode: .readWrite(backupBeforeMigration: true),
                migrator: upgradedMigrator,
                availableSpaceProvider: { _ in 1_024 })
        ) { error in
            guard case .insufficientDiskSpaceForPreMigrationBackup = error as? MeetingStoreOpenError else {
                return XCTFail("expected insufficientDiskSpaceForPreMigrationBackup, got \(error)")
            }
            XCTAssertEqual(MeetingStore.openFailureEvidence(for: error).kind, .storageUnavailable)
        }
    }

    func testReadOnlyOpenAndMCPDoNotMigrateOutdatedDatabase() async throws {
        let dbURL = directory.appendingPathComponent("outdated.sqlite")
        var partialMigrator = DatabaseMigrator()
        partialMigrator.registerMigration("v1") { db in
            try db.execute(sql: "CREATE TABLE meeting (id TEXT PRIMARY KEY)")
        }
        let queue = try DatabaseQueue(path: dbURL.path)
        try partialMigrator.migrate(queue)
        try queue.close()

        let hashBefore = try sha256(of: dbURL)

        XCTAssertThrowsError(try MeetingStore(databaseURL: dbURL, mode: .readOnly)) { error in
            XCTAssertEqual(error as? MeetingStoreOpenError, .schemaNeedsMigration)
        }

        let status = await McpCommand.execute(["--db", dbURL.path], platform: CLIPlatformDependencies())
        XCTAssertEqual(status, 1)

        let hashAfter = try sha256(of: dbURL)
        XCTAssertEqual(hashAfter, hashBefore, "read-only CLI/MCP open must not migrate an outdated database")
    }

    func testLaunchPrunesPreMigrationBackupsOlderThanMaxAgeAndKeepsRecentOnes() throws {
        let dbURL = directory.appendingPathComponent("expiry.sqlite")
        var baseMigrator = DatabaseMigrator()
        baseMigrator.registerMigration("v1_seed") { db in
            try db.execute(sql: "CREATE TABLE seedRow (id TEXT PRIMARY KEY)")
            try db.execute(sql: "INSERT INTO seedRow (id) VALUES ('kept')")
        }
        _ = try MeetingStore(
            databaseURL: dbURL,
            ownsParentDirectory: false,
            mode: .readWrite(backupBeforeMigration: false),
            migrator: baseMigrator)

        var upgradedMigrator = baseMigrator
        upgradedMigrator.registerMigration("v2_step") { db in
            try db.execute(sql: "CREATE TABLE step2 (id TEXT PRIMARY KEY)")
        }
        _ = try MeetingStore(
            databaseURL: dbURL,
            ownsParentDirectory: false,
            mode: .readWrite(backupBeforeMigration: true),
            migrator: upgradedMigrator)

        upgradedMigrator.registerMigration("v3_step") { db in
            try db.execute(sql: "CREATE TABLE step3 (id TEXT PRIMARY KEY)")
        }
        _ = try MeetingStore(
            databaseURL: dbURL,
            ownsParentDirectory: false,
            mode: .readWrite(backupBeforeMigration: true),
            migrator: upgradedMigrator)

        let backupDir = MeetingStore.preMigrationBackupDirectory(for: dbURL)
        let foreignFile = backupDir.appendingPathComponent("user-manual-copy.sqlite")
        try Data("keep me".utf8).write(to: foreignFile)

        let managed = try FileManager.default.contentsOfDirectory(
            at: backupDir,
            includingPropertiesForKeys: nil
        ).filter { $0.lastPathComponent.hasPrefix("portavoz-v") && $0.pathExtension == "sqlite" }
        XCTAssertEqual(managed.count, 2)

        let oldBackup = try XCTUnwrap(managed.first { $0.lastPathComponent.contains("-v0001-") })
        let recentBackup = try XCTUnwrap(managed.first { $0.lastPathComponent.contains("-v0002-") })
        let twentyDaysAgo = Date().addingTimeInterval(-20 * 86_400)
        let twoDaysAgo = Date().addingTimeInterval(-2 * 86_400)
        try FileManager.default.setAttributes([.modificationDate: twentyDaysAgo], ofItemAtPath: oldBackup.path)
        try FileManager.default.setAttributes([.modificationDate: twoDaysAgo], ofItemAtPath: recentBackup.path)

        // Normal non-migrating open must prune the 20-day-old backup while keeping the 2-day-old one and foreign file.
        _ = try MeetingStore(
            databaseURL: dbURL,
            ownsParentDirectory: false,
            mode: .readWrite(backupBeforeMigration: true),
            migrator: upgradedMigrator)

        XCTAssertFalse(FileManager.default.fileExists(atPath: oldBackup.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: recentBackup.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: foreignFile.path))

        // Age the last remaining backup past 14 days; reopen must remove even the final copy.
        try FileManager.default.setAttributes([.modificationDate: twentyDaysAgo], ofItemAtPath: recentBackup.path)
        _ = try MeetingStore(
            databaseURL: dbURL,
            ownsParentDirectory: false,
            mode: .readWrite(backupBeforeMigration: true),
            migrator: upgradedMigrator)

        XCTAssertFalse(FileManager.default.fileExists(atPath: recentBackup.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: foreignFile.path))
    }

    func testPurgingMeetingRemovesPreMigrationBackupsContainingItsText() async throws {
        let dbURL = directory.appendingPathComponent("purge-sensitive.sqlite")
        let token = "SECRET_HR_MEETING_TOKEN_553"
        let meeting = Meeting(title: "Confidential \(token)", startedAt: Date())
        let segment = TranscriptSegment(
            meetingID: meeting.id,
            channel: .microphone,
            text: "Discussion containing \(token) in transcript",
            startTime: 0,
            endTime: 5,
            isFinal: true)

        do {
            let initialStore = try MeetingStore(databaseURL: dbURL)
            try await initialStore.save(meeting)
            try await initialStore.save([segment])
        }

        var extendedMigrator = StorageSchema.migrator()
        extendedMigrator.registerMigration("v999_issue_553_test") { db in
            try db.execute(sql: "CREATE TABLE issue553Marker (id TEXT PRIMARY KEY)")
        }
        let upgradedStore = try MeetingStore(
            databaseURL: dbURL,
            ownsParentDirectory: false,
            mode: .readWrite(backupBeforeMigration: true),
            migrator: extendedMigrator)

        let backupDir = MeetingStore.preMigrationBackupDirectory(for: dbURL)
        let backupsBefore = try FileManager.default.contentsOfDirectory(
            at: backupDir,
            includingPropertiesForKeys: nil
        ).filter { $0.lastPathComponent.hasPrefix("portavoz-v") && $0.pathExtension == "sqlite" }
        XCTAssertEqual(backupsBefore.count, 1)
        let backupBytes = try Data(contentsOf: backupsBefore[0])
        XCTAssertNotNil(backupBytes.range(of: Data(token.utf8)), "pre-migration backup must contain the meeting text before purge")

        try await upgradedStore.delete(meeting.id)
        let result = try await PurgeMeeting(
            store: upgradedStore,
            audioFiles: NoOpPurgeAudioFiles()
        )(PurgeMeetingRequest(meetingID: meeting.id))
        XCTAssertTrue(result.audioRemovalSucceeded)

        let remainingBackups = try FileManager.default.contentsOfDirectory(
            at: backupDir,
            includingPropertiesForKeys: nil
        ).filter { $0.lastPathComponent.hasPrefix("portavoz-v") }
        XCTAssertTrue(remainingBackups.isEmpty, "permanently purging a meeting must remove pre-migration backups")
        let allMeetings = try await upgradedStore.meetings(includeDeleted: true)
        XCTAssertTrue(allMeetings.isEmpty)
    }

    func testExpiredTrashPurgeAfterMigrationRemovesPreMigrationBackups() async throws {
        let dbURL = directory.appendingPathComponent("expired-trash.sqlite")
        let meeting = Meeting(title: "Old trashed meeting", startedAt: Date())
        do {
            let initialStore = try MeetingStore(databaseURL: dbURL)
            try await initialStore.save(meeting)
            try await initialStore.delete(meeting.id)
        }

        var extendedMigrator = StorageSchema.migrator()
        extendedMigrator.registerMigration("v999_issue_553_expired") { db in
            try db.execute(sql: "CREATE TABLE issue553ExpiredMarker (id TEXT PRIMARY KEY)")
        }
        let upgradedStore = try MeetingStore(
            databaseURL: dbURL,
            ownsParentDirectory: false,
            mode: .readWrite(backupBeforeMigration: true),
            migrator: extendedMigrator)

        let backupDir = MeetingStore.preMigrationBackupDirectory(for: dbURL)
        let backupsBefore = try FileManager.default.contentsOfDirectory(
            at: backupDir,
            includingPropertiesForKeys: nil
        ).filter { $0.lastPathComponent.hasPrefix("portavoz-v") && $0.pathExtension == "sqlite" }
        XCTAssertEqual(backupsBefore.count, 1)

        _ = try await PurgeExpiredTrash(
            store: upgradedStore,
            audioFiles: NoOpPurgeAudioFiles()
        )(Date().addingTimeInterval(60))

        let remainingBackups = try FileManager.default.contentsOfDirectory(
            at: backupDir,
            includingPropertiesForKeys: nil
        ).filter { $0.lastPathComponent.hasPrefix("portavoz-v") }
        XCTAssertTrue(remainingBackups.isEmpty, "automatic trash expiry must remove pre-migration backups once a meeting is purged")
    }

    func testSameLaunchMigrationProtectsNewlyCreatedBackupFromAgePruning() throws {
        let dbURL = directory.appendingPathComponent("same-launch-protect.sqlite")
        var baseMigrator = DatabaseMigrator()
        baseMigrator.registerMigration("v1_seed") { db in
            try db.execute(sql: "CREATE TABLE seedRow (id TEXT PRIMARY KEY)")
        }
        _ = try MeetingStore(
            databaseURL: dbURL,
            ownsParentDirectory: false,
            mode: .readWrite(backupBeforeMigration: false),
            migrator: baseMigrator)

        var upgradedMigrator = baseMigrator
        upgradedMigrator.registerMigration("v2_step") { db in
            try db.execute(sql: "CREATE TABLE step2 (id TEXT PRIMARY KEY)")
        }
        // Inject a clock far in the future relative to the filesystem's current wall-clock mtime.
        let futureClock = Date().addingTimeInterval(30 * 86_400)
        _ = try MeetingStore(
            databaseURL: dbURL,
            ownsParentDirectory: false,
            mode: .readWrite(backupBeforeMigration: true, maxPreMigrationBackups: 1),
            migrator: upgradedMigrator,
            now: { futureClock })

        let summary = MeetingStore.preMigrationBackupSummary(for: dbURL)
        XCTAssertEqual(summary.count, 1, "the backup created on this launch must never be pruned during the same open")
    }

    func testFailedMigrationPreservesNewAndExistingPreMigrationBackups() throws {
        struct SimulatedMigrationFailure: Error {}

        let dbURL = directory.appendingPathComponent("failed-migration.sqlite")
        var baseMigrator = DatabaseMigrator()
        baseMigrator.registerMigration("v1_seed") { db in
            try db.execute(sql: "CREATE TABLE seedRow (id TEXT PRIMARY KEY)")
        }
        _ = try MeetingStore(
            databaseURL: dbURL,
            ownsParentDirectory: false,
            mode: .readWrite(backupBeforeMigration: false),
            migrator: baseMigrator)

        let backupDir = MeetingStore.preMigrationBackupDirectory(for: dbURL)
        try FileManager.default.createDirectory(at: backupDir, withIntermediateDirectories: true)
        let olderExpired = backupDir.appendingPathComponent("portavoz-v0001-2026-01-01T00-00-00Z-AAAAAAAA.sqlite")
        try Data("older".utf8).write(to: olderExpired)
        try FileManager.default.setAttributes(
            [.modificationDate: Date().addingTimeInterval(-30 * 86_400)],
            ofItemAtPath: olderExpired.path)

        var failingMigrator = baseMigrator
        failingMigrator.registerMigration("v2_boom") { _ in
            throw SimulatedMigrationFailure()
        }
        XCTAssertThrowsError(
            try MeetingStore(
                databaseURL: dbURL,
                ownsParentDirectory: false,
                mode: .readWrite(backupBeforeMigration: true),
                migrator: failingMigrator)
        ) { error in
            XCTAssertTrue(error is SimulatedMigrationFailure)
        }

        let summary = MeetingStore.preMigrationBackupSummary(for: dbURL)
        XCTAssertEqual(summary.count, 2, "a failed migration must preserve both the newly created backup and older copies")
        XCTAssertTrue(FileManager.default.fileExists(atPath: olderExpired.path))
    }

    func testReadOnlyOpenDoesNotPruneExpiredPreMigrationBackups() throws {
        let dbURL = directory.appendingPathComponent("readonly-no-prune.sqlite")
        var baseMigrator = DatabaseMigrator()
        baseMigrator.registerMigration("v1_seed") { db in
            try db.execute(sql: "CREATE TABLE seedRow (id TEXT PRIMARY KEY)")
        }
        _ = try MeetingStore(
            databaseURL: dbURL,
            ownsParentDirectory: false,
            mode: .readWrite(backupBeforeMigration: false),
            migrator: baseMigrator)

        let backupDir = MeetingStore.preMigrationBackupDirectory(for: dbURL)
        try FileManager.default.createDirectory(at: backupDir, withIntermediateDirectories: true)
        let expired = backupDir.appendingPathComponent("portavoz-v0001-2026-01-01T00-00-00Z-BBBBBBBB.sqlite")
        try Data("expired".utf8).write(to: expired)
        try FileManager.default.setAttributes(
            [.modificationDate: Date().addingTimeInterval(-30 * 86_400)],
            ofItemAtPath: expired.path)

        _ = try MeetingStore(
            databaseURL: dbURL,
            ownsParentDirectory: false,
            mode: .readOnly,
            migrator: baseMigrator)

        XCTAssertTrue(FileManager.default.fileExists(atPath: expired.path), "read-only open must never prune backups")
    }

    func testLaunchPrunesOnlyAbandonedPartialStagesAndOrphanSidecarsOlderThanGracePeriod() throws {
        let dbURL = directory.appendingPathComponent("stage-grace.sqlite")
        var baseMigrator = DatabaseMigrator()
        baseMigrator.registerMigration("v1_seed") { db in
            try db.execute(sql: "CREATE TABLE seedRow (id TEXT PRIMARY KEY)")
        }
        _ = try MeetingStore(
            databaseURL: dbURL,
            ownsParentDirectory: false,
            mode: .readWrite(backupBeforeMigration: false),
            migrator: baseMigrator)

        let backupDir = MeetingStore.preMigrationBackupDirectory(for: dbURL)
        try FileManager.default.createDirectory(at: backupDir, withIntermediateDirectories: true)

        let freshStage = backupDir.appendingPathComponent(".portavoz-v0001-2026-12-25T00-00-00Z-11111111.sqlite.partial")
        let oldStage = backupDir.appendingPathComponent(".portavoz-v0001-2026-12-20T00-00-00Z-22222222.sqlite.partial")
        let oldStageWal = backupDir.appendingPathComponent(".portavoz-v0001-2026-12-20T00-00-00Z-22222222.sqlite.partial-wal")
        let freshOrphanWal = backupDir.appendingPathComponent("portavoz-v0001-2026-12-25T00-00-00Z-33333333.sqlite-wal")
        let oldOrphanWal = backupDir.appendingPathComponent("portavoz-v0001-2026-12-20T00-00-00Z-44444444.sqlite-wal")
        let oldOrphanShm = backupDir.appendingPathComponent("portavoz-v0001-2026-12-20T00-00-00Z-44444444.sqlite-shm")
        let oldOrphanJournal = backupDir.appendingPathComponent("portavoz-v0001-2026-12-20T00-00-00Z-44444444.sqlite-journal")

        for url in [freshStage, oldStage, oldStageWal, freshOrphanWal, oldOrphanWal, oldOrphanShm, oldOrphanJournal] {
            try Data("stage".utf8).write(to: url)
        }
        let twoHoursAgo = Date().addingTimeInterval(-2 * 3_600)
        let twoDaysAgo = Date().addingTimeInterval(-2 * 86_400)
        for url in [freshStage, freshOrphanWal] {
            try FileManager.default.setAttributes([.modificationDate: twoHoursAgo], ofItemAtPath: url.path)
        }
        for url in [oldStage, oldStageWal, oldOrphanWal, oldOrphanShm, oldOrphanJournal] {
            try FileManager.default.setAttributes([.modificationDate: twoDaysAgo], ofItemAtPath: url.path)
        }

        _ = try MeetingStore(
            databaseURL: dbURL,
            ownsParentDirectory: false,
            mode: .readWrite(backupBeforeMigration: true),
            migrator: baseMigrator)

        XCTAssertTrue(FileManager.default.fileExists(atPath: freshStage.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: freshOrphanWal.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: oldStage.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: oldStageWal.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: oldOrphanWal.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: oldOrphanShm.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: oldOrphanJournal.path))
    }

    func testDeletePreMigrationBackupsReportsFailureAndRetriesOrphanSidecarCleanup() throws {
        let dbURL = directory.appendingPathComponent("delete-failures.sqlite")
        let backupDir = MeetingStore.preMigrationBackupDirectory(for: dbURL)
        try FileManager.default.createDirectory(at: backupDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: backupDir.path) }

        let backup = backupDir.appendingPathComponent("portavoz-v0001-2026-12-24T00-00-00Z-AAAAAAAA.sqlite")
        let stage = backupDir.appendingPathComponent(".portavoz-v0001-2026-12-24T00-00-00Z-BBBBBBBB.sqlite.partial")
        let sidecar = backupDir.appendingPathComponent("portavoz-v0001-2026-12-24T00-00-00Z-CCCCCCCC.sqlite-wal")
        let foreign = backupDir.appendingPathComponent("notes.txt")
        for url in [backup, stage, sidecar, foreign] {
            try Data("bytes".utf8).write(to: url)
        }

        // Read-only directory prevents deleting all 3 managed files while leaving foreign file out of count.
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: backupDir.path)
        let blockedResult = MeetingStore.deletePreMigrationBackups(for: dbURL)
        XCTAssertFalse(blockedResult.succeeded)
        XCTAssertEqual(blockedResult.removedCount, 0)
        XCTAssertEqual(blockedResult.failedCount, 3)

        // Unreadable directory reports a failure instead of silent success.
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: backupDir.path)
        let unreadableResult = MeetingStore.deletePreMigrationBackups(for: dbURL)
        XCTAssertFalse(unreadableResult.succeeded)
        XCTAssertEqual(unreadableResult.failedCount, 1)

        // Restore write permissions and simulate an orphaned sidecar remaining after the primary was removed.
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: backupDir.path)
        try FileManager.default.removeItem(at: backup)
        let retryResult = MeetingStore.deletePreMigrationBackups(for: dbURL)
        XCTAssertTrue(retryResult.succeeded)
        XCTAssertFalse(FileManager.default.fileExists(atPath: stage.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: sidecar.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: foreign.path))
    }

    func testPreMigrationBackupSummaryReportsPartialOnlyOrphanSidecarAndUnreadableStates() async throws {
        // In-memory stores have no on-disk directory.
        let memoryStore = try MeetingStore.inMemory()
        XCTAssertNil(memoryStore.databaseURL)
        let memorySummary = await memoryStore.preMigrationBackupSummary()
        XCTAssertEqual(memorySummary, .empty)
        let memoryDelete = await memoryStore.deletePreMigrationBackups()
        XCTAssertEqual(memoryDelete, .none)

        let dbURL = directory.appendingPathComponent("summary-states.sqlite")
        let backupDir = MeetingStore.preMigrationBackupDirectory(for: dbURL)
        try FileManager.default.createDirectory(at: backupDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: backupDir.path) }

        // Foreign file alone still yields empty summary.
        let foreign = backupDir.appendingPathComponent("unrelated.sqlite")
        try Data("foreign".utf8).write(to: foreign)
        XCTAssertTrue(MeetingStore.preMigrationBackupSummary(for: dbURL).isEmpty)

        // .partial-only produces non-empty summary with leftover counts.
        let stage = backupDir.appendingPathComponent(".portavoz-v0001-2026-12-24T00-00-00Z-11111111.sqlite.partial")
        try Data(repeating: 1, count: 128).write(to: stage)
        let stageSummary = MeetingStore.preMigrationBackupSummary(for: dbURL)
        XCTAssertFalse(stageSummary.isEmpty)
        XCTAssertEqual(stageSummary.count, 0)
        XCTAssertEqual(stageSummary.leftoverFileCount, 1)
        XCTAssertEqual(stageSummary.leftoverBytes, 128)
        XCTAssertEqual(stageSummary.totalBytes, 128)

        // Orphaned sidecar alone produces non-empty summary.
        try FileManager.default.removeItem(at: stage)
        let orphanWal = backupDir.appendingPathComponent("portavoz-v0001-2026-12-24T00-00-00Z-22222222.sqlite-wal")
        try Data(repeating: 2, count: 256).write(to: orphanWal)
        let sidecarSummary = MeetingStore.preMigrationBackupSummary(for: dbURL)
        XCTAssertFalse(sidecarSummary.isEmpty)
        XCTAssertEqual(sidecarSummary.leftoverFileCount, 1)
        XCTAssertEqual(sidecarSummary.totalBytes, 256)

        // Unreadable folder reports isReadable == false and isEmpty == false.
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: backupDir.path)
        let unreadableSummary = MeetingStore.preMigrationBackupSummary(for: dbURL)
        XCTAssertFalse(unreadableSummary.isReadable)
        XCTAssertFalse(unreadableSummary.isEmpty)
    }

    func testPreMigrationOperationsIgnoreDirectoriesAndSymlinks() throws {
        let dbURL = directory.appendingPathComponent("fs-safety.sqlite")
        var baseMigrator = DatabaseMigrator()
        baseMigrator.registerMigration("v1_seed") { db in
            try db.execute(sql: "CREATE TABLE seedRow (id TEXT PRIMARY KEY)")
        }
        _ = try MeetingStore(
            databaseURL: dbURL,
            ownsParentDirectory: false,
            mode: .readWrite(backupBeforeMigration: true),
            migrator: baseMigrator)

        let backupDir = MeetingStore.preMigrationBackupDirectory(for: dbURL)
        try FileManager.default.createDirectory(at: backupDir, withIntermediateDirectories: true)

        let foreignDir = backupDir.appendingPathComponent("portavoz-v0001-keep.sqlite", isDirectory: true)
        try FileManager.default.createDirectory(at: foreignDir, withIntermediateDirectories: true)
        let foreignNote = foreignDir.appendingPathComponent("note.txt")
        try Data("do not delete".utf8).write(to: foreignNote)

        let outsideTarget = directory.appendingPathComponent("outside-target.txt")
        try Data("outside".utf8).write(to: outsideTarget)
        let symlinkBackup = backupDir.appendingPathComponent("portavoz-v0001-link.sqlite")
        try FileManager.default.createSymbolicLink(at: symlinkBackup, withDestinationURL: outsideTarget)

        let danglingSymlink = backupDir.appendingPathComponent("portavoz-v0001-dangling.sqlite")
        try FileManager.default.createSymbolicLink(
            atPath: danglingSymlink.path,
            withDestinationPath: directory.appendingPathComponent("does-not-exist.sqlite").path)

        let sidecarDir = backupDir.appendingPathComponent("portavoz-v0001-real.sqlite-wal", isDirectory: true)
        try FileManager.default.createDirectory(at: sidecarDir, withIntermediateDirectories: true)
        let sidecarNote = sidecarDir.appendingPathComponent("keep.txt")
        try Data("sidecar dir".utf8).write(to: sidecarNote)

        let sidecarLink = backupDir.appendingPathComponent("portavoz-v0001-real.sqlite-shm")
        try FileManager.default.createSymbolicLink(at: sidecarLink, withDestinationURL: outsideTarget)

        let orphanSidecarDir = backupDir.appendingPathComponent("portavoz-v0001-orphan.sqlite-wal", isDirectory: true)
        try FileManager.default.createDirectory(at: orphanSidecarDir, withIntermediateDirectories: true)
        let orphanSidecarNote = orphanSidecarDir.appendingPathComponent("keep.txt")
        try Data("orphan sidecar dir".utf8).write(to: orphanSidecarNote)

        let stageDir = backupDir.appendingPathComponent(".portavoz-v0001-stage.sqlite.partial", isDirectory: true)
        try FileManager.default.createDirectory(at: stageDir, withIntermediateDirectories: true)
        let stageNote = stageDir.appendingPathComponent("keep.txt")
        try Data("stage dir".utf8).write(to: stageNote)

        let realOldBackup = backupDir.appendingPathComponent("portavoz-v0001-real.sqlite")
        try Data("old real backup".utf8).write(to: realOldBackup)
        let thirtyDaysAgo = Date().addingTimeInterval(-30 * 86_400)
        for url in [foreignDir, realOldBackup, sidecarDir, orphanSidecarDir, stageDir] {
            try FileManager.default.setAttributes([.modificationDate: thirtyDaysAgo], ofItemAtPath: url.path)
        }

        // Summary must count only the real regular backup file, ignoring directories and symlinks.
        let summary = MeetingStore.preMigrationBackupSummary(for: dbURL)
        XCTAssertEqual(summary.count, 1)
        XCTAssertEqual(summary.backups.map(\.id), ["portavoz-v0001-real.sqlite"])
        XCTAssertEqual(summary.leftoverFileCount, 0)

        // Launch pruning removes the expired real backup without touching directories or symlinks.
        _ = try MeetingStore(
            databaseURL: dbURL,
            ownsParentDirectory: false,
            mode: .readWrite(backupBeforeMigration: true),
            migrator: baseMigrator)
        XCTAssertFalse(FileManager.default.fileExists(atPath: realOldBackup.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: foreignNote.path))
        XCTAssertNotNil(try? FileManager.default.destinationOfSymbolicLink(atPath: symlinkBackup.path))
        XCTAssertNotNil(try? FileManager.default.destinationOfSymbolicLink(atPath: danglingSymlink.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: sidecarNote.path))
        XCTAssertNotNil(try? FileManager.default.destinationOfSymbolicLink(atPath: sidecarLink.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: orphanSidecarNote.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: stageNote.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: outsideTarget.path))

        // Delete must ignore directories and symlinks and leave them untouched.
        let deleteResult = MeetingStore.deletePreMigrationBackups(for: dbURL)
        XCTAssertEqual(deleteResult, .none)
        XCTAssertTrue(FileManager.default.fileExists(atPath: foreignNote.path))
        XCTAssertNotNil(try? FileManager.default.destinationOfSymbolicLink(atPath: symlinkBackup.path))
        XCTAssertNotNil(try? FileManager.default.destinationOfSymbolicLink(atPath: danglingSymlink.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: sidecarNote.path))
        XCTAssertNotNil(try? FileManager.default.destinationOfSymbolicLink(atPath: sidecarLink.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: orphanSidecarNote.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: stageNote.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: outsideTarget.path))
    }

    func testPreMigrationOperationsRefuseSymlinkedOrNonDirectoryBackupRoot() throws {
        let dbURL = directory.appendingPathComponent("symlink-root.sqlite")
        var baseMigrator = DatabaseMigrator()
        baseMigrator.registerMigration("v1_seed") { db in
            try db.execute(sql: "CREATE TABLE seedRow (id TEXT PRIMARY KEY)")
        }
        _ = try MeetingStore(
            databaseURL: dbURL,
            ownsParentDirectory: false,
            mode: .readWrite(backupBeforeMigration: true),
            migrator: baseMigrator)

        let outsideDir = directory.appendingPathComponent("outside-target-dir", isDirectory: true)
        try FileManager.default.createDirectory(at: outsideDir, withIntermediateDirectories: true)
        let outsideBackup = outsideDir.appendingPathComponent("portavoz-v0001-20260101.sqlite")
        let outsideWal = outsideDir.appendingPathComponent("portavoz-v0001-20260101.sqlite-wal")
        try Data("outside-db".utf8).write(to: outsideBackup)
        try Data("outside-wal".utf8).write(to: outsideWal)
        let thirtyDaysAgo = Date().addingTimeInterval(-30 * 86_400)
        for url in [outsideBackup, outsideWal] {
            try FileManager.default.setAttributes([.modificationDate: thirtyDaysAgo], ofItemAtPath: url.path)
        }

        // Case 1: pre-migration/ is a symlink to an external directory.
        let backupDir = MeetingStore.preMigrationBackupDirectory(for: dbURL)
        try FileManager.default.createSymbolicLink(at: backupDir, withDestinationURL: outsideDir)

        let summary = MeetingStore.preMigrationBackupSummary(for: dbURL)
        XCTAssertFalse(summary.isReadable, "symlinked pre-migration root must fail closed")
        XCTAssertTrue(summary.backups.isEmpty)
        XCTAssertEqual(summary.leftoverFileCount, 0)

        // Launch pruning must not traverse or remove files in the symlink target.
        _ = try MeetingStore(
            databaseURL: dbURL,
            ownsParentDirectory: false,
            mode: .readWrite(backupBeforeMigration: true),
            migrator: baseMigrator)
        XCTAssertTrue(FileManager.default.fileExists(atPath: outsideBackup.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: outsideWal.path))

        // Delete must refuse the symlinked root without touching target files or the symlink.
        let deleteResult = MeetingStore.deletePreMigrationBackups(for: dbURL)
        XCTAssertFalse(deleteResult.succeeded)
        XCTAssertGreaterThan(deleteResult.failedCount, 0)
        XCTAssertEqual(deleteResult.removedCount, 0)
        XCTAssertTrue(FileManager.default.fileExists(atPath: outsideBackup.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: outsideWal.path))
        XCTAssertNotNil(try? FileManager.default.destinationOfSymbolicLink(atPath: backupDir.path))

        // Case 2: pre-migration/ is a dangling symlink.
        try FileManager.default.removeItem(at: backupDir)
        try FileManager.default.createSymbolicLink(
            atPath: backupDir.path,
            withDestinationPath: directory.appendingPathComponent("missing-target-dir").path)
        XCTAssertFalse(MeetingStore.preMigrationBackupSummary(for: dbURL).isReadable)
        let danglingDelete = MeetingStore.deletePreMigrationBackups(for: dbURL)
        XCTAssertFalse(danglingDelete.succeeded)
        XCTAssertGreaterThan(danglingDelete.failedCount, 0)
        XCTAssertNotNil(try? FileManager.default.destinationOfSymbolicLink(atPath: backupDir.path))

        // Case 3: pre-migration/ is a regular file instead of a directory.
        try FileManager.default.removeItem(at: backupDir)
        try Data("not-a-directory".utf8).write(to: backupDir)
        XCTAssertFalse(MeetingStore.preMigrationBackupSummary(for: dbURL).isReadable)
        let fileDelete = MeetingStore.deletePreMigrationBackups(for: dbURL)
        XCTAssertFalse(fileDelete.succeeded)
        XCTAssertGreaterThan(fileDelete.failedCount, 0)
        XCTAssertTrue(FileManager.default.fileExists(atPath: backupDir.path))
    }

    func testPendingMigrationFailsClosedWhenBackupRootIsSymlinkOrNonDirectory() throws {
        let dbURL = directory.appendingPathComponent("symlink-migrate.sqlite")
        var baseMigrator = DatabaseMigrator()
        baseMigrator.registerMigration("v1_seed") { db in
            try db.execute(sql: "CREATE TABLE seedRow (id TEXT PRIMARY KEY)")
            try db.execute(sql: "INSERT INTO seedRow (id) VALUES ('kept')")
        }
        _ = try MeetingStore(
            databaseURL: dbURL,
            ownsParentDirectory: false,
            mode: .readWrite(backupBeforeMigration: false),
            migrator: baseMigrator)

        var upgradedMigrator = baseMigrator
        upgradedMigrator.registerMigration("v2_add_col") { db in
            try db.execute(sql: "ALTER TABLE seedRow ADD COLUMN note TEXT")
        }

        let outsideDir = directory.appendingPathComponent("outside-migration-target", isDirectory: true)
        try FileManager.default.createDirectory(at: outsideDir, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: outsideDir.path)
        let sentinel = outsideDir.appendingPathComponent("sentinel.txt")
        try Data("untouched".utf8).write(to: sentinel)

        // Case 1: pre-migration/ is a symlink to an external directory.
        let backupDir = MeetingStore.preMigrationBackupDirectory(for: dbURL)
        try FileManager.default.createSymbolicLink(at: backupDir, withDestinationURL: outsideDir)

        XCTAssertThrowsError(
            try MeetingStore(
                databaseURL: dbURL,
                ownsParentDirectory: false,
                mode: .readWrite(backupBeforeMigration: true),
                migrator: upgradedMigrator)
        ) { error in
            XCTAssertEqual(error as? MeetingStoreRecoveryCopyError, .destinationUnavailable)
        }

        let outsideMode = (try FileManager.default.attributesOfItem(atPath: outsideDir.path)[.posixPermissions] as? NSNumber)?.intValue
        XCTAssertEqual(outsideMode.map { $0 & 0o777 }, 0o755, "external symlink target permissions must not be modified")
        let outsideContents = try FileManager.default.contentsOfDirectory(atPath: outsideDir.path)
        XCTAssertEqual(outsideContents, ["sentinel.txt"], "no backup files may be written to symlink target")
        XCTAssertNotNil(try? FileManager.default.destinationOfSymbolicLink(atPath: backupDir.path))

        let queueAfterSymlink = try DatabaseQueue(path: dbURL.path)
        let appliedAfterSymlink = try queueAfterSymlink.read { try upgradedMigrator.appliedMigrations($0) }
        XCTAssertEqual(appliedAfterSymlink, ["v1_seed"], "pending migration must fail closed when backup root is a symlink")

        // Case 2: pre-migration/ is a dangling symlink.
        try FileManager.default.removeItem(at: backupDir)
        let missingTarget = directory.appendingPathComponent("missing-migration-target", isDirectory: true)
        try FileManager.default.createSymbolicLink(at: backupDir, withDestinationURL: missingTarget)

        XCTAssertThrowsError(
            try MeetingStore(
                databaseURL: dbURL,
                ownsParentDirectory: false,
                mode: .readWrite(backupBeforeMigration: true),
                migrator: upgradedMigrator)
        ) { error in
            XCTAssertEqual(error as? MeetingStoreRecoveryCopyError, .destinationUnavailable)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: missingTarget.path))

        // Case 3: pre-migration/ is a regular file.
        try FileManager.default.removeItem(at: backupDir)
        try Data("not-a-directory".utf8).write(to: backupDir)

        XCTAssertThrowsError(
            try MeetingStore(
                databaseURL: dbURL,
                ownsParentDirectory: false,
                mode: .readWrite(backupBeforeMigration: true),
                migrator: upgradedMigrator)
        ) { error in
            XCTAssertEqual(error as? MeetingStoreRecoveryCopyError, .destinationUnavailable)
        }
        XCTAssertEqual(try String(contentsOf: backupDir, encoding: .utf8), "not-a-directory")

        // Case 4: pre-migration/ is an unreadable directory.
        try FileManager.default.removeItem(at: backupDir)
        try FileManager.default.createDirectory(at: backupDir, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: backupDir.path)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: backupDir.path)
        }
        XCTAssertThrowsError(
            try MeetingStore(
                databaseURL: dbURL,
                ownsParentDirectory: false,
                mode: .readWrite(backupBeforeMigration: true),
                migrator: upgradedMigrator)
        ) { error in
            XCTAssertEqual(error as? MeetingStoreRecoveryCopyError, .destinationUnavailable)
        }

        let finalApplied = try queueAfterSymlink.read { try upgradedMigrator.appliedMigrations($0) }
        XCTAssertEqual(finalApplied, ["v1_seed"], "database must remain unmigrated after every unsafe backup root failure")
    }

    func testPruneExcludingMatchesOnlyBackupInsideBackupRoot() throws {
        let dbURL = directory.appendingPathComponent("exclude-match.sqlite")
        let backupDir = MeetingStore.preMigrationBackupDirectory(for: dbURL)
        try FileManager.default.createDirectory(at: backupDir, withIntermediateDirectories: true)

        let backupName = "portavoz-v0001-2026-01-01T00-00-00Z-AAAAAAAA.sqlite"
        let managedBackup = backupDir.appendingPathComponent(backupName)
        try Data("expired".utf8).write(to: managedBackup)
        let thirtyDaysAgo = Date().addingTimeInterval(-30 * 86_400)
        try FileManager.default.setAttributes([.modificationDate: thirtyDaysAgo], ofItemAtPath: managedBackup.path)

        // Excluding a file inside backupDir (even via resolved path spelling) keeps the expired backup.
        let resolvedBackup = managedBackup.resolvingSymlinksInPath()
        MeetingStore.prunePreMigrationBackups(
            for: dbURL,
            keeping: 1,
            maxAge: MeetingStore.defaultPreMigrationBackupMaxAge,
            now: Date(),
            excluding: resolvedBackup)
        XCTAssertTrue(FileManager.default.fileExists(atPath: managedBackup.path))

        // Excluding a file with the same name in a different directory must NOT protect the backup.
        let otherDir = directory.appendingPathComponent("other-dir", isDirectory: true)
        try FileManager.default.createDirectory(at: otherDir, withIntermediateDirectories: true)
        let foreignSameName = otherDir.appendingPathComponent(backupName)
        MeetingStore.prunePreMigrationBackups(
            for: dbURL,
            keeping: 1,
            maxAge: MeetingStore.defaultPreMigrationBackupMaxAge,
            now: Date(),
            excluding: foreignSameName)
        XCTAssertFalse(FileManager.default.fileExists(atPath: managedBackup.path))
    }

    func testConcurrentPreMigrationBackupDeletionTreatsAlreadyRemovedFilesAsSuccess() async throws {
        let dbURL = directory.appendingPathComponent("concurrent-delete.sqlite")
        let backupDir = MeetingStore.preMigrationBackupDirectory(for: dbURL)
        try FileManager.default.createDirectory(at: backupDir, withIntermediateDirectories: true)

        for index in 0..<40 {
            let file = backupDir.appendingPathComponent(
                String(format: "portavoz-v%04d-2026-12-24T00-00-00Z-%08X.sqlite", index, index))
            try Data("backup-\(index)".utf8).write(to: file)
        }

        let results = await withTaskGroup(of: PreMigrationBackupDeletionResult.self) { group in
            for _ in 0..<6 {
                group.addTask {
                    MeetingStore.deletePreMigrationBackups(for: dbURL)
                }
            }
            var collected: [PreMigrationBackupDeletionResult] = []
            for await result in group {
                collected.append(result)
            }
            return collected
        }

        XCTAssertTrue(results.allSatisfy(\.succeeded), "concurrent ENOENT removals must not count as failures: \(results)")
        XCTAssertEqual(results.reduce(0) { $0 + $1.failedCount }, 0)
        XCTAssertTrue(MeetingStore.preMigrationBackupSummary(for: dbURL).isEmpty)
    }

    private func sha256(of url: URL) throws -> String {
        let data = try Data(contentsOf: url)
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}

private struct NoOpPurgeAudioFiles: MeetingAudioFiles {
    func removeAudioDirectory(_ relativePath: String) async throws {}
}
