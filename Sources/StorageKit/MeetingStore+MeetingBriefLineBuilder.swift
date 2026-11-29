import Foundation
import GRDB
import PortavozCore

extension MeetingStore {
    struct AttributedTranscript {
        /// Live speakers with attributed speech, most talkative first.
        var speakers: [SpeakerID] = []
        var spoken: [SpeakerID: [MeetingBriefLines.Spoken]] = [:]
        /// Who an accepted segment reads as, and when its first row starts.
        var segments: [UUID: (speaker: SpeakerID, start: TimeInterval)] = [:]
        /// Who each readable row reads as, by row ID.
        var lines: [UUID: SpeakerID] = [:]
        /// Every effective split part, heard or not.
        var splitParts: Set<UUID> = []
    }

    /// The lines a rebuild stores, per person, chosen by `MeetingBriefLines.select`.
    static func buildMeetingBriefLines(
        in db: Database, for meetingID: MeetingID
    ) throws -> [(speakerID: SpeakerID, lines: [MeetingBriefLines.Line])] {
        let transcript = try readableTranscript(in: db, for: meetingID)
        guard !transcript.speakers.isEmpty else { return [] }
        var tracked = try commitmentLines(in: db, for: meetingID, transcript: transcript)
        for (speaker, questions) in try questionLines(in: db, for: meetingID, transcript: transcript) {
            tracked[speaker, default: []] += questions
        }
        return MeetingBriefLines.select(
            speakers: transcript.speakers, tracked: tracked, spoken: transcript.spoken)
    }

    /// The readable rows of live speakers, the reading Meeting Detail and the
    /// voice strip share.
    static func readableTranscript(
        in db: Database, for meetingID: MeetingID
    ) throws -> AttributedTranscript {
        guard let rows = try readableRows(in: db, for: [meetingID])[meetingID] else {
            return AttributedTranscript()
        }
        let live = Set(try String.fetchAll(
            db, sql: "SELECT id FROM speaker WHERE deletedAt IS NULL AND meetingID = ?",
            arguments: [meetingID.rawValue.uuidString]).compactMap(UUID.init(uuidString:)))
        var transcript = AttributedTranscript()
        // Only a split gives one accepted segment several rows.
        let rowsPerSource = Dictionary(rows.flatMap(\.sourceSegmentIDs).map { ($0, 1) }, uniquingKeysWith: +)
        transcript.splitParts = Set(rows.filter { row in
            row.sourceSegmentIDs.count == 1 && rowsPerSource[row.sourceSegmentIDs[0], default: 0] > 1
        }.map(\.id))
        var talk: [SpeakerID: (seconds: TimeInterval, firstHeard: TimeInterval)] = [:]
        for row in rows where row.startTime.isFinite {
            guard let speaker = row.speakerID, live.contains(speaker.rawValue) else { continue }
            let seconds = row.endTime.isFinite && row.endTime > row.startTime ? row.endTime - row.startTime : 0
            let known = talk[speaker]
            talk[speaker] = ((known?.seconds ?? 0) + seconds, known?.firstHeard ?? row.startTime)
            transcript.spoken[speaker, default: []].append(MeetingBriefLines.Spoken(
                segmentID: row.sourceSegmentIDs.first, text: row.text, start: row.startTime,
                sourceSegmentIDs: row.sourceSegmentIDs))
            transcript.lines[row.id] = speaker
            for segment in row.sourceSegmentIDs where transcript.segments[segment] == nil {
                transcript.segments[segment] = (speaker, row.startTime)
            }
        }
        transcript.speakers = talk
            .sorted { first, second in
                (second.value.seconds, first.value.firstHeard, first.key.rawValue.uuidString)
                    < (first.value.seconds, second.value.firstHeard, second.key.rawValue.uuidString)
            }
            .map(\.key)
        return transcript
    }

    /// Owned action items of each recipe's latest live snapshot, the rule open
    /// items use. A confirmed commitment's status wins over the checkbox.
    private static func commitmentLines(
        in db: Database, for meetingID: MeetingID, transcript: AttributedTranscript
    ) throws -> [SpeakerID: [MeetingBriefLines.Line]] {
        let rows = try ownedActionItemRows(in: db, for: meetingID)
        func ownerID(of row: Row) throws -> SpeakerID {
            SpeakerID(rawValue: try PersistedIdentity.required(
                row["ownerSpeakerID"], table: "actionItem", column: "ownerSpeakerID"))
        }
        func trimmedText(of row: Row) -> String {
            (row["text"] as String).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        var lines: [SpeakerID: [MeetingBriefLines.Line]] = [:]
        // A dismissed item stays hidden when another recipe repeats it.
        var seen: [SpeakerID: Set<String>] = [:]
        for row in rows where (row["commitmentStatus"] as String?) == CommitmentStatus.dismissed.rawValue {
            seen[try ownerID(of: row), default: []].insert(MeetingBriefLines.foldedKey(trimmedText(of: row)))
        }
        for row in rows {
            let owner = try ownerID(of: row)
            let text = trimmedText(of: row)
            let status: MeetingBriefLines.Status
            switch try (row["commitmentStatus"] as String?).map(commitmentStatus) {
            case .dismissed: continue
            case .done: status = .closed
            case .confirmed: status = .open(due: row["dueAt"])
            case nil: status = row["isDone"] ? .closed : .open(due: nil)
            }
            // Two recipes can state the same item.
            guard !text.isEmpty,
                  seen[owner, default: []].insert(MeetingBriefLines.foldedKey(text)).inserted
            else { continue }
            let segment = try PersistedIdentity.optional(
                row["segmentID"], table: "summaryActionItemEvidenceSegment", column: "segmentID")
            let evidence = segment.flatMap { id in transcript.segments[id].map { (id: id, start: $0.start) } }
            lines[owner, default: []].append(MeetingBriefLines.Line(
                kind: .commitment, text: text, segmentID: evidence?.id,
                time: max(0, evidence?.start ?? 0), status: status))
        }
        return lines.mapValues(MeetingBriefLines.pendingFirst)
    }

    /// Joins `commitment` to the live commitment an action item most recently fed.
    static let actionItemLatestCommitmentJoinSQL = """
        LEFT JOIN commitment ON commitment.id = (
            SELECT source.commitmentID FROM commitmentSource AS source
            JOIN commitment AS confirmed
              ON confirmed.id = source.commitmentID AND confirmed.deletedAt IS NULL
            WHERE source.actionItemID = actionItem.id
            ORDER BY source.firstSeenAt DESC, source.id LIMIT 1)
        """

    private static func ownedActionItemRows(in db: Database, for meetingID: MeetingID) throws -> [Row] {
        try Row.fetchAll(
            db,
            sql: """
                SELECT actionItem.text, actionItem.ownerSpeakerID, actionItem.isDone,
                       (SELECT evidenceSegment.segmentID
                        FROM summaryActionItemEvidence AS evidence
                        JOIN summaryActionItemEvidenceSegment AS evidenceSegment
                          ON evidenceSegment.evidenceID = evidence.id
                        WHERE evidence.actionItemID = actionItem.id
                          AND evidenceSegment.segmentID IS NOT NULL
                        ORDER BY evidenceSegment.ordinal LIMIT 1) AS segmentID,
                       commitment.status AS commitmentStatus, commitment.dueAt AS dueAt
                FROM actionItem
                JOIN summary ON summary.id = actionItem.summaryID AND summary.deletedAt IS NULL
                \(actionItemLatestCommitmentJoinSQL)
                WHERE actionItem.meetingID = ? AND actionItem.deletedAt IS NULL
                  AND actionItem.ownerSpeakerID IS NOT NULL
                  AND summary.version = (
                      SELECT MAX(version) FROM summary latest
                      WHERE latest.meetingID = summary.meetingID
                        AND latest.recipeID = summary.recipeID
                        AND latest.deletedAt IS NULL)
                ORDER BY actionItem.createdAt, actionItem.rowid
                """,
            arguments: [meetingID.rawValue.uuidString])
    }

    private static func questionLines(
        in db: Database, for meetingID: MeetingID, transcript: AttributedTranscript
    ) throws -> [SpeakerID: [MeetingBriefLines.Line]] {
        let rows = try Row.fetchAll(
            db,
            sql: """
                SELECT text, status, primarySegmentID FROM meetingQuestion
                WHERE sourceMeetingID = ? AND deletedAt IS NULL AND status IN ('open', 'resolved')
                ORDER BY openedAt, id
                """,
            arguments: [meetingID.rawValue.uuidString])
        var lines: [SpeakerID: [MeetingBriefLines.Line]] = [:]
        for row in rows {
            let segment = try PersistedIdentity.required(
                row["primarySegmentID"], table: "meetingQuestion", column: "primarySegmentID")
            guard let asked = transcript.segments[segment] else { continue }
            lines[asked.speaker, default: []].append(MeetingBriefLines.Line(
                kind: .question, text: row["text"], segmentID: segment, time: max(0, asked.start),
                status: try questionStatus(row["status"]) == .open ? .unresolved : .closed))
        }
        return lines.mapValues(MeetingBriefLines.pendingFirst)
    }

    private static func commitmentStatus(_ raw: String) throws -> CommitmentStatus {
        guard let status = CommitmentStatus(rawValue: raw) else {
            throw StorageError.invalidPersistedValue(table: "commitment", column: "status", value: raw)
        }
        return status
    }

    private static func questionStatus(_ raw: String) throws -> MeetingQuestionStatus {
        guard let status = MeetingQuestionStatus(rawValue: raw) else {
            throw StorageError.invalidPersistedValue(table: "meetingQuestion", column: "status", value: raw)
        }
        return status
    }
}
