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

    /// Which corrections are the app's own, for every reader that exempts them.
    static let automaticMergeCorrectionIDsSQL = "SELECT correctionID FROM autoMergeCorrection"

    /// The corrections this device wrote on its own while folding a 1:1, on every
    /// transcript revision. Any other speaker correction is the user's.
    public func automaticMergeCorrectionIDs(for meetingID: MeetingID) async throws -> Set<UUID> {
        try await database.read { try Self.fetchAutomaticMergeCorrectionIDs(meetingID, in: $0) }
    }

    static func fetchAutomaticMergeCorrectionIDs(_ meetingID: MeetingID, in db: Database) throws -> Set<UUID> {
        Set(try String.fetchAll(
            db, sql: "\(automaticMergeCorrectionIDsSQL) WHERE meetingID = ?",
            arguments: [meetingID.rawValue.uuidString]
        ).compactMap(UUID.init(uuidString:)))
    }

    static func recordAutoMergedVoice(
        meetingID: MeetingID,
        voiceID: SpeakerID,
        intoID: SpeakerID,
        at timestamp: Date,
        in db: Database
    ) throws {
        try db.execute(
            sql: """
                INSERT INTO autoMergedVoice (meetingID, voiceID, intoID, createdAt)
                VALUES (?, ?, ?, ?)
                ON CONFLICT(meetingID, voiceID) DO UPDATE SET
                    intoID = excluded.intoID,
                    createdAt = excluded.createdAt
                """,
            arguments: [
                meetingID.rawValue.uuidString, voiceID.rawValue.uuidString,
                intoID.rawValue.uuidString, timestamp
            ])
    }

    /// Replay replaces the speaker rows this device-local provenance hangs from.
    static func restoreAutoMergedVoices(
        _ rows: [Row],
        speakers: [MeetingSyncTimed<Speaker>],
        in db: Database
    ) throws {
        let live = Set(speakers.map(\.value.id.rawValue.uuidString))
        for row in rows where live.contains(row["voiceID"]) && live.contains(row["intoID"]) {
            try db.execute(
                sql: "INSERT INTO autoMergedVoice (meetingID, voiceID, intoID, createdAt) VALUES (?, ?, ?, ?)",
                arguments: [
                    row["meetingID"] as DatabaseValue, row["voiceID"] as DatabaseValue,
                    row["intoID"] as DatabaseValue, row["createdAt"] as DatabaseValue
                ])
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
