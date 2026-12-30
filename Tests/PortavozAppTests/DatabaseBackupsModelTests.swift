import ApplicationKit
import Foundation
import GRDB
import PortavozCore
@testable import StorageKit
import XCTest

@testable import portavoz_app

@MainActor
final class DatabaseBackupsModelTests: XCTestCase {
    private let backup = PreMigrationBackup(id: "a", createdAt: Date(), byteCount: 4_096)

    func testAListingThatStartedBeforeADeletionDoesNotBringTheFilesBack() async {
        let gate = AsyncStream<Void>.makeStream()
        let listing = expectation(description: "first listing started")
        let store = StubBackupStore(listings: [[backup], []], firstListing: (listing, gate.stream))
        let model = DatabaseBackupsModel(store: store)

        let stale = Task { await model.refresh() }
        await fulfillment(of: [listing], timeout: 5)
        await model.deleteAll()
        gate.continuation.finish()
        await stale.value

        XCTAssertEqual(model.contents, .loaded([]))
        XCTAssertFalse(model.removalFailed)
    }

    func testAnOlderFailedExpiryDoesNotReplaceTheResultOfADeletion() async {
        let gate = AsyncStream<Void>.makeStream()
        let expiring = expectation(description: "first expiry started")
        let store = StubBackupStore(
            listings: [[], []], expiry: .failed, firstExpiry: (expiring, gate.stream))
        let model = DatabaseBackupsModel(store: store)

        let stale = Task { await model.refresh() }
        await fulfillment(of: [expiring], timeout: 5)
        await model.deleteAll()
        gate.continuation.finish()
        await stale.value

        XCTAssertEqual(model.contents, .loaded([]))
        XCTAssertFalse(model.removalFailed)
    }

    func testAFailedRemovalStaysVisibleUntilNoBackupIsLeft() async {
        let model = DatabaseBackupsModel(
            store: StubBackupStore(listings: [[backup], nil, []], deletionSucceeds: false))

        await model.deleteAll()
        XCTAssertEqual(model.contents, .loaded([backup]))
        XCTAssertTrue(model.removalFailed)

        await model.refresh()
        XCTAssertEqual(model.contents, .unreadable)
        XCTAssertTrue(model.removalFailed)

        await model.refresh()
        XCTAssertEqual(model.contents, .loaded([]))
        XCTAssertFalse(model.removalFailed)
    }

    func testAnExpiredBackupThatStaysIsShownAndNotRetriedOnEveryRefresh() async {
        let store = StubBackupStore(listings: [[backup], [backup]], expiry: .failed)
        let model = DatabaseBackupsModel(store: store)

        await model.refresh()
        await model.refresh()

        XCTAssertTrue(model.removalFailed)
        let attempts = await store.expiryAttempts
        XCTAssertEqual(attempts, 1)
    }

    func testBackupsKeptForADamagedLibraryAreNotReportedAsAFailedRemoval() async {
        let store = StubBackupStore(listings: [[backup], [backup], []], expiry: .keptDamagedLibrary)
        let model = DatabaseBackupsModel(store: store)

        await model.refresh()
        await model.refresh()
        XCTAssertTrue(model.libraryIsDamaged)
        XCTAssertFalse(model.removalFailed)
        let attempts = await store.expiryAttempts
        XCTAssertEqual(attempts, 1)

        await model.deleteAll()
        XCTAssertFalse(model.libraryIsDamaged)
        XCTAssertFalse(model.removalFailed)
    }

    func testABackupWithOtherMeetingsIsShownWithoutAFailure() async {
        let other = PreMigrationBackup(id: "b", createdAt: Date(), byteCount: 1, mayHoldOtherMeetings: true)
        let model = DatabaseBackupsModel(store: StubBackupStore(listings: [[backup], [backup, other]]))

        await model.refresh()
        XCTAssertFalse(model.keepsOtherMeetings)

        await model.refreshAfterPurge(.keptOtherMeetings)
        XCTAssertTrue(model.keepsOtherMeetings)
        XCTAssertFalse(model.removalFailed)
        XCTAssertFalse(model.libraryIsDamaged)
    }

    func testAFolderThatCanBeReadAgainLeavesNoWarning() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("portavoz-db-backups-\(UUID().uuidString)", isDirectory: true)
        let databaseURL = root.appendingPathComponent("portavoz.sqlite")
        let folder = MeetingStore.preMigrationBackupDirectory(for: databaseURL)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
            try? FileManager.default.removeItem(at: root)
        }
        let stamp = MeetingStore.preMigrationBackupStampFormatter().string(from: Date())
        try Data("backup".utf8).write(
            to: folder.appendingPathComponent("portavoz-v0074-\(stamp)-AAAAAAAA.sqlite"))
        let model = DatabaseBackupsModel(store: try MeetingStore(databaseURL: databaseURL))

        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: folder.path)
        await model.refresh()
        XCTAssertEqual(model.contents, .unreadable)
        XCTAssertFalse(model.removalFailed)

        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
        await model.refresh()
        guard case .loaded(let backups) = model.contents else { return XCTFail("the folder can be read") }
        XCTAssertEqual(backups.count, 1)
        XCTAssertFalse(model.removalFailed)
    }

    func testTheConfirmationChecksTheLibraryEvenWhenNoBackupIsOld() async throws {
        let library = try TemporaryLibrary()
        defer { library.remove() }
        try library.damage()
        try library.addBackup(daysOld: 3)
        let model = DatabaseBackupsModel(store: try MeetingStore(databaseURL: library.databaseURL))
        await model.refresh()
        XCTAssertFalse(model.libraryIsDamaged, "expiry had nothing to delete, so it checked nothing")

        let hasBackups = await model.prepareDeletion()

        XCTAssertTrue(hasBackups)
        XCTAssertEqual(model.deletionRisk, .damagedLibrary)
        XCTAssertTrue(model.libraryIsDamaged)
    }

    func testTheConfirmationSaysWhatADeletionCanLose() async {
        let other = PreMigrationBackup(id: "b", createdAt: Date(), byteCount: 1, mayHoldOtherMeetings: true)
        func risk(
            _ health: LibraryHealth, _ backups: [PreMigrationBackup]
        ) async -> DatabaseBackupsModel.DeletionRisk {
            let model = DatabaseBackupsModel(store: StubBackupStore(listings: [backups], health: health))
            let hasBackups = await model.prepareDeletion()
            XCTAssertTrue(hasBackups)
            XCTAssertFalse(model.isCheckingLibrary)
            return model.deletionRisk
        }

        let sound = await risk(.sound, [backup])
        XCTAssertEqual(sound, .none)
        let unchecked = await risk(.unchecked, [backup])
        XCTAssertEqual(unchecked, .uncheckedLibrary)
        let others = await risk(.sound, [backup, other])
        XCTAssertEqual(others, .otherMeetings)
        XCTAssertEqual(
            others.message,
            L10n.text("Some backups may have meetings that aren’t in this library. You can’t undo this."))
        XCTAssertEqual(
            unchecked.message,
            L10n.text(
                // swiftlint:disable:next line_length
                "Your library could not be checked. One of these backups may be the only good version. You can’t undo this."))
    }

    func testAManualPurgeSaysWhyABackupWasKept() async throws {
        for (isDamaged, expected, text) in [
            (
                true, AudioImportQueueError.preMigrationBackupsKeptDamagedLibrary,
                // swiftlint:disable:next line_length
                "The meeting was deleted, but your library is damaged. Database backups were kept because one may be the only good version."
            ),
            (
                false, .preMigrationBackupsKeptOtherMeetings,
                // swiftlint:disable:next line_length
                "The meeting was deleted, but it may still be in a database backup. That backup was kept because it may have meetings that aren’t in this library."
            )
        ] {
            let library = try TemporaryLibrary()
            defer { library.remove() }
            if isDamaged { try library.damage() }
            let services = try AppServices(
                arguments: ["-use-temp-store"],
                environment: ["PORTAVOZ_UI_TEST_DATABASE_PATH": library.databaseURL.path])
            let meeting = Meeting(title: "Purged", startedAt: Date())
            try await services.store.save(meeting)
            try await services.store.delete(meeting.id)
            try library.addBackup(daysOld: 3, holding: isDamaged ? [meeting.id] : [meeting.id, MeetingID()])

            do {
                try await services.purgeMeeting(meetingID: meeting.id)
                XCTFail("a kept backup may still hold the meeting")
            } catch let error as AudioImportQueueError {
                XCTAssertEqual(error, expected)
                XCTAssertEqual(error.errorDescription, L10n.text(text))
            }
            XCTAssertEqual(services.databaseBackups.libraryIsDamaged, isDamaged)
            XCTAssertEqual(services.databaseBackups.keepsOtherMeetings, !isDamaged)
            XCTAssertFalse(services.databaseBackups.removalFailed)
        }
    }

    func testPurgesSayWhenABackupCouldNotBeRemoved() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("portavoz-db-backups-\(UUID().uuidString)", isDirectory: true)
        let databaseURL = root.appendingPathComponent("portavoz.sqlite")
        let folder = MeetingStore.preMigrationBackupDirectory(for: databaseURL)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
            try? FileManager.default.removeItem(at: root)
        }
        let services = try AppServices(
            arguments: ["-use-temp-store"],
            environment: ["PORTAVOZ_UI_TEST_DATABASE_PATH": databaseURL.path])
        let stamp = MeetingStore.preMigrationBackupStampFormatter().string(from: Date())
        let backup = try DatabaseQueue(
            path: folder.appendingPathComponent("portavoz-v0074-\(stamp)-AAAAAAAA.sqlite").path)
        try await backup.write { try $0.execute(sql: "CREATE TABLE meeting (id TEXT PRIMARY KEY)") }
        try backup.close()
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder.path)
        let manual = Meeting(title: "Manual", startedAt: Date())
        let expired = Meeting(title: "Expired", startedAt: Date())
        for meeting in [manual, expired] {
            try await services.store.save(meeting)
            try await services.store.delete(meeting.id)
        }
        let longAgo = Date().addingTimeInterval(-35 * 86_400)
        try await services.store.database.write { db in
            try db.execute(
                sql: "UPDATE meeting SET deletedAt = ? WHERE id = ?",
                arguments: [longAgo, expired.id.rawValue.uuidString])
        }

        await services.purgeExpiredTrash()
        XCTAssertTrue(services.databaseBackups.removalFailed)

        do {
            try await services.purgeMeeting(meetingID: manual.id)
            XCTFail("a backup that remains must not look like a complete deletion")
        } catch let error as AudioImportQueueError {
            XCTAssertEqual(error, .preMigrationBackupsRemain)
        }
        let left = try await services.store.meetings(includeDeleted: true)
        XCTAssertTrue(left.isEmpty)
    }
}

private struct TemporaryLibrary {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("portavoz-db-backups-\(UUID().uuidString)", isDirectory: true)
    var databaseURL: URL { root.appendingPathComponent("portavoz.sqlite") }

    init() throws {
        try FileManager.default.createDirectory(
            at: MeetingStore.preMigrationBackupDirectory(for: databaseURL), withIntermediateDirectories: true)
    }

    func remove() { try? FileManager.default.removeItem(at: root) }

    /// Before the first open: a table on the second page, which only the whole-file check reads.
    func damage() throws {
        try write("CREATE TABLE damaged (value TEXT)", to: databaseURL)
        let file = try FileHandle(forWritingTo: databaseURL)
        try file.seek(toOffset: 4_096)
        try file.write(contentsOf: Data(repeating: 0xFF, count: 512))
        try file.close()
    }

    func addBackup(daysOld: Double, holding meetings: [MeetingID] = []) throws {
        let stamp = MeetingStore.preMigrationBackupStampFormatter()
            .string(from: Date().addingTimeInterval(-daysOld * 86_400))
        let rows = meetings.map { "INSERT INTO meeting VALUES ('\($0.rawValue.uuidString)');" }.joined()
        try write(
            "CREATE TABLE meeting (id TEXT PRIMARY KEY);" + rows,
            to: MeetingStore.preMigrationBackupDirectory(for: databaseURL)
                .appendingPathComponent("portavoz-v0074-\(stamp)-AAAAAAAA.sqlite"))
    }

    private func write(_ sql: String, to url: URL) throws {
        let queue = try DatabaseQueue(path: url.path)
        try queue.write { try $0.execute(sql: sql) }
        try queue.close()
    }
}

private actor StubBackupStore: PreMigrationBackupStore {
    private var listings: [[PreMigrationBackup]?]
    private let deletionSucceeds: Bool
    private let expiry: PreMigrationBackupRemoval
    private let health: LibraryHealth
    private(set) var expiryAttempts = 0
    private var firstListing: (started: XCTestExpectation, gate: AsyncStream<Void>)?
    private var firstExpiry: (started: XCTestExpectation, gate: AsyncStream<Void>)?

    /// A `nil` listing is a folder that cannot be read.
    init(
        listings: [[PreMigrationBackup]?],
        deletionSucceeds: Bool = true,
        expiry: PreMigrationBackupRemoval = .finished,
        health: LibraryHealth = .sound,
        firstListing: (started: XCTestExpectation, gate: AsyncStream<Void>)? = nil,
        firstExpiry: (started: XCTestExpectation, gate: AsyncStream<Void>)? = nil
    ) {
        self.listings = listings
        self.deletionSucceeds = deletionSucceeds
        self.expiry = expiry
        self.health = health
        self.firstListing = firstListing
        self.firstExpiry = firstExpiry
    }

    func preMigrationBackups() async throws -> [PreMigrationBackup] {
        let listing = listings.removeFirst()
        if let held = firstListing {
            firstListing = nil
            held.started.fulfill()
            for await _ in held.gate {}
        }
        guard let listing else { throw CocoaError(.fileReadNoPermission) }
        return listing
    }

    func deletePreMigrationBackups() async -> Bool { deletionSucceeds }

    func checkLibraryHealth() async -> LibraryHealth { health }

    func deleteExpiredPreMigrationBackups() async -> PreMigrationBackupRemoval {
        expiryAttempts += 1
        guard let held = firstExpiry else { return expiry }
        firstExpiry = nil
        held.started.fulfill()
        for await _ in held.gate {}
        return expiry
    }
}
