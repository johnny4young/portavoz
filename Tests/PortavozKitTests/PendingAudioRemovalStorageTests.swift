import ApplicationKit
import Foundation
import GRDB
import PortavozCore
import XCTest

@testable import StorageKit

final class PendingAudioRemovalStorageTests: XCTestCase {
    func testSchemaV76CreatesContentFreePendingAudioRemovalTable() async throws {
        let store = try MeetingStore.inMemory()
        XCTAssertEqual(StorageSchema.version, 76)

        let columns = try await store.database.read { db in
            try db.columns(in: "pendingAudioRemoval").map(\.name)
        }
        XCTAssertEqual(Set(columns), ["relativeDirectory", "requestedAt"])
    }

    func testPurgeDeferringAudioDirectoriesDeletesHoldsAndMeetingAtomically() async throws {
        let store = try MeetingStore.inMemory()
        let meeting = Meeting(title: "Merged", startedAt: Date(), audioDirectory: "Audio/primary")
        try await store.save(meeting)
        try await store.delete(meeting.id, at: Date().addingTimeInterval(-35 * 86_400))
        try await store.database.write { db in
            try db.execute(
                sql: "INSERT INTO audioDirectoryHold (relativeDirectory, meetingID, expiresAt) VALUES (?, ?, ?)",
                arguments: ["Audio/held-part", meeting.id.rawValue.uuidString, Date().addingTimeInterval(3_600)])
        }

        let purged = try await store.purge(
            meeting.id,
            deferringAudioDirectories: ["Audio/held-part", "Audio/primary", "Audio/primary"])
        XCTAssertTrue(purged)

        let remainingMeetings = try await store.meetings(includeDeleted: true)
        let holds = try await store.heldAudioDirectories(for: meeting.id)
        let pending = try await store.pendingAudioRemovals()
        let count = try await store.pendingAudioRemovalCount()
        XCTAssertTrue(remainingMeetings.isEmpty)
        XCTAssertTrue(holds.isEmpty)
        XCTAssertEqual(Set(pending), ["Audio/held-part", "Audio/primary"])
        XCTAssertEqual(count, 2)
    }

    func testPurgeDeferringAudioDirectoriesRefusesLiveMeeting() async throws {
        let store = try MeetingStore.inMemory()
        let live = Meeting(title: "Live", startedAt: Date(), audioDirectory: "Audio/live")
        try await store.save(live)
        try await store.database.write { db in
            try db.execute(
                sql: "INSERT INTO audioDirectoryHold (relativeDirectory, meetingID, expiresAt) VALUES (?, ?, ?)",
                arguments: ["Audio/live-hold", live.id.rawValue.uuidString, Date().addingTimeInterval(3_600)])
        }

        let purged = try await store.purge(
            live.id,
            deferringAudioDirectories: ["Audio/live-hold", "Audio/live"])
        XCTAssertFalse(purged)
        let liveMeetings = try await store.meetings()
        let liveHolds = try await store.heldAudioDirectories(for: live.id)
        let pendingCount = try await store.pendingAudioRemovalCount()
        XCTAssertEqual(liveMeetings.count, 1)
        XCTAssertEqual(liveHolds, ["Audio/live-hold"])
        XCTAssertEqual(pendingCount, 0)
    }

    func testPurgeWithDuplicatePendingRowStillReportsMeetingDeleted() async throws {
        let store = try MeetingStore.inMemory()
        let meeting = Meeting(title: "DuplicatePending", startedAt: Date(), audioDirectory: "Audio/dup")
        try await store.save(meeting)
        try await store.delete(meeting.id)
        try await store.database.write { db in
            try db.execute(
                sql: "INSERT INTO pendingAudioRemoval (relativeDirectory, requestedAt) VALUES (?, ?)",
                arguments: ["Audio/dup", Date().addingTimeInterval(-600)])
        }

        let purged = try await store.purge(meeting.id, deferringAudioDirectories: ["Audio/dup"])
        XCTAssertTrue(purged)
        let remainingMeetings = try await store.meetings(includeDeleted: true)
        XCTAssertTrue(remainingMeetings.isEmpty)
        let pendingRows = try await store.pendingAudioRemovals()
        XCTAssertEqual(pendingRows, ["Audio/dup"])
    }

    func testDrainSkipsReferencedPathAndKeepsSymlinkPendingAndRemovesUnreferencedOnReconnect() async throws {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("portavoz-pending-drain-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: base) }
        let defaultRoot = base.appendingPathComponent("default", isDirectory: true)
        let customRoot = base.appendingPathComponent("custom", isDirectory: true)
        let marker = base.appendingPathComponent("root-marker.txt")
        let targetDir = base.appendingPathComponent("outside", isDirectory: true)
        try FileManager.default.createDirectory(at: defaultRoot, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: customRoot, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: targetDir, withIntermediateDirectories: true)
        let location = RecordingsLocation(defaultRoot: defaultRoot, markerURL: marker)
        try location.setRoot(customRoot)

        let unreferencedPrimary = customRoot.appendingPathComponent("Audio/primary", isDirectory: true)
        let unreferencedHeld = customRoot.appendingPathComponent("Audio/held", isDirectory: true)
        let referenced = customRoot.appendingPathComponent("Audio/referenced", isDirectory: true)
        let symlinkParent = customRoot.appendingPathComponent("Audio/sym", isDirectory: true)
        for dir in [unreferencedPrimary, unreferencedHeld, referenced] {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try Data("caf".utf8).write(to: dir.appendingPathComponent("system.caf"))
        }
        try FileManager.default.createDirectory(
            at: symlinkParent.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: symlinkParent, withDestinationURL: targetDir)

        let store = try MeetingStore.inMemory()
        let liveMeeting = Meeting(title: "Live", startedAt: Date(), audioDirectory: "Audio/referenced")
        try await store.save(liveMeeting)
        let merged = Meeting(title: "Merged", startedAt: Date(), audioDirectory: "Audio/primary")
        try await store.save(merged)
        try await store.delete(merged.id)
        try await store.database.write { db in
            try db.execute(
                sql: "INSERT INTO audioDirectoryHold (relativeDirectory, meetingID, expiresAt) VALUES (?, ?, ?)",
                arguments: ["Audio/held", merged.id.rawValue.uuidString, Date().addingTimeInterval(3_600)])
            for path in ["Audio/referenced", "Audio/sym"] {
                try db.execute(
                    sql: "INSERT INTO pendingAudioRemoval (relativeDirectory, requestedAt) VALUES (?, ?)",
                    arguments: [path, Date()])
            }
        }
        _ = try await store.purge(merged.id, deferringAudioDirectories: ["Audio/held", "Audio/primary"])

        let drain = DrainPendingAudioRemovals(
            store: store,
            audioFiles: LocationAudioFiles(location: location),
            availability: LocationAudioFiles(location: location),
            storageMutex: RecordingStorageOperationMutex())
        let result = try await drain.execute(())

        XCTAssertEqual(result.removedCount, 2)
        XCTAssertEqual(result.skippedReferencedCount, 1)
        XCTAssertEqual(result.failedCount, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: unreferencedPrimary.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: unreferencedHeld.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: referenced.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: targetDir.path))
        let remainingPending = try await store.pendingAudioRemovals()
        XCTAssertEqual(Set(remainingPending), ["Audio/referenced", "Audio/sym"])
    }

    func testPurgePreservesReachableHeldAudioWhenAnotherDirectoryIsOnMissingDrive() async throws {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("portavoz-purge-m1-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: base) }
        let defaultRoot = base.appendingPathComponent("default", isDirectory: true)
        let missingCustom = base.appendingPathComponent("unmounted-drive", isDirectory: true)
        let marker = base.appendingPathComponent("root-marker.txt")
        try FileManager.default.createDirectory(at: defaultRoot, withIntermediateDirectories: true)
        let location = RecordingsLocation(defaultRoot: defaultRoot, markerURL: marker)
        try missingCustom.path.write(to: marker, atomically: true, encoding: .utf8)

        let heldDir = defaultRoot.appendingPathComponent("Audio/held-backup", isDirectory: true)
        try FileManager.default.createDirectory(at: heldDir, withIntermediateDirectories: true)
        try Data("caf".utf8).write(to: heldDir.appendingPathComponent("mic.caf"))

        let store = try MeetingStore(databaseURL: base.appendingPathComponent("library.sqlite"))
        let merged = Meeting(title: "Merged", startedAt: Date(), audioDirectory: "Audio/on-missing-drive")
        try await store.save(merged)
        try await store.delete(merged.id)
        try await store.database.write { db in
            try db.execute(
                sql: "INSERT INTO audioDirectoryHold (relativeDirectory, meetingID, expiresAt) VALUES (?, ?, ?)",
                arguments: ["Audio/held-backup", merged.id.rawValue.uuidString, Date().addingTimeInterval(3_600)])
        }

        let files = LocationAudioFiles(location: location)
        let result = try await PurgeMeeting(store: store, audioFiles: files, availability: files)
            .execute(PurgeMeetingRequest(meetingID: merged.id, allowTextOnlyWhenRootUnavailable: false))

        XCTAssertEqual(result.outcome, .audioRootUnavailable(path: missingCustom.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: heldDir.path))
        let remaining = try await store.meetings(includeDeleted: true)
        XCTAssertEqual(remaining.map(\.id), [merged.id])
    }
}

private struct LocationAudioFiles: MeetingAudioFiles, RecordingRootAvailability {
    let location: RecordingsLocation

    func removeAudioDirectory(_ relativePath: String) throws {
        try location.removeAudioDirectory(relativePath)
    }

    func unavailableConfiguredRootPath() -> String? {
        location.unavailableConfiguredRoot()?.path
    }

    func hasReachableAudioDirectory(_ relativePath: String) -> Bool {
        location.hasReachableAudioDirectory(relativePath)
    }

    func validateAudioDirectoryRemoval(_ relativePath: String) throws {
        try location.validateAudioDirectoryRemoval(relativePath)
    }
}
