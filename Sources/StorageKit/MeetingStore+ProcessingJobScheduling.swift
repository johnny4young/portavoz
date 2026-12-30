import Foundation
import GRDB
import PortavozCore

extension MeetingStore {
    /// True for the first caller only: the external action for a finished
    /// meeting runs once, whatever its jobs do later. An import takes the claim
    /// itself when it completes: its summary does not mean a meeting just ended.
    /// Imports from before that still have their input row.
    public func claimPostMeetingAction(
        for meetingID: MeetingID,
        at timestamp: Date = Date()
    ) async throws -> Bool {
        let key = meetingID.rawValue.uuidString
        return try await database.write { db in
            try db.execute(
                sql: """
                    INSERT INTO outboxEvent (
                        id, aggregateID, kind, idempotencyKey, payloadJSON,
                        state, attempts, createdAt, deliveredAt
                    )
                    SELECT ?, ?, 'post-meeting-action', ?, '{}', 'delivered', 1, ?, ?
                    WHERE NOT EXISTS (SELECT 1 FROM audioImportInput WHERE meetingID = ?)
                    ON CONFLICT(idempotencyKey) DO NOTHING
                    """,
                arguments: [UUID().uuidString, key, "post-meeting-action:\(key)", timestamp, timestamp, key])
            return db.changesCount > 0
        }
    }

    /// Takes the action's claim for an import and keeps what the user had set for
    /// it. Unlike the import's own rows, this one outlives a merge of its meeting.
    static func recordCompletedImport(
        _ input: AudioImportRequest, at timestamp: Date, in db: Database
    ) throws {
        let key = input.meetingID.rawValue.uuidString
        try db.execute(
            sql: """
                INSERT INTO outboxEvent (
                    id, aggregateID, kind, idempotencyKey, payloadJSON,
                    state, attempts, createdAt, deliveredAt
                ) VALUES (?, ?, '\(importCompletedEvent)', ?, ?, 'delivered', 0, ?, ?)
                ON CONFLICT(idempotencyKey) DO UPDATE SET kind = excluded.kind, payloadJSON = excluded.payloadJSON
                """,
            arguments: [
                UUID().uuidString, key, "post-meeting-action:\(key)",
                String(bytes: try JSONEncoder().encode(input.preferences), encoding: .utf8), timestamp, timestamp
            ])
    }

    /// Imports from before that row existed only have the input a merge deletes.
    static func keepCompletedImport(_ meetingKey: String, at timestamp: Date, in db: Database) throws {
        guard let input = try? AudioImportInputRecord.fetchOne(db, key: meetingKey)?.decoded() else { return }
        try recordCompletedImport(input, at: timestamp, in: db)
    }

    /// The merged meeting counts as run when the part it absorbs already ran the
    /// action. `attempts` tells a real run from the claim an import only holds.
    static func carryPostMeetingAction(
        from sourceKey: String, to targetKey: String, in db: Database
    ) throws {
        try db.execute(
            sql: """
                INSERT INTO outboxEvent (
                    id, aggregateID, kind, idempotencyKey, payloadJSON,
                    state, attempts, createdAt, deliveredAt
                )
                SELECT ?, ?, 'post-meeting-action', ?, '{}', 'delivered', attempts, createdAt, deliveredAt
                FROM outboxEvent WHERE idempotencyKey = ? AND attempts > 0
                ON CONFLICT(idempotencyKey) DO UPDATE SET attempts = MAX(attempts, excluded.attempts)
                """,
            arguments: [
                UUID().uuidString, targetKey, "post-meeting-action:\(targetKey)", "post-meeting-action:\(sourceKey)"
            ])
    }

    static let importCompletedEvent = "import-completed"

    /// Work nobody claimed yet counts from when it was queued, except an explicit
    /// retry, the only one with a `notBefore`.
    static let owedBeforeRunSQL = """
        (startedAt <= ? OR (startedAt IS NULL AND notBefore IS NULL AND createdAt < ?))
        """

    /// Earliest durable wake-up for the worker's supported kinds. Deadlines
    /// that became due after the last claim request an immediate wake.
    /// Unscheduled pending work stays signal-driven, including suspension.
    public func nextScheduledProcessingDate(
        kinds: Set<ProcessingJobKind>,
        after timestamp: Date = Date()
    ) async throws -> Date? {
        try Self.validateKinds(kinds)
        let rawKinds = kinds.map(\.rawValue)
        let placeholders = databaseQuestionMarks(count: rawKinds.count)
        return try await database.read { db in
            // A running job's lease expiry is a wake-up too. Without it a
            // worker that died mid-job leaves its meeting in `processing` with
            // nothing scheduled to reclaim the lease, so the spinner never
            // clears until some unrelated event happens to run a claim. This
            // mirrors `nextScheduledDerivedMaintenanceDate`.
            let liveMeeting = """
                EXISTS (
                    SELECT 1 FROM meeting
                    WHERE meeting.id = processingJob.meetingID
                      AND meeting.deletedAt IS NULL
                )
                """
            return try Date.fetchOne(
                db,
                sql: """
                    SELECT MAX(MIN(wakeAt), ?) FROM (
                        SELECT notBefore AS wakeAt
                        FROM processingJob
                        WHERE state = 'pending'
                          AND kind IN (\(placeholders))
                          AND notBefore IS NOT NULL
                          AND attempt < maxAttempts
                          AND \(liveMeeting)
                        UNION ALL
                        SELECT leaseExpiresAt AS wakeAt
                        FROM processingJob
                        WHERE state = 'running'
                          AND kind IN (\(placeholders))
                          AND leaseExpiresAt IS NOT NULL
                          AND \(liveMeeting)
                    )
                    """,
                arguments: StatementArguments([timestamp] + rawKinds + rawKinds))
        }
    }

    /// Repeat-safe lease recovery primitive for the launch reconciler. An
    /// interrupted attempt becomes due again, or terminal after exhaustion.
    @discardableResult
    public func recoverExpiredProcessingJobs(
        at timestamp: Date = Date()
    ) async throws -> [ProcessingJob] {
        try await database.write { db in
            try Self.recoverExpiredProcessingJobs(at: timestamp, in: db)
        }
    }

    /// Reclaims leases whose owner died without releasing them.
    ///
    /// Callable inside an existing write so a claim can recover first: launch
    /// recovery alone is not enough, because a worker that dies mid-job leaves
    /// 90–120 s of lease behind, and an immediate relaunch recovers nothing.
    @discardableResult
    static func recoverExpiredProcessingJobs(
        at timestamp: Date,
        in db: Database
    ) throws -> [ProcessingJob] {
        let expired = try ProcessingJobRecord
        .filter(Column("state") == ProcessingJobState.running.rawValue)
        .filter(sql: "leaseExpiresAt <= ?", arguments: [timestamp])
        .fetchAll(db)
        var recovered: [ProcessingJob] = []
        var meetingIDs: Set<MeetingID> = []
        for var record in expired {
            let canRetry = record.attempt < record.maxAttempts
            record.state = canRetry
                ? ProcessingJobState.pending.rawValue
                : ProcessingJobState.failed.rawValue
            record.progress = canRetry ? 0 : record.progress
            record.notBefore = canRetry ? timestamp : nil
            record.leaseOwner = nil
            record.leaseExpiresAt = nil
            record.errorCode = canRetry
                ? "processing.lease.expired" : "processing.lease.exhausted"
            record.errorMessage = "The previous worker stopped before releasing its lease."
            record.finishedAt = canRetry ? nil : timestamp
            record.updatedAt = timestamp
            try record.update(db)
            let job = try record.job
            recovered.append(job)
            meetingIDs.insert(job.meetingID)
        }
        for meetingID in meetingIDs {
            try Self.reconcileProcessingLifecycle(
                for: meetingID, at: timestamp, in: db)
        }
        return recovered
    }
}
