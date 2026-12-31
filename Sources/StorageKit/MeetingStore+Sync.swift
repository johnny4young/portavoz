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
                            isDeleted = excluded.isDeleted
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
            guard let row = try Row.fetchOne(
                db,
                sql: """
                    SELECT localGeneration, acknowledgedGeneration,
                           acknowledgedEncryption, rewriteGeneration
                      FROM meetingSyncState
                     WHERE meetingID = ?
                    """,
                arguments: [key])
            else {
                throw StorageError.invalidSyncState("acknowledged meeting has no journal state")
            }
            let localGeneration: Int = row["localGeneration"]
            let currentAcknowledged: Int = row["acknowledgedGeneration"]
            let currentEncryption: String = row["acknowledgedEncryption"]
            let rewriteGeneration: Int? = row["rewriteGeneration"]
            guard change.generation <= localGeneration else {
                throw StorageError.invalidSyncState(
                    "acknowledged generation is newer than local state")
            }
            let newAcknowledged = max(currentAcknowledged, change.generation)
            // A stale acknowledgement must never overwrite a newer generation's encryption.
            let newEncryption = change.generation >= currentAcknowledged
                ? encryption.rawValue
                : currentEncryption
            let newRewrite: Int? = rewriteGeneration.flatMap {
                newAcknowledged >= $0 ? nil : $0
            }
            try db.execute(
                sql: """
                    UPDATE meetingSyncState
                       SET acknowledgedGeneration = ?,
                           acknowledgedEncryption = ?,
                           rewriteGeneration = ?
                     WHERE meetingID = ?
                    """,
                arguments: [newAcknowledged, newEncryption, newRewrite, key])
        }
    }

    /// Updates the proven encryption format when inspecting an already-applied
    /// or self-authored remote record without bumping local generations.
    /// Returns true when the row matched the guard and may update the rewrite queue.
    @discardableResult
    public func recordMeetingSyncEncryption(
        _ meetingID: MeetingID,
        encryption: MeetingSyncRecordEncryption,
        expectedOwnGeneration: Int? = nil,
        onlyIfUnknown: Bool = false
    ) async throws -> Bool {
        try await database.write { db in
            var clauses = [
                "meetingID = ?",
                "acknowledgedGeneration > 0",
                "localGeneration = acknowledgedGeneration"
            ]
            var arguments: StatementArguments = [encryption.rawValue, meetingID.rawValue.uuidString]
            if let expectedOwnGeneration {
                clauses.append("acknowledgedGeneration = ?")
                arguments += [expectedOwnGeneration]
            }
            if onlyIfUnknown {
                clauses.append("acknowledgedEncryption = ?")
                arguments += [MeetingSyncRecordEncryption.unknown.rawValue]
            }
            try db.execute(
                sql: "UPDATE meetingSyncState SET acknowledgedEncryption = ? WHERE \(clauses.joined(separator: " AND "))",
                arguments: arguments)
            return db.changesCount > 0
        }
    }

    /// Queues pure format-1 asset rewrites without modifying meeting rows or
    /// timestamps. The `acknowledgedEncryption = 'unencrypted-asset'` guard
    /// makes replay after a cross-store crash idempotent.
    @discardableResult
    public func queueMeetingSyncRewrite(meetingIDs: [MeetingID]) async throws -> [MeetingID] {
        guard !meetingIDs.isEmpty else { return [] }
        var seen = Set<MeetingID>()
        let uniqueIDs = meetingIDs.filter { seen.insert($0).inserted }
        return try await database.write { db in
            var queued: [MeetingID] = []
            for meetingID in uniqueIDs {
                try db.execute(
                    sql: """
                        UPDATE meetingSyncState
                           SET localGeneration = localGeneration + 1,
                               rewriteGeneration = localGeneration + 1
                         WHERE meetingID = ?
                           AND isDeleted = 0
                           AND acknowledgedGeneration > 0
                           AND localGeneration = acknowledgedGeneration
                           AND acknowledgedEncryption = ?
                        """,
                    arguments: [
                        meetingID.rawValue.uuidString,
                        MeetingSyncRecordEncryption.unencryptedAsset.rawValue
                    ])
                if db.changesCount > 0 {
                    queued.append(meetingID)
                }
            }
            return queued
        }
    }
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
