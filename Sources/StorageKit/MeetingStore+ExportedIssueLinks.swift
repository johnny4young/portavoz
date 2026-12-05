import Foundation
import GRDB
import PortavozCore

extension MeetingStore {
    /// Persists a verified exported issue link after GitHub/Linear confirmed
    /// creation. If the action item is already linked to a live confirmed
    /// commitment, binds `commitmentID` immediately. Re-recording the same
    /// `(actionItemID, provider, issueURL)` preserves cached remote state.
    @discardableResult
    public func recordExportedIssueLink(
        _ link: ExportedIssueLink
    ) async throws -> ExportedIssueLink {
        try Self.validateExportedIssueLink(link)
        return try await database.write { db in
            guard try MeetingRecord.exists(
                db, key: link.meetingID.rawValue.uuidString)
            else { throw StorageError.meetingNotFound(link.meetingID) }

            let resolvedCommitmentID = try Self.resolveCommitmentID(
                preferred: link.commitmentID,
                actionItemID: link.actionItemID,
                in: db)

            try db.execute(
                sql: """
                    INSERT INTO exportedIssueLink (
                        id, meetingID, actionItemID, commitmentID, provider,
                        externalRef, issueURL, remoteState, remoteStateCheckedAt,
                        exportedAt, updatedAt
                    ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                    ON CONFLICT(actionItemID, provider, issueURL) DO UPDATE SET
                        commitmentID = COALESCE(excluded.commitmentID, exportedIssueLink.commitmentID),
                        externalRef = excluded.externalRef,
                        updatedAt = MAX(exportedIssueLink.updatedAt, excluded.updatedAt)
                    """,
                arguments: [
                    link.id.rawValue.uuidString,
                    link.meetingID.rawValue.uuidString,
                    link.actionItemID.uuidString,
                    resolvedCommitmentID?.rawValue.uuidString,
                    link.provider.rawValue,
                    link.externalRef,
                    link.issueURL.absoluteString,
                    link.remoteState.rawValue,
                    link.remoteStateCheckedAt,
                    link.exportedAt,
                    max(link.updatedAt, link.exportedAt)
                ])

            guard let stored = try ExportedIssueLinkRecord.fetchOne(
                db,
                sql: """
                    SELECT * FROM exportedIssueLink
                    WHERE actionItemID = ? AND provider = ? AND issueURL = ?
                    """,
                arguments: [
                    link.actionItemID.uuidString,
                    link.provider.rawValue,
                    link.issueURL.absoluteString
                ])
            else {
                throw StorageError.invalidCommitment(
                    "exported issue link disappeared after upsert")
            }
            return try stored.link
        }
    }

    /// Bounded local read of exported issue links for a page of commitments.
    /// Matches both direct `commitmentID` links and links recorded against any
    /// `commitmentSource.actionItemID`, so exporting before or after confirming
    /// a commitment resolves identically.
    public func exportedIssueLinks(
        forCommitmentIDs commitmentIDs: [CommitmentID]
    ) async throws -> [CommitmentID: [ExportedIssueLink]] {
        let unique = Array(Set(commitmentIDs))
        guard !unique.isEmpty else { return [:] }
        guard unique.count <= CommitmentRadarQuery.maximumItemCount else {
            throw CommitmentRadarQueryError.invalidLimit
        }
        let keys = unique.map(\.rawValue.uuidString)
        let placeholders = databaseQuestionMarks(count: keys.count)

        return try await database.read { db in
            let rows = try Row.fetchAll(
                db,
                sql: """
                    SELECT matched.commitmentID AS resolvedCommitmentID,
                           link.*
                    FROM exportedIssueLink AS link
                    JOIN (
                        SELECT id AS linkID, commitmentID
                        FROM exportedIssueLink
                        WHERE commitmentID IN (\(placeholders))
                        UNION
                        SELECT l.id AS linkID, src.commitmentID AS commitmentID
                        FROM exportedIssueLink AS l
                        JOIN commitmentSource AS src
                          ON src.actionItemID = l.actionItemID
                        WHERE src.commitmentID IN (\(placeholders))
                          AND src.actionItemID IS NOT NULL
                    ) AS matched ON matched.linkID = link.id
                    JOIN meeting ON meeting.id = link.meetingID AND meeting.deletedAt IS NULL
                    ORDER BY link.exportedAt DESC, link.id ASC
                    """,
                arguments: StatementArguments(keys + keys))

            var grouped: [CommitmentID: [ExportedIssueLink]] = [:]
            var seen: [CommitmentID: Set<ExportedIssueLinkID>] = [:]
            for row in rows {
                let commitmentUUID = try PersistedIdentity.required(
                    row["resolvedCommitmentID"],
                    table: ExportedIssueLinkRecord.databaseTableName,
                    column: "commitmentID")
                let commitmentID = CommitmentID(rawValue: commitmentUUID)
                let link = try ExportedIssueLinkRecord(row: row).link
                if seen[commitmentID, default: []].insert(link.id).inserted {
                    grouped[commitmentID, default: []].append(link)
                }
            }
            return grouped
        }
    }

    public func exportedIssueLinks(
        forMeetingID meetingID: MeetingID
    ) async throws -> [ExportedIssueLink] {
        try await database.read { db in
            try ExportedIssueLinkRecord
                .filter(Column("meetingID") == meetingID.rawValue.uuidString)
                .order(Column("exportedAt").desc, Column("id").asc)
                .fetchAll(db)
                .map { try $0.link }
        }
    }

    public func exportedIssueLinks(
        forActionItemIDs actionItemIDs: [UUID]
    ) async throws -> [UUID: [ExportedIssueLink]] {
        let unique = Array(Set(actionItemIDs))
        guard !unique.isEmpty else { return [:] }
        guard unique.count <= CommitmentRadarQuery.maximumItemCount else {
            throw CommitmentRadarQueryError.invalidLimit
        }
        let keys = unique.map(\.uuidString)
        let placeholders = databaseQuestionMarks(count: keys.count)

        return try await database.read { db in
            let records = try ExportedIssueLinkRecord.fetchAll(
                db,
                sql: """
                    SELECT * FROM exportedIssueLink
                    WHERE actionItemID IN (\(placeholders))
                    ORDER BY exportedAt DESC, id ASC
                    """,
                arguments: StatementArguments(keys))
            var grouped: [UUID: [ExportedIssueLink]] = [:]
            for record in records {
                let link = try record.link
                grouped[link.actionItemID, default: []].append(link)
            }
            return grouped
        }
    }

    /// Updates only the cached remote issue state and check timestamp.
    /// Never modifies local confirmed commitment truth.
    @discardableResult
    public func updateExportedIssueRemoteState(
        id: ExportedIssueLinkID,
        remoteState: ExportedIssueRemoteState,
        checkedAt: Date
    ) async throws -> ExportedIssueLink? {
        guard checkedAt.timeIntervalSinceReferenceDate.isFinite else {
            throw StorageError.invalidCommitment("remote status check date is not finite")
        }
        return try await database.write { db in
            guard var record = try ExportedIssueLinkRecord.fetchOne(
                db, key: id.rawValue.uuidString)
            else { return nil }
            record.remoteState = remoteState.rawValue
            record.remoteStateCheckedAt = checkedAt
            record.updatedAt = max(record.updatedAt, checkedAt)
            try record.update(db)
            return try record.link
        }
    }
}

private extension MeetingStore {
    static func validateExportedIssueLink(_ link: ExportedIssueLink) throws {
        let trimmedRef = link.externalRef.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedRef.isEmpty,
              trimmedRef.count <= 200,
              link.issueURL.scheme?.lowercased() == "https",
              link.issueURL.absoluteString.count <= 500,
              link.exportedAt.timeIntervalSinceReferenceDate.isFinite,
              link.updatedAt.timeIntervalSinceReferenceDate.isFinite,
              link.remoteStateCheckedAt?.timeIntervalSinceReferenceDate.isFinite ?? true
        else {
            throw StorageError.invalidCommitment("exported issue link metadata is invalid")
        }
        switch link.provider {
        case .github:
            guard link.gitHubCoordinates != nil else {
                throw StorageError.invalidCommitment("GitHub issue URL is not canonical")
            }
        case .linear:
            guard link.linearIdentifier != nil else {
                throw StorageError.invalidCommitment("Linear issue reference is not canonical")
            }
        }
    }

    static func resolveCommitmentID(
        preferred: CommitmentID?,
        actionItemID: UUID,
        in db: Database
    ) throws -> CommitmentID? {
        if let preferred {
            let exists = try Bool.fetchOne(
                db,
                sql: "SELECT EXISTS(SELECT 1 FROM commitment WHERE id = ? AND deletedAt IS NULL)",
                arguments: [preferred.rawValue.uuidString]) ?? false
            if exists { return preferred }
        }
        guard let raw = try String.fetchOne(
            db,
            sql: """
                SELECT src.commitmentID
                FROM commitmentSource AS src
                JOIN commitment AS c ON c.id = src.commitmentID AND c.deletedAt IS NULL
                WHERE src.actionItemID = ?
                ORDER BY src.firstSeenAt DESC, src.id ASC
                LIMIT 1
                """,
            arguments: [actionItemID.uuidString])
        else { return nil }
        return CommitmentID(rawValue: try PersistedIdentity.required(
            raw, table: "commitmentSource", column: "commitmentID"))
    }
}

struct ExportedIssueLinkRecord: Codable, FetchableRecord, PersistableRecord {
    static let databaseTableName = "exportedIssueLink"

    var id: String
    var meetingID: String
    var actionItemID: String
    var commitmentID: String?
    var provider: String
    var externalRef: String
    var issueURL: String
    var remoteState: String
    var remoteStateCheckedAt: Date?
    var exportedAt: Date
    var updatedAt: Date

    var link: ExportedIssueLink {
        get throws {
            guard let parsedProvider = ExportedIssueProvider(rawValue: provider) else {
                throw StorageError.invalidPersistedValue(
                    table: Self.databaseTableName,
                    column: "provider",
                    value: provider)
            }
            guard let parsedState = ExportedIssueRemoteState(rawValue: remoteState) else {
                throw StorageError.invalidPersistedValue(
                    table: Self.databaseTableName,
                    column: "remoteState",
                    value: remoteState)
            }
            guard let url = URL(string: issueURL),
                  url.scheme?.lowercased() == "https"
            else {
                throw StorageError.invalidPersistedValue(
                    table: Self.databaseTableName,
                    column: "issueURL",
                    value: issueURL)
            }
            return ExportedIssueLink(
                id: ExportedIssueLinkID(rawValue: try PersistedIdentity.required(
                    id, table: Self.databaseTableName, column: "id")),
                meetingID: MeetingID(rawValue: try PersistedIdentity.required(
                    meetingID, table: Self.databaseTableName, column: "meetingID")),
                actionItemID: try PersistedIdentity.required(
                    actionItemID, table: Self.databaseTableName, column: "actionItemID"),
                commitmentID: try PersistedIdentity.optional(
                    commitmentID, table: Self.databaseTableName, column: "commitmentID")
                    .map(CommitmentID.init(rawValue:)),
                provider: parsedProvider,
                externalRef: externalRef,
                issueURL: url,
                remoteState: parsedState,
                remoteStateCheckedAt: remoteStateCheckedAt,
                exportedAt: exportedAt,
                updatedAt: updatedAt)
        }
    }
}
