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
    /// Another live speaker in the meeting already carries the new name.
    case nameInUse(String)
}

extension MeetingStore {
    /// Sets a live speaker's display name only while its stored label and name
    /// still match what the caller showed, so a stale row never overwrites a
    /// rename made elsewhere, and no other speaker in the meeting has the name.
    /// Blank names compare as unnamed; a speaker already so named is a no-op.
    public func renameSpeaker(
        _ speakerID: SpeakerID,
        in meetingID: MeetingID,
        expectedLabel: String,
        expectedDisplayName: String?,
        to newName: String?
    ) async throws -> SpeakerRenameWrite {
        try await database.write { db in
            try Self.renameSpeaker(
                speakerID, in: meetingID, expectedLabel: expectedLabel,
                expectedDisplayName: expectedDisplayName, to: newName, db: db)
        }
    }

    /// The rename's transaction body, shared by writes that must commit with it.
    static func renameSpeaker(
        _ speakerID: SpeakerID,
        in meetingID: MeetingID,
        expectedLabel: String,
        expectedDisplayName: String?,
        to newName: String?,
        db: Database
    ) throws -> SpeakerRenameWrite {
        let meetingKey = meetingID.rawValue.uuidString
        guard try MeetingRecord
            .filter(Column("id") == meetingKey)
            .filter(Column("deletedAt") == nil)
            .fetchCount(db) > 0,
            var record = try SpeakerRecord.fetchOne(db, key: speakerID.rawValue.uuidString),
            record.meetingID == meetingKey,
            record.deletedAt == nil
        else { return .notFound }
        let stored = record.displayName.flatMap(PersonAliasNormalizer.displayName)
        let newKey = newName.flatMap(PersonAliasNormalizer.normalize)
        if record.label == expectedLabel, let newKey,
           stored.flatMap(PersonAliasNormalizer.normalize) == newKey {
            return .renamed(try record.speaker)
        }
        guard record.label == expectedLabel,
              stored == expectedDisplayName.flatMap(PersonAliasNormalizer.displayName)
        else { return .changed(try record.speaker) }
        if let newKey, let clash = try SpeakerRecord
            .filter(Column("meetingID") == meetingKey)
            .filter(Column("deletedAt") == nil)
            .fetchAll(db)
            .first(where: {
                $0.id != record.id && $0.displayName.flatMap(PersonAliasNormalizer.normalize) == newKey
            }),
            let clashName = clash.displayName.flatMap(PersonAliasNormalizer.displayName) {
            return .nameInUse(clashName)
        }
        record.displayName = newName
        record.updatedAt = Date()
        try record.update(db)
        return .renamed(try record.speaker)
    }
}
