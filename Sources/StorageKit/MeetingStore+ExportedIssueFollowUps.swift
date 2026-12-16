import Foundation
import GRDB
import PortavozCore

extension MeetingStore {
    private static let recentClosedFollowUpWindowSeconds: TimeInterval = 14 * 24 * 60 * 60
    private static let maximumBriefFollowUpLimit = 20

    /// Loads open/overdue and recently closed exported commitments from prior
    /// meetings involving recurring participants or related meetings, along
    /// with each commitment's last-checked remote issue status and earliest
    /// transcript evidence timestamp. Pure local read — zero network traffic.
    public func exportedFollowUpsForMeetingBrief(
        attendees: [String],
        relatedMeetingIDs: [MeetingID],
        before referenceDate: Date,
        limit: Int = 8
    ) async throws -> [ExportedMeetingFollowUp] {
        let clampedLimit = max(1, min(limit, Self.maximumBriefFollowUpLimit))
        guard referenceDate.timeIntervalSinceReferenceDate.isFinite else { return [] }
        let recentClosedFloor = referenceDate.addingTimeInterval(
            -Self.recentClosedFollowUpWindowSeconds)
        let normalizedAttendees = Array(Set(
            attendees.compactMap(PersonAliasNormalizer.normalize)
        )).sorted()
        let uniqueRelatedIDs = Array(Set(relatedMeetingIDs))

        guard !normalizedAttendees.isEmpty || !uniqueRelatedIDs.isEmpty else {
            return []
        }

        return try await database.read { db in
            let personIDs = try Self.matchingPersonIDs(
                normalizedAttendees: normalizedAttendees,
                in: db)
            let participantMeetingIDs = try Self.priorMeetingIDs(
                personIDs: personIDs,
                normalizedAttendees: normalizedAttendees,
                before: referenceDate,
                in: db)
            let eligibleMeetingIDs = Set(uniqueRelatedIDs.map(\.rawValue.uuidString))
                .union(participantMeetingIDs)

            guard !personIDs.isEmpty || !eligibleMeetingIDs.isEmpty else {
                return []
            }

            let rows = try Self.fetchBriefFollowUpRows(
                BriefFollowUpQuery(
                    personIDs: Array(personIDs),
                    meetingIDs: Array(eligibleMeetingIDs),
                    referenceDate: referenceDate,
                    recentClosedFloor: recentClosedFloor,
                    limit: clampedLimit),
                in: db)
            return try rows.map { try $0.followUp(referenceDate: referenceDate) }
        }
    }
}

private struct BriefFollowUpQuery {
    let personIDs: [String]
    let meetingIDs: [String]
    let referenceDate: Date
    let recentClosedFloor: Date
    let limit: Int
}

private extension MeetingStore {
    static func matchingPersonIDs(
        normalizedAttendees: [String],
        in db: Database
    ) throws -> Set<String> {
        guard !normalizedAttendees.isEmpty else { return [] }
        let placeholders = databaseQuestionMarks(count: normalizedAttendees.count)
        let ids = try String.fetchAll(
            db,
            sql: """
                SELECT DISTINCT person.id
                FROM person
                JOIN personAlias ON personAlias.personID = person.id
                WHERE person.deletedAt IS NULL
                  AND personAlias.deletedAt IS NULL
                  AND personAlias.normalizedAlias IN (\(placeholders))
                """,
            arguments: StatementArguments(normalizedAttendees))
        return Set(ids)
    }

    static func priorMeetingIDs(
        personIDs: Set<String>,
        normalizedAttendees: [String],
        before referenceDate: Date,
        in db: Database
    ) throws -> Set<String> {
        var matched: Set<String> = []
        if !personIDs.isEmpty {
            let keys = Array(personIDs)
            let placeholders = databaseQuestionMarks(count: keys.count)
            let byPerson = try String.fetchAll(
                db,
                sql: """
                    SELECT DISTINCT speaker.meetingID
                    FROM speaker
                    JOIN meeting ON meeting.id = speaker.meetingID
                    WHERE speaker.deletedAt IS NULL
                      AND meeting.deletedAt IS NULL
                      AND meeting.startedAt < ?
                      AND speaker.personID IN (\(placeholders))
                    """,
                arguments: StatementArguments([referenceDate]) + StatementArguments(keys))
            matched.formUnion(byPerson)
        }
        guard !normalizedAttendees.isEmpty else { return matched }
        let attendeeSet = Set(normalizedAttendees)
        let namedSpeakers = try Row.fetchAll(
            db,
            sql: """
                SELECT speaker.meetingID, speaker.displayName
                FROM speaker
                JOIN meeting ON meeting.id = speaker.meetingID
                WHERE speaker.deletedAt IS NULL
                  AND meeting.deletedAt IS NULL
                  AND meeting.startedAt < ?
                  AND speaker.displayName IS NOT NULL
                  AND length(trim(speaker.displayName)) > 0
                """,
            arguments: [referenceDate])
        for row in namedSpeakers {
            guard let displayName = row["displayName"] as String?,
                  let normalized = PersonAliasNormalizer.normalize(displayName),
                  attendeeSet.contains(normalized),
                  let meetingID = row["meetingID"] as String?
            else { continue }
            matched.insert(meetingID)
        }
        return matched
    }

    static func fetchBriefFollowUpRows(
        _ query: BriefFollowUpQuery,
        in db: Database
    ) throws -> [BriefFollowUpRow] {
        var matchClauses: [String] = []
        var arguments = StatementArguments()
        if !query.personIDs.isEmpty {
            let placeholders = databaseQuestionMarks(count: query.personIDs.count)
            matchClauses.append(
                "(c.assigneeKind = 'person' AND c.canonicalPersonID IN (\(placeholders)))")
            arguments += StatementArguments(query.personIDs)
        }
        if !query.meetingIDs.isEmpty {
            let placeholders = databaseQuestionMarks(count: query.meetingIDs.count)
            matchClauses.append("link.meetingID IN (\(placeholders))")
            arguments += StatementArguments(query.meetingIDs)
        }
        guard !matchClauses.isEmpty else { return [] }

        let sql = briefFollowUpSQL(matchClause: matchClauses.joined(separator: " OR "))
        var finalArgs: StatementArguments = [query.referenceDate]
        finalArgs += arguments
        finalArgs += [query.recentClosedFloor, query.referenceDate, query.limit]
        return try BriefFollowUpRow.fetchAll(db, sql: sql, arguments: finalArgs)
    }

    static func briefFollowUpSQL(matchClause: String) -> String {
        """
        WITH linked AS (
            SELECT c.id AS commitmentID, c.title, c.status, c.assigneeKind,
                   c.canonicalPersonID, c.dueAt, c.updatedAt, link.id AS linkID,
                   link.meetingID AS sourceMeetingID, link.actionItemID,
                   link.provider, link.externalRef, link.issueURL,
                   link.remoteState, link.remoteStateCheckedAt, link.exportedAt,
                   meeting.title AS sourceMeetingTitle, person.preferredName AS ownerName,
                   ROW_NUMBER() OVER (
                       PARTITION BY c.id ORDER BY link.exportedAt DESC, link.id ASC
                   ) AS linkRank
            FROM commitment AS c
            JOIN exportedIssueLink AS link
              ON link.commitmentID = c.id
              OR EXISTS (
                  SELECT 1 FROM commitmentSource AS src
                  WHERE src.commitmentID = c.id AND src.actionItemID = link.actionItemID
              )
            JOIN meeting ON meeting.id = link.meetingID AND meeting.deletedAt IS NULL
            LEFT JOIN person ON person.id = c.canonicalPersonID AND person.deletedAt IS NULL
            WHERE c.deletedAt IS NULL AND c.status IN ('confirmed', 'done')
              AND meeting.startedAt < ? AND (\(matchClause))
              AND (c.status = 'confirmed'
                   OR MAX(COALESCE(link.remoteStateCheckedAt, c.updatedAt), c.updatedAt) >= ?)
        )
        SELECT l.commitmentID, l.title, l.status, l.assigneeKind, l.ownerName,
               l.dueAt, l.sourceMeetingID, l.sourceMeetingTitle, l.provider,
               l.externalRef, l.issueURL, l.remoteState, l.remoteStateCheckedAt,
               COALESCE(
                   (SELECT MIN(seg.startTime)
                    FROM commitmentSource AS cs
                    JOIN commitmentEvidenceSegment AS ces ON ces.sourceID = cs.id
                    JOIN segment AS seg ON seg.id = ces.segmentID AND seg.deletedAt IS NULL
                    WHERE cs.commitmentID = l.commitmentID AND cs.meetingID = l.sourceMeetingID),
                   (SELECT MIN(seg.startTime)
                    FROM summaryActionItemEvidence AS ev
                    JOIN summaryActionItemEvidenceSegment AS evSeg ON evSeg.evidenceID = ev.id
                    JOIN segment AS seg ON seg.id = evSeg.segmentID AND seg.deletedAt IS NULL
                    WHERE ev.actionItemID = l.actionItemID)
               ) AS evidenceTimestamp
        FROM linked AS l
        WHERE l.linkRank = 1
        ORDER BY
            CASE
                WHEN l.status = 'confirmed' AND l.dueAt IS NOT NULL AND l.dueAt < ? THEN 0
                WHEN l.status = 'confirmed'
                 AND l.remoteState IN ('closed', 'completed', 'canceled') THEN 1
                WHEN l.status = 'confirmed' AND l.dueAt IS NOT NULL THEN 2
                WHEN l.status = 'confirmed' THEN 3
                ELSE 4
            END,
            CASE WHEN l.status = 'confirmed' THEN l.dueAt END ASC,
            l.updatedAt DESC,
            l.commitmentID ASC
        LIMIT ?
        """
    }
}

private struct BriefFollowUpRow: Decodable, FetchableRecord {
    let commitmentID: String
    let title: String
    let status: String
    let assigneeKind: String
    let ownerName: String?
    let dueAt: Date?
    let sourceMeetingID: String
    let sourceMeetingTitle: String
    let provider: String
    let externalRef: String
    let issueURL: String
    let remoteState: String
    let remoteStateCheckedAt: Date?
    let evidenceTimestamp: Double?

    func followUp(referenceDate: Date) throws -> ExportedMeetingFollowUp {
        guard let commitmentStatus = CommitmentStatus(rawValue: status) else {
            throw StorageError.invalidPersistedValue(
                table: "commitment", column: "status", value: status)
        }
        guard let parsedProvider = ExportedIssueProvider(rawValue: provider) else {
            throw StorageError.invalidPersistedValue(
                table: "exportedIssueLink", column: "provider", value: provider)
        }
        guard let parsedState = ExportedIssueRemoteState(rawValue: remoteState) else {
            throw StorageError.invalidPersistedValue(
                table: "exportedIssueLink", column: "remoteState", value: remoteState)
        }
        guard let url = URL(string: issueURL),
              url.scheme?.lowercased() == "https"
        else {
            throw StorageError.invalidPersistedValue(
                table: "exportedIssueLink", column: "issueURL", value: issueURL)
        }
        let isDone = commitmentStatus == .done
        let isOverdue = !isDone && dueAt.map { $0 < referenceDate } == true
        let safeTimestamp = evidenceTimestamp.flatMap {
            $0.isFinite && $0 >= 0 ? $0 : nil
        }
        let resolvedOwner: String? = assigneeKind == CommitmentAssigneeKind.person.rawValue
            ? ownerName
            : nil
        return ExportedMeetingFollowUp(
            commitmentID: CommitmentID(rawValue: try PersistedIdentity.required(
                commitmentID, table: "commitment", column: "id")),
            title: title,
            isDoneLocally: isDone,
            dueAt: dueAt,
            isOverdue: isOverdue,
            ownerName: resolvedOwner,
            sourceMeetingID: MeetingID(rawValue: try PersistedIdentity.required(
                sourceMeetingID, table: "exportedIssueLink", column: "meetingID")),
            sourceMeetingTitle: sourceMeetingTitle,
            evidenceTimestamp: safeTimestamp,
            provider: parsedProvider,
            externalRef: externalRef,
            issueURL: url,
            remoteState: parsedState,
            remoteStateCheckedAt: remoteStateCheckedAt)
    }
}
