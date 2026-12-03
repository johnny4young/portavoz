import Foundation
import GRDB
import PortavozCore

extension MeetingStore {
    /// Cancels an owned summary whose speakers were renamed while it ran and
    /// admits the summary of the current cast in the same transaction.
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
            record.state = ProcessingJobState.cancelled.rawValue
            record.notBefore = nil
            record.leaseOwner = nil
            record.leaseExpiresAt = nil
            record.errorCode = reason.code
            record.errorMessage = reason.message
            record.finishedAt = timestamp
            record.updatedAt = timestamp
            try record.update(db)
            let admitted = try Self.readmitSummary(
                replacement, meetingID: current.meetingID, at: timestamp, in: db)
            try Self.reconcileProcessingLifecycle(for: current.meetingID, at: timestamp, in: db)
            return ProcessingJobCancellation(cancelledJob: try record.job, enqueuedJobs: [admitted])
        }
    }

    /// Admits a summary of a live meeting's current cast, for a rename the
    /// summary text cannot follow safely.
    public func requeueSummaryJob(
        for meetingID: MeetingID,
        request: ProcessingJobRequest,
        at timestamp: Date = Date()
    ) async throws -> ProcessingJob {
        try Self.validateSummaryReadmission(request)
        return try await database.write { db in
            _ = try Self.liveMeeting(meetingID, in: db)
            let job = try Self.readmitSummary(request, meetingID: meetingID, at: timestamp, in: db)
            try Self.reconcileProcessingLifecycle(for: meetingID, at: timestamp, in: db)
            return job
        }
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
    static func readmitSummary(
        _ request: ProcessingJobRequest,
        meetingID: MeetingID,
        at timestamp: Date,
        in db: Database
    ) throws -> ProcessingJob {
        guard var existing = try ProcessingJobRecord
            .filter(Column("meetingID") == meetingID.rawValue.uuidString)
            .filter(Column("kind") == request.kind.rawValue)
            .filter(Column("inputFingerprint") == request.inputFingerprint)
            .fetchOne(db)
        else {
            return try enqueueProcessingRequest(request, meetingID: meetingID, timestamp: timestamp, in: db)
        }
        let active = [ProcessingJobState.pending.rawValue, ProcessingJobState.running.rawValue]
        if !active.contains(existing.state) {
            existing.resetForExplicitRetry(at: timestamp)
            try existing.update(db)
        }
        return try existing.job
    }
}
