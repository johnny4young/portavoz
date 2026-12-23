import Foundation
import GRDB
import PortavozCore

/// The complete, storage-owned search document for one live meeting.
/// Platform adapters decide how to publish it; StorageKit keeps SQL and
/// newest-summary semantics out of the app shell.
public struct SpotlightDocument: Sendable, Equatable {
    public let meetingID: MeetingID
    public let title: String
    public let startedAt: Date
    public let contentDescription: String

    public init(
        meetingID: MeetingID,
        title: String,
        startedAt: Date,
        contentDescription: String
    ) {
        self.meetingID = meetingID
        self.title = title
        self.startedAt = startedAt
        self.contentDescription = contentDescription
    }
}

/// Lightweight canonical person material published through the native
/// App-Entity Spotlight surface on supported macOS versions.
public struct SpotlightPersonDocument: Sendable, Equatable {
    public let personID: PersonID
    public let preferredName: String

    public init(personID: PersonID, preferredName: String) {
        self.personID = personID
        self.preferredName = preferredName
    }
}

/// Lightweight confirmed commitment material published through the native
/// App-Entity Spotlight surface on supported macOS versions.
public struct SpotlightCommitmentDocument: Sendable, Equatable {
    public let commitmentID: CommitmentID
    public let title: String
    public let dueAt: Date?

    public init(commitmentID: CommitmentID, title: String, dueAt: Date?) {
        self.commitmentID = commitmentID
        self.title = title
        self.dueAt = dueAt
    }
}

/// One transactionally consistent search projection. Meetings retain the
/// released capped summary/transcript body; people and commitments add only
/// the narrow fields already exposed by their App Entities.
public struct SpotlightIndexSnapshot: Sendable, Equatable {
    public let meetings: [SpotlightDocument]
    public let people: [SpotlightPersonDocument]
    public let commitments: [SpotlightCommitmentDocument]

    public init(
        meetings: [SpotlightDocument],
        people: [SpotlightPersonDocument],
        commitments: [SpotlightCommitmentDocument]
    ) {
        self.meetings = meetings
        self.people = people
        self.commitments = commitments
    }
}

extension MeetingStore {
    /// Marks or unmarks a meeting as excluded from system Spotlight and Siri indexing.
    public func setExcludeFromSystemIndex(
        _ excluded: Bool,
        for meetingID: MeetingID,
        at timestamp: Date = Date()
    ) async throws {
        try await database.write { db in
            let key = meetingID.rawValue.uuidString
            let previous = try Date.fetchOne(
                db, sql: "SELECT systemIndexExclusionChangedAt FROM meeting WHERE id = ?", arguments: [key])
            try db.execute(
                sql: """
                    UPDATE meeting
                    SET excludeFromSystemIndex = ?, systemIndexExclusionChangedAt = ?, updatedAt = ?
                    WHERE id = ? AND deletedAt IS NULL
                    """,
                arguments: [excluded, Self.exclusionDate(timestamp, after: [previous]), timestamp, key])
        }
    }

    /// A choice made after seeing another one is later, whatever this Mac's
    /// clock says; dates are stored to the millisecond.
    static func exclusionDate(_ now: Date, after previous: [Date?]) -> Date {
        previous.compactMap { $0?.addingTimeInterval(0.001) }.reduce(now, max)
    }

    /// Emits when the meetings that system search must not show change, however
    /// the change arrived: here, from another Mac, or from the command line.
    public func observeMeetingsHiddenFromSystemIndex() -> AsyncThrowingStream<Set<String>, Error> {
        observedStream(ValueObservation.tracking { db in
            try String.fetchSet(
                db, sql: "SELECT id FROM meeting WHERE excludeFromSystemIndex = 1 OR deletedAt IS NOT NULL")
        }.removeDuplicates())
    }

    /// Projects every live meeting for Spotlight from one consistent SQLite
    /// snapshot. The query scans each relevant table once instead of loading
    /// a full cast/transcript and then another summary snapshot per meeting.
    public func spotlightDocuments() async throws -> [SpotlightDocument] {
        try await spotlightDocuments(level: .summaryAndTranscript)
    }

    public func spotlightDocuments(
        level: SpotlightIndexingLevel
    ) async throws -> [SpotlightDocument] {
        try await database.read { db in
            try Self.spotlightDocuments(in: db, level: level)
        }
    }

    /// Projects every search surface inside one SQLite read transaction so a
    /// mutation cannot publish a meeting generation beside stale entity rows.
    public func spotlightIndexSnapshot() async throws -> SpotlightIndexSnapshot {
        try await spotlightIndexSnapshot(level: .summaryAndTranscript)
    }

    /// A person is private when an excluded meeting mentions them, or did
    /// before it was purged, and no shared meeting currently does. Trash does
    /// not lift the exclusion.
    static let spotlightVisiblePersonPredicate = """
        (
            NOT EXISTS (SELECT 1 FROM systemIndexSuppression WHERE entityID = person.id)
            AND NOT EXISTS (
                SELECT 1
                FROM speaker
                JOIN meeting ON meeting.id = speaker.meetingID
                WHERE speaker.personID = person.id
                  AND meeting.excludeFromSystemIndex = 1
            )
            OR EXISTS (
                SELECT 1
                FROM speaker
                JOIN meeting ON meeting.id = speaker.meetingID
                WHERE speaker.personID = person.id
                  AND speaker.deletedAt IS NULL
                  AND meeting.deletedAt IS NULL
                  AND meeting.excludeFromSystemIndex = 0
            )
        )
        """

    static let spotlightVisibleCommitmentPredicate = """
        (
            NOT EXISTS (SELECT 1 FROM systemIndexSuppression WHERE entityID = commitment.id)
            AND NOT EXISTS (
                SELECT 1
                FROM commitmentSource
                JOIN meeting ON meeting.id = commitmentSource.meetingID
                WHERE commitmentSource.commitmentID = commitment.id
                  AND meeting.excludeFromSystemIndex = 1
            )
        )
        """

    /// People and commitments outlive a purged meeting. Remembering which ones
    /// an excluded meeting hid keeps the purge from publishing them.
    static func suppressEntitiesOfExcludedMeeting(_ meetingKey: String, in db: Database) throws {
        for source in [
            "SELECT personID FROM speaker WHERE personID IS NOT NULL AND meetingID = :id",
            "SELECT commitmentID FROM commitmentSource WHERE meetingID = :id"
        ] {
            try db.execute(
                sql: """
                    INSERT OR IGNORE INTO systemIndexSuppression (entityID)
                    \(source)
                      AND EXISTS (
                          SELECT 1 FROM meeting WHERE id = :id AND excludeFromSystemIndex = 1)
                    """,
                arguments: ["id": meetingKey])
        }
    }

    public func spotlightIndexSnapshot(
        level: SpotlightIndexingLevel
    ) async throws -> SpotlightIndexSnapshot {
        try await database.read { db in
            let meetings = try Self.spotlightDocuments(in: db, level: level)
            guard level != .titleAndDate else {
                return SpotlightIndexSnapshot(
                    meetings: meetings,
                    people: [],
                    commitments: [])
            }
            return SpotlightIndexSnapshot(
                meetings: meetings,
                people: try SpotlightPersonDocumentRow.fetchAll(
                    db,
                    sql: """
                        SELECT id, preferredName
                        FROM person
                        WHERE deletedAt IS NULL
                          AND \(Self.spotlightVisiblePersonPredicate)
                        ORDER BY preferredName COLLATE NOCASE, createdAt, id
                        """)
                    .map { try $0.document },
                commitments: try SpotlightCommitmentDocumentRow.fetchAll(
                    db,
                    sql: """
                        SELECT commitment.id, commitment.title, commitment.dueAt
                        FROM commitment
                        WHERE commitment.deletedAt IS NULL
                          AND commitment.status != 'dismissed'
                          AND \(Self.spotlightVisibleCommitmentPredicate)
                        ORDER BY commitment.updatedAt DESC, commitment.id
                        """)
                    .map { try $0.document })
        }
    }
}

private extension MeetingStore {
    static func spotlightDocuments(
        in database: Database,
        level: SpotlightIndexingLevel
    ) throws -> [SpotlightDocument] {
        let requiresCorrectionProjection = try Bool.fetchOne(
            database,
            sql: spotlightRequiresCorrectionProjectionSQL) ?? true
        let rows = try SpotlightDocumentRow.fetchAll(
            database,
            sql: requiresCorrectionProjection
                ? spotlightDocumentsSQL
                : spotlightAcceptedDocumentsSQL)
        var transcripts: [String: String] = [:]
        if level == .summaryAndTranscript {
            // SQLite does not promise GROUP_CONCAT follows a subquery's ORDER BY,
            // so the first segments are joined here in rank order.
            let segments = try Row.fetchCursor(
                database,
                sql: requiresCorrectionProjection
                    ? spotlightCorrectedTranscriptSQL
                    : spotlightAcceptedTranscriptSQL)
            while let row = try segments.next() {
                let meetingID: String = row["meetingID"]
                let text: String = row["text"]
                transcripts[meetingID] = transcripts[meetingID].map { "\($0) \(text)" } ?? text
            }
        }
        return try rows.map { try $0.document(transcript: transcripts[$0.id], level: level) }
    }

    /// Preserve D85's fast transcript path for libraries with no current overlay.
    /// The probe and selected projection share the caller's SQLite snapshot;
    /// active history without sparse state still selects the fail-closed path.
    static var spotlightRequiresCorrectionProjectionSQL: String {
        """
            WITH \(spotlightActiveCorrectionMeetingSQL)
            SELECT EXISTS (
                       SELECT 1 FROM activeCorrectionMeeting LIMIT 1
                   )
                OR EXISTS (
                       SELECT 1
                       FROM transcriptCorrectionSearchState
                       LIMIT 1
                   )
            """
    }

    static let spotlightAcceptedDocumentsSQL = """
        WITH rankedSummary AS (
            SELECT summary.meetingID, summary.markdown,
                   ROW_NUMBER() OVER (
                       PARTITION BY summary.meetingID
                       ORDER BY summary.createdAt DESC, summary.rowid DESC
                   ) AS summaryRank
            FROM summary
            LEFT JOIN generationRun
              ON generationRun.id = summary.generationRunID
            WHERE summary.deletedAt IS NULL
              AND CASE
                  WHEN summary.generationRunID IS NULL THEN 1
                  WHEN generationRun.id IS NULL
                       OR json_valid(generationRun.configJSON) = 0 THEN 0
                  WHEN json_type(
                      generationRun.configJSON,
                      '$.sourceCorrectionRevision') IS NULL THEN 1
                  WHEN json_type(
                      generationRun.configJSON,
                      '$.sourceCorrectionRevision') <> 'text' THEN 0
                  ELSE json_extract(
                      generationRun.configJSON,
                      '$.sourceCorrectionRevision') = 'accepted'
              END
        )
        \(spotlightMeetingSelectionSQL)
        """

    static let spotlightAcceptedTranscriptSQL = """
        WITH rankedSegment AS (
            SELECT meetingID, text,
                   ROW_NUMBER() OVER (
                       PARTITION BY meetingID
                       ORDER BY startTime, rowid
                   ) AS segmentRank
            FROM segment
            WHERE deletedAt IS NULL
        )
        SELECT meetingID, text
        FROM rankedSegment
        WHERE segmentRank <= 40
        ORDER BY meetingID, segmentRank
        """

    static var spotlightDocumentsSQL: String {
        """
            WITH \(spotlightActiveCorrectionMeetingSQL),
            \(spotlightRankedSummarySQL)
            \(spotlightMeetingSelectionSQL)
            """
    }

    static var spotlightCorrectedTranscriptSQL: String {
        """
            WITH \(spotlightCorrectionAwareSegmentSQL),
            \(spotlightTranscriptSQL)
            """
    }

    static let spotlightActiveCorrectionMeetingSQL = """
        activeCorrectionMeeting AS (
            SELECT DISTINCT correction.meetingID
            FROM transcriptCorrection AS correction
            JOIN meeting
              ON meeting.id = correction.meetingID
            WHERE correction.baseTranscriptRevision = meeting.transcriptRevision
              AND correction.deletedAt IS NULL
              AND correction.kind <> 'restore'
              AND NOT EXISTS (
                  SELECT 1
                  FROM transcriptCorrection AS successor
                  WHERE successor.supersedesCorrectionID = correction.id
              )
        )
        """

    static let spotlightRankedSummarySQL = """
        rankedSummary AS (
            SELECT summary.meetingID, summary.markdown,
                   ROW_NUMBER() OVER (
                       PARTITION BY summary.meetingID
                       ORDER BY summary.createdAt DESC, summary.rowid DESC
                   ) AS summaryRank
            FROM summary
            JOIN meeting
              ON meeting.id = summary.meetingID
            LEFT JOIN generationRun
              ON generationRun.id = summary.generationRunID
            LEFT JOIN activeCorrectionMeeting
              ON activeCorrectionMeeting.meetingID = summary.meetingID
            LEFT JOIN transcriptCorrectionSearchState AS correctionState
              ON correctionState.meetingID = summary.meetingID
             AND correctionState.baseTranscriptRevision = meeting.transcriptRevision
            WHERE summary.deletedAt IS NULL
              AND CASE
                  WHEN summary.generationRunID IS NULL THEN
                      activeCorrectionMeeting.meetingID IS NULL
                          AND correctionState.meetingID IS NULL
                  WHEN generationRun.id IS NULL
                       OR json_valid(generationRun.configJSON) = 0 THEN 0
                  WHEN json_type(
                      generationRun.configJSON,
                      '$.sourceCorrectionRevision') IS NULL THEN
                      activeCorrectionMeeting.meetingID IS NULL
                          AND correctionState.meetingID IS NULL
                  WHEN json_type(
                      generationRun.configJSON,
                      '$.sourceCorrectionRevision') <> 'text' THEN 0
                  WHEN activeCorrectionMeeting.meetingID IS NULL
                       AND correctionState.meetingID IS NULL THEN
                      json_extract(
                          generationRun.configJSON,
                          '$.sourceCorrectionRevision') = 'accepted'
                  WHEN activeCorrectionMeeting.meetingID IS NOT NULL
                       AND correctionState.meetingID IS NOT NULL THEN
                      json_extract(
                          generationRun.configJSON,
                          '$.sourceCorrectionRevision'
                      ) = correctionState.correctionRevision
                  ELSE 0
              END
        )
        """

    static var spotlightCorrectionAwareSegmentSQL: String {
        """
            correctionAwareSegment AS (
                SELECT segment.meetingID,
                       segment.text,
                       segment.startTime,
                       segment.rowid AS segmentRowID,
                       segment.id AS resultID
                FROM segment
                JOIN meeting
                  ON meeting.id = segment.meetingID
                WHERE segment.deletedAt IS NULL
                  AND meeting.deletedAt IS NULL
                  AND \(Self.acceptedSegmentHasNoActiveTextCorrectionSQL)
                UNION ALL
                SELECT segment.meetingID,
                       corrected.text,
                       segment.startTime,
                       segment.rowid AS segmentRowID,
                       segment.id AS resultID
                FROM segmentCorrectedText AS corrected
                JOIN segment
                  ON segment.id = corrected.segmentID
                JOIN meeting
                  ON meeting.id = corrected.meetingID
                JOIN transcriptCorrectionSearchState AS correctionState
                  ON correctionState.meetingID = corrected.meetingID
                 AND correctionState.baseTranscriptRevision = meeting.transcriptRevision
                JOIN transcriptCorrection AS correction
                  ON correction.id = corrected.correctionID
                WHERE corrected.baseTranscriptRevision = meeting.transcriptRevision
                  AND segment.deletedAt IS NULL
                  AND meeting.deletedAt IS NULL
                  AND correction.deletedAt IS NULL
                  AND correction.kind = 'replaceText'
                  AND correction.baseTranscriptRevision = meeting.transcriptRevision
                  AND NOT EXISTS (
                      SELECT 1
                      FROM transcriptCorrection AS successor
                      WHERE successor.supersedesCorrectionID = correction.id
                  )
                UNION ALL
                SELECT structural.meetingID,
                       structural.text,
                       structural.startTime,
                       structural.rowid AS segmentRowID,
                       structural.resultID AS resultID
                FROM transcriptStructuralSearchRow AS structural
                JOIN meeting
                  ON meeting.id = structural.meetingID
                JOIN transcriptCorrectionSearchState AS correctionState
                  ON correctionState.meetingID = structural.meetingID
                JOIN transcriptCorrection AS correction
                  ON correction.id = structural.correctionID
                WHERE meeting.deletedAt IS NULL
                  AND \(Self.currentStructuralTextSourceSQL)
            )
            """
    }

    static let spotlightTranscriptSQL = """
        rankedSegment AS (
            SELECT meetingID, text,
                   ROW_NUMBER() OVER (
                       PARTITION BY meetingID
                       ORDER BY startTime, segmentRowID, resultID
                   ) AS segmentRank
            FROM correctionAwareSegment
        )
        SELECT meetingID, text
        FROM rankedSegment
        WHERE segmentRank <= 40
        ORDER BY meetingID, segmentRank
        """

    static let spotlightMeetingSelectionSQL = """
        SELECT meeting.id,
               meeting.title,
               meeting.startedAt,
               rankedSummary.markdown AS summaryMarkdown
        FROM meeting
        LEFT JOIN rankedSummary
          ON rankedSummary.meetingID = meeting.id
         AND rankedSummary.summaryRank = 1
        WHERE meeting.deletedAt IS NULL
          AND meeting.excludeFromSystemIndex = 0
        ORDER BY meeting.startedAt DESC, meeting.id
        """
}

private struct SpotlightDocumentRow: FetchableRecord, Decodable {
    let id: String
    let title: String
    let startedAt: Date
    let summaryMarkdown: String?

    func document(
        transcript: String?,
        level: SpotlightIndexingLevel
    ) throws -> SpotlightDocument {
        let body: String = switch level {
        case .titleAndDate:
            ""
        case .titleAndSummary:
            summaryMarkdown ?? ""
        case .summaryAndTranscript:
            // A live meeting always contributes transcript text to the old
            // projection, even when that text is empty. Preserve that shape.
            [summaryMarkdown, transcript ?? ""]
                .compactMap { $0 }
                .joined(separator: "\n")
        }
        return SpotlightDocument(
            meetingID: MeetingID(rawValue: try PersistedIdentity.required(
                id, table: MeetingRecord.databaseTableName, column: "id")),
            title: title,
            startedAt: startedAt,
            contentDescription: String(body.prefix(4_000)))
    }
}

private struct SpotlightPersonDocumentRow: FetchableRecord, Decodable {
    let id: String
    let preferredName: String

    var document: SpotlightPersonDocument {
        get throws {
            SpotlightPersonDocument(
                personID: PersonID(rawValue: try PersistedIdentity.required(
                    id, table: PersonRecord.databaseTableName, column: "id")),
                preferredName: preferredName)
        }
    }
}

private struct SpotlightCommitmentDocumentRow: FetchableRecord, Decodable {
    let id: String
    let title: String
    let dueAt: Date?

    var document: SpotlightCommitmentDocument {
        get throws {
            SpotlightCommitmentDocument(
                commitmentID: CommitmentID(rawValue: try PersistedIdentity.required(
                    id, table: CommitmentRecord.databaseTableName, column: "id")),
                title: title,
                dueAt: dueAt)
        }
    }
}
