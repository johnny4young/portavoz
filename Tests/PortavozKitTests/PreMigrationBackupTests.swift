import ApplicationKit
import Foundation
import GRDB
import PortavozCore
@testable import StorageKit
import XCTest

final class PreMigrationBackupTests: XCTestCase {
    private let day: TimeInterval = 86_400
    private var root: URL!
    private var databaseURL: URL { root.appendingPathComponent("portavoz.sqlite") }
    private var folder: URL { MeetingStore.preMigrationBackupDirectory(for: databaseURL) }

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("portavoz-pre-migration-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
        try? FileManager.default.removeItem(at: root)
    }

    func testAnOrdinaryLaunchRemovesExpiredBackupsAndNothingElseInTheFolder() async throws {
        _ = try MeetingStore(databaseURL: databaseURL)
        let recent = try file(name(id: "AAAAAAAA"), age: 13 * day)
        try file(name(id: "BBBBBBBB"), age: 15 * day)
        try file(name(id: "BBBBBBBB") + "-wal", age: 15 * day)
        let others = try [
            "portavoz-vacation.sqlite", "portavoz-v2-my-copy.sqlite", "keep.sqlite",
            name(id: "CCCCCCCC").replacingOccurrences(of: ".sqlite", with: " copy.sqlite"),
            name(id: "DDDDDDDD") + ".partial", "." + name(id: "DDDDDDDD")
        ].map { try file($0, age: 400 * day) }
        let outside = root.appendingPathComponent("outside.sqlite")
        try Data("outside".utf8).write(to: outside)
        let link = name(id: "EEEEEEEE")
        try FileManager.default.createSymbolicLink(
            at: folder.appendingPathComponent(link), withDestinationURL: outside)
        let directory = name(id: "FFFFFFFF")
        try FileManager.default.createDirectory(
            at: folder.appendingPathComponent(directory), withIntermediateDirectories: false)

        let store = try MeetingStore(databaseURL: databaseURL)
        XCTAssertEqual(try names(), Set(others + [recent, link, directory]))

        let removed = await store.deletePreMigrationBackups()
        XCTAssertTrue(removed)
        XCTAssertEqual(try names(), Set(others + [link, directory]))
        XCTAssertTrue(FileManager.default.fileExists(atPath: outside.path))
    }

    func testAMigrationThatFailsKeepsItsOwnBackupAndTheOlderOnes() throws {
        struct Failure: Error {}
        _ = try MeetingStore(databaseURL: databaseURL)
        let expired = try file(name(id: "AAAAAAAA"), age: 30 * day)

        XCTAssertThrowsError(try migrate { _ in throw Failure() })

        XCTAssertTrue(try names().contains(expired))
        XCTAssertEqual(try names().count, 2)
    }

    func testAMigrationLeavesOnlyItsFinishedBackup() async throws {
        _ = try MeetingStore(databaseURL: databaseURL)
        let store = try migrate()

        let backups = try await store.preMigrationBackups()
        XCTAssertEqual(try names(), Set(backups.map(\.id)))
        XCTAssertEqual(backups.count, 1)
    }

    func testAReadOnlyOpenRemovesNothing() throws {
        _ = try MeetingStore(databaseURL: databaseURL)
        let expired = try file(name(id: "AAAAAAAA"), age: 30 * day)

        _ = try MeetingStore(databaseURL: databaseURL, ownsParentDirectory: false, mode: .readOnly)

        XCTAssertEqual(try names(), [expired])
    }

    func testThisLaunchsBackupSurvivesAClockJumpAndTheLimit() throws {
        let created = try file(name(id: "AAAAAAAA"), age: 60 * day)
        try file(name(id: "BBBBBBBB"), age: 0)

        MeetingStore.prunePreMigrationBackups(
            for: databaseURL, keeping: 1, created: folder.appendingPathComponent(created))

        XCTAssertEqual(try names(), [created])
    }

    func testABackupDatedInTheFutureStartsItsAgeOver() throws {
        let future = try file(name(id: "AAAAAAAA"), age: -3_650 * day)

        MeetingStore.prunePreMigrationBackups(for: databaseURL, keeping: 5, created: nil)
        XCTAssertEqual(try names(), [future])

        MeetingStore.prunePreMigrationBackups(
            for: databaseURL, keeping: 5, created: nil, now: Date().addingTimeInterval(15 * day))
        XCTAssertEqual(try names(), [])
    }

    func testAnInterruptedCopyIsRemovedOnceNoProcessCanBeWritingIt() throws {
        let stage = "." + name(id: "AAAAAAAA") + ".partial"
        try file(stage, age: 2 * day)
        try file(stage + "-wal", age: 2 * day)
        try file("." + name(id: "BBBBBBBB") + ".partial-shm", age: 2 * day)
        let active = try file("." + name(id: "CCCCCCCC") + ".partial", age: 60)

        MeetingStore.prunePreMigrationBackups(for: databaseURL, keeping: 1, created: nil)

        XCTAssertEqual(try names(), [active])
    }

    func testPurgingAMeetingLeavesItsTextInNoBackup() async throws {
        let token = "PURGED-MEETING-TOKEN"
        let (store, meetingID) = try await migratedStore(withTrashedMeeting: token)
        // Only this file holds the text now, so it must count as a copy too.
        try file("." + name(id: "AAAAAAAA") + ".partial-wal", age: 0, contents: token)
        let kept = try file("my-notes.txt", age: 0)

        let result = try await PurgeMeeting(store: store, audioFiles: NoAudioFiles())(
            PurgeMeetingRequest(meetingID: meetingID))

        XCTAssertTrue(result.backupRemovalSucceeded)
        XCTAssertEqual(try names(), [kept])
    }

    func testExpiredTrashOnTheLaunchThatMigratedAlsoRemovesTheBackup() async throws {
        let (store, _) = try await migratedStore(withTrashedMeeting: "expired")
        XCTAssertEqual(try names().count, 1)

        let result = try await PurgeExpiredTrash(store: store, audioFiles: NoAudioFiles())(
            Date().addingTimeInterval(60))

        XCTAssertTrue(result.backupRemovalSucceeded)
        XCTAssertEqual(try names(), [])
    }

    func testABackupThatCannotBeRemovedOrListedIsNeverReportedAsRemoved() async throws {
        let store = try MeetingStore(databaseURL: databaseURL)
        let locked = try file(name(id: "AAAAAAAA"), age: 0)

        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder.path)
        let removedLocked = await store.deletePreMigrationBackups()
        XCTAssertFalse(removedLocked)
        let remaining = try await store.preMigrationBackups().map(\.id)
        XCTAssertEqual(remaining, [locked])

        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: folder.path)
        await assertBackupsCannotBeChecked(in: store, "unreadable folder")

        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
        let removed = await store.deletePreMigrationBackups()
        XCTAssertTrue(removed)
        XCTAssertEqual(try names(), [])
    }

    func testABackupThatCannotBeInspectedIsNotSkipped() async throws {
        let store = try MeetingStore(databaseURL: databaseURL)
        let backup = folder.appendingPathComponent(try file(name(id: "AAAAAAAA"), age: 0))
        // The folder still lists this file; only reading its attributes fails.
        let chmod = try Process.run(
            URL(fileURLWithPath: "/bin/chmod"), arguments: ["+a", "everyone deny readattr", backup.path])
        chmod.waitUntilExit()
        XCTAssertEqual(chmod.terminationStatus, 0)

        await assertBackupsCannotBeChecked(in: store, "backup without readable attributes")
        XCTAssertEqual(try names(), [backup.lastPathComponent])
    }

    func testAFolderMovedElsewhereBehindALinkIsStillUsedAndCleared() async throws {
        let moved = root.appendingPathComponent("moved", isDirectory: true)
        try FileManager.default.moveItem(at: folder, to: moved)
        try FileManager.default.createSymbolicLink(at: folder, withDestinationURL: moved)
        _ = try MeetingStore(databaseURL: databaseURL)
        let store = try migrate()
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: moved.path).count, 1)

        let removed = await store.deletePreMigrationBackups()

        XCTAssertTrue(removed)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: moved.path), [])

        // An unplugged disk leaves the link behind, and the copies on that disk.
        try FileManager.default.removeItem(at: moved)
        await assertBackupsCannotBeChecked(in: store, "link without its folder")
    }

    private func assertBackupsCannotBeChecked(
        in store: MeetingStore, _ reason: String, line: UInt = #line
    ) async {
        let removed = await store.deletePreMigrationBackups()
        XCTAssertFalse(removed, reason, line: line)
        do {
            let backups = try await store.preMigrationBackups()
            XCTFail("\(reason): listed \(backups.count) backups instead of failing", line: line)
        } catch {}
    }

    private func name(id: String) -> String {
        "portavoz-v0074-2026-12-01T120000-\(id).sqlite"
    }

    @discardableResult
    private func file(_ name: String, age: TimeInterval, contents: String = "backup") throws -> String {
        let url = folder.appendingPathComponent(name)
        try Data(contents.utf8).write(to: url)
        try FileManager.default.setAttributes(
            [.modificationDate: Date().addingTimeInterval(-age)], ofItemAtPath: url.path)
        return name
    }

    private func names() throws -> Set<String> {
        Set(try FileManager.default.contentsOfDirectory(atPath: folder.path))
    }

    @discardableResult
    private func migrate(
        _ migration: @escaping @Sendable (Database) throws -> Void = { db in
            try db.execute(sql: "CREATE TABLE nextVersion (id TEXT)")
        }
    ) throws -> MeetingStore {
        var migrator = StorageSchema.migrator()
        migrator.registerMigration("v999_next", migrate: migration)
        return try MeetingStore(databaseURL: databaseURL, ownsParentDirectory: false, migrator: migrator)
    }

    private func migratedStore(withTrashedMeeting title: String) async throws -> (MeetingStore, MeetingID) {
        let meeting = Meeting(title: title, startedAt: Date())
        do {
            let store = try MeetingStore(databaseURL: databaseURL)
            try await store.save(meeting)
            try await store.delete(meeting.id)
        }
        let store = try migrate()
        let backup = try XCTUnwrap(try names().first)
        let bytes = try Data(contentsOf: folder.appendingPathComponent(backup))
        XCTAssertNotNil(bytes.range(of: Data(title.utf8)))
        return (store, meeting.id)
    }
}

private struct NoAudioFiles: MeetingAudioFiles {
    func removeAudioDirectory(_ relativePath: String) async throws {}
}
