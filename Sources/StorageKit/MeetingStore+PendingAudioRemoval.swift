import Foundation
import GRDB
import PortavozCore

extension MeetingStore {
    /// Permanently removes a soft-deleted meeting while optionally deferring
    /// unavailable relative audio paths into `pendingAudioRemoval` atomically.
    /// Deleting the meeting last keeps `changesCount` accurate for the WAL
    /// erasure checkpoint even when a pending path already existed.
    @discardableResult
    public func purge(_ id: MeetingID, deferringAudioDirectories: [String]) async throws -> Bool {
        let key = id.rawValue.uuidString
        let requestedAt = Date()
        var seen: Set<String> = []
        let uniqueDeferred = deferringAudioDirectories.filter { seen.insert($0).inserted }
        let purged = try await database.write { db -> Bool in
            guard
                let record = try MeetingRecord.fetchOne(db, key: key),
                record.deletedAt != nil
            else { return false }
            // `transcriptCorrection.supersedesCorrectionID` is a self-reference
            // with RESTRICT, which SQLite checks per row. Editing one line twice
            // builds such a chain, and the meeting cascade would then delete the
            // superseded parent before its successor within the same statement.
            // Deferring to commit lets the whole cascade unwind first; the
            // constraint is still enforced, just once the statement is done.
            try db.execute(sql: "PRAGMA defer_foreign_keys = ON")
            try Self.suppressEntitiesOfExcludedMeeting(key, in: db)
            let tables = ["actionItem", "summary", "contextItem", "companionCard", "segment", "speaker"]
            for table in tables {
                try db.execute(
                    sql: "DELETE FROM \(table) WHERE meetingID = ?", arguments: [key])
            }
            // No foreign key reaches this table, and an import keeps its vocabulary there.
            try db.execute(sql: "DELETE FROM outboxEvent WHERE aggregateID = ?", arguments: [key])
            if !uniqueDeferred.isEmpty {
                try db.execute(sql: "DELETE FROM audioDirectoryHold WHERE meetingID = ?", arguments: [key])
                for relativeDirectory in uniqueDeferred {
                    try db.execute(
                        sql: """
                            INSERT OR IGNORE INTO pendingAudioRemoval (relativeDirectory, requestedAt)
                            VALUES (?, ?)
                            """,
                        arguments: [relativeDirectory, requestedAt])
                }
            }
            try db.execute(sql: "DELETE FROM meeting WHERE id = ?", arguments: [key])
            return db.changesCount > 0
        }
        if purged {
            _ = await checkpointWALForErasureIfPossible()
        }
        return purged
    }

    /// Relative audio directories waiting for an unavailable custom root to
    /// reconnect, oldest request first.
    public func pendingAudioRemovals() async throws -> [String] {
        try await database.read { db in
            try String.fetchAll(
                db,
                sql: """
                    SELECT relativeDirectory FROM pendingAudioRemoval
                    ORDER BY requestedAt ASC, relativeDirectory ASC
                    """)
        }
    }

    public func pendingAudioRemovalCount() async throws -> Int {
        try await database.read { db in
            try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM pendingAudioRemoval") ?? 0
        }
    }

    public func removePendingAudioRemoval(_ relativeDirectory: String) async throws {
        try await database.write { db in
            try db.execute(
                sql: "DELETE FROM pendingAudioRemoval WHERE relativeDirectory = ?",
                arguments: [relativeDirectory])
        }
    }

    /// Moves an existing tombstone's timestamp (for disposable UI test fixtures).
    public func backdateDeletedMeeting(_ id: MeetingID, to deletedAt: Date) async throws {
        try await database.write { db in
            try db.execute(
                sql: "UPDATE meeting SET deletedAt = ? WHERE id = ? AND deletedAt IS NOT NULL",
                arguments: [deletedAt, id.rawValue.uuidString])
        }
    }
}
