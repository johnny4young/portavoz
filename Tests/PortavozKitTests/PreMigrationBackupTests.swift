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

    func testAnOpenAppRemovesExpiredBackupsAndNothingElseInTheFolder() async throws {
        let store = try MeetingStore(databaseURL: databaseURL)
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

        let expired = await store.deleteExpiredPreMigrationBackups()
        XCTAssertEqual(expired, .finished)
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
            for: databaseURL, replacedBy: try MeetingStore(databaseURL: databaseURL).database,
            keeping: 1, created: folder.appendingPathComponent(created))

        XCTAssertEqual(try names(), [created])
    }

    func testABackupDatedInTheFutureStartsItsAgeOver() throws {
        let future = try file(name(id: "AAAAAAAA"), age: -3_650 * day)

        try prune()
        XCTAssertEqual(try names(), [future])

        try prune(now: Date().addingTimeInterval(15 * day))
        XCTAssertEqual(try names(), [])
    }

    func testALaunchWithTheClockSetBackDoesNotAgeTheBackups() throws {
        let backups = try [file(name(id: "AAAAAAAA"), age: 3_600), file(name(id: "BBBBBBBB"), age: 5 * day)]

        try prune(now: Date().addingTimeInterval(-60 * day))
        try prune()
        XCTAssertEqual(try names(), Set(backups))

        try prune(now: Date().addingTimeInterval(10 * day))
        XCTAssertEqual(try names(), [backups[0]])
    }

    func testADamagedDatabaseKeepsItsBackupsUntilTheUserDeletesThem() async throws {
        let trashed = [Meeting(title: "One", startedAt: Date()), Meeting(title: "Two", startedAt: Date())]
        do {
            let store = try MeetingStore(databaseURL: databaseURL)
            for meeting in trashed {
                try await store.save(meeting)
                try await store.delete(meeting.id)
            }
            try damageAPageNoLaunchReads(in: store)
        }
        let backups = Set(try [file(name(id: "AAAAAAAA"), age: 20 * day), file(name(id: "BBBBBBBB"), age: 0)])

        let store = try MeetingStore(databaseURL: databaseURL)
        XCTAssertEqual(try names(), backups)
        let expired = await store.deleteExpiredPreMigrationBackups()
        XCTAssertEqual(expired, .keptDamagedLibrary)

        let result = try await PurgeMeeting(store: store, audioFiles: NoAudioFiles())(
            PurgeMeetingRequest(meetingID: trashed[0].id))
        XCTAssertEqual(result.backupRemoval, .keptDamagedLibrary)
        let left = try await store.meetings(includeDeleted: true)
        XCTAssertEqual(left.map(\.id), [trashed[1].id])
        XCTAssertEqual(try names(), backups)

        let confirmed = await store.deletePreMigrationBackups()
        XCTAssertTrue(confirmed)
        XCTAssertEqual(try names(), [])
    }

    func testOnlyAProvenDamageCountsAsADamagedLibrary() async throws {
        for code in [ResultCode.SQLITE_CORRUPT, .SQLITE_NOTADB] {
            XCTAssertTrue(MeetingStore.provesDamage(DatabaseError(resultCode: code)), "\(code)")
        }
        for code in [ResultCode.SQLITE_BUSY, .SQLITE_IOERR] {
            XCTAssertFalse(MeetingStore.provesDamage(DatabaseError(resultCode: code)), "\(code)")
        }
        let store = try MeetingStore(databaseURL: databaseURL)
        let expired = try file(name(id: "AAAAAAAA"), age: 20 * day)
        let sound = await store.checkLibraryHealth()
        XCTAssertEqual(sound, .sound)

        // Every read of a closed database fails, although its file is fine.
        try store.database.close()
        let health = await store.checkLibraryHealth()
        XCTAssertEqual(health, .unchecked)
        let removal = await store.deleteExpiredPreMigrationBackups()
        XCTAssertEqual(removal, .failed)
        XCTAssertEqual(try names(), [expired])
    }

    func testOnlyAMigrationRemovesBackupsWhileTheDatabaseOpens() throws {
        _ = try MeetingStore(databaseURL: databaseURL)
        let expired = try file(name(id: "AAAAAAAA"), age: 20 * day)

        // An ordinary open would have to check the whole database first, in the CLI too.
        _ = try MeetingStore(databaseURL: databaseURL)
        XCTAssertEqual(try names(), [expired])

        let store = try migrate()
        XCTAssertEqual(try names(), [try XCTUnwrap(store.createdPreMigrationBackup).lastPathComponent])
    }

    func testAnInterruptedCopyIsRemovedOnceNoProcessCanBeWritingIt() throws {
        let stage = "." + name(id: "AAAAAAAA") + ".partial"
        try file(stage, age: 2 * day)
        try file(stage + "-wal", age: 2 * day)
        try file("." + name(id: "BBBBBBBB") + ".partial-shm", age: 2 * day)
        let active = try file("." + name(id: "CCCCCCCC") + ".partial", age: 60)

        try prune()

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

        XCTAssertEqual(result.backupRemoval, .finished)
        XCTAssertEqual(try names(), [kept])
    }

    /// The library file went missing, so Portavoz opened a new one beside the old copies.
    func testANewLibraryNeverRemovesTheCopiesOfTheOneItReplaced() async throws {
        let lost = Meeting(title: "Lost", startedAt: Date())
        let synced = Meeting(title: "Synced", startedAt: Date())
        let copies = Set(try [
            file(name(id: "AAAAAAAA"), age: 20 * day, holding: [lost.id, synced.id]),
            file(name(id: "BBBBBBBB"), age: 0, holding: [lost.id])
        ])
        let store = try MeetingStore(databaseURL: databaseURL)
        // Sync brings a meeting back with its original dates.
        let mine = Meeting(title: "New", startedAt: Date().addingTimeInterval(-400 * day))
        for meeting in [mine, synced] {
            try await store.save(meeting)
            try await store.delete(meeting.id)
        }
        try await store.database.write { [day] db in
            try db.execute(
                sql: "UPDATE meeting SET createdAt = ?", arguments: [Date().addingTimeInterval(-400 * day)])
        }

        let expired = await store.deleteExpiredPreMigrationBackups()
        XCTAssertEqual(expired, .finished)
        XCTAssertEqual(try names(), copies)
        let listed = try await store.preMigrationBackups()
        XCTAssertEqual(listed.map(\.mayHoldOtherMeetings), [true, true])

        let purge = PurgeMeeting(store: store, audioFiles: NoAudioFiles())
        let unrelated = try await purge(PurgeMeetingRequest(meetingID: mine.id))
        XCTAssertEqual(unrelated.backupRemoval, .finished, "no copy holds this meeting")
        let held = try await purge(PurgeMeetingRequest(meetingID: synced.id))
        XCTAssertEqual(held.backupRemoval, .keptOtherMeetings)
        XCTAssertEqual(try names(), copies)

        let next = try migrate()
        XCTAssertEqual(
            try names(), copies.union([try XCTUnwrap(next.createdPreMigrationBackup).lastPathComponent]))
    }

    /// What only the lost `-wal` held may survive in a copy, so that copy never counts as replaced.
    func testALibraryThatLostItsWALKeepsTheCopiesOfWhatItNoLongerKnows() async throws {
        let store = try MeetingStore(databaseURL: databaseURL)
        let saved = Meeting(title: "Saved", startedAt: Date())
        try await store.save(saved)
        try await store.database.writeWithoutTransaction { _ = try $0.checkpoint(.truncate) }
        let lost = MeetingID()
        let redundant = try file(name(id: "AAAAAAAA"), age: 20 * day, holding: [saved.id])
        let onlyCopy = try file(name(id: "BBBBBBBB"), age: 20 * day, holding: [saved.id, lost])
        for suffix in ["-wal", "-shm"] { try FileManager.default.removeItem(atPath: databaseURL.path + suffix) }

        XCTAssertThrowsError(try migrate()) { error in
            XCTAssertEqual(error as? MeetingStoreOpenError, .needsReopen(isAppLibrary: false))
        }
        XCTAssertEqual(try names(), [redundant, onlyCopy], "a refused open neither copies nor deletes")

        try store.database.close()
        let reopened = try migrate()
        let own = try XCTUnwrap(reopened.createdPreMigrationBackup).lastPathComponent
        let health = await reopened.checkLibraryHealth()
        XCTAssertEqual(health, .sound)
        let expired = await reopened.deleteExpiredPreMigrationBackups()
        XCTAssertEqual(expired, .finished)
        XCTAssertEqual(try names(), [onlyCopy, own])
    }

    func testCopiesOfPurgedMeetingsStillExpireFromAnEmptiedLibrary() async throws {
        let store = try MeetingStore(databaseURL: databaseURL)
        let meeting = Meeting(title: "Purged", startedAt: Date())
        try await store.save(meeting)
        try await store.delete(meeting.id)
        try await store.purge(meeting.id)
        try file(name(id: "AAAAAAAA"), age: 20 * day, holding: [meeting.id])

        let expired = await store.deleteExpiredPreMigrationBackups()

        XCTAssertEqual(expired, .finished)
        XCTAssertEqual(try names(), [])
    }

    func testACopyThatCannotBeReadIsKeptAndShown() async throws {
        let store = try MeetingStore(databaseURL: databaseURL)
        let unreadable = try file(name(id: "AAAAAAAA"), age: 20 * day, contents: "not a database")

        let expired = await store.deleteExpiredPreMigrationBackups()

        XCTAssertEqual(expired, .finished)
        XCTAssertEqual(try names(), [unreadable])
        let listed = try await store.preMigrationBackups()
        XCTAssertEqual(listed.map(\.mayHoldOtherMeetings), [true])
    }

    func testExpiredTrashOnTheLaunchThatMigratedAlsoRemovesTheBackup() async throws {
        let (store, _) = try await migratedStore(withTrashedMeeting: "expired")
        XCTAssertEqual(try names().count, 1)

        let result = try await PurgeExpiredTrash(store: store, audioFiles: NoAudioFiles())(
            Date().addingTimeInterval(60))

        XCTAssertEqual(result.backupRemoval, .finished)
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
        let expired = await store.deleteExpiredPreMigrationBackups()
        XCTAssertEqual(expired, .finished, "the listing reports the folder; no deletion failed")

        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
        let removed = await store.deletePreMigrationBackups()
        XCTAssertTrue(removed)
        XCTAssertEqual(try names(), [])
    }

    func testOneStubbornBackupDoesNotKeepTheOthers() async throws {
        let store = try MeetingStore(databaseURL: databaseURL)
        try file(name(id: "AAAAAAAA"), age: 0)
        let unreadable = try file(name(id: "BBBBBBBB"), age: 0)
        // The folder still lists this file; only reading its attributes fails.
        let chmod = try Process.run(
            URL(fileURLWithPath: "/bin/chmod"),
            arguments: ["+a", "everyone deny readattr", folder.appendingPathComponent(unreadable).path])
        chmod.waitUntilExit()
        XCTAssertEqual(chmod.terminationStatus, 0)
        let locked = folder.appendingPathComponent(try file(name(id: "CCCCCCCC"), age: 0))
        try FileManager.default.setAttributes([.immutable: true], ofItemAtPath: locked.path)
        defer { try? FileManager.default.setAttributes([.immutable: false], ofItemAtPath: locked.path) }
        let listed = try await store.preMigrationBackups()
        XCTAssertEqual(Set(listed.map(\.id)), try names())

        let removed = await store.deletePreMigrationBackups()

        XCTAssertFalse(removed)
        XCTAssertEqual(try names(), [locked.lastPathComponent])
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

    private let stamp = "2026-12-01T120000"

    private func name(id: String) -> String {
        "portavoz-v0074-\(stamp)-\(id).sqlite"
    }

    /// Dates the file, and the time stamp in its name, `age` seconds ago.
    @discardableResult
    private func file(
        _ name: String, age: TimeInterval, holding meetings: [MeetingID] = [], contents: String? = nil
    ) throws -> String {
        let date = Date().addingTimeInterval(-age)
        let name = name.replacingOccurrences(
            of: stamp, with: MeetingStore.preMigrationBackupStampFormatter().string(from: date))
        let url = folder.appendingPathComponent(name)
        if let contents {
            try Data(contents.utf8).write(to: url)
        } else {
            let copy = try DatabaseQueue(path: url.path)
            try copy.write { db in
                try db.execute(sql: "CREATE TABLE meeting (id TEXT PRIMARY KEY)")
                for id in meetings {
                    try db.execute(sql: "INSERT INTO meeting VALUES (?)", arguments: [id.rawValue.uuidString])
                }
            }
            try copy.close()
        }
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: url.path)
        return name
    }

    private func prune(now: Date = Date()) throws {
        MeetingStore.prunePreMigrationBackups(
            for: databaseURL, replacedBy: try MeetingStore(databaseURL: databaseURL).database, now: now)
    }

    /// Damages a table that neither a launch nor a purge touches, then closes the store.
    private func damageAPageNoLaunchReads(in store: MeetingStore) throws {
        let offset = try store.database.writeWithoutTransaction { db -> Int in
            _ = try db.checkpoint(.truncate)
            let page = try Int.fetchOne(
                db, sql: "SELECT rootpage FROM sqlite_master WHERE type = 'table' AND name = 'searchQueryHistory'")
            let size = try Int.fetchOne(db, sql: "PRAGMA page_size")
            return try (XCTUnwrap(page) - 1) * XCTUnwrap(size)
        }
        try store.database.close()
        let file = try FileHandle(forWritingTo: databaseURL)
        try file.seek(toOffset: UInt64(offset))
        try file.write(contentsOf: Data(repeating: 0xFF, count: 512))
        try file.close()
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
