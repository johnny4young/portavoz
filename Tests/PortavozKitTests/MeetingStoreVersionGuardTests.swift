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

    private func sha256(of url: URL) throws -> String {
        let data = try Data(contentsOf: url)
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}
