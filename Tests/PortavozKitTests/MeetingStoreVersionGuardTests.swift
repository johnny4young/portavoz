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

    func testSidecarlessWALDatabaseReportsNeedsReopenToReadOnlyAndRecoversOnWriterOpen() async throws {
        let specialDir = directory.appendingPathComponent("my library #1?50%", isDirectory: true)
        let manager = FileManager.default
        try manager.createDirectory(at: specialDir, withIntermediateDirectories: true)
        let dbURL = specialDir.appendingPathComponent("portavoz.sqlite")

        let meeting = Meeting(title: "Saved before sidecar removal", startedAt: Date())
        let writer = try MeetingStore(databaseURL: dbURL)
        try await writer.save(meeting)
        let checkpointed = await writer.checkpoint()
        XCTAssertTrue(checkpointed)
        try writer.database.close()

        try? manager.removeItem(atPath: dbURL.path + "-wal")
        try? manager.removeItem(atPath: dbURL.path + "-shm")
        XCTAssertFalse(manager.fileExists(atPath: dbURL.path + "-wal"))
        XCTAssertFalse(manager.fileExists(atPath: dbURL.path + "-shm"))
        let hashBefore = try sha256(of: dbURL)

        XCTAssertThrowsError(try MeetingStore(databaseURL: dbURL, mode: .readOnly)) { error in
            XCTAssertEqual(error as? MeetingStoreOpenError, .needsReopen)
            let evidence = MeetingStore.openFailureEvidence(for: error)
            XCTAssertEqual(evidence.kind, .storageUnavailable)
            XCTAssertEqual(evidence.authority, "sqlite")
            XCTAssertEqual(evidence.numericCode, Int(ResultCode.SQLITE_CANTOPEN.rawValue))
        }

        let mcpStatus = await McpCommand.execute(["--db", dbURL.path], platform: CLIPlatformDependencies())
        XCTAssertEqual(mcpStatus, 1)

        XCTAssertEqual(try sha256(of: dbURL), hashBefore)
        XCTAssertFalse(manager.fileExists(atPath: dbURL.path + "-wal"))
        XCTAssertFalse(manager.fileExists(atPath: dbURL.path + "-shm"))

        // Writer open recreates sidecars cleanly even with zero pending migrations.
        let recoveredWriter = try MeetingStore(databaseURL: dbURL)
        let meetings = try await recoveredWriter.meetings()
        XCTAssertEqual(meetings.map(\.id), [meeting.id])
        try recoveredWriter.database.close()

        let walPath = dbURL.path + "-wal"
        let shmPath = dbURL.path + "-shm"
        XCTAssertTrue(manager.fileExists(atPath: walPath))
        XCTAssertTrue(manager.fileExists(atPath: shmPath))
        let walMode = (try manager.attributesOfItem(atPath: walPath)[.posixPermissions] as? NSNumber)?.intValue
        let shmMode = (try manager.attributesOfItem(atPath: shmPath)[.posixPermissions] as? NSNumber)?.intValue
        XCTAssertEqual(walMode.map { $0 & 0o777 }, 0o600)
        XCTAssertEqual(shmMode.map { $0 & 0o777 }, 0o600)

        let reader = try MeetingStore(databaseURL: dbURL, mode: .readOnly)
        let readMeetings = try await reader.meetings()
        XCTAssertEqual(readMeetings.map(\.id), [meeting.id])
        try reader.database.close()
    }

    func testSidecarlessNewerSchemaWALDatabaseIsRefusedUntouchedByWriterAndReader() async throws {
        let dbURL = directory.appendingPathComponent("future-sidecarless.sqlite")
        var futureMigrator = StorageSchema.migrator()
        futureMigrator.registerMigration("v999_future_test") { db in
            try db.execute(sql: "CREATE TABLE futureSentinel (id TEXT PRIMARY KEY)")
        }
        let store = try MeetingStore(
            databaseURL: dbURL,
            ownsParentDirectory: false,
            mode: .readWrite(backupBeforeMigration: false),
            migrator: futureMigrator)
        _ = await store.checkpoint()
        try store.database.close()

        let manager = FileManager.default
        try? manager.removeItem(atPath: dbURL.path + "-wal")
        try? manager.removeItem(atPath: dbURL.path + "-shm")
        let hashBefore = try sha256(of: dbURL)

        XCTAssertThrowsError(try MeetingStore(databaseURL: dbURL)) { error in
            XCTAssertEqual(error as? MeetingStoreOpenError, .schemaNewerThanApp)
        }
        XCTAssertThrowsError(try MeetingStore(databaseURL: dbURL, mode: .readOnly)) { error in
            XCTAssertEqual(error as? MeetingStoreOpenError, .schemaNewerThanApp)
        }

        XCTAssertEqual(try sha256(of: dbURL), hashBefore)
        XCTAssertFalse(manager.fileExists(atPath: dbURL.path + "-wal"))
        XCTAssertFalse(manager.fileExists(atPath: dbURL.path + "-shm"))
    }

    func testSidecarlessOlderSchemaWALDatabaseCreatesPreMigrationBackupAndMigrates() async throws {
        let dbURL = directory.appendingPathComponent("older-sidecarless.sqlite")
        var baseMigrator = DatabaseMigrator()
        baseMigrator.registerMigration("v1_seed") { db in
            try db.execute(sql: "CREATE TABLE seedRow (id TEXT PRIMARY KEY)")
            try db.execute(sql: "INSERT INTO seedRow (id) VALUES ('kept')")
        }
        let baseStore = try MeetingStore(
            databaseURL: dbURL,
            ownsParentDirectory: false,
            mode: .readWrite(backupBeforeMigration: false),
            migrator: baseMigrator)
        _ = await baseStore.checkpoint()
        try baseStore.database.close()

        let manager = FileManager.default
        try? manager.removeItem(atPath: dbURL.path + "-wal")
        try? manager.removeItem(atPath: dbURL.path + "-shm")

        var upgradedMigrator = baseMigrator
        upgradedMigrator.registerMigration("v2_add_col") { db in
            try db.execute(sql: "ALTER TABLE seedRow ADD COLUMN note TEXT")
        }
        let upgradedStore = try MeetingStore(
            databaseURL: dbURL,
            ownsParentDirectory: false,
            mode: .readWrite(backupBeforeMigration: true, maxPreMigrationBackups: 2),
            migrator: upgradedMigrator)
        let rows = try await upgradedStore.database.read { db in
            try String.fetchAll(db, sql: "SELECT id FROM seedRow")
        }
        XCTAssertEqual(rows, ["kept"])
        try upgradedStore.database.close()

        let backupDir = MeetingStore.preMigrationBackupDirectory(for: dbURL)
        let backups = try manager.contentsOfDirectory(
            at: backupDir,
            includingPropertiesForKeys: nil
        ).filter { $0.pathExtension == "sqlite" }
        XCTAssertEqual(backups.count, 1)

        let walPath = dbURL.path + "-wal"
        let shmPath = dbURL.path + "-shm"
        XCTAssertTrue(manager.fileExists(atPath: walPath))
        XCTAssertTrue(manager.fileExists(atPath: shmPath))
        let walMode = (try manager.attributesOfItem(atPath: walPath)[.posixPermissions] as? NSNumber)?.intValue
        let shmMode = (try manager.attributesOfItem(atPath: shmPath)[.posixPermissions] as? NSNumber)?.intValue
        XCTAssertEqual(walMode.map { $0 & 0o777 }, 0o600)
        XCTAssertEqual(shmMode.map { $0 & 0o777 }, 0o600)
    }

    func testNonEmptyWALWithoutSHMInUnwritableDirectoryReportsNeedsReopenWithoutBypassingWAL() async throws {
        try XCTSkipIf(geteuid() == 0, "root ignores directory write permissions")
        let manager = FileManager.default
        let sourceDir = directory.appendingPathComponent("wal-source", isDirectory: true)
        let lockedDir = directory.appendingPathComponent("wal-locked", isDirectory: true)
        try manager.createDirectory(at: sourceDir, withIntermediateDirectories: true)
        try manager.createDirectory(at: lockedDir, withIntermediateDirectories: true)

        let sourceURL = sourceDir.appendingPathComponent("portavoz.sqlite")
        let copiedURL = lockedDir.appendingPathComponent("portavoz.sqlite")

        let sourceStore = try MeetingStore(databaseURL: sourceURL)
        defer { try? sourceStore.database.close() }
        try await sourceStore.save(Meeting(title: "Uncheckpointed frame in WAL", startedAt: Date()))

        try manager.copyItem(at: sourceURL, to: copiedURL)
        try manager.copyItem(atPath: sourceURL.path + "-wal", toPath: copiedURL.path + "-wal")
        let copiedWALSize = (try manager.attributesOfItem(
            atPath: copiedURL.path + "-wal")[.size] as? NSNumber)?.uint64Value ?? 0
        XCTAssertGreaterThan(copiedWALSize, 0)
        XCTAssertFalse(manager.fileExists(atPath: copiedURL.path + "-shm"))

        try manager.setAttributes([.posixPermissions: 0o500], ofItemAtPath: lockedDir.path)
        defer { try? manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: lockedDir.path) }

        var sawImmutableFallback = false
        XCTAssertThrowsError(
            try MeetingStore.withReadOnlyInspectionQueue(
                at: copiedURL,
                busyTimeout: MeetingStore.defaultBusyTimeout
            ) { queue, usedImmutableFallback in
                if usedImmutableFallback { sawImmutableFallback = true }
                _ = try queue.read { db in try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM meeting") }
            }
        ) { error in
            XCTAssertEqual((error as? DatabaseError)?.resultCode, .SQLITE_CANTOPEN)
        }
        XCTAssertFalse(sawImmutableFallback, "Non-empty -wal must never fall back to ?immutable=1")

        XCTAssertThrowsError(try MeetingStore(databaseURL: copiedURL, mode: .readOnly)) { error in
            XCTAssertEqual(error as? MeetingStoreOpenError, .needsReopen)
        }
    }

    func testUnreadableDatabaseWithoutSidecarsThrowsDatabaseErrorNotNeedsReopen() async throws {
        try XCTSkipIf(geteuid() == 0, "root ignores file permissions")
        let dbURL = directory.appendingPathComponent("unreadable.sqlite")
        let store = try MeetingStore(databaseURL: dbURL)
        _ = await store.checkpoint()
        try store.database.close()

        let manager = FileManager.default
        try? manager.removeItem(atPath: dbURL.path + "-wal")
        try? manager.removeItem(atPath: dbURL.path + "-shm")
        try manager.setAttributes([.posixPermissions: 0o000], ofItemAtPath: dbURL.path)
        defer { try? manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: dbURL.path) }

        XCTAssertThrowsError(try MeetingStore(databaseURL: dbURL, mode: .readOnly)) { error in
            XCTAssertTrue(error is DatabaseError, "Expected DatabaseError for chmod 000, got \(error)")
            XCTAssertNotEqual(error as? MeetingStoreOpenError, .needsReopen)
        }
    }

    func testSymlinkToNonEmptyWALWithoutSHMInUnwritableDirectoryReportsNeedsReopenWithoutBypassingWAL() async throws {
        try XCTSkipIf(geteuid() == 0, "root ignores directory write permissions")
        let manager = FileManager.default
        let sourceDir = directory.appendingPathComponent("symlink-source", isDirectory: true)
        let lockedDir = directory.appendingPathComponent("symlink-locked", isDirectory: true)
        let linkDir = directory.appendingPathComponent("symlink-front", isDirectory: true)
        try manager.createDirectory(at: sourceDir, withIntermediateDirectories: true)
        try manager.createDirectory(at: lockedDir, withIntermediateDirectories: true)
        try manager.createDirectory(at: linkDir, withIntermediateDirectories: true)

        let sourceURL = sourceDir.appendingPathComponent("portavoz.sqlite")
        let targetURL = lockedDir.appendingPathComponent("portavoz.sqlite")
        let symlinkURL = linkDir.appendingPathComponent("portavoz.sqlite")

        let sourceStore = try MeetingStore(databaseURL: sourceURL)
        defer { try? sourceStore.database.close() }
        try await sourceStore.save(Meeting(title: "Uncheckpointed frame via symlink", startedAt: Date()))

        try manager.copyItem(at: sourceURL, to: targetURL)
        try manager.copyItem(atPath: sourceURL.path + "-wal", toPath: targetURL.path + "-wal")
        let copiedWALSize = (try manager.attributesOfItem(
            atPath: targetURL.path + "-wal")[.size] as? NSNumber)?.uint64Value ?? 0
        XCTAssertGreaterThan(copiedWALSize, 0)
        XCTAssertFalse(manager.fileExists(atPath: targetURL.path + "-shm"))

        try manager.createSymbolicLink(at: symlinkURL, withDestinationURL: targetURL)
        try manager.setAttributes([.posixPermissions: 0o500], ofItemAtPath: lockedDir.path)
        defer { try? manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: lockedDir.path) }

        var sawImmutableFallback = false
        XCTAssertThrowsError(
            try MeetingStore.withReadOnlyInspectionQueue(
                at: symlinkURL,
                busyTimeout: MeetingStore.defaultBusyTimeout
            ) { queue, usedImmutableFallback in
                if usedImmutableFallback { sawImmutableFallback = true }
                _ = try queue.read { db in try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM meeting") }
            }
        ) { error in
            XCTAssertEqual((error as? DatabaseError)?.resultCode, .SQLITE_CANTOPEN)
        }
        XCTAssertFalse(sawImmutableFallback, "Symlink to non-empty -wal must never fall back to ?immutable=1")

        XCTAssertThrowsError(try MeetingStore(databaseURL: symlinkURL, mode: .readOnly)) { error in
            XCTAssertEqual(error as? MeetingStoreOpenError, .needsReopen)
        }
    }

    func testFailedMigrationOnSidecarlessWALDatabaseRestrictsPersistedSidecarPermissions() async throws {
        let dbURL = directory.appendingPathComponent("failed-migration-perms.sqlite")
        var baseMigrator = DatabaseMigrator()
        baseMigrator.registerMigration("v1_seed") { db in
            try db.execute(sql: "CREATE TABLE seedRow (id TEXT PRIMARY KEY)")
            try db.execute(sql: "INSERT INTO seedRow (id) VALUES ('kept')")
        }
        let baseStore = try MeetingStore(
            databaseURL: dbURL,
            ownsParentDirectory: false,
            mode: .readWrite(backupBeforeMigration: false),
            migrator: baseMigrator)
        _ = await baseStore.checkpoint()
        try baseStore.database.close()

        let manager = FileManager.default
        try? manager.removeItem(atPath: dbURL.path + "-wal")
        try? manager.removeItem(atPath: dbURL.path + "-shm")
        try manager.setAttributes([.posixPermissions: 0o644], ofItemAtPath: dbURL.path)
        XCTAssertFalse(manager.fileExists(atPath: dbURL.path + "-wal"))
        XCTAssertFalse(manager.fileExists(atPath: dbURL.path + "-shm"))

        var failingMigrator = baseMigrator
        failingMigrator.registerMigration("v2_fail") { _ in
            throw DatabaseError(resultCode: .SQLITE_ABORT, message: "simulated migration failure")
        }

        XCTAssertThrowsError(
            try MeetingStore(
                databaseURL: dbURL,
                ownsParentDirectory: false,
                mode: .readWrite(backupBeforeMigration: false),
                migrator: failingMigrator)
        )

        let walPath = dbURL.path + "-wal"
        let shmPath = dbURL.path + "-shm"
        XCTAssertTrue(manager.fileExists(atPath: walPath))
        XCTAssertTrue(manager.fileExists(atPath: shmPath))
        let dbMode = (try manager.attributesOfItem(atPath: dbURL.path)[.posixPermissions] as? NSNumber)?.intValue
        let walMode = (try manager.attributesOfItem(atPath: walPath)[.posixPermissions] as? NSNumber)?.intValue
        let shmMode = (try manager.attributesOfItem(atPath: shmPath)[.posixPermissions] as? NSNumber)?.intValue
        XCTAssertEqual(dbMode.map { $0 & 0o777 }, 0o600, "Database file must be 0600 even when migration throws")
        XCTAssertEqual(walMode.map { $0 & 0o777 }, 0o600, "Persisted -wal must be 0600 even when migration throws")
        XCTAssertEqual(shmMode.map { $0 & 0o777 }, 0o600, "Persisted -shm must be 0600 even when migration throws")
    }

    func testPreMigrationBackupProducesSingleSelfContainedFileWithoutOrphanedSidecars() throws {
        let dbURL = directory.appendingPathComponent("clean-backup.sqlite")
        var baseMigrator = DatabaseMigrator()
        baseMigrator.registerMigration("v1_seed") { db in
            try db.execute(sql: "CREATE TABLE seedRow (id TEXT PRIMARY KEY)")
            try db.execute(sql: "INSERT INTO seedRow (id) VALUES ('kept')")
        }
        let store = try MeetingStore(
            databaseURL: dbURL,
            ownsParentDirectory: false,
            mode: .readWrite(backupBeforeMigration: false),
            migrator: baseMigrator)
        try store.database.close()

        let backupURL = try MeetingStore.createPreMigrationBackup(of: dbURL, fromVersion: 1)
        let backupDir = MeetingStore.preMigrationBackupDirectory(for: dbURL)
        let allEntries = try FileManager.default.contentsOfDirectory(
            at: backupDir,
            includingPropertiesForKeys: nil,
            options: [])

        XCTAssertEqual(
            allEntries.map(\.lastPathComponent),
            [backupURL.lastPathComponent],
            "pre-migration/ must contain only the single .sqlite backup with no orphaned .partial-wal/-shm sidecars")

        let backupQueue = try DatabaseQueue(path: backupURL.path)
        let journalMode = try backupQueue.read { db in
            try String.fetchOne(db, sql: "PRAGMA journal_mode")
        }
        try backupQueue.close()
        XCTAssertEqual(journalMode?.lowercased(), "delete")
    }

    private func sha256(of url: URL) throws -> String {
        let data = try Data(contentsOf: url)
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}
