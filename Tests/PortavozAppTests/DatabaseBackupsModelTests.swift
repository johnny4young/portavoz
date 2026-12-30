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

private actor StubBackupStore: PreMigrationBackupStore {
    private var listings: [[PreMigrationBackup]?]
    private let deletionSucceeds: Bool
    private let expiry: PreMigrationBackupRemoval
    private(set) var expiryAttempts = 0
    private var firstListing: (started: XCTestExpectation, gate: AsyncStream<Void>)?
    private var firstExpiry: (started: XCTestExpectation, gate: AsyncStream<Void>)?

    /// A `nil` listing is a folder that cannot be read.
    init(
        listings: [[PreMigrationBackup]?],
        deletionSucceeds: Bool = true,
        expiry: PreMigrationBackupRemoval = .finished,
        firstListing: (started: XCTestExpectation, gate: AsyncStream<Void>)? = nil,
        firstExpiry: (started: XCTestExpectation, gate: AsyncStream<Void>)? = nil
    ) {
        self.listings = listings
        self.deletionSucceeds = deletionSucceeds
        self.expiry = expiry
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

    func deleteExpiredPreMigrationBackups() async -> PreMigrationBackupRemoval {
        expiryAttempts += 1
        guard let held = firstExpiry else { return expiry }
        firstExpiry = nil
        held.started.fulfill()
        for await _ in held.gate {}
        return expiry
    }
}
