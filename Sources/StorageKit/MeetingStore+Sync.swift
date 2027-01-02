import Foundation
import GRDB
import PortavozCore

/// Content-free notification that one meeting aggregate needs synchronization.
/// The generation is a compare-and-ack fence: acknowledging generation N can
/// never hide a local generation N+1 that arrived while a send was in flight.
public struct MeetingSyncChange: Equatable, Sendable, Identifiable {
    public let meetingID: MeetingID
    public let generation: Int
    public let changedAt: Date
    public let isDeleted: Bool

    public var id: MeetingID { meetingID }

    public init(
        meetingID: MeetingID,
        generation: Int,
        changedAt: Date,
        isDeleted: Bool
    ) {
        self.meetingID = meetingID
        self.generation = generation
        self.changedAt = changedAt
        self.isDeleted = isDeleted
    }
}

/// One committed checkpoint while an existing library is admitted to sync.
/// The opaque meeting identity is a durable cursor owned by the transport
/// policy; no meeting content crosses this boundary.
public struct MeetingInitialSyncSeedBatch: Equatable, Sendable {
    public let processedCount: Int
    public let lastMeetingID: MeetingID?
    public let isComplete: Bool

    public init(
        processedCount: Int,
        lastMeetingID: MeetingID?,
        isComplete: Bool
    ) {
        self.processedCount = processedCount
        self.lastMeetingID = lastMeetingID
        self.isComplete = isComplete
    }
}

extension MeetingStore {
    /// Marks one deterministic batch after explicit existing-library opt-in.
    /// Replaying a committed batch is idempotent while its rows remain pending,
    /// which closes the cross-store crash window before the transport cursor
    /// is published.
    @discardableResult
    public func markMeetingsForInitialSync(
        after cursor: MeetingID?,
        limit: Int = 100
    ) async throws -> MeetingInitialSyncSeedBatch {
        guard limit > 0 else {
            throw StorageError.invalidSyncState("initial seed limit must be positive")
        }
        return try await database.write { db in
            let cursorValue = cursor?.rawValue.uuidString
            let rows = try InitialSyncMeetingRecord.fetchAll(
                db,
                sql: """
                    SELECT id, updatedAt, deletedAt
                      FROM meeting
                     WHERE (? IS NULL OR id > ?)
                     ORDER BY id
                     LIMIT ?
                    """,
                arguments: [cursorValue, cursorValue, limit])
            for row in rows {
                try db.execute(
                    sql: """
                        INSERT INTO meetingSyncState (
                            meetingID, localGeneration, acknowledgedGeneration,
                            changedAt, isDeleted
                        )
                        VALUES (?, 1, 0, ?, ?)
                        ON CONFLICT(meetingID) DO UPDATE SET
                            localGeneration = CASE
                                WHEN meetingSyncState.localGeneration
                                    > meetingSyncState.acknowledgedGeneration
                                THEN meetingSyncState.localGeneration
                                ELSE meetingSyncState.localGeneration + 1
                            END,
                            changedAt = MAX(
                                meetingSyncState.changedAt,
                                excluded.changedAt
                            ),
                            isDeleted = excluded.isDeleted,
                            rewriteGeneration = NULL
                        """,
                    arguments: [row.id, row.updatedAt, row.deletedAt != nil])
            }
            return MeetingInitialSyncSeedBatch(
                processedCount: rows.count,
                lastMeetingID: try rows.last?.meetingID,
                isComplete: rows.count < limit)
        }
    }

    public func pendingMeetingSyncChanges(limit: Int = 100) async throws -> [MeetingSyncChange] {
        guard limit > 0 else {
            throw StorageError.invalidSyncState("pending limit must be positive")
        }
        return try await database.read { db in
            try MeetingSyncStateRecord.fetchAll(
                db,
                sql: """
                    SELECT * FROM meetingSyncState
                     WHERE localGeneration > acknowledgedGeneration
                     ORDER BY changedAt, meetingID
                     LIMIT ?
                    """,
                arguments: [limit])
                .map { try $0.syncChange }
        }
    }

    public func pendingMeetingSyncChange(
        for meetingID: MeetingID
    ) async throws -> MeetingSyncChange? {
        try await database.read { database in
            guard let record = try MeetingSyncStateRecord.fetchOne(
                database,
                key: meetingID.rawValue.uuidString),
                record.localGeneration > record.acknowledgedGeneration
            else { return nil }
            return try record.syncChange
        }
    }

    /// Local and permanent: records that a meeting was about to be sent, even if
    /// no reply ever confirms it.
    public func markMeetingSyncStaged(_ meetingID: MeetingID, at timestamp: Date) async throws {
        try await database.write { db in
            try db.execute(
                sql: "UPDATE meetingSyncState SET stagedAt = ? WHERE meetingID = ? AND stagedAt IS NULL",
                arguments: [timestamp, meetingID.rawValue.uuidString])
        }
    }

    /// Acknowledges only the generation actually sent. If a newer local edit
    /// arrived meanwhile, it remains pending by construction.
    public func acknowledgeMeetingSync(
        _ change: MeetingSyncChange,
        encryption: MeetingSyncRecordEncryption = .unknown
    ) async throws {
        guard change.generation > 0 else {
            throw StorageError.invalidSyncState("acknowledged generation must be positive")
        }
        try await database.write { db in
            let key = change.meetingID.rawValue.uuidString
            guard var record = try MeetingSyncStateRecord.fetchOne(db, key: key) else {
                throw StorageError.invalidSyncState("acknowledged meeting has no journal state")
            }
            guard change.generation <= record.localGeneration else {
                throw StorageError.invalidSyncState(
                    "acknowledged generation is newer than local state")
            }
            // A late acknowledgement says nothing about the newer upload.
            if change.generation >= record.acknowledgedGeneration {
                record.acknowledgedEncryption = encryption
                record.hasCloudCopy = true
            }
            record.acknowledgedGeneration = max(
                record.acknowledgedGeneration,
                change.generation)
            if let rewrite = record.rewriteGeneration, record.acknowledgedGeneration >= rewrite {
                record.rewriteGeneration = nil
            }
            try record.update(db)
        }
    }

    /// Fills in the format of a cloud copy acknowledged before formats were
    /// tracked. A recorded format is never changed here: only an upload or a
    /// remote apply can replace the cloud copy.
    public func recordMeetingSyncEncryption(
        _ meetingID: MeetingID,
        encryption: MeetingSyncRecordEncryption,
        ifItHolds edit: MeetingSyncEnvelope? = nil
    ) async throws {
        try await database.write { db in
            guard var record = try MeetingSyncStateRecord.fetchOne(
                db,
                key: meetingID.rawValue.uuidString),
                record.acknowledgedEncryption == .unknown,
                record.acknowledgedGeneration > 0,
                record.localGeneration == record.acknowledgedGeneration,
                edit.map(record.holds) ?? true
            else { return }
            record.acknowledgedEncryption = encryption
            record.hasCloudCopy = true
            try record.update(db)
        }
    }

    /// Meetings whose cloud copy is an asset without client-side encryption and
    /// that have no local change already waiting to replace it.
    public func meetingsNeedingSyncRewrite() async throws -> [MeetingID] {
        try await database.read { db in
            try MeetingSyncStateRecord.fetchAll(
                db,
                sql: "SELECT * FROM meetingSyncState WHERE \(Self.needsSyncRewrite) ORDER BY meetingID")
                .map { try $0.syncChange.meetingID }
        }
    }

    /// Queues another upload of unchanged meetings. The meeting rows and
    /// `changedAt` stay as they are, and a repeated call matches no row.
    public func queueMeetingSyncRewrite(meetingIDs: [MeetingID]) async throws {
        try await database.write { db in
            for meetingID in meetingIDs {
                try db.execute(
                    sql: """
                        UPDATE meetingSyncState
                           SET localGeneration = localGeneration + 1,
                               rewriteGeneration = localGeneration + 1
                         WHERE meetingID = ? AND \(Self.needsSyncRewrite)
                        """,
                    arguments: [meetingID.rawValue.uuidString])
            }
        }
    }

    /// Rewrites still waiting to be sent, without a later local edit.
    public func pendingMeetingSyncRewrites() async throws -> [MeetingID] {
        try await pendingUneditedMeetings(withCloudCopy: true)
    }

    /// Unchanged meetings waiting to be uploaded again because the zone lost them.
    public func pendingMeetingSyncReuploads() async throws -> [MeetingID] {
        try await pendingUneditedMeetings(withCloudCopy: false)
    }

    private func pendingUneditedMeetings(withCloudCopy hasCloudCopy: Bool) async throws -> [MeetingID] {
        try await database.read { db in
            try MeetingSyncStateRecord.fetchAll(
                db,
                sql: """
                    SELECT * FROM meetingSyncState
                     WHERE \(Self.isPendingWithoutEdit) AND hasCloudCopy = ?
                     ORDER BY meetingID
                    """,
                arguments: [hasCloudCopy])
                .map { try $0.syncChange.meetingID }
        }
    }

    /// iCloud no longer holds these meetings. An unchanged one is queued again
    /// with a new generation and no edit, so a newer copy from another Mac still
    /// wins. `stagedAt` keeps the proof that the meeting was once shared.
    public func requeueMeetingsMissingFromCloud(
        _ meetingIDs: [MeetingID],
        at timestamp: Date
    ) async throws {
        try await database.write { db in
            for meetingID in meetingIDs {
                try db.execute(
                    sql: """
                        UPDATE meetingSyncState
                           SET \(Self.forgetsCloudCopy),
                               localGeneration = localGeneration
                                   + (localGeneration = acknowledgedGeneration),
                               rewriteGeneration = CASE
                                   WHEN localGeneration = acknowledgedGeneration THEN localGeneration + 1
                                   ELSE rewriteGeneration
                               END
                         WHERE meetingID = ? AND hasCloudCopy = 1
                        """,
                    arguments: [timestamp, meetingID.rawValue.uuidString])
            }
        }
    }

    /// The user deleted the iCloud data, so nothing recorded until now may be
    /// uploaded without being asked for again.
    public func settleMeetingSyncAfterPurge(
        copiesOf meetingIDs: [MeetingID],
        at timestamp: Date
    ) async throws {
        try await database.write { db in
            for meetingID in meetingIDs {
                try db.execute(
                    sql: """
                        UPDATE meetingSyncState SET \(Self.forgetsCloudCopy)
                         WHERE meetingID = ? AND hasCloudCopy = 1
                        """,
                    arguments: [timestamp, meetingID.rawValue.uuidString])
            }
            try db.execute(sql: """
                UPDATE meetingSyncState
                   SET acknowledgedGeneration = localGeneration, rewriteGeneration = NULL
                 WHERE localGeneration > acknowledgedGeneration
                """)
        }
    }

    /// The generation is spent, not reused: an upload of it may still arrive,
    /// and another Mac would reject a second edit with the same number.
    public func withdrawMeetingSyncRewrites(meetingIDs: [MeetingID]) async throws {
        try await database.write { db in
            for meetingID in meetingIDs {
                try db.execute(
                    sql: """
                        UPDATE meetingSyncState
                           SET acknowledgedGeneration = localGeneration, rewriteGeneration = NULL
                         WHERE meetingID = ? AND \(Self.isPendingWithoutEdit)
                        """,
                    arguments: [meetingID.rawValue.uuidString])
            }
        }
    }

    /// What one account's copies were stored as says nothing about another's.
    public func forgetMeetingSyncEncryption() async throws {
        try await database.write { db in
            try db.execute(sql: "UPDATE meetingSyncState SET acknowledgedEncryption = 'unknown'")
        }
    }

    /// Whether this Mac's last change to the meeting is the envelope's edit.
    public func holdsEdit(of envelope: MeetingSyncEnvelope) async throws -> Bool {
        try await database.read { db in
            try MeetingSyncStateRecord.fetchOne(
                db,
                key: envelope.meetingID.rawValue.uuidString)?
                .holds(envelope) ?? false
        }
    }

    private static let forgetsCloudCopy = """
        stagedAt = COALESCE(stagedAt, ?), hasCloudCopy = 0, acknowledgedEncryption = 'unknown'
        """

    private static let isPendingWithoutEdit =
        "localGeneration > acknowledgedGeneration AND rewriteGeneration = localGeneration"

    private static let needsSyncRewrite = """
        isDeleted = 0 AND acknowledgedGeneration > 0
        AND localGeneration = acknowledgedGeneration
        AND acknowledgedEncryption = 'unencrypted-asset'
        """
}

private struct InitialSyncMeetingRecord: FetchableRecord, Decodable {
    let id: String
    let updatedAt: Date
    let deletedAt: Date?

    var meetingID: MeetingID {
        get throws {
            MeetingID(rawValue: try PersistedIdentity.required(
                id,
                table: MeetingRecord.databaseTableName,
                column: "id"))
        }
    }
}

struct MeetingSyncStateRecord: Codable, FetchableRecord, PersistableRecord {
    static let databaseTableName = "meetingSyncState"

    var meetingID: String
    var localGeneration: Int
    var acknowledgedGeneration: Int
    var changedAt: Date
    var isDeleted: Bool
    var acknowledgedEncryption = MeetingSyncRecordEncryption.unknown
    var rewriteGeneration: Int?
    var hasCloudCopy = false
}

extension MeetingSyncStateRecord {
    /// Compared by time because a rewrite takes a new generation without a new
    /// edit. SQLite keeps dates to the millisecond.
    func holds(_ edit: MeetingSyncEnvelope) -> Bool {
        abs(changedAt.timeIntervalSince(edit.changedAt)) < 0.002
    }

    func isNewer(than edit: MeetingSyncEnvelope) -> Bool {
        changedAt > edit.changedAt && !holds(edit)
    }
}

private extension MeetingSyncStateRecord {
    var syncChange: MeetingSyncChange {
        get throws {
            MeetingSyncChange(
                meetingID: MeetingID(rawValue: try PersistedIdentity.required(
                    meetingID,
                    table: Self.databaseTableName,
                    column: "meetingID")),
                generation: localGeneration,
                changedAt: changedAt,
                isDeleted: isDeleted)
        }
    }
}
