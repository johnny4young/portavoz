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
            // Pruning compares the meetings of the library and its copies.
            try db.execute(sql: "CREATE TABLE meeting (id TEXT PRIMARY KEY)")
            try db.execute(sql: "CREATE TABLE meetingSyncState (meetingID TEXT PRIMARY KEY)")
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

    func testReadOnlyOpenRefusesLibraryWithoutWALFilesUntilAWriterRecreatesThem() async throws {
        let folder = directory.appendingPathComponent("my library #1?50%", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let dbURL = folder.appendingPathComponent("restored.sqlite")
        let meeting = Meeting(title: "Restored", startedAt: Date())
        let original = try MeetingStore(databaseURL: dbURL)
        try await original.save(meeting)
        try closeAndRemoveWALFiles(of: original, at: dbURL)
        let hashBefore = try sha256(of: dbURL)

        XCTAssertThrowsError(try MeetingStore(databaseURL: dbURL, mode: .readOnly)) { error in
            XCTAssertEqual(error as? MeetingStoreOpenError, .needsReopen(isAppLibrary: false))
        }
        XCTAssertEqual(try sha256(of: dbURL), hashBefore)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), ["restored.sqlite"])

        let writer = try MeetingStore(databaseURL: dbURL)
        let reopened = try await writer.meetings()
        XCTAssertEqual(reopened.map(\.id), [meeting.id])
        try writer.database.close()

        let reader = try MeetingStore(databaseURL: dbURL, mode: .readOnly)
        let read = try await reader.meetings()
        XCTAssertEqual(read.map(\.id), [meeting.id])
    }

    func testNewerSchemaWithoutWALFilesIsRefusedWithoutTouchingTheFolder() throws {
        let dbURL = directory.appendingPathComponent("future.sqlite")
        var futureMigrator = StorageSchema.migrator()
        futureMigrator.registerMigration("v999_future_test") { db in
            try db.execute(sql: "CREATE TABLE futureSentinel (id TEXT PRIMARY KEY)")
        }
        let future = try MeetingStore(databaseURL: dbURL, ownsParentDirectory: false, migrator: futureMigrator)
        try closeAndRemoveWALFiles(of: future, at: dbURL)
        let hashBefore = try sha256(of: dbURL)

        for mode in [MeetingStore.OpenMode.readWrite(), .readOnly] {
            XCTAssertThrowsError(try MeetingStore(databaseURL: dbURL, mode: mode)) { error in
                XCTAssertEqual(error as? MeetingStoreOpenError, .schemaNewerThanApp)
            }
        }
        XCTAssertEqual(try sha256(of: dbURL), hashBefore)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path), ["future.sqlite"])
    }

    func testOlderSchemaWithoutWALFilesIsBackedUpAndMigrated() async throws {
        let dbURL = directory.appendingPathComponent("older.sqlite")
        var migrator = DatabaseMigrator()
        migrator.registerMigration("v1_seed") { db in
            try db.execute(sql: "CREATE TABLE seedRow (id TEXT PRIMARY KEY)")
            try db.execute(sql: "INSERT INTO seedRow (id) VALUES ('kept')")
        }
        let older = try MeetingStore(databaseURL: dbURL, ownsParentDirectory: false, migrator: migrator)
        try closeAndRemoveWALFiles(of: older, at: dbURL)

        migrator.registerMigration("v2_add_col") { db in
            try db.execute(sql: "ALTER TABLE seedRow ADD COLUMN note TEXT")
        }
        let upgraded = try MeetingStore(databaseURL: dbURL, ownsParentDirectory: false, migrator: migrator)
        let rows = try await upgraded.database.read { db in
            try String.fetchAll(db, sql: "SELECT id FROM seedRow WHERE note IS NULL")
        }
        XCTAssertEqual(rows, ["kept"])
        let backups = try FileManager.default.contentsOfDirectory(
            atPath: MeetingStore.preMigrationBackupDirectory(for: dbURL).path)
        XCTAssertEqual(backups.filter { $0.hasSuffix(".sqlite") }.count, 1)
    }

    func testDamagedCopyWithoutWALFilesIsRefusedBeforeAnythingIsWritten() async throws {
        let dbURL = directory.appendingPathComponent("damaged.sqlite")
        let store = try MeetingStore(databaseURL: dbURL)
        try await store.save(Meeting(title: "Copied while in use", startedAt: Date()))
        let (page, pageSize) = try await store.database.read { db in
            (try Int.fetchOne(db, sql: "SELECT rootpage FROM sqlite_master WHERE name = 'meeting'") ?? 0,
             try Int.fetchOne(db, sql: "PRAGMA page_size") ?? 0)
        }
        try closeAndRemoveWALFiles(of: store, at: dbURL)
        let file = try FileHandle(forWritingTo: dbURL)
        try file.seek(toOffset: UInt64((page - 1) * pageSize))
        try file.write(contentsOf: Data(count: pageSize))
        try file.close()
        let hashBefore = try sha256(of: dbURL)

        for mode in [MeetingStore.OpenMode.readWrite(), .readOnly] {
            XCTAssertThrowsError(try MeetingStore(databaseURL: dbURL, mode: mode)) { error in
                XCTAssertEqual(error as? MeetingStoreOpenError, .damagedWithoutWAL)
                XCTAssertEqual(MeetingStore.openFailureEvidence(for: error).kind, .damagedOrIncompatible)
            }
        }
        XCTAssertEqual(try sha256(of: dbURL), hashBefore)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path), ["damaged.sqlite"])
    }

    /// Another process opening the same library creates `-wal`, at any point of this inspection.
    func testWALCreatedDuringTheInspectionNeverSurfacesTheRawError() throws {
        let dbURL = directory.appendingPathComponent("contended.sqlite")
        try closeAndRemoveWALFiles(of: MeetingStore(databaseURL: dbURL), at: dbURL)
        let walPath = dbURL.path + "-wal"
        for round in 0..<600 {
            let otherProcess = Thread {
                usleep(UInt32(round % 60) * 10)
                FileManager.default.createFile(atPath: walPath, contents: nil)
            }
            otherProcess.start()
            do {
                try MeetingStore.guardExistingDatabaseSchema(
                    at: dbURL,
                    mode: .readOnly,
                    migrator: StorageSchema.migrator(),
                    busyTimeout: 1,
                    availableSpaceProvider: nil)
            } catch MeetingStoreOpenError.needsReopen {
                // The inspection finished before `-wal` appeared.
            }
            while !otherProcess.isFinished { usleep(50) }
            for suffix in ["-wal", "-shm"] {
                try? FileManager.default.removeItem(atPath: dbURL.path + suffix)
            }
        }
    }

    /// The check takes no locks, so it can read a page that another process is still writing.
    func testPageWrittenDuringTheCheckIsNotReportedAsDamage() throws {
        let sourceURL = directory.appendingPathComponent("source.sqlite")
        var migrator = DatabaseMigrator()
        migrator.registerMigration("v1_items") { db in
            try db.execute(sql: """
                CREATE TABLE item (id INTEGER PRIMARY KEY, name TEXT);
                CREATE INDEX itemByName ON item (name);
                WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < 60000)
                INSERT INTO item (name) SELECT hex(randomblob(20)) FROM n;
                """)
        }
        let source = try MeetingStore(databaseURL: sourceURL, ownsParentDirectory: false, migrator: migrator)
        let indexPage = try source.database.read { db in
            try XCTUnwrap(Int.fetchOne(db, sql: "SELECT rootpage FROM sqlite_master WHERE name = 'itemByName'"))
        }
        try closeAndRemoveWALFiles(of: source, at: sourceURL)
        func inspect(_ url: URL) throws {
            try MeetingStore.guardExistingDatabaseSchema(
                at: url, mode: .readOnly, migrator: migrator, busyTimeout: 1, availableSpaceProvider: nil)
        }
        let start = ContinuousClock.now
        XCTAssertThrowsError(try inspect(sourceURL))
        let uncontended = ContinuousClock.now - start

        for round in 0..<20 {
            let dbURL = directory.appendingPathComponent("shared-\(round).sqlite")
            try FileManager.default.copyItem(at: sourceURL, to: dbURL)
            let file = try FileHandle(forWritingTo: dbURL)
            let otherProcess = Thread {
                Thread.sleep(forTimeInterval: uncontended / .seconds(1) * Double(round) / 20)
                FileManager.default.createFile(atPath: dbURL.path + "-wal", contents: nil)
                try? file.seek(toOffset: UInt64((indexPage - 1) * 4096))
                try? file.write(contentsOf: Data(count: 4096))
            }
            otherProcess.start()
            do {
                try inspect(dbURL)
            } catch MeetingStoreOpenError.needsReopen {
                // The inspection finished before the other process opened the library.
            }
            while !otherProcess.isFinished { usleep(50) }
            try FileManager.default.removeItem(at: dbURL)
        }
    }

    func testOnlyTheAppLibraryIsToldToOpenPortavoz() throws {
        let app = MeetingStoreOpenError.needsReopen(isAppLibrary: true).localizedDescription
        let other = MeetingStoreOpenError.needsReopen(isAppLibrary: false).localizedDescription
        XCTAssertTrue(app.contains("open Portavoz once"))
        XCTAssertFalse(other.contains("open Portavoz"))
        XCTAssertTrue(other.contains("sqlite3"))
    }

    func testLinkedLibraryRestrictsTheRealFiles() throws {
        let dbURL = directory.appendingPathComponent("real.sqlite")
        let folder = directory.appendingPathComponent("elsewhere", isDirectory: true)
        let linkURL = folder.appendingPathComponent("link.sqlite")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try closeAndRemoveWALFiles(of: MeetingStore(databaseURL: dbURL), at: dbURL)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: dbURL.path)
        try FileManager.default.createSymbolicLink(at: linkURL, withDestinationURL: dbURL)

        let store = try MeetingStore(databaseURL: linkURL)
        for suffix in ["", "-wal", "-shm"] {
            let attributes = try FileManager.default.attributesOfItem(atPath: dbURL.path + suffix)
            XCTAssertEqual(attributes[.posixPermissions] as? Int, 0o600, suffix)
        }
        try store.database.close()
    }

    /// SQLite looks for `-wal` beside the file a link points to, so the guard must too.
    func testLinkedLibraryWithCommittedWALIsNeverInspectedWithoutIt() async throws {
        try XCTSkipIf(geteuid() == 0, "root ignores folder permissions")
        let manager = FileManager.default
        let sourceURL = directory.appendingPathComponent("source.sqlite")
        let lockedFolder = directory.appendingPathComponent("locked", isDirectory: true)
        let targetURL = lockedFolder.appendingPathComponent("target.sqlite")
        let linkURL = directory.appendingPathComponent("link.sqlite")
        let source = try MeetingStore(databaseURL: sourceURL)
        try await source.save(Meeting(title: "Only in the WAL", startedAt: Date()))
        try manager.createDirectory(at: lockedFolder, withIntermediateDirectories: true)
        try manager.copyItem(at: sourceURL, to: targetURL)
        try manager.copyItem(atPath: sourceURL.path + "-wal", toPath: targetURL.path + "-wal")
        try manager.createSymbolicLink(at: linkURL, withDestinationURL: targetURL)
        try manager.setAttributes([.posixPermissions: 0o500], ofItemAtPath: lockedFolder.path)
        defer { try? manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: lockedFolder.path) }

        XCTAssertThrowsError(try MeetingStore(databaseURL: linkURL, mode: .readOnly)) { error in
            XCTAssertEqual((error as? DatabaseError)?.resultCode, .SQLITE_CANTOPEN)
        }
    }

    /// Leaves the library as a copy or restore of the `.sqlite` file alone does.
    private func closeAndRemoveWALFiles(of store: MeetingStore, at url: URL) throws {
        // Closing does not empty `-wal` when a reader is the last to close.
        try store.database.writeWithoutTransaction { _ = try $0.checkpoint(.truncate) }
        try store.database.close()
        for suffix in ["-wal", "-shm"] {
            try FileManager.default.removeItem(atPath: url.path + suffix)
        }
    }

    private func sha256(of url: URL) throws -> String {
        let data = try Data(contentsOf: url)
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}
