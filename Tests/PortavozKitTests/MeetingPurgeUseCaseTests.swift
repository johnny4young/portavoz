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
        XCTAssertTrue(result.preMigrationBackupRemovalSucceeded)
        XCTAssertEqual(result.failedPreMigrationBackupCount, 0)
        XCTAssertEqual(recordedPaths, ["Audio/meeting"])
        XCTAssertEqual(recordedPurges, [meetingID])
        XCTAssertEqual(operations, [.audio, .storage, .preMigrationBackups])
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
        let backupDeleteCalls = await store.backupDeleteCallCount()
        XCTAssertEqual(result.attempted, 2)
        XCTAssertTrue(result.preMigrationBackupRemovalSucceeded)
        XCTAssertEqual(recordedPurges, [first.meetingID, second.meetingID])
        XCTAssertEqual(recordedPaths, ["Audio/first"])
        XCTAssertEqual(backupDeleteCalls, 1)
    }

    func testPurgeReportsFailedPreMigrationBackupRemoval() async throws {
        let meetingID = MeetingID()
        let store = MeetingPurgeStoreSpy(
            candidates: [.init(meetingID: meetingID, audioDirectory: nil, deletedAt: Date())],
            backupDeletionResult: PreMigrationBackupDeletionResult(removedCount: 1, failedCount: 2))
        let files = MeetingAudioFilesSpy()

        let result = try await PurgeMeeting(store: store, audioFiles: files)(
            PurgeMeetingRequest(meetingID: meetingID))

        XCTAssertTrue(result.audioRemovalSucceeded)
        XCTAssertFalse(result.preMigrationBackupRemovalSucceeded)
        XCTAssertEqual(result.failedPreMigrationBackupCount, 2)
    }

    func testPurgeDoesNotDeletePreMigrationBackupsWhenAudioFailsOrCandidateMissing() async throws {
        let failingID = MeetingID()
        let failingStore = MeetingPurgeStoreSpy(candidates: [
            .init(meetingID: failingID, audioDirectory: "Audio/locked", deletedAt: Date())
        ])
        let failingFiles = MeetingAudioFilesSpy(failingPaths: ["Audio/locked"])

        let failedResult = try await PurgeMeeting(store: failingStore, audioFiles: failingFiles)(
            PurgeMeetingRequest(meetingID: failingID))
        XCTAssertFalse(failedResult.audioRemovalSucceeded)
        let failedCalls = await failingStore.backupDeleteCallCount()
        XCTAssertEqual(failedCalls, 0)

        let missingStore = MeetingPurgeStoreSpy(candidates: [])
        let missingResult = try await PurgeMeeting(store: missingStore, audioFiles: MeetingAudioFilesSpy())(
            PurgeMeetingRequest(meetingID: MeetingID()))
        XCTAssertTrue(missingResult.audioRemovalSucceeded)
        XCTAssertTrue(missingResult.preMigrationBackupRemovalSucceeded)
        let missingCalls = await missingStore.backupDeleteCallCount()
        XCTAssertEqual(missingCalls, 0)
    }

    func testExpiredTrashPurgeDeletesPreMigrationBackupsOnceAndReportsFailure() async throws {
        let cutoff = Date(timeIntervalSince1970: 10_000)
        let first = MeetingPurgeCandidate(
            meetingID: MeetingID(), audioDirectory: nil, deletedAt: cutoff.addingTimeInterval(-10))
        let second = MeetingPurgeCandidate(
            meetingID: MeetingID(), audioDirectory: nil, deletedAt: cutoff.addingTimeInterval(-5))
        let store = MeetingPurgeStoreSpy(
            candidates: [first, second],
            backupDeletionResult: PreMigrationBackupDeletionResult(removedCount: 0, failedCount: 3))
        let files = MeetingAudioFilesSpy()

        let result = try await PurgeExpiredTrash(store: store, audioFiles: files)(cutoff)

        let backupDeleteCalls = await store.backupDeleteCallCount()
        XCTAssertEqual(result.attempted, 2)
        XCTAssertFalse(result.preMigrationBackupRemovalSucceeded)
        XCTAssertEqual(result.failedPreMigrationBackupCount, 3)
        XCTAssertEqual(backupDeleteCalls, 1)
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
    private let backupDeletionResult: PreMigrationBackupDeletionResult
    private var purgedIDs: [MeetingID] = []
    private var backupDeleteCalls = 0

    init(
        candidates: [MeetingPurgeCandidate] = [],
        failingIDs: Set<MeetingID> = [],
        trace: PurgeOperationTrace? = nil,
        backupDeletionResult: PreMigrationBackupDeletionResult = .none
    ) {
        self.candidates = candidates
        self.failingIDs = failingIDs
        self.trace = trace
        self.backupDeletionResult = backupDeletionResult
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

    func deletePreMigrationBackups() async -> PreMigrationBackupDeletionResult {
        await trace?.record(.preMigrationBackups)
        backupDeleteCalls += 1
        return backupDeletionResult
    }

    func recordedPurges() -> [MeetingID] {
        purgedIDs
    }

    func backupDeleteCallCount() -> Int {
        backupDeleteCalls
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
        case preMigrationBackups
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
