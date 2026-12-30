import ApplicationKit
import Foundation
import PortavozCore
import StorageKit
import XCTest

final class MeetingPurgeUseCaseTests: XCTestCase {
    func testPurgeDelegatesAudioAndStorageRemoval() async throws {
        let meetingID = MeetingID()
        let trace = PurgeOperationTrace()
        let store = MeetingPurgeStoreSpy(candidates: [.init(meetingID: meetingID, audioDirectory: "Audio/meeting",
                                                          deletedAt: Date())], trace: trace)
        let files = MeetingAudioFilesSpy(trace: trace)

        let result = try await PurgeMeeting(store: store, audioFiles: files)(
            PurgeMeetingRequest(
                meetingID: meetingID))

        let recordedPaths = await files.recordedPaths()
        let recordedPurges = await store.recordedPurges()
        let operations = await trace.recordedOperations()
        XCTAssertTrue(result.audioRemovalSucceeded)
        XCTAssertEqual(recordedPaths, ["Audio/meeting"])
        XCTAssertEqual(recordedPurges, [meetingID])
        XCTAssertEqual(operations, [.audio, .storage, .backups])
    }

    func testBackupsStayWhenNothingWasPurgedAndAFailedRemovalIsReported() async throws {
        let now = Date()
        let purged = MeetingPurgeCandidate(meetingID: MeetingID(), audioDirectory: nil, deletedAt: now)
        let locked = MeetingPurgeCandidate(meetingID: MeetingID(), audioDirectory: "Audio/locked", deletedAt: now)
        let broken = MeetingPurgeCandidate(meetingID: MeetingID(), audioDirectory: nil, deletedAt: now)
        let files = MeetingAudioFilesSpy(failingPaths: ["Audio/locked"])

        func expire(_ candidates: [MeetingPurgeCandidate]) async throws -> (removal: PreMigrationBackupRemoval, removals: Int) {
            let trace = PurgeOperationTrace()
            let store = MeetingPurgeStoreSpy(
                candidates: candidates, failingIDs: [broken.meetingID], trace: trace, backupsRemain: true)
            let result = try await PurgeExpiredTrash(store: store, audioFiles: files)(now.addingTimeInterval(1))
            let removals = await trace.recordedOperations().count { $0 == .backups }
            return (result.backupRemoval, removals)
        }

        let untouched = try await expire([locked, broken])
        XCTAssertEqual(untouched.removal, .finished)
        XCTAssertEqual(untouched.removals, 0)
        let another = MeetingPurgeCandidate(meetingID: MeetingID(), audioDirectory: nil, deletedAt: now)
        let remaining = try await expire([purged, locked, broken, another])
        XCTAssertEqual(remaining.removal, .keptDamagedLibrary)
        XCTAssertEqual(remaining.removals, 1)
    }

    func testPurgeKeepsTheRowWhenAudioRemovalFailsAndPropagatesStorageFailure() async throws {
        let audioFailureID = MeetingID()
        let audioFailureStore = MeetingPurgeStoreSpy(candidates: [
            .init(meetingID: audioFailureID, audioDirectory: "Audio/unreadable", deletedAt: Date())
        ])
        let failingFiles = MeetingAudioFilesSpy(failingPaths: ["Audio/unreadable"])

        let result = try await PurgeMeeting(
            store: audioFailureStore, audioFiles: failingFiles)(
                PurgeMeetingRequest(
                    meetingID: audioFailureID))

        let audioFailurePurges = await audioFailureStore.recordedPurges()
        XCTAssertFalse(result.audioRemovalSucceeded)
        XCTAssertEqual(audioFailurePurges, [], "audio that could not be removed keeps its tombstone")

        let storageFailureID = MeetingID()
        let failingStore = MeetingPurgeStoreSpy(candidates: [
            .init(meetingID: storageFailureID, audioDirectory: "Audio/removed-first", deletedAt: Date())
        ], failingIDs: [storageFailureID])
        let successfulFiles = MeetingAudioFilesSpy()
        do {
            _ = try await PurgeMeeting(store: failingStore, audioFiles: successfulFiles)(
                PurgeMeetingRequest(
                    meetingID: storageFailureID))
            XCTFail("storage purge failures must propagate")
        } catch is MeetingPurgeStoreSpy.Failure {
            // Expected: the presentation layer retains its best-effort policy.
        }
        let storageFailurePaths = await successfulFiles.recordedPaths()
        XCTAssertEqual(storageFailurePaths, ["Audio/removed-first"])
    }

    func testExpiredPurgeUsesStrictCutoffAndContinuesAfterOneFailure() async throws {
        let cutoff = Date(timeIntervalSince1970: 10_000)
        let first = MeetingPurgeCandidate(
            meetingID: MeetingID(), audioDirectory: "Audio/first",
            deletedAt: cutoff.addingTimeInterval(-2))
        let boundary = MeetingPurgeCandidate(
            meetingID: MeetingID(), audioDirectory: "Audio/boundary",
            deletedAt: cutoff)
        let second = MeetingPurgeCandidate(
            meetingID: MeetingID(), audioDirectory: nil,
            deletedAt: cutoff.addingTimeInterval(-1))
        let store = MeetingPurgeStoreSpy(
            candidates: [boundary, first, second], failingIDs: [first.meetingID])
        let files = MeetingAudioFilesSpy()

        let result = try await PurgeExpiredTrash(store: store, audioFiles: files)(cutoff)

        let recordedPurges = await store.recordedPurges()
        let recordedPaths = await files.recordedPaths()
        XCTAssertEqual(result.attempted, 2)
        XCTAssertEqual(recordedPurges, [first.meetingID, second.meetingID])
        XCTAssertEqual(recordedPaths, ["Audio/first"])
    }

    func testPurgeRemovesRealAggregateAndScratchAudio() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("portavoz-purge-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let relativePath = "Audio/meeting"
        let audioDirectory = root.appendingPathComponent(relativePath)
        try FileManager.default.createDirectory(
            at: audioDirectory, withIntermediateDirectories: true)
        try Data("audio".utf8).write(to: audioDirectory.appendingPathComponent("system.caf"))

        let store = try MeetingStore.inMemory()
        let meeting = Meeting(
            title: "Expired", startedAt: Date(), audioDirectory: relativePath)
        try await store.save(meeting)
        try await store.delete(meeting.id)

        let result = try await PurgeMeeting(
            store: store, audioFiles: RootedMeetingAudioFiles(root: root))(
                PurgeMeetingRequest(
                    meetingID: meeting.id))

        let allMeetings = try await store.meetings(includeDeleted: true)
        XCTAssertTrue(result.audioRemovalSucceeded)
        XCTAssertTrue(allMeetings.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: audioDirectory.path))
    }
}

private actor MeetingPurgeStoreSpy: MeetingPurgeStore {
    struct Failure: Error {}

    private let candidates: [MeetingPurgeCandidate]
    private let failingIDs: Set<MeetingID>
    private let trace: PurgeOperationTrace?
    private let backupsRemain: Bool
    private var purgedIDs: [MeetingID] = []

    init(
        candidates: [MeetingPurgeCandidate] = [],
        failingIDs: Set<MeetingID> = [],
        trace: PurgeOperationTrace? = nil,
        backupsRemain: Bool = false
    ) {
        self.candidates = candidates
        self.failingIDs = failingIDs
        self.trace = trace
        self.backupsRemain = backupsRemain
    }

    func purge(_ id: MeetingID) async throws {
        await trace?.record(.storage)
        purgedIDs.append(id)
        if failingIDs.contains(id) { throw Failure() }
    }

    func meetingPurgeCandidate(_ id: MeetingID) -> MeetingPurgeCandidate? {
        candidates.first { $0.meetingID == id }
    }

    func meetingPurgeCandidates() -> [MeetingPurgeCandidate] {
        candidates
    }

    func deletePreMigrationBackups(afterPurging id: MeetingID) async -> PreMigrationBackupRemoval {
        await trace?.record(.backups)
        return backupsRemain ? .keptDamagedLibrary : .finished
    }

    func recordedPurges() -> [MeetingID] {
        purgedIDs
    }
}

private actor MeetingAudioFilesSpy: MeetingAudioFiles {
    struct Failure: Error {}

    private let failingPaths: Set<String>
    private let trace: PurgeOperationTrace?
    private var paths: [String] = []

    init(
        failingPaths: Set<String> = [],
        trace: PurgeOperationTrace? = nil
    ) {
        self.failingPaths = failingPaths
        self.trace = trace
    }

    func removeAudioDirectory(_ relativePath: String) async throws {
        await trace?.record(.audio)
        paths.append(relativePath)
        if failingPaths.contains(relativePath) { throw Failure() }
    }

    func recordedPaths() -> [String] {
        paths
    }
}

private actor PurgeOperationTrace {
    enum Operation: Equatable, Sendable {
        case audio
        case storage
        case backups
    }

    private var operations: [Operation] = []

    func record(_ operation: Operation) {
        operations.append(operation)
    }

    func recordedOperations() -> [Operation] {
        operations
    }
}

private struct RootedMeetingAudioFiles: MeetingAudioFiles {
    let root: URL

    func removeAudioDirectory(_ relativePath: String) throws {
        try FileManager.default.removeItem(at: root.appendingPathComponent(relativePath))
    }
}
