import Foundation
import GRDB
import PortavozCore

extension MeetingStore {
    /// Returns correction-aware `SearchHit`s backed by stored commitments or decisions inside `dateRange`.
    public func dateScopedEvidence(
        intent: AskQueryIntent,
        dateRange: AskDateRange,
        meetingID: MeetingID? = nil,
        limit: Int
    ) async throws -> [SearchHit] {
        guard limit > 0, intent != .general else { return [] }
        return try await database.read { database in
            let segmentIDs = try Self.evidenceSegmentIDs(
                intent: intent,
                dateRange: dateRange,
                meetingID: meetingID,
                in: database)
            guard !segmentIDs.isEmpty else { return [] }
            let hydrated = try Self.hydrateCorrectionAwareHits(
                forSegmentIDs: segmentIDs,
                dateRange: dateRange,
                meetingID: meetingID,
                in: database)
            return Self.sortAndDeduplicate(hydrated, limit: limit)
        }
    }

    /// Returns bounded, correction-aware transcript hits inside `dateRange` for date-only questions.
    public func dateRangeFallbackHits(
        in dateRange: AskDateRange,
        meetingID: MeetingID? = nil,
        limit: Int
    ) async throws -> [SearchHit] {
        guard limit > 0 else { return [] }
        return try await database.read { database in
            let hits = try Self.fetchDateRangeTranscriptHits(
                in: dateRange,
                meetingID: meetingID,
                limit: limit,
                database: database)
            return Self.sortAndDeduplicate(hits, limit: limit)
        }
    }

    private static func evidenceSegmentIDs(
        intent: AskQueryIntent,
        dateRange: AskDateRange,
        meetingID: MeetingID?,
        in database: Database
    ) throws -> [String] {
        let meetingFilter = meetingID == nil ? "" : "AND meeting.id = ?"
        let sql: String
        switch intent {
        case .commitments:
            sql = DateRangeEvidenceSQL.commitments(meetingFilter: meetingFilter)
        case .decisions:
            sql = DateRangeEvidenceSQL.decisions(meetingFilter: meetingFilter)
        case .general:
            return []
        }
        var arguments = StatementArguments()
        for _ in 0..<2 {
            arguments += [dateRange.startInclusive, dateRange.endExclusive]
            if let meetingID { arguments += [meetingID.rawValue.uuidString] }
        }
        return try String.fetchAll(database, sql: sql, arguments: arguments)
    }

    private static func hydrateCorrectionAwareHits(
        forSegmentIDs segmentIDs: [String],
        dateRange: AskDateRange,
        meetingID: MeetingID?,
        in database: Database
    ) throws -> [SearchHit] {
        var hits: [SearchHit] = []
        let meetingFilter = meetingID == nil ? "" : "AND meeting.id = ?"
        for lowerBound in stride(from: 0, to: segmentIDs.count, by: 400) {
            let chunk = Array(segmentIDs[lowerBound..<min(lowerBound + 400, segmentIDs.count)])
            let marks = databaseQuestionMarks(count: chunk.count)
            var args = StatementArguments(chunk)
            args += [dateRange.startInclusive, dateRange.endExclusive]
            if let meetingID { args += [meetingID.rawValue.uuidString] }

            for sql in DateRangeEvidenceSQL.hydrationLanes(marks: marks, meetingFilter: meetingFilter) {
                let rows = try Row.fetchAll(database, sql: sql, arguments: args)
                hits.append(contentsOf: try decodeHits(rows))
            }
        }
        return hits
    }

    private static func fetchDateRangeTranscriptHits(
        in dateRange: AskDateRange,
        meetingID: MeetingID?,
        limit: Int,
        database: Database
    ) throws -> [SearchHit] {
        let meetingFilter = meetingID == nil ? "" : "AND meeting.id = ?"
        var args = StatementArguments()
        for _ in 0..<3 {
            args += [dateRange.startInclusive, dateRange.endExclusive]
            if let meetingID { args += [meetingID.rawValue.uuidString] }
            args += [limit]
        }
        let rows = try Row.fetchAll(
            database,
            sql: DateRangeEvidenceSQL.fallbackTranscripts(meetingFilter: meetingFilter),
            arguments: args)
        return try decodeHits(rows)
    }

    private static func decodeHits(_ rows: [Row]) throws -> [SearchHit] {
        try rows.map { row in
            let resultID = try PersistedIdentity.required(
                row["segmentID"], table: "segment", column: "id")
            let sourceIDs = try sourceSegmentIDs(
                row["sourceSegmentIDs"],
                resultID: resultID.uuidString)
            let text: String = row["text"]
            return SearchHit(
                meetingID: MeetingID(rawValue: try PersistedIdentity.required(
                    row["meetingID"], table: "segment", column: "meetingID")),
                meetingTitle: row["title"],
                resultID: resultID,
                sourceSegmentIDs: sourceIDs,
                text: text,
                snippet: text,
                startTime: row["startTime"],
                transcriptRevision: row["transcriptRevision"],
                meetingStartedAt: row["meetingStartedAt"])
        }
    }

    private static func sortAndDeduplicate(_ hits: [SearchHit], limit: Int) -> [SearchHit] {
        var seen = Set<UUID>()
        let unique = hits.filter { seen.insert($0.resultID).inserted }
        let sorted = unique.sorted { left, right in
            let leftDate = left.meetingStartedAt ?? .distantPast
            let rightDate = right.meetingStartedAt ?? .distantPast
            if leftDate != rightDate { return leftDate > rightDate }
            if left.startTime != right.startTime { return left.startTime < right.startTime }
            return left.resultID.uuidString < right.resultID.uuidString
        }
        return Array(sorted.prefix(limit))
    }
}

private enum DateRangeEvidenceSQL {
    static func commitments(meetingFilter: String) -> String {
        """
        SELECT DISTINCT segment.id AS segmentID
        FROM commitment AS c
        JOIN commitmentSource AS cs ON cs.commitmentID = c.id
        JOIN commitmentEvidenceSegment AS ces ON ces.sourceID = cs.id
        JOIN segment ON segment.id = ces.segmentID
        JOIN meeting ON meeting.id = segment.meetingID
        WHERE c.deletedAt IS NULL
          AND c.status IN ('confirmed', 'done')
          AND ces.segmentID IS NOT NULL
          AND segment.deletedAt IS NULL
          AND meeting.deletedAt IS NULL
          AND meeting.startedAt >= ?
          AND meeting.startedAt < ?
          \(meetingFilter)
        UNION
        SELECT DISTINCT segment.id AS segmentID
        FROM actionItem AS ai
        JOIN summary AS s ON s.id = ai.summaryID
        JOIN summaryActionItemEvidence AS saie ON saie.actionItemID = ai.id
        JOIN summaryActionItemEvidenceSegment AS saies ON saies.evidenceID = saie.id
        JOIN segment ON segment.id = saies.segmentID
        JOIN meeting ON meeting.id = segment.meetingID
        WHERE ai.deletedAt IS NULL
          AND s.deletedAt IS NULL
          AND s.version = (
              SELECT MAX(s2.version) FROM summary AS s2
              WHERE s2.meetingID = s.meetingID AND s2.recipeID = s.recipeID AND s2.deletedAt IS NULL
          )
          AND NOT EXISTS (SELECT 1 FROM commitmentSource AS cs WHERE cs.actionItemID = ai.id)
          AND NOT EXISTS (
              SELECT 1 FROM commitmentReviewDecision AS r
              WHERE r.actionItemID = ai.id AND r.deletedAt IS NULL AND r.disposition = 'dismissed'
          )
          AND saies.segmentID IS NOT NULL
          AND segment.deletedAt IS NULL
          AND meeting.deletedAt IS NULL
          AND meeting.startedAt >= ?
          AND meeting.startedAt < ?
          \(meetingFilter)
        """
    }

    static func decisions(meetingFilter: String) -> String {
        """
        SELECT DISTINCT segment.id AS segmentID
        FROM decisionContinuity AS dc
        JOIN decisionContinuitySource AS dcs ON dcs.decisionID = dc.id
        JOIN decisionContinuityEvidenceSegment AS dces ON dces.sourceID = dcs.id
        JOIN segment ON segment.id = dces.segmentID
        JOIN meeting ON meeting.id = segment.meetingID
        WHERE dc.deletedAt IS NULL
          AND dc.status = 'confirmed'
          AND segment.deletedAt IS NULL
          AND meeting.deletedAt IS NULL
          AND meeting.startedAt >= ?
          AND meeting.startedAt < ?
          \(meetingFilter)
        UNION
        SELECT DISTINCT segment.id AS segmentID
        FROM summaryDecisionEvidence AS sde
        JOIN summary AS s ON s.id = sde.summaryID
        JOIN summaryDecisionEvidenceSegment AS sdes ON sdes.decisionID = sde.id
        JOIN segment ON segment.id = sdes.segmentID
        JOIN meeting ON meeting.id = segment.meetingID
        WHERE s.deletedAt IS NULL
          AND s.version = (
              SELECT MAX(s2.version) FROM summary AS s2
              WHERE s2.meetingID = s.meetingID AND s2.recipeID = s.recipeID AND s2.deletedAt IS NULL
          )
          AND NOT EXISTS (SELECT 1 FROM decisionContinuitySource AS dcs WHERE dcs.summaryDecisionID = sde.id)
          AND sdes.segmentID IS NOT NULL
          AND segment.deletedAt IS NULL
          AND meeting.deletedAt IS NULL
          AND meeting.startedAt >= ?
          AND meeting.startedAt < ?
          \(meetingFilter)
        """
    }

    static func hydrationLanes(marks: String, meetingFilter: String) -> [String] {
        [
            """
            SELECT segment.id AS segmentID, segment.meetingID AS meetingID,
                   segment.startTime AS startTime, segment.text AS text,
                   meeting.title AS title, meeting.startedAt AS meetingStartedAt,
                   meeting.transcriptRevision AS transcriptRevision,
                   '0:' || segment.id AS sourceSegmentIDs
            FROM segment
            JOIN meeting ON meeting.id = segment.meetingID
            WHERE segment.id IN (\(marks))
              AND segment.deletedAt IS NULL
              AND meeting.deletedAt IS NULL
              AND meeting.startedAt >= ?
              AND meeting.startedAt < ?
              \(meetingFilter)
              AND \(MeetingStore.acceptedSegmentHasNoActiveTextCorrectionSQL)
            """,
            """
            SELECT segment.id AS segmentID, corrected.meetingID AS meetingID,
                   segment.startTime AS startTime, corrected.text AS text,
                   meeting.title AS title, meeting.startedAt AS meetingStartedAt,
                   meeting.transcriptRevision AS transcriptRevision,
                   '0:' || segment.id AS sourceSegmentIDs
            FROM segmentCorrectedText AS corrected
            JOIN segment ON segment.id = corrected.segmentID
            JOIN meeting ON meeting.id = corrected.meetingID
            JOIN transcriptCorrectionSearchState AS correctionState ON correctionState.meetingID = corrected.meetingID
            JOIN transcriptCorrection AS correction ON correction.id = corrected.correctionID
            WHERE segment.id IN (\(marks))
              AND segment.deletedAt IS NULL
              AND meeting.deletedAt IS NULL
              AND meeting.startedAt >= ?
              AND meeting.startedAt < ?
              \(meetingFilter)
              AND \(MeetingStore.currentCorrectedTextSourceSQL)
            """,
            """
            SELECT DISTINCT structural.resultID AS segmentID, structural.meetingID AS meetingID,
                   structural.startTime AS startTime, structural.text AS text,
                   meeting.title AS title, meeting.startedAt AS meetingStartedAt,
                   meeting.transcriptRevision AS transcriptRevision,
                   (SELECT GROUP_CONCAT(src.ordinal || ':' || src.segmentID, ',')
                    FROM transcriptStructuralSearchSource AS src
                    WHERE src.resultID = structural.resultID) AS sourceSegmentIDs
            FROM transcriptStructuralSearchRow AS structural
            JOIN transcriptStructuralSearchSource AS matched ON matched.resultID = structural.resultID
            JOIN meeting ON meeting.id = structural.meetingID
            JOIN transcriptCorrectionSearchState AS correctionState ON correctionState.meetingID = structural.meetingID
            JOIN transcriptCorrection AS correction ON correction.id = structural.correctionID
            WHERE matched.segmentID IN (\(marks))
              AND meeting.deletedAt IS NULL
              AND meeting.startedAt >= ?
              AND meeting.startedAt < ?
              \(meetingFilter)
              AND \(MeetingStore.currentStructuralTextSourceSQL)
            """
        ]
    }

    static func fallbackTranscripts(meetingFilter: String) -> String {
        """
        SELECT * FROM (
            SELECT segment.id AS segmentID, segment.meetingID AS meetingID,
                   segment.startTime AS startTime, segment.text AS text,
                   meeting.title AS title, meeting.startedAt AS meetingStartedAt,
                   meeting.transcriptRevision AS transcriptRevision,
                   '0:' || segment.id AS sourceSegmentIDs
            FROM segment
            JOIN meeting ON meeting.id = segment.meetingID
            WHERE segment.deletedAt IS NULL
              AND meeting.deletedAt IS NULL AND meeting.startedAt >= ? AND meeting.startedAt < ?
              \(meetingFilter)
              AND \(MeetingStore.acceptedSegmentHasNoActiveTextCorrectionSQL)
            ORDER BY meeting.startedAt DESC, segment.startTime ASC, segment.id ASC
            LIMIT ?
        )
        UNION ALL
        SELECT * FROM (
            SELECT segment.id AS segmentID, corrected.meetingID AS meetingID,
                   segment.startTime AS startTime, corrected.text AS text,
                   meeting.title AS title, meeting.startedAt AS meetingStartedAt,
                   meeting.transcriptRevision AS transcriptRevision,
                   '0:' || segment.id AS sourceSegmentIDs
            FROM segmentCorrectedText AS corrected
            JOIN segment ON segment.id = corrected.segmentID
            JOIN meeting ON meeting.id = corrected.meetingID
            JOIN transcriptCorrectionSearchState AS correctionState ON correctionState.meetingID = corrected.meetingID
            JOIN transcriptCorrection AS correction ON correction.id = corrected.correctionID
            WHERE segment.deletedAt IS NULL
              AND meeting.deletedAt IS NULL AND meeting.startedAt >= ? AND meeting.startedAt < ?
              \(meetingFilter)
              AND \(MeetingStore.currentCorrectedTextSourceSQL)
            ORDER BY meeting.startedAt DESC, segment.startTime ASC, segment.id ASC
            LIMIT ?
        )
        UNION ALL
        SELECT * FROM (
            SELECT structural.resultID AS segmentID, structural.meetingID AS meetingID,
                   structural.startTime AS startTime, structural.text AS text,
                   meeting.title AS title, meeting.startedAt AS meetingStartedAt,
                   meeting.transcriptRevision AS transcriptRevision,
                   (SELECT GROUP_CONCAT(src.ordinal || ':' || src.segmentID, ',')
                    FROM transcriptStructuralSearchSource AS src
                    WHERE src.resultID = structural.resultID) AS sourceSegmentIDs
            FROM transcriptStructuralSearchRow AS structural
            JOIN meeting ON meeting.id = structural.meetingID
            JOIN transcriptCorrectionSearchState AS correctionState ON correctionState.meetingID = structural.meetingID
            JOIN transcriptCorrection AS correction ON correction.id = structural.correctionID
            WHERE meeting.deletedAt IS NULL AND meeting.startedAt >= ? AND meeting.startedAt < ?
              \(meetingFilter)
              AND \(MeetingStore.currentStructuralTextSourceSQL)
            ORDER BY meeting.startedAt DESC, structural.startTime ASC, structural.resultID ASC
            LIMIT ?
        )
        """
    }
}
