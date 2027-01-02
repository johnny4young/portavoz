import Accelerate
import Foundation
import GRDB
import PortavozCore

// Exact local semantic retrieval and authoritative result projection.
extension MeetingStore {
    /// The accepted-segment lane, shared by the accepted-only scan and the
    /// first branch of the corrected scan.
    private static let acceptedSemanticScanBranchSQL = """
        SELECT segment.embedding AS embedding,
               segment.rowid AS rowID,
               0 AS sourceKind,
               NULL AS correctionID
        FROM segment
        WHERE segment.embedding IS NOT NULL
          AND segment.embeddingFingerprint = ?
          AND segment.deletedAt IS NULL
          AND segment.meetingID NOT IN (
              SELECT meeting.id FROM meeting WHERE meeting.deletedAt IS NOT NULL
          )
          AND \(acceptedSegmentHasNoActiveTextCorrectionSQL)
        """

    private static let acceptedUnfencedSemanticScanSQL = """
        SELECT segment.embedding AS embedding,
               segment.rowid AS rowID,
               0 AS sourceKind,
               NULL AS correctionID
        FROM segment
        WHERE segment.embedding IS NOT NULL
          AND segment.embeddingFingerprint = ?
          AND segment.deletedAt IS NULL
          AND segment.meetingID NOT IN (
              SELECT meeting.id FROM meeting WHERE meeting.deletedAt IS NOT NULL
          )
        ORDER BY segment.rowid ASC
        """

    private static let acceptedSemanticScanSQL = """
        \(acceptedSemanticScanBranchSQL)
        ORDER BY segment.rowid ASC
        """

    // The accepted lane is the same predicate in both scans; interpolating it
    // keeps one definition so the two cannot drift apart.
    private static let correctedSemanticScanSQL = """
        \(acceptedSemanticScanBranchSQL)
        UNION ALL
        SELECT corrected.embedding AS embedding,
               segment.rowid AS rowID,
               1 AS sourceKind,
               corrected.correctionID AS correctionID
        FROM segmentCorrectedText AS corrected
        JOIN segment ON segment.id = corrected.segmentID
        JOIN meeting ON meeting.id = corrected.meetingID
        JOIN transcriptCorrectionSearchState AS correctionState
          ON correctionState.meetingID = corrected.meetingID
        JOIN transcriptCorrection AS correction
          ON correction.id = corrected.correctionID
        WHERE corrected.embedding IS NOT NULL
          AND corrected.embeddingFingerprint = ?
          AND segment.deletedAt IS NULL
          AND meeting.deletedAt IS NULL
          AND \(currentCorrectedTextSourceSQL)
        UNION ALL
        SELECT structural.embedding AS embedding,
               structural.rowid AS rowID,
               2 AS sourceKind,
               structural.correctionID AS correctionID
        FROM transcriptStructuralSearchRow AS structural
        JOIN meeting ON meeting.id = structural.meetingID
        JOIN transcriptCorrectionSearchState AS correctionState
          ON correctionState.meetingID = structural.meetingID
        JOIN transcriptCorrection AS correction
          ON correction.id = structural.correctionID
        WHERE structural.embedding IS NOT NULL
          AND structural.embeddingFingerprint = ?
          AND meeting.deletedAt IS NULL
          AND \(currentStructuralTextSourceSQL)
        ORDER BY rowID ASC, sourceKind ASC
        """

    /// Exact cosine top-k over every embedded segment. Embeddings are
    /// normalized at write time, so cosine is a dot product. Rows stream from
    /// SQLite, BLOB bytes are scored without a Float-array copy, and only the
    /// bounded best candidates survive (D83).
    public func searchSemantic(
        _ query: [Float],
        profile: SemanticEmbeddingProfile,
        limit: Int = 8,
        dateRange: AskDateRange? = nil
    ) async throws -> [SearchHit] {
        try await searchSemantic([query], profile: profile, limit: limit, dateRange: dateRange)
            .first ?? []
    }

    /// The same exact top-k, scoring every query variant during **one** corpus
    /// traversal. Bilingual expansion asks several variants of one question, so
    /// scanning per variant multiplied the streamed BLOB volume by the variant
    /// count for no additional evidence.
    ///
    /// Results correspond positionally to `queries`; a query that does not
    /// match the profile contributes an empty result instead of dropping the
    /// alignment its caller ranks by.
    public func searchSemantic(
        _ queries: [[Float]],
        profile: SemanticEmbeddingProfile,
        limit: Int = 8,
        dateRange: AskDateRange? = nil
    ) async throws -> [[SearchHit]] {
        guard let batch = SemanticQueryBatch(
            queries: queries,
            profile: profile,
            limit: limit,
            dateRange: dateRange)
        else { return [[SearchHit]](repeating: [], count: queries.count) }
        let cache = semanticVectorCache
        return try await database.read { db in
            try Self.searchSemantic(batch, in: db, cache: cache)
        }
    }

    private static func searchSemantic(
        _ batch: SemanticQueryBatch,
        in database: Database,
        cache: SemanticVectorPackCache
    ) throws -> [[SearchHit]] {
        // The vector pack holds the whole library and no dates.
        let packed = batch.dateRange == nil
            ? try semanticPackedCandidates(for: batch.packQuery, in: database, cache: cache)
            : nil
        let candidates = try packed ?? semanticCandidates(for: batch, in: database)
        var results = [[SearchHit]](
            repeating: [],
            count: batch.resultCount)
        for (slot, resultIndex) in batch.scoredIndices.enumerated() {
            results[resultIndex] = try Self.semanticHits(
                in: database,
                candidates: candidates[slot])
        }
        return results
    }

    private static func semanticCandidates(
        for batch: SemanticQueryBatch,
        in database: Database
    ) throws -> [[SemanticCandidate]] {
        let scan = try semanticScan(
            profileFingerprint: batch.profileFingerprint,
            in: database,
            dateRange: batch.dateRange)
        let rows = try Row.fetchCursor(
            database,
            sql: scan.sql,
            arguments: scan.arguments)
        var candidates = [[SemanticCandidate]](
            repeating: [],
            count: batch.scoredIndices.count)
        for slot in candidates.indices {
            candidates[slot].reserveCapacity(min(batch.limit, 64))
        }
        var traversalOrder = 0

        try batch.flattenedQueries.withUnsafeBufferPointer { queryBuffer in
            // Slice each variant once and mutate candidate slots through one
            // buffer; rebasing or inout subscripting per row multiplies work.
            let variants = (0..<batch.scoredIndices.count).map { slot in
                UnsafeBufferPointer(
                    rebasing: queryBuffer[
                        (slot * batch.dimension)..<((slot + 1) * batch.dimension)])
            }
            try candidates.withUnsafeMutableBufferPointer { admitted in
                while let row = try rows.next() {
                    let order = traversalOrder
                    traversalOrder += 1
                    try row.withUnsafeData(atIndex: 0) { blob in
                        guard let blob else { return }
                        let rowID: Int64 = row["rowID"]
                        let source = try semanticCandidateSource(from: row)
                        for slot in variants.indices {
                            guard let score = semanticDotProduct(
                                blob,
                                query: variants[slot],
                                expectedBytes: batch.expectedBytes)
                            else { continue }
                            admit(
                                score: score,
                                order: order,
                                rowID: rowID,
                                source: source,
                                into: &admitted[slot],
                                limit: batch.limit)
                        }
                    }
                }
            }
        }
        return candidates
    }

    static func semanticScan(
        profileFingerprint: String,
        in database: Database,
        dateRange: AskDateRange? = nil
    ) throws -> (sql: String, arguments: StatementArguments) {
        let hasAnyCorrections = try Bool.fetchOne(
            database,
            sql: "SELECT EXISTS (SELECT 1 FROM transcriptCorrection LIMIT 1)") ?? false
        func scan(_ sql: String, lanes: Int) -> (sql: String, arguments: StatementArguments) {
            guard let dateRange else {
                return (sql, StatementArguments(repeatElement(profileFingerprint, count: lanes)))
            }
            let lane: StatementArguments = [profileFingerprint, dateRange.start, dateRange.end]
            return (SemanticSearchSQL.dated(sql), (1..<lanes).reduce(lane) { all, _ in all + lane })
        }
        guard hasAnyCorrections else {
            return scan(acceptedUnfencedSemanticScanSQL, lanes: 1)
        }
        let hasCorrectionVectors = try Bool.fetchOne(
            database,
            sql: """
                SELECT EXISTS (
                    SELECT 1
                    FROM segmentCorrectedText AS corrected
                    JOIN segment ON segment.id = corrected.segmentID
                    JOIN meeting ON meeting.id = corrected.meetingID
                    JOIN transcriptCorrectionSearchState AS correctionState
                      ON correctionState.meetingID = corrected.meetingID
                    JOIN transcriptCorrection AS correction
                      ON correction.id = corrected.correctionID
                    WHERE corrected.embedding IS NOT NULL
                      AND corrected.embeddingFingerprint = ?
                      AND segment.deletedAt IS NULL
                      AND meeting.deletedAt IS NULL
                      AND \(currentCorrectedTextSourceSQL)
                    LIMIT 1
                )
                OR EXISTS (
                    SELECT 1
                    FROM transcriptStructuralSearchRow AS structural
                    JOIN meeting ON meeting.id = structural.meetingID
                    JOIN transcriptCorrectionSearchState AS correctionState
                      ON correctionState.meetingID = structural.meetingID
                    JOIN transcriptCorrection AS correction
                      ON correction.id = structural.correctionID
                    WHERE structural.embedding IS NOT NULL
                      AND structural.embeddingFingerprint = ?
                      AND meeting.deletedAt IS NULL
                      AND \(currentStructuralTextSourceSQL)
                    LIMIT 1
                )
                """,
            arguments: [profileFingerprint, profileFingerprint]) ?? false
        if hasCorrectionVectors {
            return scan(correctedSemanticScanSQL, lanes: 3)
        }
        return scan(acceptedSemanticScanSQL, lanes: 1)
    }

    static func semanticCandidateSource(
        from row: Row
    ) throws -> SemanticEmbeddingCandidate.Source {
        let sourceKind: Int = row[2]
        switch sourceKind {
        case 0:
            return .accepted
        case 1:
            return .corrected(correctionID: try PersistedIdentity.required(
                row[3],
                table: "segmentCorrectedText",
                column: "correctionID"))
        case 2:
            return .structural(correctionID: try PersistedIdentity.required(
                row[3],
                table: "transcriptStructuralSearchRow",
                column: "correctionID"))
        default:
            throw StorageError.invalidPersistedValue(
                table: "transcriptStructuralSearchRow",
                column: "semanticSource",
                value: String(sourceKind))
        }
    }

    /// Bounded insertion into one variant's top-k, preserving the exact
    /// score-then-traversal-order tie-break of the single-query scan.
    static func admit(
        score: Float,
        order: Int,
        rowID: Int64,
        source: SemanticEmbeddingCandidate.Source,
        into candidates: inout [SemanticCandidate],
        limit: Int
    ) {
        if candidates.count == limit,
           let worst = candidates.last,
           !SemanticCandidate.isBetter(score: score, order: order, than: worst) {
            return
        }
        let candidate = SemanticCandidate(
            score: score,
            order: order,
            rowID: rowID,
            source: source)
        let insertionIndex = candidates.firstIndex {
            candidate.isBetter(than: $0)
        } ?? candidates.endIndex
        candidates.insert(candidate, at: insertionIndex)
        if candidates.count > limit { candidates.removeLast() }
    }

    /// Resolves ordered derived-index identities through current authoritative
    /// transcript rows. Missing, deleted, duplicate, invalid-revision, or stale
    /// candidates are omitted without allowing later ranks to exceed `limit`.
    /// This research identity carries no correction UUID/revision, so an active
    /// text correction is deliberately omitted instead of rehydrating a stale
    /// rank against different corrected material.
    public func projectSemanticSearchCandidates(
        _ candidates: [SemanticSearchCandidateIdentity],
        limit: Int
    ) async throws -> [SearchHit] {
        let ordered = Self.semanticProjectionCandidates(candidates, limit: limit)
        guard !ordered.isEmpty else { return [] }
        return try await database.read { database in
            try Self.projectSemanticSearchCandidates(ordered, in: database)
        }
    }

    private static func semanticProjectionCandidates(
        _ candidates: [SemanticSearchCandidateIdentity],
        limit: Int
    ) -> [SemanticSearchCandidateIdentity] {
        guard limit > 0 else { return [] }
        var seen: Set<UUID> = []
        var ordered: [SemanticSearchCandidateIdentity] = []
        ordered.reserveCapacity(min(limit, candidates.count))
        for candidate in candidates.prefix(limit) where candidate.transcriptRevision >= 0 {
            guard seen.insert(candidate.segmentID).inserted else { continue }
            ordered.append(candidate)
        }
        return ordered
    }

    private static func projectSemanticSearchCandidates(
        _ ordered: [SemanticSearchCandidateIdentity],
        in database: Database
    ) throws -> [SearchHit] {
        let current = try acceptedSemanticProjectionHits(
            segmentIDs: ordered.map(\.segmentID),
            in: database)
        return ordered.compactMap { candidate in
            guard let hit = current[candidate.segmentID],
                  hit.transcriptRevision == candidate.transcriptRevision
            else { return nil }
            return hit
        }
    }

    private static func acceptedSemanticProjectionHits(
        segmentIDs: [UUID],
        in database: Database
    ) throws -> [UUID: SearchHit] {
        let segmentKeys = segmentIDs.map(\.uuidString)
        let rows = try Row.fetchAll(
            database,
            sql: """
                SELECT segment.id AS segmentID,
                       segment.meetingID AS meetingID,
                       segment.startTime AS startTime,
                       segment.text AS text,
                       meeting.title AS title,
                       meeting.startedAt AS meetingStartedAt,
                       meeting.transcriptRevision AS transcriptRevision
                FROM segment
                JOIN meeting ON meeting.id = segment.meetingID
                    AND meeting.deletedAt IS NULL
                WHERE segment.id IN (\(databaseQuestionMarks(count: segmentKeys.count)))
                  AND segment.deletedAt IS NULL
                  AND \(Self.acceptedSegmentHasNoActiveTextCorrectionSQL)
                """,
            arguments: StatementArguments(segmentKeys))
        var current: [UUID: SearchHit] = [:]
        current.reserveCapacity(rows.count)
        for row in rows {
            let segmentID = try PersistedIdentity.required(
                row["segmentID"], table: "segment", column: "id")
            current[segmentID] = SearchHit(
                meetingID: MeetingID(rawValue: try PersistedIdentity.required(
                    row["meetingID"], table: "segment", column: "meetingID")),
                meetingTitle: row["title"],
                segmentID: segmentID,
                text: row["text"],
                snippet: row["text"],
                startTime: row["startTime"],
                transcriptRevision: row["transcriptRevision"],
                meetingStartedAt: row["meetingStartedAt"])
        }
        return current
    }

    static func semanticDotProduct(
        _ blob: Data,
        query: UnsafeBufferPointer<Float>,
        expectedBytes: Int
    ) -> Float? {
        guard blob.count == expectedBytes else { return nil }
        return blob.withUnsafeBytes { rawBuffer -> Float? in
            guard let vectorAddress = rawBuffer.baseAddress,
                  let queryAddress = query.baseAddress
            else { return nil }
            var result: Float = 0
            if Int(bitPattern: vectorAddress).isMultiple(of: MemoryLayout<Float>.alignment) {
                vDSP_dotpr(
                    vectorAddress.assumingMemoryBound(to: Float.self), 1,
                    queryAddress, 1,
                    &result, vDSP_Length(query.count))
            } else {
                for index in query.indices {
                    let value = rawBuffer.loadUnaligned(
                        fromByteOffset: index * MemoryLayout<Float>.size,
                        as: Float.self)
                    result += value * query[index]
                }
            }
            return result.isFinite ? result : nil
        }
    }

    private static func semanticHits(
        in database: Database,
        candidates: [SemanticCandidate]
    ) throws -> [SearchHit] {
        guard !candidates.isEmpty else { return [] }
        let acceptedRowIDs = candidates.compactMap { candidate in
            candidate.source == .accepted ? candidate.rowID : nil
        }
        let correctedRowIDs = candidates.compactMap { candidate in
            if case .corrected = candidate.source { return candidate.rowID }
            return nil
        }
        let structuralRowIDs = candidates.compactMap { candidate in
            if case .structural = candidate.source { return candidate.rowID }
            return nil
        }
        var hits = try semanticAcceptedHits(
            in: database,
            rowIDs: acceptedRowIDs)
        hits.merge(
            try semanticCorrectedHits(in: database, rowIDs: correctedRowIDs),
            uniquingKeysWith: { current, _ in current })
        hits.merge(
            try semanticStructuralHits(in: database, rowIDs: structuralRowIDs),
            uniquingKeysWith: { current, _ in current })
        return try candidates.map { candidate in
            let key = SemanticCandidateKey(
                rowID: candidate.rowID,
                source: candidate.source)
            guard let hit = hits[key] else {
                throw StorageError.invalidPersistedValue(
                    table: "segment", column: "rowid", value: String(candidate.rowID))
            }
            return SearchHit(
                meetingID: hit.meetingID,
                meetingTitle: hit.meetingTitle,
                resultID: hit.resultID,
                sourceSegmentIDs: hit.sourceSegmentIDs,
                text: hit.text,
                snippet: hit.snippet,
                startTime: hit.startTime,
                transcriptRevision: hit.transcriptRevision,
                semanticSimilarity: candidate.score,
                meetingStartedAt: hit.meetingStartedAt)
        }
    }

    private static func semanticAcceptedHits(
        in database: Database,
        rowIDs: [Int64]
    ) throws -> [SemanticCandidateKey: SearchHit] {
        var hits: [SemanticCandidateKey: SearchHit] = [:]
        hits.reserveCapacity(rowIDs.count)
        for lowerBound in stride(from: 0, to: rowIDs.count, by: 500) {
            let upperBound = min(lowerBound + 500, rowIDs.count)
            let chunk = Array(rowIDs[lowerBound..<upperBound])
            let rows = try Row.fetchAll(
                database,
                sql: """
                    SELECT segment.rowid AS rowID,
                           segment.id AS segmentID,
                           segment.meetingID AS meetingID,
                           segment.startTime AS startTime,
                           segment.text AS text,
                           meeting.title AS title,
                           meeting.startedAt AS meetingStartedAt,
                           meeting.transcriptRevision AS transcriptRevision
                    FROM segment
                    JOIN meeting ON meeting.id = segment.meetingID AND meeting.deletedAt IS NULL
                    WHERE segment.rowid IN (\(databaseQuestionMarks(count: chunk.count)))
                      AND segment.deletedAt IS NULL
                      AND \(Self.acceptedSegmentHasNoActiveTextCorrectionSQL)
                    """,
                arguments: StatementArguments(chunk))
            for row in rows {
                let rowID: Int64 = row["rowID"]
                hits[SemanticCandidateKey(rowID: rowID, source: .accepted)] = SearchHit(
                    meetingID: MeetingID(rawValue: try PersistedIdentity.required(
                        row["meetingID"], table: "segment", column: "meetingID")),
                    meetingTitle: row["title"],
                    segmentID: try PersistedIdentity.required(
                        row["segmentID"], table: "segment", column: "id"),
                    text: row["text"],
                    snippet: row["text"],
                    startTime: row["startTime"],
                    transcriptRevision: row["transcriptRevision"],
                    meetingStartedAt: row["meetingStartedAt"])
            }
        }
        return hits
    }

    private static func semanticCorrectedHits(
        in database: Database,
        rowIDs: [Int64]
    ) throws -> [SemanticCandidateKey: SearchHit] {
        var hits: [SemanticCandidateKey: SearchHit] = [:]
        hits.reserveCapacity(rowIDs.count)
        for lowerBound in stride(from: 0, to: rowIDs.count, by: 500) {
            let upperBound = min(lowerBound + 500, rowIDs.count)
            let chunk = Array(rowIDs[lowerBound..<upperBound])
            let rows = try Row.fetchAll(
                database,
                sql: """
                    SELECT segment.rowid AS rowID,
                           segment.id AS segmentID,
                           corrected.meetingID AS meetingID,
                           segment.startTime AS startTime,
                           corrected.text AS text,
                           corrected.correctionID AS correctionID,
                           meeting.title AS title,
                           meeting.startedAt AS meetingStartedAt,
                           meeting.transcriptRevision AS transcriptRevision
                    FROM segmentCorrectedText AS corrected
                    JOIN segment ON segment.id = corrected.segmentID
                    JOIN meeting ON meeting.id = corrected.meetingID
                    JOIN transcriptCorrectionSearchState AS correctionState
                      ON correctionState.meetingID = corrected.meetingID
                    JOIN transcriptCorrection AS correction
                      ON correction.id = corrected.correctionID
                    WHERE segment.rowid IN (\(databaseQuestionMarks(count: chunk.count)))
                      AND segment.deletedAt IS NULL
                      AND meeting.deletedAt IS NULL
                      AND \(currentCorrectedTextSourceSQL)
                    """,
                arguments: StatementArguments(chunk))
            for row in rows {
                let rowID: Int64 = row["rowID"]
                let correctionID = try PersistedIdentity.required(
                    row["correctionID"],
                    table: "segmentCorrectedText",
                    column: "correctionID")
                let source = SemanticEmbeddingCandidate.Source.corrected(
                    correctionID: correctionID)
                hits[SemanticCandidateKey(rowID: rowID, source: source)] = SearchHit(
                    meetingID: MeetingID(rawValue: try PersistedIdentity.required(
                        row["meetingID"],
                        table: "segmentCorrectedText",
                        column: "meetingID")),
                    meetingTitle: row["title"],
                    segmentID: try PersistedIdentity.required(
                        row["segmentID"], table: "segment", column: "id"),
                    text: row["text"],
                    snippet: row["text"],
                    startTime: row["startTime"],
                    transcriptRevision: row["transcriptRevision"],
                    meetingStartedAt: row["meetingStartedAt"])
            }
        }
        return hits
    }

    private static func semanticStructuralHits(
        in database: Database,
        rowIDs: [Int64]
    ) throws -> [SemanticCandidateKey: SearchHit] {
        var hits: [SemanticCandidateKey: SearchHit] = [:]
        hits.reserveCapacity(rowIDs.count)
        for lowerBound in stride(from: 0, to: rowIDs.count, by: 500) {
            let upperBound = min(lowerBound + 500, rowIDs.count)
            let chunk = Array(rowIDs[lowerBound..<upperBound])
            let rows = try Row.fetchAll(
                database,
                sql: SemanticSearchSQL.structuralHits.replacingOccurrences(
                    of: SemanticSearchSQL.rowIDsPlaceholder,
                    with: databaseQuestionMarks(count: chunk.count)),
                arguments: StatementArguments(chunk))
            for row in rows {
                let rowID: Int64 = row["rowID"]
                let correctionID = try PersistedIdentity.required(
                    row["correctionID"],
                    table: "transcriptStructuralSearchRow",
                    column: "correctionID")
                let source = SemanticEmbeddingCandidate.Source.structural(
                    correctionID: correctionID)
                let resultID = try PersistedIdentity.required(
                    row["segmentID"],
                    table: "transcriptStructuralSearchRow",
                    column: "resultID")
                hits[SemanticCandidateKey(rowID: rowID, source: source)] = SearchHit(
                    meetingID: MeetingID(rawValue: try PersistedIdentity.required(
                        row["meetingID"],
                        table: "transcriptStructuralSearchRow",
                        column: "meetingID")),
                    meetingTitle: row["title"],
                    resultID: resultID,
                    sourceSegmentIDs: try sourceSegmentIDs(
                        row["sourceSegmentIDs"],
                        resultID: resultID.uuidString),
                    text: row["text"],
                    snippet: row["text"],
                    startTime: row["startTime"],
                    transcriptRevision: row["transcriptRevision"],
                    meetingStartedAt: row["meetingStartedAt"])
            }
        }
        return hits
    }

    static func blob(from vector: [Float]) -> Data {
        vector.withUnsafeBufferPointer { Data(buffer: $0) }
    }

    static func floats(from data: Data) -> [Float] {
        data.withUnsafeBytes { raw in
            Array(raw.bindMemory(to: Float.self))
        }
    }
}

private struct SemanticQueryBatch: Sendable {
    let resultCount: Int
    let scoredIndices: [Int]
    let flattenedQueries: [Float]
    let dimension: Int
    let expectedBytes: Int
    let profileFingerprint: String
    let limit: Int
    let dateRange: AskDateRange?

    var packQuery: SemanticPackQuery {
        SemanticPackQuery(
            variantCount: scoredIndices.count,
            flattenedQueries: flattenedQueries,
            dimension: dimension,
            expectedBytes: expectedBytes,
            profileFingerprint: profileFingerprint,
            limit: limit)
    }

    init?(
        queries: [[Float]],
        profile: SemanticEmbeddingProfile,
        limit: Int,
        dateRange: AskDateRange?
    ) {
        guard profile.isValid, limit > 0, !queries.isEmpty else { return nil }
        let (expectedBytes, overflow) = profile.vectorDimension
            .multipliedReportingOverflow(by: MemoryLayout<Float>.size)
        guard !overflow else { return nil }

        // Preserve positions so one unusable variant contributes an empty slot
        // instead of shifting the caller's cross-variant ranking inputs.
        let scoredIndices = queries.indices.filter { index in
            queries[index].count == profile.vectorDimension
                && queries[index].allSatisfy(\.isFinite)
        }
        guard !scoredIndices.isEmpty else { return nil }

        resultCount = queries.count
        self.scoredIndices = scoredIndices
        flattenedQueries = scoredIndices.flatMap { queries[$0] }
        dimension = profile.vectorDimension
        self.expectedBytes = expectedBytes
        profileFingerprint = profile.fingerprint
        self.limit = limit
        self.dateRange = dateRange
    }
}

struct SemanticCandidate: Sendable {
    let score: Float
    let order: Int
    let rowID: Int64
    let source: SemanticEmbeddingCandidate.Source

    func isBetter(than other: SemanticCandidate) -> Bool {
        Self.isBetter(score: score, order: order, than: other)
    }

    static func isBetter(score: Float, order: Int, than other: SemanticCandidate) -> Bool {
        score > other.score || (score == other.score && order < other.order)
    }
}

struct SemanticCandidateKey: Hashable, Sendable {
    let rowID: Int64
    let source: SemanticEmbeddingCandidate.Source
}

private enum SemanticSearchSQL {
    static let rowIDsPlaceholder = "__ROW_IDS__"

    /// Limits every lane of a scan to meetings that started inside two more bound dates.
    static func dated(_ scan: String) -> String {
        ["segment", "corrected", "structural"].reduce(scan) { sql, lane in
            sql.replacingOccurrences(
                of: "AND \(lane).embeddingFingerprint = ?",
                with: """
                    AND \(lane).embeddingFingerprint = ?
                    AND \(lane).meetingID IN (SELECT id FROM meeting WHERE startedAt >= ? AND startedAt < ?)
                    """)
        }
    }

    static let structuralHits = """
        SELECT structural.rowid AS rowID,
               structural.resultID AS segmentID,
               structural.meetingID AS meetingID,
               structural.startTime AS startTime,
               structural.text AS text,
               structural.correctionID AS correctionID,
               meeting.title AS title,
               meeting.startedAt AS meetingStartedAt,
               meeting.transcriptRevision AS transcriptRevision,
               (
                   -- SQLite does not promise GROUP_CONCAT follows a
                   -- subquery's ORDER BY, and the deployment floor predates
                   -- ORDER BY inside aggregates. Carry the ordinal in the
                   -- value and let the decoder restore the order.
                   SELECT GROUP_CONCAT(
                       source.ordinal || ':' || source.segmentID, ',')
                   FROM transcriptStructuralSearchSource AS source
                   WHERE source.resultID = structural.resultID
               ) AS sourceSegmentIDs
        FROM transcriptStructuralSearchRow AS structural
        JOIN meeting ON meeting.id = structural.meetingID
        JOIN transcriptCorrectionSearchState AS correctionState
          ON correctionState.meetingID = structural.meetingID
        JOIN transcriptCorrection AS correction
          ON correction.id = structural.correctionID
        WHERE structural.rowid IN (__ROW_IDS__)
          AND meeting.deletedAt IS NULL
          AND \(MeetingStore.currentStructuralTextSourceSQL)
        """
}
