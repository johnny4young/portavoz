import Foundation
import GRDB
import PortavozCore

/// What one conditional speaker rename found inside its write transaction.
public enum SpeakerRenameWrite: Sendable {
    case renamed(Speaker)
    /// The meeting or speaker is gone (deleted or trashed).
    case notFound
    /// Someone renamed or relabeled the speaker since the caller read it.
    case changed(Speaker)
}

extension MeetingStore {
    /// Sets a live speaker's display name only while its stored label and name
    /// still match what the caller showed, so a stale row never overwrites a
    /// rename made elsewhere. Blank names compare as unnamed.
    public func renameSpeaker(
        _ speakerID: SpeakerID,
        in meetingID: MeetingID,
        expectedLabel: String,
        expectedDisplayName: String?,
        to newName: String?
    ) async throws -> SpeakerRenameWrite {
        let meetingKey = meetingID.rawValue.uuidString
        return try await database.write { db in
            guard try MeetingRecord
                .filter(Column("id") == meetingKey)
                .filter(Column("deletedAt") == nil)
                .fetchCount(db) > 0,
                var record = try SpeakerRecord.fetchOne(db, key: speakerID.rawValue.uuidString),
                record.meetingID == meetingKey,
                record.deletedAt == nil
            else { return .notFound }
            let stored = record.displayName.flatMap(PersonAliasNormalizer.displayName)
            guard record.label == expectedLabel,
                  stored == expectedDisplayName.flatMap(PersonAliasNormalizer.displayName)
            else { return .changed(try record.speaker) }
            record.displayName = newName
            record.updatedAt = Date()
            try record.update(db)
            return .renamed(try record.speaker)
        }
    }
}
