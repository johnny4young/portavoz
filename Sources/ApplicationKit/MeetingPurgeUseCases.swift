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
    func deletePreMigrationBackups(afterPurging id: MeetingID) async -> PreMigrationBackupRemoval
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
    /// Anything but `finished` means the meeting was purged but a database copy may still hold it.
    public let backupRemoval: PreMigrationBackupRemoval
}

public struct PurgeExpiredTrashResult: Equatable, Sendable {
    public let attempted: Int
    public let backupRemoval: PreMigrationBackupRemoval
}

/// Permanently removes audio, then the tombstoned aggregate, then the database
/// copies that still hold it. Copies stay when the purge fails: nothing was
/// erased, and they may be the way back from a bad migration.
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
        try await execute(request, deletingBackups: true)
    }

    func execute(_ request: PurgeMeetingRequest, deletingBackups: Bool) async throws -> PurgeMeetingResult {
        let outcome = if let acquisition {
            try await acquisition.withAcquisitionAccess { try await purge(request) }
        } else {
            try await purge(request)
        }
        guard outcome == .purged else {
            return PurgeMeetingResult(
                audioRemovalSucceeded: outcome != .audioRemains, backupRemoval: .finished)
        }
        // Outside the lock: checking a large library takes seconds, and imports, restores and other purges need it.
        return PurgeMeetingResult(
            audioRemovalSucceeded: true,
            backupRemoval: deletingBackups
                ? await store.deletePreMigrationBackups(afterPurging: request.meetingID) : .finished)
    }

    private enum Outcome {
        case purged, nothingToPurge, audioRemains
    }

    private func purge(_ request: PurgeMeetingRequest) async throws -> Outcome {
        guard let candidate = try await store.meetingPurgeCandidate(request.meetingID),
              request.deletedBefore.map({ candidate.deletedAt < $0 }) ?? true else {
            return .nothingToPurge
        }
        // A removed folder's hold row stays; its expiry finds nothing to delete.
        for relativePath in candidate.heldAudioDirectories + [candidate.audioDirectory].compactMap({ $0 }) {
            do {
                try await audioFiles.removeAudioDirectory(relativePath)
            } catch {
                return .audioRemains
            }
        }
        try await store.purge(request.meetingID)
        return .purged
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
        var backupRemoval = PreMigrationBackupRemoval.finished
        for candidate in expired {
            let request = PurgeMeetingRequest(meetingID: candidate.meetingID, deletedBefore: cutoff)
            // After one refusal, the rest would only repeat the same whole-file check.
            if let result = try? await purgeMeeting.execute(request, deletingBackups: backupRemoval == .finished),
               backupRemoval == .finished {
                backupRemoval = result.backupRemoval
            }
        }
        return PurgeExpiredTrashResult(
            attempted: expired.count, backupRemoval: backupRemoval)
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
