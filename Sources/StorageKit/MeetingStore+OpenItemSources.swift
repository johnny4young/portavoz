import Foundation
import GRDB
import PortavozCore

extension MeetingStore {
    /// Who said each open to-do and who owns it, read on demand for the few
    /// rows Today splits by owner: attribution needs the meeting's corrected transcript,
    /// which an observation would rebuild on every caption.
    public func openItemSources(for itemIDs: [UUID]) async throws -> [UUID: OpenItemSource] {
        let ids = Array(Set(itemIDs.map(\.uuidString)))
        guard !ids.isEmpty else { return [:] }
        return try await database.read { db in
            let evidence = try Self.evidenceSegments(in: db, itemIDs: ids)
            var transcripts: [MeetingID: AttributedTranscript] = [:]
            var speakerIDs: Set<String> = []
            var pending: [PendingSource] = []
            for row in try Row.fetchAll(
                db,
                sql: """
                    SELECT actionItem.id, actionItem.meetingID, actionItem.ownerSpeakerID,
                           commitment.status AS commitmentStatus, commitment.dueAt AS dueAt,
                           commitment.assigneeKind AS assigneeKind,
                           commitment.canonicalPersonID AS assigneePersonID,
                           person.preferredName AS personName
                    FROM actionItem
                    JOIN meeting ON meeting.id = actionItem.meetingID AND meeting.deletedAt IS NULL
                    \(Self.actionItemLatestCommitmentJoinSQL)
                    LEFT JOIN person ON person.id = commitment.canonicalPersonID AND person.deletedAt IS NULL
                    WHERE actionItem.deletedAt IS NULL
                      AND actionItem.id IN (\(databaseQuestionMarks(count: ids.count)))
                    """,
                arguments: StatementArguments(ids)) {
                let id: UUID = try PersistedIdentity.required(row["id"], table: "actionItem", column: "id")
                let meetingID = MeetingID(rawValue: try PersistedIdentity.required(
                    row["meetingID"], table: "actionItem", column: "meetingID"))
                let owner = try PersistedIdentity.optional(
                    row["ownerSpeakerID"], table: "actionItem", column: "ownerSpeakerID"
                ).map(SpeakerID.init(rawValue:))
                var line: OpenItemSource.EvidenceLine?
                if let lines = evidence[id] {
                    if transcripts[meetingID] == nil {
                        // One unreadable meeting must not drop every other item's source.
                        transcripts[meetingID] = (try? Self.readableTranscript(in: db, for: meetingID))
                            ?? AttributedTranscript()
                    }
                    // The first evidence line still in the readable transcript.
                    let segments = transcripts[meetingID]?.segments ?? [:]
                    if let first = lines.first(where: { segments[$0.segment] != nil }),
                       let heard = segments[first.segment] {
                        line = OpenItemSource.EvidenceLine(
                            storedSpeaker: first.rawSpeaker, heardSpeaker: heard.speaker, start: heard.start)
                    }
                }
                let confirmed = (row["commitmentStatus"] as String?) == CommitmentStatus.confirmed.rawValue
                pending.append(PendingSource(
                    id: id, owner: owner, line: line,
                    confirmation: confirmed ? try Self.confirmation(of: row) : nil))
                for speaker in [owner, line?.heardSpeaker].compactMap(\.self) {
                    speakerIDs.insert(speaker.rawValue.uuidString)
                }
            }
            let voices = try Self.liveVoices(in: db, ids: Array(speakerIDs))
            return Dictionary(uniqueKeysWithValues: pending.map { item in
                (item.id, OpenItemSource.attributing(
                    proposedOwner: item.owner, line: item.line, confirmation: item.confirmation, voices: voices))
            })
        }
    }

    private struct PendingSource {
        let id: UUID
        let owner: SpeakerID?
        let line: OpenItemSource.EvidenceLine?
        let confirmation: OpenItemSource.Confirmation?
    }

    private struct EvidenceRef {
        let segment: UUID
        let rawSpeaker: SpeakerID?
    }

    /// Each item's evidence segments in order, with the speaker stored on each.
    private static func evidenceSegments(in db: Database, itemIDs: [String]) throws -> [UUID: [EvidenceRef]] {
        var lines: [UUID: [EvidenceRef]] = [:]
        for row in try Row.fetchAll(
            db,
            sql: """
                SELECT evidence.actionItemID, evidenceSegment.segmentID, segment.speakerID
                FROM summaryActionItemEvidence AS evidence
                JOIN summaryActionItemEvidenceSegment AS evidenceSegment
                  ON evidenceSegment.evidenceID = evidence.id
                LEFT JOIN segment ON segment.id = evidenceSegment.segmentID
                WHERE evidence.actionItemID IN (\(databaseQuestionMarks(count: itemIDs.count)))
                  AND evidenceSegment.segmentID IS NOT NULL
                ORDER BY evidence.actionItemID, evidenceSegment.ordinal
                """,
            arguments: StatementArguments(itemIDs)) {
            let item: UUID = try PersistedIdentity.required(
                row["actionItemID"], table: "summaryActionItemEvidence", column: "actionItemID")
            lines[item, default: []].append(EvidenceRef(
                segment: try PersistedIdentity.required(
                    row["segmentID"], table: "summaryActionItemEvidenceSegment", column: "segmentID"),
                rawSpeaker: try PersistedIdentity.optional(
                    row["speakerID"], table: "segment", column: "speakerID").map(SpeakerID.init(rawValue:))))
        }
        return lines
    }

    private static func confirmation(of row: Row) throws -> OpenItemSource.Confirmation? {
        guard let kind = (row["assigneeKind"] as String?).flatMap(CommitmentAssigneeKind.init(rawValue:)),
              let assignee = CommitmentAssignee(
                  kind: kind,
                  canonicalPersonID: try PersistedIdentity.optional(
                      row["assigneePersonID"], table: "commitment", column: "canonicalPersonID"
                  ).map(PersonID.init(rawValue:)))
        else { return nil }
        return OpenItemSource.Confirmation(assignee: assignee, assigneeName: row["personName"], dueAt: row["dueAt"])
    }

    private static func liveVoices(in db: Database, ids: [String]) throws -> [SpeakerID: OpenItemSource.Voice] {
        guard !ids.isEmpty else { return [:] }
        var voices: [SpeakerID: OpenItemSource.Voice] = [:]
        for row in try Row.fetchAll(
            db,
            sql: """
                SELECT id, isMe, label, displayName, personID FROM speaker
                WHERE deletedAt IS NULL AND id IN (\(databaseQuestionMarks(count: ids.count)))
                """,
            arguments: StatementArguments(ids)) {
            let id = SpeakerID(rawValue: try PersistedIdentity.required(row["id"], table: "speaker", column: "id"))
            voices[id] = OpenItemSource.Voice(
                speakerID: id, isMe: row["isMe"], label: row["label"], displayName: row["displayName"],
                personID: try PersistedIdentity.optional(row["personID"], table: "speaker", column: "personID")
                    .map(PersonID.init(rawValue:)))
        }
        return voices
    }
}
