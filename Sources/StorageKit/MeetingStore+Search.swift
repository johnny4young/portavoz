import Foundation
import GRDB
import PortavozCore

// Full-text (FTS5) search. Split out of MeetingStore.swift so the core type stays small.
extension MeetingStore {
    // MARK: - Full-text search

    /// `requireAll: false` turns the tokens into an OR query — what a
    /// natural-language QUESTION needs (AND of every question word almost
    /// never matches a transcript).
    public func search(
        _ query: String,
        meetingID: MeetingID? = nil,
        limit: Int = 20,
        requireAll: Bool = true,
        dateRange: AskDateRange? = nil
    ) async throws -> [SearchHit] {
        let match = Self.ftsQuery(from: query, requireAll: requireAll)
        guard !match.isEmpty else { return [] }
        return try await database.read { db in
            try Self.fetchSearch(
                in: db,
                match: match,
                meetingID: meetingID,
                limit: limit,
                dateRange: dateRange)
        }
    }

    static func fetchSearch(
        in database: Database,
        match: String,
        meetingID: MeetingID? = nil,
        limit: Int,
        dateRange: AskDateRange? = nil
    ) throws -> [SearchHit] {
        guard limit > 0 else { return [] }
        // Three lanes, one retrieval contract: accepted text for segments
        // without an active text-affecting correction, corrected text
        // (T28b/D313) under accepted identity, and structural split/merge text
        // (T28/D334) under stable result identity with accepted provenance.
        // Active targets can never also serve from the accepted lane.
        let sql: String
        var arguments = StatementArguments()
        if let meetingID {
            sql = dateRange == nil
                ? CorrectionAwareSearchSQL.meetingQuery
                : CorrectionAwareSearchSQL.meetingDateQuery
            let key = meetingID.rawValue.uuidString
            for _ in 0..<3 {
                arguments += [match, key]
                if let dateRange {
                    arguments += [dateRange.startInclusive, dateRange.endExclusive]
                }
                arguments += [limit]
            }
            arguments += [limit]
        } else {
            sql = dateRange == nil
                ? CorrectionAwareSearchSQL.libraryQuery
                : CorrectionAwareSearchSQL.libraryDateQuery
            for _ in 0..<3 {
                arguments += [match]
                if let dateRange {
                    arguments += [dateRange.startInclusive, dateRange.endExclusive]
                }
                arguments += [limit]
            }
            arguments += [limit]
        }
        let rows = try Row.fetchAll(database, sql: sql, arguments: arguments)
        return try Self.searchHits(from: rows)
    }

    private static func searchHits(from rows: [Row]) throws -> [SearchHit] {
        try rows.map { row in
            let sourceIDs = try sourceSegmentIDs(
                row["sourceSegmentIDs"],
                resultID: row["segmentID"])
            return SearchHit(
                meetingID: MeetingID(rawValue: try PersistedIdentity.required(
                    row["meetingID"], table: "segment", column: "meetingID")),
                meetingTitle: row["title"],
                resultID: try PersistedIdentity.required(
                    row["segmentID"], table: "segment", column: "id"),
                sourceSegmentIDs: sourceIDs,
                text: row["text"],
                snippet: row["snippet"],
                startTime: row["startTime"],
                transcriptRevision: row["transcriptRevision"],
                meetingStartedAt: row["meetingStartedAt"])
        }
    }

    static func sourceSegmentIDs(
        _ persisted: String?,
        resultID: String?
    ) throws -> [UUID] {
        // Each element is "<ordinal>:<segmentID>"; the concatenation order is
        // not guaranteed, so the ordinal is what restores merge provenance.
        let ordered = try (persisted?.split(separator: ",") ?? []).map { value -> (Int, String) in
            let parts = value.split(separator: ":", maxSplits: 1)
            guard parts.count == 2, let ordinal = Int(parts[0]) else {
                throw StorageError.invalidPersistedValue(
                    table: "transcriptStructuralSearchSource",
                    column: "ordinal",
                    value: String(value))
            }
            return (ordinal, String(parts[1]))
        }
        guard !ordered.isEmpty else {
            throw StorageError.invalidPersistedValue(
                table: "transcriptStructuralSearchSource",
                column: "segmentID",
                value: resultID ?? "missing")
        }
        guard Set(ordered.map(\.0)).count == ordered.count else {
            throw StorageError.invalidPersistedValue(
                table: "transcriptStructuralSearchSource",
                column: "ordinal",
                value: persisted ?? "missing")
        }
        let sources = try ordered.sorted { $0.0 < $1.0 }.map {
            try PersistedIdentity.required(
                $0.1,
                table: "transcriptStructuralSearchSource",
                column: "segmentID")
        }
        guard Set(sources).count == sources.count else {
            throw StorageError.invalidPersistedValue(
                table: "transcriptStructuralSearchSource",
                column: "segmentID",
                value: persisted ?? "missing")
        }
        return sources
    }

    /// User text → safe FTS5 MATCH expression: every token quoted,
    /// embedded quotes doubled, so no input can break the query syntax.
    /// Tokens are ANDed (exact search) or ORed (question retrieval).
    static func ftsQuery(from text: String, requireAll: Bool = true) -> String {
        text.split(whereSeparator: \.isWhitespace)
            .map { "\"\($0.replacingOccurrences(of: "\"", with: "\"\""))\"" }
            .joined(separator: requireAll ? " " : " OR ")
    }

}

private enum CorrectionAwareSearchSQL {
    private static let datePredicate = "AND meeting.startedAt >= ? AND meeting.startedAt < ?"

    static let libraryQuery = query(
        acceptedScope: "",
        correctedScope: "",
        structuralScope: "",
        dateScope: "")

    static let libraryDateQuery = query(
        acceptedScope: "",
        correctedScope: "",
        structuralScope: "",
        dateScope: datePredicate)

    static let meetingQuery = query(
        acceptedScope: "AND segment.meetingID = ?",
        correctedScope: "AND corrected.meetingID = ?",
        structuralScope: "AND structural.meetingID = ?",
        dateScope: "")

    static let meetingDateQuery = query(
        acceptedScope: "AND segment.meetingID = ?",
        correctedScope: "AND corrected.meetingID = ?",
        structuralScope: "AND structural.meetingID = ?",
        dateScope: datePredicate)

    private static func query(
        acceptedScope: String,
        correctedScope: String,
        structuralScope: String,
        dateScope: String
    ) -> String {
        """
        \(acceptedQuery(scope: acceptedScope, dateScope: dateScope))
        UNION ALL
        \(correctedQuery(scope: correctedScope, dateScope: dateScope))
        UNION ALL
        \(structuralQuery(scope: structuralScope, dateScope: dateScope))
        ORDER BY searchRank
        LIMIT ?
        """
    }

    private static func acceptedQuery(scope: String, dateScope: String) -> String {
        """
        SELECT * FROM (
            SELECT segment.id AS segmentID,
                   segment.meetingID AS meetingID,
                   segment.startTime AS startTime,
                   segment.text AS text,
                   meeting.title AS title,
                   meeting.startedAt AS meetingStartedAt,
                   meeting.transcriptRevision AS transcriptRevision,
                   -- One ordinal-prefixed element, so every lane decodes
                   -- through the same provenance shape.
                   '0:' || segment.id AS sourceSegmentIDs,
                   snippet(segmentSearch, 0, '[', ']', '…', 12) AS snippet,
                   rank AS searchRank
            FROM segmentSearch
            JOIN segment ON segment.rowid = segmentSearch.rowid
            JOIN meeting ON meeting.id = segment.meetingID
            WHERE segmentSearch MATCH ?
              \(scope)
              \(dateScope)
              AND segment.deletedAt IS NULL
              AND meeting.deletedAt IS NULL
              AND \(MeetingStore.acceptedSegmentHasNoActiveTextCorrectionSQL)
            -- FTS5's hidden rank column defaults to bm25(), but unlike
            -- calling bm25() here it can abandon scoring after LIMIT.
            ORDER BY rank
            LIMIT ?
        )
        """
    }

    private static func correctedQuery(scope: String, dateScope: String) -> String {
        """
        SELECT * FROM (
            SELECT segment.id AS segmentID,
                   segment.meetingID AS meetingID,
                   segment.startTime AS startTime,
                   corrected.text AS text,
                   meeting.title AS title,
                   meeting.startedAt AS meetingStartedAt,
                   meeting.transcriptRevision AS transcriptRevision,
                   -- One ordinal-prefixed element, so every lane decodes
                   -- through the same provenance shape.
                   '0:' || segment.id AS sourceSegmentIDs,
                   snippet(segmentCorrectedSearch, 0, '[', ']', '…', 12) AS snippet,
                   rank AS searchRank
            FROM segmentCorrectedSearch
            JOIN segmentCorrectedText AS corrected
              ON corrected.rowid = segmentCorrectedSearch.rowid
            JOIN segment ON segment.id = corrected.segmentID
            JOIN meeting ON meeting.id = corrected.meetingID
            WHERE segmentCorrectedSearch MATCH ?
              \(scope)
              \(dateScope)
              AND corrected.baseTranscriptRevision = meeting.transcriptRevision
              AND segment.deletedAt IS NULL
              AND meeting.deletedAt IS NULL
            ORDER BY rank
            LIMIT ?
        )
        """
    }

    private static func structuralQuery(scope: String, dateScope: String) -> String {
        """
        SELECT * FROM (
            SELECT structural.resultID AS segmentID,
                   structural.meetingID AS meetingID,
                   structural.startTime AS startTime,
                   structural.text AS text,
                   meeting.title AS title,
                   meeting.startedAt AS meetingStartedAt,
                   meeting.transcriptRevision AS transcriptRevision,
                   (
                       -- SQLite does not promise GROUP_CONCAT follows a
                       -- subquery's ORDER BY, and the deployment floor
                       -- predates ORDER BY inside aggregates. Carry the
                       -- ordinal and let the decoder restore the order.
                       SELECT GROUP_CONCAT(
                           source.ordinal || ':' || source.segmentID, ',')
                       FROM transcriptStructuralSearchSource AS source
                       WHERE source.resultID = structural.resultID
                   ) AS sourceSegmentIDs,
                   snippet(
                       transcriptStructuralSearch, 0, '[', ']', '…', 12
                   ) AS snippet,
                   rank AS searchRank
            FROM transcriptStructuralSearch
            JOIN transcriptStructuralSearchRow AS structural
              ON structural.rowid = transcriptStructuralSearch.rowid
            JOIN meeting ON meeting.id = structural.meetingID
            JOIN transcriptCorrectionSearchState AS correctionState
              ON correctionState.meetingID = structural.meetingID
            JOIN transcriptCorrection AS correction
              ON correction.id = structural.correctionID
            WHERE transcriptStructuralSearch MATCH ?
              \(scope)
              \(dateScope)
              AND meeting.deletedAt IS NULL
              AND \(MeetingStore.currentStructuralTextSourceSQL)
            ORDER BY rank
            LIMIT ?
        )
        """
    }
}
