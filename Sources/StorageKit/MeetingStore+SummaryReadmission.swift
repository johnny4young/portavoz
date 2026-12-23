import Foundation
import GRDB
import PortavozCore

extension MeetingStore {
    /// Summaries one meeting may get back because its speakers' names or voices
    /// changed. The fingerprint guard allows one replacement per kind; names may
    /// change a few times, but no automatic renamer may keep the summary chasing
    /// them. Each correction starts the count over: only a person makes those.
    public static let maxSummaryNameReadmissions = 3

    /// Error code recorded when a summary attempt is cancelled because speaker
    /// names changed; excluded from the one-slot generic drift guard.
    public static let summarySpeakersChangedCode = "processing.summary.speakers_changed"

    /// Error code of a job another summary replaced; it repaired nothing, so the
    /// drift guard excludes it too.
    static let summaryReplacedCode = "processing.summary.replaced"

    /// Cancels an owned summary whose speakers were renamed while it ran and
    /// admits the summary of the current cast in the same transaction, unless
    /// the meeting used its readmissions: then the job ends without one.
    public func supersedeRenamedSummaryJob(
        _ id: ProcessingJobID,
        owner: String,
        replacement: ProcessingJobRequest,
        reason: ProcessingJobFailure,
        at timestamp: Date = Date()
    ) async throws -> ProcessingJobCancellation {
        try Self.validateOwner(owner)
        try Self.validateFailure(reason)
        try Self.validateSummaryReadmission(replacement)
        return try await database.write { db in
            var record = try Self.ownedJob(id, owner: owner, at: timestamp, in: db)
            let current = try record.job
            guard current.kind == .summary, current.inputFingerprint != replacement.inputFingerprint else {
                throw StorageError.invalidProcessingJob("a renamed summary needs a different replacement")
            }
            try Self.cancel(&record, reason: reason, at: timestamp, in: db)
            let admitted = try Self.readmitSummary(
                replacement, meetingID: current.meetingID, at: timestamp, in: db)
            try Self.reconcileProcessingLifecycle(for: current.meetingID, at: timestamp, in: db)
            return ProcessingJobCancellation(cancelledJob: try record.job, enqueuedJobs: [admitted].compactMap { $0 })
        }
    }

    /// Admits a summary of a live meeting's current cast, for a rename the
    /// summary text cannot follow safely; nil once its readmissions are used.
    public func requeueSummaryJob(
        for meetingID: MeetingID,
        request: ProcessingJobRequest,
        at timestamp: Date = Date()
    ) async throws -> ProcessingJob? {
        try Self.validateSummaryReadmission(request)
        return try await database.write { db in
            let meeting = try Self.liveMeeting(meetingID, in: db)
            guard meeting.lifecycleState != MeetingLifecycleState.recording.rawValue else {
                throw StorageError.invalidProcessingJob(
                    "work cannot be enqueued before capture is installed")
            }
            let job = try Self.readmitSummary(request, meetingID: meetingID, at: timestamp, in: db)
            try Self.reconcileProcessingLifecycle(for: meetingID, at: timestamp, in: db)
            return job
        }
    }

    /// Ends a job, saving nothing, when someone asked for a summary and got it
    /// after the job was queued. Only a job's own run names a job.
    static func endSummaryReplacedByHand(
        _ record: inout ProcessingJobRecord, at timestamp: Date, in db: Database
    ) throws -> ProcessingArtifactCommit? {
        guard let version = try Int.fetchOne(
            db,
            sql: """
                SELECT MAX(summary.version) FROM summary
                JOIN generationRun AS run ON run.id = summary.generationRunID
                WHERE summary.meetingID = ? AND summary.deletedAt IS NULL AND run.finishedAt > ?
                    AND json_extract(run.configJSON, '$.jobID') IS NULL
                """,
            arguments: [record.meetingID, record.createdAt])
        else { return nil }
        try cancel(&record, reason: ProcessingJobFailure(code: summaryReplacedCode), at: timestamp, in: db)
        let job = try record.job
        try reconcileProcessingLifecycle(for: job.meetingID, at: timestamp, in: db)
        return ProcessingArtifactCommit(completedJob: job, enqueuedJobs: [], artifactVersion: version)
    }

    static func cancel(
        _ record: inout ProcessingJobRecord, reason: ProcessingJobFailure, at timestamp: Date, in db: Database
    ) throws {
        record.state = ProcessingJobState.cancelled.rawValue
        record.notBefore = nil
        record.leaseOwner = nil
        record.leaseExpiresAt = nil
        record.errorCode = reason.code
        record.errorMessage = reason.message
        record.finishedAt = timestamp
        record.updatedAt = timestamp
        try record.update(db)
    }
}

private extension MeetingStore {
    static func validateSummaryReadmission(_ request: ProcessingJobRequest) throws {
        guard request.kind == .summary else {
            throw StorageError.invalidProcessingJob("only a summary is re-admitted after a rename")
        }
        try validateProcessingRequests([request])
    }

    /// Names can return to a cast an earlier job already summarized or was
    /// cancelled for, so a finished job with the same identity runs again.
    /// Only new work counts against the meeting's readmissions.
    static func readmitSummary(
        _ request: ProcessingJobRequest,
        meetingID: MeetingID,
        at timestamp: Date,
        in db: Database
    ) throws -> ProcessingJob? {
        let meetingKey = meetingID.rawValue.uuidString
        let existing = try ProcessingJobRecord
            .filter(Column("meetingID") == meetingKey)
            .filter(Column("kind") == request.kind.rawValue)
            .filter(Column("inputFingerprint") == request.inputFingerprint)
            .fetchOne(db)
        let active = [ProcessingJobState.pending.rawValue, ProcessingJobState.running.rawValue]
        if var existing, active.contains(existing.state) {
            // Asked for again now, so an older manual summary does not end it.
            existing.createdAt = timestamp
            try existing.update(db)
            return try existing.job
        }
        let used = try Int.fetchOne(
            db,
            sql: "SELECT readmissions FROM summaryNameReadmission WHERE meetingID = ?",
            arguments: [meetingKey]) ?? 0
        guard used < maxSummaryNameReadmissions else { return nil }
        try db.execute(
            sql: """
                INSERT INTO summaryNameReadmission (meetingID, readmissions, updatedAt) VALUES (?, 1, ?)
                ON CONFLICT(meetingID) DO UPDATE SET
                    readmissions = readmissions + 1,
                    updatedAt = excluded.updatedAt
                """,
            arguments: [meetingKey, timestamp])
        guard var existing else {
            return try enqueueProcessingRequest(request, meetingID: meetingID, timestamp: timestamp, in: db)
        }
        existing.resetForExplicitRetry(at: timestamp)
        try existing.update(db)
        return try existing.job
    }
}
