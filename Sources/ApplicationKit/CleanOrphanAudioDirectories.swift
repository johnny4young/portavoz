import Foundation
import PortavozCore
import StorageKit

/// Narrow storage port listing every referenced audio directory across live
/// meetings, trashed meetings, import inputs, and audio assets.
public protocol AudioReferencedDirectoryListing: Sendable {
    func referencedAudioDirectories() async throws -> Set<String>
}

extension MeetingStore: AudioReferencedDirectoryListing {}

/// Outer audio directory audit and Trash port for orphan cleanup.
public protocol OrphanAudioFiles: Sendable {
    func unavailableCustomRootPath() async -> String?
    func auditOrphanAudioDirectories(
        referencedDirectories: Set<String>,
        now: Date,
        graceInterval: TimeInterval
    ) async throws -> OrphanAudioAudit
    /// Tries the folder's copy in every root; one that cannot move stays in place.
    func moveAudioDirectoryToTrash(_ relativePath: String) async throws -> AudioTrashOutcome
}

public enum CleanOrphanAudioError: Error, Equatable, LocalizedError, Sendable {
    case customRootUnavailable(String)
    case recordingInProgress

    public var errorDescription: String? {
        switch self {
        case .customRootUnavailable(let path):
            "Reconnect your custom recordings folder (\(path)) before cleaning up leftover audio folders."
        case .recordingInProgress:
            "Finish the current recording before cleaning up leftover audio folders."
        }
    }
}

public struct CleanOrphanAudioRequest: Equatable, Sendable {
    /// Folders the user confirmed. The re-audit may drop some, never add any.
    public let confirmedDirectories: Set<String>
    public let now: Date
    public let graceInterval: TimeInterval

    public init(
        confirmedDirectories: Set<String>,
        now: Date = Date(),
        graceInterval: TimeInterval = RecordingsLocation.defaultOrphanGraceInterval
    ) {
        self.confirmedDirectories = confirmedDirectories
        self.now = now
        self.graceInterval = graceInterval
    }
}

/// A folder with one copy moved and another kept counts as trashed and failed.
public struct CleanOrphanAudioResult: Equatable, Sendable {
    public let trashedCount: Int
    public let trashedBytes: Int64
    public let skippedCount: Int
    public let failedCount: Int

    public init(
        trashedCount: Int = 0,
        trashedBytes: Int64 = 0,
        skippedCount: Int = 0,
        failedCount: Int = 0
    ) {
        self.trashedCount = trashedCount
        self.trashedBytes = trashedBytes
        self.skippedCount = skippedCount
        self.failedCount = failedCount
    }
}

/// Re-audits unreferenced audio directories under the shared storage mutex and
/// moves to the Trash only confirmed directories that remain unreferenced,
/// unleased, and past the grace window.
public struct CleanOrphanAudioDirectories: ApplicationUseCase {
    private let referencedDirectories: any AudioReferencedDirectoryListing
    private let files: any OrphanAudioFiles
    private let activity: (any RecordingStorageActivity)?
    private let directoryLock: MeetingAudioDirectoryLock
    private let playbackLeases: MeetingAudioPlaybackLeaseRegistry
    private let storageMutex: RecordingStorageOperationMutex

    public init(
        referencedDirectories: any AudioReferencedDirectoryListing,
        files: any OrphanAudioFiles,
        activity: (any RecordingStorageActivity)? = nil,
        directoryLock: MeetingAudioDirectoryLock = .shared,
        playbackLeases: MeetingAudioPlaybackLeaseRegistry,
        storageMutex: RecordingStorageOperationMutex
    ) {
        self.referencedDirectories = referencedDirectories
        self.files = files
        self.activity = activity
        self.directoryLock = directoryLock
        self.playbackLeases = playbackLeases
        self.storageMutex = storageMutex
    }

    public func execute(
        _ request: CleanOrphanAudioRequest
    ) async throws -> CleanOrphanAudioResult {
        if let unavailable = await files.unavailableCustomRootPath() {
            throw CleanOrphanAudioError.customRootUnavailable(unavailable)
        }
        if await activity?.recordingStorageIsBusy() == true {
            throw CleanOrphanAudioError.recordingInProgress
        }
        return try await storageMutex.withExclusiveAccess(.orphanCleanup) {
            try await trashAuditedOrphans(request: request)
        }
    }

    private func trashAuditedOrphans(
        request: CleanOrphanAudioRequest
    ) async throws -> CleanOrphanAudioResult {
        if let unavailable = await files.unavailableCustomRootPath() {
            throw CleanOrphanAudioError.customRootUnavailable(unavailable)
        }
        let referenced = try await referencedDirectories.referencedAudioDirectories()
        let audit = try await files.auditOrphanAudioDirectories(
            referencedDirectories: referenced,
            now: request.now,
            graceInterval: request.graceInterval)
        if audit.pausedForUnavailableRoot {
            let path = await files.unavailableCustomRootPath() ?? ""
            throw CleanOrphanAudioError.customRootUnavailable(path)
        }

        var trashedCount = 0
        var trashedBytes: Int64 = 0
        var skippedCount = 0
        var failedCount = 0

        for orphan in audit.orphans where request.confirmedDirectories.contains(orphan.relativePath) {
            try Task.checkCancellation()
            if await activity?.recordingStorageIsBusy() == true {
                skippedCount += 1
                continue
            }
            let path = orphan.relativePath
            guard playbackLeases.reserveForRemoval(path) else {
                skippedCount += 1
                continue
            }
            defer { playbackLeases.endRemoval(path) }

            do {
                let outcome = try await directoryLock.withLockIfAvailable(path) {
                    try await files.moveAudioDirectoryToTrash(path)
                } ?? AudioTrashOutcome()
                if outcome.movedCopies > 0 {
                    trashedCount += 1
                    trashedBytes += outcome.movedBytes
                }
                if outcome.keptCopies > 0 {
                    failedCount += 1
                } else if outcome.movedCopies == 0 {
                    skippedCount += 1
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                failedCount += 1
            }
        }

        return CleanOrphanAudioResult(
            trashedCount: trashedCount,
            trashedBytes: trashedBytes,
            skippedCount: skippedCount,
            failedCount: failedCount)
    }
}
