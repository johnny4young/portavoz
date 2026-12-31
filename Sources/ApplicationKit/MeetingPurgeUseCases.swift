import Foundation
import PortavozCore
import StorageKit

/// Storage projection needed to decide which tombstones have expired.
public struct MeetingPurgeCandidate: Equatable, Sendable {
    public let meetingID: MeetingID
    public let audioDirectory: String?
    /// Folders a merge superseded and still keeps for recovery.
    public let heldAudioDirectories: [String]
    public let deletedAt: Date

    public init(
        meetingID: MeetingID,
        audioDirectory: String?,
        heldAudioDirectories: [String] = [],
        deletedAt: Date
    ) {
        self.meetingID = meetingID
        self.audioDirectory = audioDirectory
        self.heldAudioDirectories = heldAudioDirectories
        self.deletedAt = deletedAt
    }

    fileprivate var allAudioDirectories: [String] {
        var seen: Set<String> = []
        return (heldAudioDirectories + [audioDirectory].compactMap { $0 })
            .filter { seen.insert($0).inserted }
    }
}

/// Narrow storage port for permanent deletion and trash expiry.
public protocol MeetingPurgeStore: Sendable {
    func purge(_ id: MeetingID) async throws
    func purge(_ id: MeetingID, deferringAudioDirectories: [String]) async throws -> Bool
    func meetingPurgeCandidates() async throws -> [MeetingPurgeCandidate]
    func meetingPurgeCandidate(_ id: MeetingID) async throws -> MeetingPurgeCandidate?
    func deletePreMigrationBackups(afterPurging id: MeetingID) async -> PreMigrationBackupRemoval
}

/// Narrow storage port for draining deferred audio directory removals.
public protocol PendingAudioRemovalStore: Sendable {
    func pendingAudioRemovals() async throws -> [String]
    func referencedAudioDirectories() async throws -> Set<String>
    func removePendingAudioRemoval(_ relativeDirectory: String) async throws
}

/// Narrow root-availability port kept separate from `MeetingAudioFiles` so
/// existing audio test doubles stay untouched.
public protocol RecordingRootAvailability: Sendable {
    func unavailableConfiguredRootPath() async -> String?
    func hasReachableAudioDirectory(_ relativePath: String) async -> Bool
    func validateAudioDirectoryRemoval(_ relativePath: String) async throws
}

/// Matches relative audio directories case-insensitively (default APFS) and
/// treats any referenced descendant path as protecting its ancestor directory.
public func isAudioDirectoryReferenced(_ relativeDirectory: String, in referenced: Set<String>) -> Bool {
    let candidate = relativeDirectory.lowercased()
    let prefix = candidate + "/"
    return referenced.contains { entry in
        let lower = entry.lowercased()
        return lower == candidate || lower.hasPrefix(prefix)
    }
}

extension MeetingStore: MeetingPurgeStore {
    public func meetingPurgeCandidate(_ id: MeetingID) async throws -> MeetingPurgeCandidate? {
        guard let entry = try await deletedMeeting(id) else { return nil }
        return MeetingPurgeCandidate(
            meetingID: id,
            audioDirectory: entry.meeting.audioDirectory,
            heldAudioDirectories: try await heldAudioDirectories(for: id),
            deletedAt: entry.deletedAt)
    }

    public func meetingPurgeCandidates() async throws -> [MeetingPurgeCandidate] {
        try await deletedMeetings().map {
            MeetingPurgeCandidate(
                meetingID: $0.meeting.id,
                audioDirectory: $0.meeting.audioDirectory,
                deletedAt: $0.deletedAt)
        }
    }
}

extension MeetingStore: PendingAudioRemovalStore {}

/// Filesystem capability kept outside ApplicationKit's orchestration.
public protocol MeetingAudioFiles: Sendable {
    func removeAudioDirectory(_ relativePath: String) async throws
}

public struct PurgeMeetingRequest: Equatable, Sendable {
    public let meetingID: MeetingID
    public let deletedBefore: Date?
    public let allowTextOnlyWhenRootUnavailable: Bool

    public init(
        meetingID: MeetingID,
        deletedBefore: Date? = nil,
        allowTextOnlyWhenRootUnavailable: Bool = false
    ) {
        self.meetingID = meetingID
        self.deletedBefore = deletedBefore
        self.allowTextOnlyWhenRootUnavailable = allowTextOnlyWhenRootUnavailable
    }
}

public enum PurgeMeetingOutcome: Equatable, Sendable {
    case purged
    case purgedTextOnly(deferredDirectories: Int, unavailableRootPath: String)
    case nothingToPurge
    case audioRootUnavailable(path: String)
    case audioRemovalFailed
}

public struct PurgeMeetingResult: Equatable, Sendable {
    public let outcome: PurgeMeetingOutcome
    /// Anything but `finished` means the meeting was purged but a database copy may still hold it.
    public let backupRemoval: PreMigrationBackupRemoval

    /// True when there was no referenced directory, removal completed, or the
    /// user explicitly purged meeting text and deferred unavailable paths.
    public var audioRemovalSucceeded: Bool {
        switch outcome {
        case .purged, .purgedTextOnly, .nothingToPurge:
            true
        case .audioRootUnavailable, .audioRemovalFailed:
            false
        }
    }

    public init(outcome: PurgeMeetingOutcome, backupRemoval: PreMigrationBackupRemoval) {
        self.outcome = outcome
        self.backupRemoval = backupRemoval
    }
}

public struct PurgeExpiredTrashResult: Equatable, Sendable {
    public let purgedCount: Int
    public let blockedByUnavailableRootCount: Int
    public let unavailableRootPath: String?
    public let failedCount: Int
    public let backupRemoval: PreMigrationBackupRemoval

    public var attempted: Int {
        purgedCount + blockedByUnavailableRootCount + failedCount
    }

    public init(
        purgedCount: Int,
        blockedByUnavailableRootCount: Int,
        unavailableRootPath: String?,
        failedCount: Int,
        backupRemoval: PreMigrationBackupRemoval
    ) {
        self.purgedCount = purgedCount
        self.blockedByUnavailableRootCount = blockedByUnavailableRootCount
        self.unavailableRootPath = unavailableRootPath
        self.failedCount = failedCount
        self.backupRemoval = backupRemoval
    }
}

public struct DrainPendingAudioRemovalsResult: Equatable, Sendable {
    public let removedCount: Int
    public let skippedReferencedCount: Int
    public let failedCount: Int
    public let unavailableRootPath: String?
    public let wasBusy: Bool

    public init(
        removedCount: Int = 0,
        skippedReferencedCount: Int = 0,
        failedCount: Int = 0,
        unavailableRootPath: String? = nil,
        wasBusy: Bool = false
    ) {
        self.removedCount = removedCount
        self.skippedReferencedCount = skippedReferencedCount
        self.failedCount = failedCount
        self.unavailableRootPath = unavailableRootPath
        self.wasBusy = wasBusy
    }
}

/// Read-only projection of expired tombstones waiting on a missing custom root.
public struct TrashDriveStatus: Equatable, Sendable {
    public let waitingForDriveCount: Int
    public let unavailableRootPath: String?

    public static let clear = TrashDriveStatus(waitingForDriveCount: 0, unavailableRootPath: nil)

    public init(waitingForDriveCount: Int, unavailableRootPath: String?) {
        self.waitingForDriveCount = waitingForDriveCount
        self.unavailableRootPath = unavailableRootPath
    }

    public static func load(
        cutoff: Date,
        store: any MeetingPurgeStore,
        availability: any RecordingRootAvailability
    ) async throws -> TrashDriveStatus {
        guard let unavailableRootPath = await availability.unavailableConfiguredRootPath() else {
            return .clear
        }
        let expired = try await store.meetingPurgeCandidates()
            .filter { $0.deletedAt < cutoff }
        var waiting = 0
        for candidate in expired {
            guard let full = try await store.meetingPurgeCandidate(candidate.meetingID),
                  full.deletedAt < cutoff
            else { continue }
            if await hasMissingReachableDirectory(in: full, availability: availability) {
                waiting += 1
            }
        }
        return TrashDriveStatus(
            waitingForDriveCount: waiting,
            unavailableRootPath: waiting > 0 ? unavailableRootPath : nil)
    }

    private static func hasMissingReachableDirectory(
        in candidate: MeetingPurgeCandidate,
        availability: any RecordingRootAvailability
    ) async -> Bool {
        for path in candidate.allAudioDirectories {
            guard await availability.hasReachableAudioDirectory(path) else { return true }
        }
        return false
    }
}

/// Permanently removes audio, then the tombstoned aggregate, then the database
/// copies that still hold it. Copies stay when the purge fails: nothing was
/// erased, and they may be the way back from a bad migration.
///
/// When audio removal fails the row is kept unless the user explicitly permits
/// text-only purge for an unavailable custom root. Security and permission
/// errors always abort and never defer paths.
public struct PurgeMeeting: ApplicationUseCase {
    private let store: any MeetingPurgeStore
    private let audioFiles: any MeetingAudioFiles
    private let acquisition: (any AudioImportFiles)?
    private let availability: (any RecordingRootAvailability)?

    public init(
        store: any MeetingPurgeStore,
        audioFiles: any MeetingAudioFiles,
        acquisition: (any AudioImportFiles)? = nil,
        availability: (any RecordingRootAvailability)? = nil
    ) {
        self.store = store
        self.audioFiles = audioFiles
        self.acquisition = acquisition
        self.availability = availability
    }

    public func execute(_ request: PurgeMeetingRequest) async throws -> PurgeMeetingResult {
        try await execute(request, deletingBackups: true)
    }

    func execute(_ request: PurgeMeetingRequest, deletingBackups: Bool) async throws -> PurgeMeetingResult {
        let outcome = if let acquisition {
            try await acquisition.withAcquisitionAccess { try await purge(request) }
        } else {
            try await purge(request)
        }
        let didPurge: Bool
        switch outcome {
        case .purged, .purgedTextOnly:
            didPurge = true
        case .nothingToPurge, .audioRootUnavailable, .audioRemovalFailed:
            didPurge = false
        }
        guard didPurge else {
            return PurgeMeetingResult(outcome: outcome, backupRemoval: .finished)
        }
        // Outside the lock: checking a large library takes seconds, and imports, restores and other purges need it.
        return PurgeMeetingResult(
            outcome: outcome,
            backupRemoval: deletingBackups
                ? await store.deletePreMigrationBackups(afterPurging: request.meetingID) : .finished)
    }

    private func purge(_ request: PurgeMeetingRequest) async throws -> PurgeMeetingOutcome {
        guard let candidate = try await store.meetingPurgeCandidate(request.meetingID),
              request.deletedBefore.map({ candidate.deletedAt < $0 }) ?? true else {
            return .nothingToPurge
        }
        let directories = candidate.allAudioDirectories
        if let availability {
            // Preflight all directories before deleting any reachable folder so a
            // missing-drive prompt or symlink error never destroys merge backups.
            var preflightUnavailableRoot: String?
            for relativePath in directories {
                do {
                    try await availability.validateAudioDirectoryRemoval(relativePath)
                } catch AudioDirectoryRemovalError.rootUnavailable(let path) {
                    preflightUnavailableRoot = preflightUnavailableRoot ?? path
                } catch {
                    return .audioRemovalFailed
                }
            }
            if let preflightUnavailableRoot, !request.allowTextOnlyWhenRootUnavailable {
                return .audioRootUnavailable(path: preflightUnavailableRoot)
            }
        }
        var unavailablePaths: [String] = []
        var unavailableRootPath: String?
        for relativePath in directories {
            do {
                try await audioFiles.removeAudioDirectory(relativePath)
            } catch AudioDirectoryRemovalError.rootUnavailable(let path) {
                unavailablePaths.append(relativePath)
                unavailableRootPath = unavailableRootPath ?? path
            } catch {
                return .audioRemovalFailed
            }
        }
        guard let unavailableRootPath else {
            let deleted = try await store.purge(request.meetingID, deferringAudioDirectories: [])
            return deleted ? .purged : .nothingToPurge
        }
        guard request.allowTextOnlyWhenRootUnavailable else {
            return .audioRootUnavailable(path: unavailableRootPath)
        }
        let deleted = try await store.purge(
            request.meetingID,
            deferringAudioDirectories: unavailablePaths)
        return deleted
            ? .purgedTextOnly(
                deferredDirectories: unavailablePaths.count,
                unavailableRootPath: unavailableRootPath)
            : .nothingToPurge
    }
}

/// Purges every tombstone strictly older than the supplied cutoff.
/// Individual failures remain best-effort so one damaged entry cannot block
/// later expired meetings.
public struct PurgeExpiredTrash: ApplicationUseCase {
    private let store: any MeetingPurgeStore
    private let purgeMeeting: PurgeMeeting

    public init(
        store: any MeetingPurgeStore,
        audioFiles: any MeetingAudioFiles,
        acquisition: (any AudioImportFiles)? = nil,
        availability: (any RecordingRootAvailability)? = nil
    ) {
        self.store = store
        purgeMeeting = PurgeMeeting(
            store: store, audioFiles: audioFiles, acquisition: acquisition, availability: availability)
    }

    public func execute(_ cutoff: Date) async throws -> PurgeExpiredTrashResult {
        let expired = try await store.meetingPurgeCandidates()
            .filter { $0.deletedAt < cutoff }
        var purgedCount = 0
        var blockedCount = 0
        var unavailableRootPath: String?
        var failedCount = 0
        var backupRemoval = PreMigrationBackupRemoval.finished
        for candidate in expired {
            let request = PurgeMeetingRequest(meetingID: candidate.meetingID, deletedBefore: cutoff)
            do {
                // After one refusal, the rest would only repeat the same whole-file check.
                let result = try await purgeMeeting.execute(
                    request, deletingBackups: backupRemoval == .finished)
                switch result.outcome {
                case .purged, .purgedTextOnly:
                    purgedCount += 1
                    if backupRemoval == .finished {
                        backupRemoval = result.backupRemoval
                    }
                case .audioRootUnavailable(let path):
                    blockedCount += 1
                    unavailableRootPath = unavailableRootPath ?? path
                case .audioRemovalFailed:
                    failedCount += 1
                case .nothingToPurge:
                    break
                }
            } catch {
                failedCount += 1
            }
        }
        return PurgeExpiredTrashResult(
            purgedCount: purgedCount,
            blockedByUnavailableRootCount: blockedCount,
            unavailableRootPath: unavailableRootPath,
            failedCount: failedCount,
            backupRemoval: backupRemoval)
    }
}

/// Removes deferred audio directories once the configured root is reachable
/// again. Holds the storage mutex per directory so user folder moves can
/// preempt between directories, and re-checks root reachability after each
/// removal so a mid-drain unmount never clears a pending row.
public struct DrainPendingAudioRemovals: ApplicationUseCase {
    private let store: any PendingAudioRemovalStore
    private let audioFiles: any MeetingAudioFiles
    private let availability: any RecordingRootAvailability
    private let storageMutex: RecordingStorageOperationMutex
    private let acquisition: (any AudioImportFiles)?

    public init(
        store: any PendingAudioRemovalStore,
        audioFiles: any MeetingAudioFiles,
        availability: any RecordingRootAvailability,
        storageMutex: RecordingStorageOperationMutex,
        acquisition: (any AudioImportFiles)? = nil
    ) {
        self.store = store
        self.audioFiles = audioFiles
        self.availability = availability
        self.storageMutex = storageMutex
        self.acquisition = acquisition
    }

    public func execute(_ input: Void) async throws -> DrainPendingAudioRemovalsResult {
        if let unavailable = await availability.unavailableConfiguredRootPath() {
            return DrainPendingAudioRemovalsResult(unavailableRootPath: unavailable)
        }
        let pending = try await store.pendingAudioRemovals()
        guard !pending.isEmpty else { return DrainPendingAudioRemovalsResult() }

        var removedCount = 0
        var skippedReferencedCount = 0
        var failedCount = 0
        for relativeDirectory in pending {
            try Task.checkCancellation()
            if let unavailable = await availability.unavailableConfiguredRootPath() {
                return DrainPendingAudioRemovalsResult(
                    removedCount: removedCount,
                    skippedReferencedCount: skippedReferencedCount,
                    failedCount: failedCount,
                    unavailableRootPath: unavailable)
            }
            guard storageMutex.tryAcquire(.maintenance) else {
                return DrainPendingAudioRemovalsResult(
                    removedCount: removedCount,
                    skippedReferencedCount: skippedReferencedCount,
                    failedCount: failedCount,
                    wasBusy: true)
            }
            let step: StepResult
            do {
                step = try await drainOneUnderMutex(relativeDirectory)
            } catch {
                storageMutex.release(.maintenance)
                throw error
            }
            storageMutex.release(.maintenance)
            switch step {
            case .removed:
                removedCount += 1
            case .skippedReferenced:
                skippedReferencedCount += 1
            case .failed:
                failedCount += 1
            case .rootUnavailable(let path):
                return DrainPendingAudioRemovalsResult(
                    removedCount: removedCount,
                    skippedReferencedCount: skippedReferencedCount,
                    failedCount: failedCount,
                    unavailableRootPath: path)
            case .busy:
                return DrainPendingAudioRemovalsResult(
                    removedCount: removedCount,
                    skippedReferencedCount: skippedReferencedCount,
                    failedCount: failedCount,
                    wasBusy: true)
            }
        }
        return DrainPendingAudioRemovalsResult(
            removedCount: removedCount,
            skippedReferencedCount: skippedReferencedCount,
            failedCount: failedCount)
    }

    private enum StepResult: Sendable {
        case removed, skippedReferenced, failed
        case rootUnavailable(String)
        case busy
    }

    private func drainOneUnderMutex(_ relativeDirectory: String) async throws -> StepResult {
        let work: @Sendable () async throws -> StepResult = {
            let referenced = try await store.referencedAudioDirectories()
            if isAudioDirectoryReferenced(relativeDirectory, in: referenced) {
                return .skippedReferenced
            }
            if let unavailable = await availability.unavailableConfiguredRootPath() {
                return .rootUnavailable(unavailable)
            }
            do {
                try await audioFiles.removeAudioDirectory(relativeDirectory)
            } catch AudioDirectoryRemovalError.rootUnavailable(let path) {
                return .rootUnavailable(path)
            } catch {
                return .failed
            }
            // A volume disconnect mid-removal turns lstat into ENOENT; keep the row.
            if let unavailable = await availability.unavailableConfiguredRootPath() {
                return .rootUnavailable(unavailable)
            }
            try await store.removePendingAudioRemoval(relativeDirectory)
            return .removed
        }
        guard let acquisition else { return try await work() }
        do {
            return try await acquisition.withAcquisitionAccess(work)
        } catch AudioImportFileError.acquisitionBusy {
            return .busy
        } catch AudioImportFileError.sourceUnavailable {
            if let unavailable = await availability.unavailableConfiguredRootPath() {
                return .rootUnavailable(unavailable)
            }
            return .failed
        }
    }
}

/// Cohesive composition value for manual and launch-time purge workflows.
public struct MeetingPurgeUseCases: Sendable {
    public let purge: PurgeMeeting
    public let expired: PurgeExpiredTrash

    public init(
        store: any MeetingPurgeStore,
        audioFiles: any MeetingAudioFiles,
        acquisition: (any AudioImportFiles)? = nil,
        availability: (any RecordingRootAvailability)? = nil
    ) {
        purge = PurgeMeeting(
            store: store, audioFiles: audioFiles, acquisition: acquisition, availability: availability)
        expired = PurgeExpiredTrash(
            store: store, audioFiles: audioFiles, acquisition: acquisition, availability: availability)
    }
}
