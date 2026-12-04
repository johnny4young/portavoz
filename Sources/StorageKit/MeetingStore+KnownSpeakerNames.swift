import Foundation
import GRDB
import PortavozCore

/// Names already given to voices, as the rename sheet offers them.
public struct StoredSpeakerNames: Equatable, Sendable {
    public let meetingStartedAt: Date
    /// Names the meeting's replaced cast carried, newest first.
    public let previousCast: [String]
    public let people: [String]
    /// Names in other meetings, most recent meeting first.
    public let recent: [String]
}

extension MeetingStore {
    /// Nil when the meeting does not exist.
    public func storedSpeakerNames(for meetingID: MeetingID, recentLimit: Int) async throws -> StoredSpeakerNames? {
        let key = meetingID.rawValue.uuidString
        return try await database.read { db in
            guard let startedAt = try Date.fetchOne(
                db,
                sql: "SELECT startedAt FROM meeting WHERE id = ? AND deletedAt IS NULL",
                arguments: [key])
            else { return nil }
            let previousCast = try String.fetchAll(
                db,
                sql: """
                    SELECT displayName FROM speaker
                    WHERE meetingID = ? AND deletedAt IS NOT NULL AND isMe = 0
                      AND displayName IS NOT NULL AND trim(displayName) <> ''
                    GROUP BY displayName
                    ORDER BY MAX(updatedAt) DESC, displayName
                    """,
                arguments: [key])
            let people = try String.fetchAll(
                db,
                sql: "SELECT preferredName FROM person WHERE deletedAt IS NULL ORDER BY updatedAt DESC, id")
            let recent = try String.fetchAll(
                db,
                sql: """
                    SELECT speaker.displayName FROM speaker
                    JOIN meeting ON meeting.id = speaker.meetingID
                    WHERE speaker.deletedAt IS NULL AND meeting.deletedAt IS NULL
                      AND speaker.isMe = 0 AND speaker.meetingID <> ?
                      AND speaker.displayName IS NOT NULL AND trim(speaker.displayName) <> ''
                    GROUP BY speaker.displayName
                    ORDER BY MAX(meeting.startedAt) DESC, speaker.displayName
                    LIMIT ?
                    """,
                arguments: [key, max(recentLimit, 0)])
            return StoredSpeakerNames(
                meetingStartedAt: startedAt, previousCast: previousCast, people: people, recent: recent)
        }
    }
}
