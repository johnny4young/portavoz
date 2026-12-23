import Foundation
import GRDB
import PortavozCore

/// Settled meeting whose audio has aged past the configured retention cutoff.
public struct AudioRetentionCandidate: Equatable, Sendable {
    public let meetingID: MeetingID
    public let relativeAudioDirectory: String
    public let settledAnchorDate: Date

    public init(
        meetingID: MeetingID,
        relativeAudioDirectory: String,
        settledAnchorDate: Date
    ) {
        self.meetingID = meetingID
        self.relativeAudioDirectory = relativeAudioDirectory
        self.settledAnchorDate = settledAnchorDate
    }
}

extension MeetingStore {
    /// Single local settled-age clock shared by audio retention, automatic
    /// age-based compression, and Settings confirmation counts:
    /// `max(endedAt ?? startedAt, createdAt, maxSucceededJobFinishedAt)`, plus, for a
    /// merged meeting, the date of its merged audio.
    static func audioSettledAnchorDate(for meeting: MeetingRecord, in db: Database) throws -> Date {
        var anchor = max(meeting.endedAt ?? meeting.startedAt, meeting.createdAt)
        // Merged audio is new audio, even when both sessions are old imports.
        // Compressing it later adds rows of another role and must not count.
        if meeting.lastSessionEndedAt != nil, let mergedAt = try Date.fetchOne(
            db, sql: "SELECT MAX(createdAt) FROM audioAsset "
                + "WHERE meetingID = ? AND role = ? AND deletedAt IS NULL",
            arguments: [meeting.id, AudioAssetRole.capture.rawValue]) {
            anchor = max(anchor, mergedAt)
        }
        let latestSucceeded: Date? = try Date.fetchOne(
            db,
            sql: """
                SELECT MAX(finishedAt)
                FROM processingJob
                WHERE meetingID = ?
                  AND state = ?
                  AND finishedAt IS NOT NULL
                """,
            arguments: [meeting.id, ProcessingJobState.succeeded.rawValue])
        if let latestSucceeded, latestSucceeded > anchor {
            anchor = latestSucceeded
        }
        return anchor
    }

    /// Lists live `ready` settled meetings whose audio settled at or before
    /// `cutoff`, ordered oldest anchor first.
    public func audioRetentionCandidates(olderThan cutoff: Date) async throws -> [AudioRetentionCandidate] {
        try await database.read { db in
            let rows = try MeetingRecord
                .filter(Column("deletedAt") == nil)
                .filter(Column("audioDirectory") != nil)
                .order(Column("startedAt").asc, Column("id").asc)
                .fetchAll(db)

            var candidates: [AudioRetentionCandidate] = []
            for row in rows {
                guard let directory = row.audioDirectory,
                      let meeting = try Self.settledAudioOwner(
                        relativeAudioDirectory: directory,
                        expectedMeetingID: nil,
                        admitsNeedsAttention: false,
                        in: db),
                      meeting.id == row.id,
                      let uuid = UUID(uuidString: meeting.id)
                else { continue }
                let anchor = try Self.audioSettledAnchorDate(for: meeting, in: db)
                guard anchor <= cutoff else { continue }
                candidates.append(AudioRetentionCandidate(
                    meetingID: MeetingID(rawValue: uuid),
                    relativeAudioDirectory: directory,
                    settledAnchorDate: anchor))
            }
            return candidates.sorted {
                if $0.settledAnchorDate != $1.settledAnchorDate {
                    return $0.settledAnchorDate < $1.settledAnchorDate
                }
                return $0.meetingID.rawValue.uuidString < $1.meetingID.rawValue.uuidString
            }
        }
    }

    /// Exact count of settled meetings affected by a retention cutoff, sharing
    /// the same query and anchor clock as `audioRetentionCandidates(olderThan:)`.
    public func countAudioRetentionCandidates(olderThan cutoff: Date) async throws -> Int {
        try await audioRetentionCandidates(olderThan: cutoff).count
    }

    /// Anti-TOCTOU re-check performed inside the meeting folder lock right
    /// before deleting expired audio files on disk.
    public func canClearExpiredMeetingAudio(
        meetingID: MeetingID,
        relativeAudioDirectory: String,
        olderThan cutoff: Date
    ) async throws -> Bool {
        try await database.read { db in
            guard let meeting = try Self.settledAudioOwner(
                relativeAudioDirectory: relativeAudioDirectory,
                expectedMeetingID: meetingID,
                admitsNeedsAttention: false,
                in: db)
            else { return false }
            let anchor = try Self.audioSettledAnchorDate(for: meeting, in: db)
            return anchor <= cutoff
        }
    }

    /// Batch admission plus the settled-age cutoff, re-checked under the folder
    /// lock so audio that a Refine just re-settled stays lossless.
    public func canAutoCompressMeetingAudio(
        relativeAudioDirectory: String,
        olderThan cutoff: Date
    ) async throws -> Bool {
        try await database.read { db in
            guard let meeting = try Self.settledAudioOwner(
                relativeAudioDirectory: relativeAudioDirectory,
                expectedMeetingID: nil,
                admitsNeedsAttention: false,
                in: db)
            else { return false }
            return try Self.audioSettledAnchorDate(for: meeting, in: db) <= cutoff
        }
    }

    /// Clears `meeting.audioDirectory` and tombstones live `audioAsset` rows
    /// after expired audio files are removed from disk. The files are already
    /// gone, so only the meeting/directory pair is matched: a trash or
    /// reprocess that landed after `canClearExpiredMeetingAudio` must not keep
    /// rows pointing at deleted audio. Does not write `meeting.retention` or
    /// any portable sync column, so `meetingSyncState.localGeneration` remains
    /// unchanged.
    @discardableResult
    public func clearExpiredMeetingAudio(
        meetingID: MeetingID,
        relativeAudioDirectory: String,
        at timestamp: Date = Date()
    ) async throws -> Bool {
        let meetingKey = meetingID.rawValue.uuidString
        return try await database.write { db in
            try db.execute(
                sql: "UPDATE meeting SET audioDirectory = NULL WHERE id = ? AND audioDirectory = ?",
                arguments: [meetingKey, relativeAudioDirectory])
            guard db.changesCount > 0 else { return false }

            let liveAssets = try AudioAssetRecord
                .filter(Column("meetingID") == meetingKey)
                .filter(Column("deletedAt") == nil)
                .fetchAll(db)
            for var asset in liveAssets {
                asset.deletedAt = timestamp
                asset.updatedAt = timestamp
                try asset.update(db)
            }
            return true
        }
    }
}
