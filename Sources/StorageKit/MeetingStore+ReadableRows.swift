import Foundation
import GRDB
import PortavozCore

extension MeetingStore {
    /// Each live meeting's readable rows, composed as Meeting Detail composes
    /// them. Throws when any meeting's correction history is malformed, so a
    /// caller that must isolate meetings reads them one at a time.
    static func readableRows(
        in db: Database, for meetingIDs: [MeetingID]
    ) throws -> [MeetingID: [TranscriptRow]] {
        guard !meetingIDs.isEmpty else { return [:] }
        let ids = meetingIDs.map { $0.rawValue.uuidString }
        let placeholders = databaseQuestionMarks(count: ids.count)
        let meetings = try Row.fetchAll(
            db,
            sql: """
                SELECT meeting.id, meeting.transcriptRevision AS revision,
                       EXISTS (
                           SELECT 1 FROM transcriptCorrection AS correction
                           WHERE correction.meetingID = meeting.id) AS corrected
                FROM meeting
                WHERE meeting.deletedAt IS NULL AND meeting.id IN (\(placeholders))
                """,
            arguments: StatementArguments(ids))
        let segments = try finalSegments(in: db, placeholders: placeholders, ids: ids)
        var rows: [MeetingID: [TranscriptRow]] = [:]
        for row in meetings {
            let key: String = row["id"]
            let id = MeetingID(rawValue: try PersistedIdentity.required(key, table: "meeting", column: "id"))
            let revision: Int = row["revision"]
            let history = row["corrected"] as Bool
                ? try fetchTranscriptCorrectionHistory(meetingID: id, in: db)
                : []
            rows[id] = try TranscriptRowComposition.readableRows(
                history: history, meetingID: id, baseTranscriptRevision: revision,
                segments: segments[key] ?? [])
        }
        return rows
    }

    /// Final, live segments by meeting key, without the embedding columns.
    private static func finalSegments(
        in db: Database, placeholders: String, ids: [String]
    ) throws -> [String: [TranscriptSegment]] {
        var segments: [String: [TranscriptSegment]] = [:]
        for row in try Row.fetchAll(
            db,
            sql: """
                SELECT id, meetingID, speakerID, channel, text, language,
                       startTime, endTime, confidence
                FROM segment
                WHERE deletedAt IS NULL AND isFinal = 1 AND meetingID IN (\(placeholders))
                """,
            arguments: StatementArguments(ids)) {
            let key: String = row["meetingID"]
            let rawChannel: String = row["channel"]
            guard let channel = AudioChannel(rawValue: rawChannel) else {
                throw StorageError.invalidPersistedValue(table: "segment", column: "channel", value: rawChannel)
            }
            segments[key, default: []].append(TranscriptSegment(
                id: try PersistedIdentity.required(row["id"], table: "segment", column: "id"),
                meetingID: MeetingID(rawValue: try PersistedIdentity.required(
                    key, table: "segment", column: "meetingID")),
                speakerID: try PersistedIdentity.optional(
                    row["speakerID"], table: "segment", column: "speakerID").map(SpeakerID.init(rawValue:)),
                channel: channel,
                text: row["text"],
                language: row["language"],
                startTime: row["startTime"],
                endTime: row["endTime"],
                confidence: row["confidence"],
                isFinal: true))
        }
        return segments
    }
}
