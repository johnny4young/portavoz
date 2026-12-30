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
            listings: [[], []], expirySucceeds: false, firstExpiry: (expiring, gate.stream))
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
        let store = StubBackupStore(listings: [[backup], [backup]], expirySucceeds: false)
        let model = DatabaseBackupsModel(store: store)

        await model.refresh()
        await model.refresh()

        XCTAssertTrue(model.removalFailed)
        let attempts = await store.expiryAttempts
        XCTAssertEqual(attempts, 1)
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
        try Data("backup".utf8).write(
            to: folder.appendingPathComponent("portavoz-v0074-\(stamp)-AAAAAAAA.sqlite"))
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

        do {
            try await services.purgeMeeting(meetingID: manual.id)
            XCTFail("a backup that remains must not look like a complete deletion")
        } catch let error as AudioImportQueueError {
            XCTAssertEqual(error, .preMigrationBackupsRemain)
        }
        XCTAssertFalse(services.databaseBackups.removalFailed)

        await services.purgeExpiredTrash()

        XCTAssertTrue(services.databaseBackups.removalFailed)
        let left = try await services.store.meetings(includeDeleted: true)
        XCTAssertTrue(left.isEmpty)
    }
}

private actor StubBackupStore: PreMigrationBackupStore {
    private var listings: [[PreMigrationBackup]?]
    private let deletionSucceeds: Bool
    private let expirySucceeds: Bool
    private(set) var expiryAttempts = 0
    private var firstListing: (started: XCTestExpectation, gate: AsyncStream<Void>)?
    private var firstExpiry: (started: XCTestExpectation, gate: AsyncStream<Void>)?

    /// A `nil` listing is a folder that cannot be read.
    init(
        listings: [[PreMigrationBackup]?],
        deletionSucceeds: Bool = true,
        expirySucceeds: Bool = true,
        firstListing: (started: XCTestExpectation, gate: AsyncStream<Void>)? = nil,
        firstExpiry: (started: XCTestExpectation, gate: AsyncStream<Void>)? = nil
    ) {
        self.listings = listings
        self.deletionSucceeds = deletionSucceeds
        self.expirySucceeds = expirySucceeds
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

    func deleteExpiredPreMigrationBackups() async -> Bool {
        expiryAttempts += 1
        guard let held = firstExpiry else { return expirySucceeds }
        firstExpiry = nil
        held.started.fulfill()
        for await _ in held.gate {}
        return expirySucceeds
    }
}
