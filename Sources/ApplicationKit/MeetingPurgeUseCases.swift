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
}

/// Narrow storage port for permanent deletion and trash expiry.
public protocol MeetingPurgeStore: Sendable {
    func purge(_ id: MeetingID) async throws
    func meetingPurgeCandidates() async throws -> [MeetingPurgeCandidate]
    func meetingPurgeCandidate(_ id: MeetingID) async throws -> MeetingPurgeCandidate?
    func deletePreMigrationBackups() async -> PreMigrationBackupDeletionResult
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

/// Filesystem capability kept outside ApplicationKit's orchestration.
public protocol MeetingAudioFiles: Sendable {
    func removeAudioDirectory(_ relativePath: String) async throws
}

public struct PurgeMeetingRequest: Equatable, Sendable {
    public let meetingID: MeetingID
    public let deletedBefore: Date?

    public init(meetingID: MeetingID, deletedBefore: Date? = nil) {
        self.meetingID = meetingID
        self.deletedBefore = deletedBefore
    }
}

public struct PurgeMeetingResult: Equatable, Sendable {
    /// True when there was no referenced directory or removal completed. False
    /// means the tombstone was kept so the meeting stays in Recently deleted.
    public let audioRemovalSucceeded: Bool
    /// Number of Portavoz-managed files in `pre-migration/` that could not be removed.
    public let failedPreMigrationBackupCount: Int

    public var preMigrationBackupRemovalSucceeded: Bool {
        failedPreMigrationBackupCount == 0
    }

    public init(
        audioRemovalSucceeded: Bool,
        failedPreMigrationBackupCount: Int = 0
    ) {
        self.audioRemovalSucceeded = audioRemovalSucceeded
        self.failedPreMigrationBackupCount = max(0, failedPreMigrationBackupCount)
    }
}

public struct PurgeExpiredTrashResult: Equatable, Sendable {
    public let attempted: Int
    public let failedPreMigrationBackupCount: Int

    public var preMigrationBackupRemovalSucceeded: Bool {
        failedPreMigrationBackupCount == 0
    }

    public init(attempted: Int, failedPreMigrationBackupCount: Int = 0) {
        self.attempted = max(0, attempted)
        self.failedPreMigrationBackupCount = max(0, failedPreMigrationBackupCount)
    }
}

/// Permanently removes audio, then purges the tombstoned aggregate and any
/// pre-migration database backups that may still retain deleted rows.
///
/// When audio removal fails the row is kept, so no audio outlives the meeting
/// that owns it and the purge can be retried. A busy acquisition or storage
/// failure propagates; neither is reported as successful removal.
public struct PurgeMeeting: ApplicationUseCase {
    private let store: any MeetingPurgeStore
    private let audioFiles: any MeetingAudioFiles
    private let acquisition: (any AudioImportFiles)?

    public init(store: any MeetingPurgeStore, audioFiles: any MeetingAudioFiles,
                acquisition: (any AudioImportFiles)? = nil) {
        self.store = store
        self.audioFiles = audioFiles
        self.acquisition = acquisition
    }

    public func execute(_ request: PurgeMeetingRequest) async throws -> PurgeMeetingResult {
        if let acquisition {
            return try await acquisition.withAcquisitionAccess {
                try await purge(request, deletePreMigrationBackups: true).result
            }
        }
        return try await purge(request, deletePreMigrationBackups: true).result
    }

    func executeBatchItem(
        _ request: PurgeMeetingRequest
    ) async throws -> (result: PurgeMeetingResult, didPurge: Bool) {
        if let acquisition {
            return try await acquisition.withAcquisitionAccess {
                try await purge(request, deletePreMigrationBackups: false)
            }
        }
        return try await purge(request, deletePreMigrationBackups: false)
    }

    private func purge(
        _ request: PurgeMeetingRequest,
        deletePreMigrationBackups: Bool
    ) async throws -> (result: PurgeMeetingResult, didPurge: Bool) {
        guard let candidate = try await store.meetingPurgeCandidate(request.meetingID),
              request.deletedBefore.map({ candidate.deletedAt < $0 }) ?? true else {
            return (PurgeMeetingResult(audioRemovalSucceeded: true), false)
        }
        // A removed folder's hold row stays; its expiry finds nothing to delete.
        for relativePath in candidate.heldAudioDirectories + [candidate.audioDirectory].compactMap({ $0 }) {
            do {
                try await audioFiles.removeAudioDirectory(relativePath)
            } catch {
                return (PurgeMeetingResult(audioRemovalSucceeded: false), false)
            }
        }
        try await store.purge(request.meetingID)
        let failedBackupCount: Int
        if deletePreMigrationBackups {
            failedBackupCount = await store.deletePreMigrationBackups().failedCount
        } else {
            failedBackupCount = 0
        }
        return (
            PurgeMeetingResult(
                audioRemovalSucceeded: true,
                failedPreMigrationBackupCount: failedBackupCount),
            true)
    }
}

/// Purges every tombstone strictly older than the supplied cutoff.
/// Individual failures remain best-effort so one damaged entry cannot block
/// later expired meetings, matching the released launch cleanup behavior.
public struct PurgeExpiredTrash: ApplicationUseCase {
    private let store: any MeetingPurgeStore
    private let purgeMeeting: PurgeMeeting

    public init(store: any MeetingPurgeStore, audioFiles: any MeetingAudioFiles,
                acquisition: (any AudioImportFiles)? = nil) {
        self.store = store
        purgeMeeting = PurgeMeeting(store: store, audioFiles: audioFiles, acquisition: acquisition)
    }

    public func execute(_ cutoff: Date) async throws -> PurgeExpiredTrashResult {
        let expired = try await store.meetingPurgeCandidates()
            .filter { $0.deletedAt < cutoff }
        var purgedAny = false
        for candidate in expired {
            let request = PurgeMeetingRequest(meetingID: candidate.meetingID, deletedBefore: cutoff)
            if let outcome = try? await purgeMeeting.executeBatchItem(request), outcome.didPurge {
                purgedAny = true
            }
        }
        let backupRemoval = purgedAny
            ? await store.deletePreMigrationBackups()
            : .none
        return PurgeExpiredTrashResult(
            attempted: expired.count,
            failedPreMigrationBackupCount: backupRemoval.failedCount)
    }
}

/// Cohesive composition value for manual and launch-time purge workflows.
public struct MeetingPurgeUseCases: Sendable {
    public let purge: PurgeMeeting
    public let expired: PurgeExpiredTrash

    public init(store: any MeetingPurgeStore, audioFiles: any MeetingAudioFiles,
                acquisition: (any AudioImportFiles)? = nil) {
        purge = PurgeMeeting(store: store, audioFiles: audioFiles, acquisition: acquisition)
        expired = PurgeExpiredTrash(store: store, audioFiles: audioFiles, acquisition: acquisition)
    }
}
