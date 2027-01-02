import Foundation
import GRDB
import PortavozCore

extension MeetingStore {
    /// Transcript evidence of a period when the words of a question are not
    /// enough to find it: the moments behind its stored commitments or decisions,
    /// newest meeting first, or for any other question the longest moments of
    /// each meeting in turn. A topic keeps only the moments that mention it.
    public func datedEvidence(
        _ filter: AskDateFilter,
        topic: [String] = [],
        limit: Int
    ) async throws -> [SearchHit] {
        try await database.read { database in
            let rows = try Row.fetchCursor(
                database,
                sql: DatedEvidenceSQL.query(filter.subject),
                arguments: ["start": filter.range.start, "end": filter.range.end])
            var kept: [Row] = []
            while kept.count < limit, let row = try rows.next() {
                if topic.isEmpty || AskQuestionWords.text(row["text"], mentions: topic) { kept.append(row.copy()) }
            }
            return try Self.searchHits(from: kept)
        }
    }
}

private enum DatedEvidenceSQL {
    static func query(_ subject: AskDateFilter.Subject) -> String {
        let evidence = switch subject {
        case .anything: ""
        case .myCommitments: myCommitments
        case .decisions: decisions
        }
        // A merged or split row is evidence when any segment it came from is.
        let segmentScope = evidence.isEmpty ? "" : "AND segment.id IN (\(evidence))"
        let structuralScope = evidence.isEmpty ? "" : """
            AND EXISTS (
                SELECT 1 FROM transcriptStructuralSearchSource AS source
                WHERE source.resultID = structural.resultID AND source.segmentID IN (\(evidence))
            )
            """
        let moments = """
            SELECT segment.id AS segmentID, segment.startTime AS startTime,
                   segment.text AS text, segment.text AS snippet,
                   '0:' || segment.id AS sourceSegmentIDs, \(meetingColumns)
            FROM meeting
            JOIN segment ON segment.meetingID = meeting.id
            WHERE \(meetingScope) \(segmentScope)
              AND segment.deletedAt IS NULL
              AND \(MeetingStore.acceptedSegmentHasNoActiveTextCorrectionSQL)
            UNION ALL
            SELECT segment.id, segment.startTime, corrected.text, corrected.text,
                   '0:' || segment.id, \(meetingColumns)
            FROM meeting
            JOIN segmentCorrectedText AS corrected ON corrected.meetingID = meeting.id
            JOIN segment ON segment.id = corrected.segmentID
            JOIN transcriptCorrectionSearchState AS correctionState ON correctionState.meetingID = meeting.id
            JOIN transcriptCorrection AS correction ON correction.id = corrected.correctionID
            WHERE \(meetingScope) \(segmentScope)
              AND segment.deletedAt IS NULL
              AND \(MeetingStore.currentCorrectedTextSourceSQL)
            UNION ALL
            SELECT structural.resultID, structural.startTime, structural.text, structural.text,
                   (SELECT GROUP_CONCAT(source.ordinal || ':' || source.segmentID, ',')
                    FROM transcriptStructuralSearchSource AS source
                    WHERE source.resultID = structural.resultID), \(meetingColumns)
            FROM meeting
            JOIN transcriptStructuralSearchRow AS structural ON structural.meetingID = meeting.id
            JOIN transcriptCorrectionSearchState AS correctionState ON correctionState.meetingID = meeting.id
            JOIN transcriptCorrection AS correction ON correction.id = structural.correctionID
            WHERE \(meetingScope) \(structuralScope)
              AND \(MeetingStore.currentStructuralTextSourceSQL)
            """
        guard evidence.isEmpty else {
            return moments + "\nORDER BY meetingStartedAt DESC, startTime, segmentID"
        }
        return """
            SELECT *, ROW_NUMBER() OVER (
                PARTITION BY meetingID ORDER BY LENGTH(text) DESC, startTime, segmentID
            ) AS turn
            FROM (\(moments))
            ORDER BY turn, meetingStartedAt DESC, segmentID
            """
    }

    private static let meetingColumns = """
        meeting.id AS meetingID, meeting.title AS title, meeting.startedAt AS meetingStartedAt,
        meeting.transcriptRevision AS transcriptRevision
        """
    private static let meetingScope =
        "meeting.deletedAt IS NULL AND meeting.startedAt >= :start AND meeting.startedAt < :end"

    /// The user's confirmed commitments, and their action items nobody reviewed yet.
    private static let myCommitments = """
        SELECT evidence.segmentID
        FROM commitment
        JOIN commitmentSource AS source ON source.commitmentID = commitment.id
        JOIN commitmentEvidenceSegment AS evidence ON evidence.sourceID = source.id
        WHERE commitment.deletedAt IS NULL
          AND commitment.status IN ('confirmed', 'done')
          AND commitment.assigneeKind = 'me'
          AND evidence.segmentID IS NOT NULL
        UNION
        SELECT evidence.segmentID
        FROM actionItem
        JOIN summary ON summary.id = actionItem.summaryID
        JOIN speaker AS owner ON owner.id = actionItem.ownerSpeakerID AND owner.isMe AND owner.deletedAt IS NULL
        JOIN summaryActionItemEvidence AS item ON item.actionItemID = actionItem.id
        JOIN summaryActionItemEvidenceSegment AS evidence ON evidence.evidenceID = item.id
        WHERE actionItem.deletedAt IS NULL
          AND \(isLatestSummary)
          AND NOT EXISTS (SELECT 1 FROM commitmentSource WHERE commitmentSource.actionItemID = actionItem.id)
          AND NOT EXISTS (
              SELECT 1 FROM commitmentReviewDecision AS review
              WHERE review.actionItemID = actionItem.id
                AND review.deletedAt IS NULL AND review.disposition = 'dismissed'
          )
          AND evidence.segmentID IS NOT NULL
        """

    /// Confirmed decisions, and those of the latest summaries nobody reviewed yet.
    private static let decisions = """
        SELECT evidence.segmentID
        FROM decisionContinuity AS decision
        JOIN decisionContinuitySource AS source ON source.decisionID = decision.id
        JOIN decisionContinuityEvidenceSegment AS evidence ON evidence.sourceID = source.id
        WHERE decision.deletedAt IS NULL
          AND decision.status = 'confirmed'
          AND evidence.segmentID IS NOT NULL
        UNION
        SELECT evidence.segmentID
        FROM summaryDecisionEvidence AS decision
        JOIN summary ON summary.id = decision.summaryID
        JOIN summaryDecisionEvidenceSegment AS evidence ON evidence.decisionID = decision.id
        WHERE \(isLatestSummary)
          AND NOT EXISTS (
              SELECT 1 FROM decisionContinuitySource AS source WHERE source.summaryDecisionID = decision.id
          )
          AND evidence.segmentID IS NOT NULL
        """

    private static let isLatestSummary = """
        summary.deletedAt IS NULL AND NOT EXISTS (
            SELECT 1 FROM summary AS newer
            WHERE newer.meetingID = summary.meetingID AND newer.recipeID = summary.recipeID
              AND newer.deletedAt IS NULL AND newer.version > summary.version
        )
        """
}
