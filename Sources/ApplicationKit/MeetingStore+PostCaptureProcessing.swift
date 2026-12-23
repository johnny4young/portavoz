import Foundation
import IntelligenceKit
import PortavozCore
import StorageKit

extension MeetingStore: PostCaptureProcessingStore {
    public func claimPostCaptureJob(
        kinds: Set<ProcessingJobKind>,
        owner: String,
        leaseDuration: TimeInterval,
        at timestamp: Date
    ) async throws -> ProcessingJob? {
        try await claimNextProcessingJob(
            kinds: kinds,
            owner: owner,
            leaseDuration: leaseDuration,
            at: timestamp)
    }

    public func heartbeatPostCaptureJob(
        _ id: ProcessingJobID,
        owner: String,
        progress: Double,
        leaseDuration: TimeInterval,
        at timestamp: Date
    ) async throws {
        _ = try await heartbeatProcessingJob(
            id,
            owner: owner,
            progress: progress,
            leaseDuration: leaseDuration,
            at: timestamp)
    }

    public func suspendPostCaptureJob(
        _ id: ProcessingJobID,
        owner: String,
        at timestamp: Date
    ) async throws {
        _ = try await suspendProcessingJob(
            id,
            owner: owner,
            at: timestamp)
    }

    public func postCaptureDetail(_ meetingID: MeetingID) async throws -> MeetingDetail? {
        try await detailWithSegmentWords(meetingID)
    }

    public func postCaptureAudioAssets(_ meetingID: MeetingID) async throws -> [AudioAsset] {
        try await audioAssets(for: meetingID)
    }

    public func postCaptureContextItems(_ meetingID: MeetingID) async throws -> [ContextItem] {
        try await contextItems(for: meetingID)
    }

    public func publishPostCaptureTranscription(
        _ jobID: ProcessingJobID,
        owner: String,
        artifact: TranscriptionArtifact,
        followUps: [ProcessingJobRequest],
        at timestamp: Date
    ) async throws -> ProcessingArtifactCommit {
        try await completeTranscriptionJob(
            jobID,
            owner: owner,
            artifact: artifact,
            enqueue: followUps,
            at: timestamp)
    }

    public func publishPostCaptureDiarization(
        _ jobID: ProcessingJobID,
        owner: String,
        artifact: DiarizationArtifact,
        followUps: [ProcessingJobRequest],
        at timestamp: Date
    ) async throws -> ProcessingArtifactCommit {
        try await completeDiarizationJob(
            jobID,
            owner: owner,
            artifact: artifact,
            enqueue: followUps,
            at: timestamp)
    }

    public func publishPostCaptureSummary(
        _ jobID: ProcessingJobID,
        owner: String,
        artifact: SummaryArtifact,
        at timestamp: Date
    ) async throws -> Bool {
        try await completeSummaryJob(
            jobID,
            owner: owner,
            artifact: artifact,
            at: timestamp).completedJob.state == .succeeded
    }

    public func savePostCaptureGenerationRun(_ run: GenerationRun) async throws {
        try await saveGenerationRun(run)
    }

    public func failPostCaptureJob(
        _ jobID: ProcessingJobID,
        owner: String,
        failure: ProcessingJobFailure,
        retryAt: Date?,
        at timestamp: Date
    ) async throws {
        _ = try await failProcessingJob(
            jobID,
            owner: owner,
            failure: failure,
            retryAt: retryAt,
            at: timestamp)
    }

    public func cancelPostCaptureJob(
        _ jobID: ProcessingJobID,
        owner: String,
        reason: ProcessingJobFailure,
        enqueue replacements: [ProcessingJobRequest],
        at timestamp: Date
    ) async throws -> ProcessingJobCancellation {
        try await cancelProcessingJob(
            jobID,
            owner: owner,
            reason: reason,
            enqueue: replacements,
            at: timestamp)
    }

    public func supersedeRenamedPostCaptureSummary(
        _ jobID: ProcessingJobID,
        owner: String,
        replacement: ProcessingJobRequest,
        reason: ProcessingJobFailure,
        at timestamp: Date
    ) async throws -> ProcessingJobCancellation {
        try await supersedeRenamedSummaryJob(
            jobID, owner: owner, replacement: replacement, reason: reason, at: timestamp)
    }

    public func requeuePostCaptureSummary(
        for meetingID: MeetingID,
        request: ProcessingJobRequest,
        at timestamp: Date
    ) async throws -> Bool {
        try await requeueSummaryJob(for: meetingID, request: request, at: timestamp) != nil
    }

    public func postCaptureCurrentSummaryStyle(_ meetingID: MeetingID) async throws -> PostCaptureSummaryStyle? {
        guard let origin = try await currentSummaryOrigin(meetingID) else { return nil }
        let config = origin.generationConfigJSON
            .flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] } ?? [:]
        let recorded = (config["detail"] as? String).flatMap(SummaryDetail.init(rawValue:))
        // Manual regeneration omits the standard level; other runs never recorded theirs.
        let manual = config["workflow"] as? String == RegenerateSummary.workflow
        return PostCaptureSummaryStyle(
            recipeID: origin.recipeID,
            outputLanguage: origin.language,
            detail: recorded ?? (manual ? .standard : nil))
    }

    public func nextPostCaptureProcessingDate(
        kinds: Set<ProcessingJobKind>,
        after timestamp: Date
    ) async throws -> Date? {
        try await nextScheduledProcessingDate(kinds: kinds, after: timestamp)
    }

    public func postCaptureSummaryJobs(_ meetingID: MeetingID) async throws -> [ProcessingJob] {
        try await processingJobs(for: meetingID).filter { $0.kind == .summary }
    }

    public func postCaptureImportPreferences(
        _ meetingID: MeetingID
    ) async throws -> ImportMeetingPreferencesSnapshot? {
        try await audioImportPreferences(for: meetingID)
    }

    public func clearPostCaptureSpeakerNaming(_ meetingID: MeetingID) async throws {
        try await clearSpeakerNamingPending(for: meetingID)
    }

    public func postCaptureTranscriptCorrections(_ meetingID: MeetingID) async throws -> [TranscriptCorrectionEvent] {
        try await transcriptCorrectionHistory(for: meetingID)
    }
}
