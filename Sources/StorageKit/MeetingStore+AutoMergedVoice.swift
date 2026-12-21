import Foundation
import GRDB
import PortavozCore

extension MeetingStore {
    /// Mapping of `voiceID -> intoID` for voices folded automatically during
    /// post-capture 1:1 consolidation on this device.
    public func autoMergedVoiceTargets(for meetingID: MeetingID) async throws -> [SpeakerID: SpeakerID] {
        let key = meetingID.rawValue.uuidString
        return try await database.read { db in
            let rows = try Row.fetchAll(
                db,
                sql: """
                    SELECT autoMergedVoice.voiceID, autoMergedVoice.intoID
                    FROM autoMergedVoice
                    JOIN meeting ON meeting.id = autoMergedVoice.meetingID AND meeting.deletedAt IS NULL
                    WHERE autoMergedVoice.meetingID = ?
                    """,
                arguments: [key])
            var targets: [SpeakerID: SpeakerID] = [:]
            targets.reserveCapacity(rows.count)
            for row in rows {
                guard let voiceRaw: String = row["voiceID"],
                      let intoRaw: String = row["intoID"],
                      let voiceUUID = UUID(uuidString: voiceRaw),
                      let intoUUID = UUID(uuidString: intoRaw),
                      voiceUUID != intoUUID
                else { continue }
                targets[SpeakerID(rawValue: voiceUUID)] = SpeakerID(rawValue: intoUUID)
            }
            return targets
        }
    }

    public func autoMergedVoiceIDs(for meetingID: MeetingID) async throws -> Set<SpeakerID> {
        Set(try await autoMergedVoiceTargets(for: meetingID).keys)
    }

    public func recordAutoMergedVoice(
        meetingID: MeetingID,
        voiceID: SpeakerID,
        intoID: SpeakerID,
        at timestamp: Date = Date()
    ) async throws {
        guard voiceID != intoID else { return }
        let meetingKey = meetingID.rawValue.uuidString
        let voiceKey = voiceID.rawValue.uuidString
        let intoKey = intoID.rawValue.uuidString
        try await database.write { db in
            let live = try Int.fetchOne(
                db,
                sql: "SELECT 1 FROM meeting WHERE id = ? AND deletedAt IS NULL",
                arguments: [meetingKey]) != nil
            guard live else { return }
            try db.execute(
                sql: """
                    INSERT INTO autoMergedVoice (meetingID, voiceID, intoID, createdAt)
                    VALUES (?, ?, ?, ?)
                    ON CONFLICT(meetingID, voiceID) DO UPDATE SET
                        intoID = excluded.intoID,
                        createdAt = excluded.createdAt
                    """,
                arguments: [meetingKey, voiceKey, intoKey, timestamp])
        }
    }

    public func clearAutoMergedVoice(meetingID: MeetingID, voiceID: SpeakerID) async throws {
        try await database.write { db in
            try db.execute(
                sql: "DELETE FROM autoMergedVoice WHERE meetingID = ? AND voiceID = ?",
                arguments: [meetingID.rawValue.uuidString, voiceID.rawValue.uuidString])
        }
    }
}
