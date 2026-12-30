import Foundation
import GRDB
import PortavozCore

/// How the meeting's current summary was written: its structure, language and
/// the configuration of the run that generated it.
public struct CurrentSummaryOrigin: Equatable, Sendable {
    public let recipeID: String
    public let language: String?
    public let generationConfigJSON: String?
}

extension MeetingStore {
    /// The recipe, language and generation configuration of the summary the
    /// meeting shows now, so a rewrite keeps what the user chose.
    public func currentSummaryOrigin(_ meetingID: MeetingID) async throws -> CurrentSummaryOrigin? {
        try await database.read { db in
            guard let record = try Self.currentSummaryRecord(meetingID, in: db) else { return nil }
            let config = try record.generationRunID.flatMap {
                try GenerationRunRecord.fetchOne(db, key: $0)?.configJSON
            }
            return CurrentSummaryOrigin(
                recipeID: record.recipeID, language: record.language, generationConfigJSON: config)
        }
    }

    /// Saves a deterministic rewrite of the meeting's current summary as its
    /// next version, linked to the run that generated the original text so its
    /// freshness is unchanged. Returns nil when there is nothing to rewrite.
    @discardableResult
    public func rewriteCurrentSummary(
        meetingID: MeetingID,
        _ rewrite: @escaping @Sendable (SummaryDraft) -> SummaryDraft?
    ) async throws -> Int? {
        try await database.write { db in
            try Self.rewriteCurrentSummary(meetingID: meetingID, in: db, rewrite)
        }
    }

    static func rewriteCurrentSummary(
        meetingID: MeetingID,
        in db: Database,
        _ rewrite: (SummaryDraft) -> SummaryDraft?
    ) throws -> Int? {
        guard let record = try currentSummaryRecord(meetingID, in: db) else { return nil }
        let current = try summarySnapshot(record, meetingID: meetingID, in: db)
        guard let next = rewrite(current.draft) else { return nil }
        let runID = try PersistedIdentity.optional(
            record.generationRunID,
            table: SummaryRecord.databaseTableName,
            column: "generationRunID"
        ).map { GenerationRunID(rawValue: $0) }
        return try insertSummarySnapshot(
            next,
            at: max(Date(), record.createdAt.addingTimeInterval(0.001)),
            generationRunID: runID,
            allowClaimFeedback: true,
            revisionRule: .currentOrOlder,
            in: db)
    }

    private static func currentSummaryRecord(_ meetingID: MeetingID, in db: Database) throws -> SummaryRecord? {
        let meetingKey = meetingID.rawValue.uuidString
        guard try MeetingRecord
            .filter(Column("id") == meetingKey)
            .filter(Column("deletedAt") == nil)
            .fetchCount(db) > 0
        else { return nil }
        return try SummaryRecord
            .filter(Column("meetingID") == meetingKey)
            .filter(Column("deletedAt") == nil)
            .order(Column("createdAt").desc, Column("rowid").desc)
            .fetchOne(db)
    }
}
