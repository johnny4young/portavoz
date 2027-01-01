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
        XCTAssertEqual(result.outcome, .purged)
        XCTAssertTrue(result.audioRemovalSucceeded)
        XCTAssertEqual(recordedPaths, ["Audio/meeting"])
        XCTAssertEqual(recordedPurges, [meetingID])
        XCTAssertEqual(operations, [.audio, .storage, .backups])
    }

    func testPurgeReturnsRootUnavailableAndDefersOnlyWhenAllowed() async throws {
        let meetingID = MeetingID()
        let store = MeetingPurgeStoreSpy(candidates: [
            .init(
                meetingID: meetingID,
                audioDirectory: "Audio/primary",
                heldAudioDirectories: ["Audio/held", "Audio/default-ok"],
                deletedAt: Date())
        ])
        let files = MeetingAudioFilesSpy(
            errorByPath: [
                "Audio/held": AudioDirectoryRemovalError.rootUnavailable("/Volumes/Backup"),
                "Audio/primary": AudioDirectoryRemovalError.rootUnavailable("/Volumes/Backup")
            ])

        let refused = try await PurgeMeeting(store: store, audioFiles: files)(
            PurgeMeetingRequest(meetingID: meetingID))
        XCTAssertEqual(refused.outcome, .audioRootUnavailable(path: "/Volumes/Backup"))
        XCTAssertFalse(refused.audioRemovalSucceeded)
        let purgesAfterRefusal = await store.recordedPurges()
        XCTAssertEqual(purgesAfterRefusal, [])

        let deferredResult = try await PurgeMeeting(store: store, audioFiles: files)(
            PurgeMeetingRequest(meetingID: meetingID, allowTextOnlyWhenRootUnavailable: true))
        XCTAssertEqual(
            deferredResult.outcome,
            .purgedTextOnly(deferredDirectories: 2, unavailableRootPath: "/Volumes/Backup"))
        XCTAssertTrue(deferredResult.audioRemovalSucceeded)
        let recordedDeferred = await store.recordedDeferred()
        XCTAssertEqual(recordedDeferred, [["Audio/held", "Audio/primary"]])
    }

    func testPurgeRefusesTextOnlyWhenAnyDirectoryHasNonRootError() async throws {
        let meetingID = MeetingID()
        let store = MeetingPurgeStoreSpy(candidates: [
            .init(
                meetingID: meetingID,
                audioDirectory: "Audio/symlink",
                heldAudioDirectories: ["Audio/missing"],
                deletedAt: Date())
        ])
        let files = MeetingAudioFilesSpy(
            errorByPath: [
                "Audio/missing": AudioDirectoryRemovalError.rootUnavailable("/Volumes/Backup"),
                "Audio/symlink": AudioDirectoryRemovalError.symlinkRejected("/Volumes/Backup/Audio/symlink")
            ])

        let result = try await PurgeMeeting(store: store, audioFiles: files)(
            PurgeMeetingRequest(meetingID: meetingID, allowTextOnlyWhenRootUnavailable: true))
        XCTAssertEqual(result.outcome, .audioRemovalFailed)
        XCTAssertFalse(result.audioRemovalSucceeded)
        let purges = await store.recordedPurges()
        XCTAssertEqual(purges, [])
    }

    func testPurgeReturnsPurgedWithZeroDeferredWhenDriveReconnectsBeforeConfirm() async throws {
        let meetingID = MeetingID()
        let store = MeetingPurgeStoreSpy(candidates: [
            .init(meetingID: meetingID, audioDirectory: "Audio/reconnected", deletedAt: Date())
        ])
        let files = MeetingAudioFilesSpy()

        let result = try await PurgeMeeting(store: store, audioFiles: files)(
            PurgeMeetingRequest(meetingID: meetingID, allowTextOnlyWhenRootUnavailable: true))
        XCTAssertEqual(result.outcome, .purged)
        let recordedDeferred = await store.recordedDeferred()
        XCTAssertEqual(recordedDeferred, [[]])
    }

    func testExpiredPurgeReportsAccurateCountsAndContinuesAfterThrownError() async throws {
        let cutoff = Date(timeIntervalSince1970: 10_000)
        let purged = MeetingPurgeCandidate(
            meetingID: MeetingID(), audioDirectory: "Audio/default", deletedAt: cutoff.addingTimeInterval(-3))
        let blocked = MeetingPurgeCandidate(
            meetingID: MeetingID(), audioDirectory: "Audio/missing", deletedAt: cutoff.addingTimeInterval(-2))
        let thrown = MeetingPurgeCandidate(
            meetingID: MeetingID(), audioDirectory: nil, deletedAt: cutoff.addingTimeInterval(-1))
        let store = MeetingPurgeStoreSpy(
            candidates: [purged, blocked, thrown], failingIDs: [thrown.meetingID])
        let files = MeetingAudioFilesSpy(
            errorByPath: ["Audio/missing": AudioDirectoryRemovalError.rootUnavailable("/Volumes/External")])

        let result = try await PurgeExpiredTrash(store: store, audioFiles: files)(cutoff)
        XCTAssertEqual(result.attempted, 3)
        XCTAssertEqual(result.purgedCount, 1)
        XCTAssertEqual(result.blockedByUnavailableRootCount, 1)
        XCTAssertEqual(result.unavailableRootPath, "/Volumes/External")
        XCTAssertEqual(result.failedCount, 1)
    }

    func testDrainKeepsPendingRowWhenDriveDisconnectsMidRemoval() async throws {
        let pendingStore = PendingAudioRemovalStoreSpy(
            pending: ["Audio/mid-disconnect"], referenced: [])
        let availability = RootAvailabilitySpy(sequence: [nil, nil, nil, "/Volumes/External"])
        let files = MeetingAudioFilesSpy()

        let result = try await DrainPendingAudioRemovals(
            store: pendingStore,
            audioFiles: files,
            availability: availability,
            storageMutex: RecordingStorageOperationMutex()
        ).execute(())

        XCTAssertEqual(result.removedCount, 0)
        XCTAssertEqual(result.unavailableRootPath, "/Volumes/External")
        let recordedPaths = await files.recordedPaths()
        XCTAssertEqual(recordedPaths, ["Audio/mid-disconnect"])
        let removedRows = await pendingStore.removedRows()
        XCTAssertEqual(removedRows, [])
    }

    func testDrainSkipsCaseInsensitiveAndAncestorReferencedDirectories() async throws {
        let pendingStore = PendingAudioRemovalStoreSpy(
            pending: ["Audio/abc-123", "Audio/def-456"],
            referenced: ["Audio/ABC-123", "Audio/def-456/Imports/sub"])
        let availability = RootAvailabilitySpy(sequence: [nil])
        let files = MeetingAudioFilesSpy()

        let result = try await DrainPendingAudioRemovals(
            store: pendingStore,
            audioFiles: files,
            availability: availability,
            storageMutex: RecordingStorageOperationMutex()
        ).execute(())

        XCTAssertEqual(result.removedCount, 0)
        XCTAssertEqual(result.skippedReferencedCount, 2)
        let recordedPaths = await files.recordedPaths()
        XCTAssertEqual(recordedPaths, [])
    }

    func testTrashDriveStatusCountsExpiredMergedMeetingWhoseHeldFolderIsMissing() async throws {
        let cutoff = Date(timeIntervalSince1970: 10_000)
        let mergedID = MeetingID()
        let fallbackID = MeetingID()
        let recentID = MeetingID()
        let store = MeetingPurgeStoreSpy(candidates: [
            .init(
                meetingID: mergedID,
                audioDirectory: "Audio/reachable",
                heldAudioDirectories: ["Audio/held-missing"],
                deletedAt: cutoff.addingTimeInterval(-10)),
            .init(
                meetingID: fallbackID,
                audioDirectory: "Audio/reachable",
                deletedAt: cutoff.addingTimeInterval(-10)),
            .init(
                meetingID: recentID,
                audioDirectory: "Audio/held-missing",
                deletedAt: cutoff.addingTimeInterval(10))
        ])
        let availability = RootAvailabilitySpy(
            sequence: ["/Volumes/Backup"],
            reachable: ["Audio/reachable"])

        let status = try await TrashDriveStatus.load(
            cutoff: cutoff,
            store: store,
            availability: availability)
        XCTAssertEqual(status.waitingForDriveCount, 1)
        XCTAssertEqual(status.unavailableRootPath, "/Volumes/Backup")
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
    private var deferredBatches: [[String]] = []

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
        _ = try await purge(id, deferringAudioDirectories: [])
    }

    func purge(_ id: MeetingID, deferringAudioDirectories: [String]) async throws -> Bool {
        await trace?.record(.storage)
        purgedIDs.append(id)
        deferredBatches.append(deferringAudioDirectories)
        if failingIDs.contains(id) { throw Failure() }
        return true
    }

    func meetingPurgeCandidate(_ id: MeetingID) -> MeetingPurgeCandidate? {
        candidates.first { $0.meetingID == id }
    }

    func meetingPurgeCandidates() -> [MeetingPurgeCandidate] {
        // Mirror MeetingStore.meetingPurgeCandidates() which omits held directories.
        candidates.map {
            MeetingPurgeCandidate(
                meetingID: $0.meetingID,
                audioDirectory: $0.audioDirectory,
                deletedAt: $0.deletedAt)
        }
    }

    func deletePreMigrationBackups(afterPurging id: MeetingID) async -> PreMigrationBackupRemoval {
        await trace?.record(.backups)
        return backupsRemain ? .keptDamagedLibrary : .finished
    }

    func recordedPurges() -> [MeetingID] {
        purgedIDs
    }

    func recordedDeferred() -> [[String]] {
        deferredBatches
    }
}

private actor MeetingAudioFilesSpy: MeetingAudioFiles {
    struct Failure: Error {}

    private let failingPaths: Set<String>
    private let errorByPath: [String: any Error]
    private let trace: PurgeOperationTrace?
    private var paths: [String] = []

    init(
        failingPaths: Set<String> = [],
        errorByPath: [String: any Error] = [:],
        trace: PurgeOperationTrace? = nil
    ) {
        self.failingPaths = failingPaths
        self.errorByPath = errorByPath
        self.trace = trace
    }

    func removeAudioDirectory(_ relativePath: String) async throws {
        await trace?.record(.audio)
        paths.append(relativePath)
        if let error = errorByPath[relativePath] { throw error }
        if failingPaths.contains(relativePath) { throw Failure() }
    }

    func recordedPaths() -> [String] {
        paths
    }
}

private actor PendingAudioRemovalStoreSpy: PendingAudioRemovalStore {
    private var pending: [String]
    private let referenced: Set<String>
    private var removed: [String] = []

    init(pending: [String], referenced: Set<String>) {
        self.pending = pending
        self.referenced = referenced
    }

    func pendingAudioRemovals() -> [String] { pending }
    func referencedAudioDirectories() -> Set<String> { referenced }
    func removePendingAudioRemoval(_ relativeDirectory: String) {
        removed.append(relativeDirectory)
        pending.removeAll { $0 == relativeDirectory }
    }
    func removedRows() -> [String] { removed }
}

private actor RootAvailabilitySpy: RecordingRootAvailability {
    private let sequence: [String?]
    private let reachable: Set<String>
    private var index = 0

    init(sequence: [String?], reachable: Set<String> = []) {
        self.sequence = sequence
        self.reachable = reachable
    }

    func unavailableConfiguredRootPath() -> String? {
        guard !sequence.isEmpty else { return nil }
        let value = sequence[min(index, sequence.count - 1)]
        index += 1
        return value
    }

    func hasReachableAudioDirectory(_ relativePath: String) -> Bool {
        reachable.contains(relativePath)
    }

    func validateAudioDirectoryRemoval(_ relativePath: String) throws {
        if !reachable.contains(relativePath), let unavailable = sequence.first ?? nil {
            throw AudioDirectoryRemovalError.rootUnavailable(unavailable)
        }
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
