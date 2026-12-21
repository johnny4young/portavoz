import Foundation
import IntelligenceKit
import PortavozCore
import StorageKit

extension ProcessPostCaptureJobs {
    func preserveSpeakerNameSupersession(
        _ error: any Error,
        for job: ProcessingJob,
        owner: String,
        at timestamp: Date
    ) async throws -> Bool? {
        switch error as? PostCaptureProcessingError {
        case .initialSpeakersNamed(let replacement):
            let cancellation = try await store.cancelPostCaptureJob(
                job.id,
                owner: owner,
                reason: ProcessingJobFailure(
                    code: MeetingStore.summarySpeakersChangedCode,
                    message: error.localizedDescription),
                enqueue: [replacement],
                at: timestamp)
            return cancellation.enqueuedJobs.isEmpty
        case .speakerNamesChanged(let replacement):
            let cancellation = try await store.supersedeRenamedPostCaptureSummary(
                job.id,
                owner: owner,
                replacement: replacement,
                reason: ProcessingJobFailure(
                    code: MeetingStore.summarySpeakersChangedCode,
                    message: PostCaptureProcessingError.speakerNamesChanged(replacement: replacement)
                        .localizedDescription),
                at: timestamp)
            return cancellation.enqueuedJobs.isEmpty
        default:
            return nil
        }
    }

    func composedSegmentsAndRevision(
        for detail: MeetingDetail
    ) async throws -> (segments: [TranscriptSegment], correctionRevision: TranscriptCorrectionRevision) {
        let corrections = try await store.postCaptureTranscriptCorrections(detail.meeting.id)
        let textOrStructure = try TranscriptCorrectionRevision.currentTextOrStructure(
            meetingID: detail.meeting.id,
            baseTranscriptRevision: detail.meeting.transcriptRevision,
            history: corrections)
        // Post-capture summaries adopt speaker-lane merges only; text or structural
        // edits must supersede accepted-only summary jobs rather than stamping a
        // text-edited revision over unmodified segment text.
        guard textOrStructure.isAccepted else {
            throw PostCaptureProcessingError.inputSuperseded(replacement: nil)
        }
        let segments = try TranscriptCorrectionPolicy.applyingSpeakerCorrections(
            to: detail.segments,
            corrections: corrections,
            meetingID: detail.meeting.id,
            baseTranscriptRevision: detail.meeting.transcriptRevision)
        let revision = try TranscriptCorrectionRevision.current(
            meetingID: detail.meeting.id,
            baseTranscriptRevision: detail.meeting.transcriptRevision,
            history: corrections)
        return (segments, revision)
    }

    func currentSummaryRequest(for meetingID: MeetingID) async throws -> ProcessingJobRequest? {
        guard let detail = try await store.postCaptureDetail(meetingID), !detail.segments.isEmpty,
              let selection = await summaries.postCaptureSummaryProvider()
        else { return nil }
        let (segments, _) = try await composedSegmentsAndRevision(for: detail)
        let request = try await summaryRequest(
            meeting: detail.meeting,
            segments: segments,
            speakers: detail.speakers,
            spokenLanguage: detail.meeting.language)
        return Self.summaryJobRequest(fingerprint: SummaryOperationFingerprint.compute(
            request: request,
            providerID: selection.providerID,
            transcriptRevision: detail.meeting.transcriptRevision))
    }

    func summaryFollowUp(
        meeting: Meeting,
        segments: [TranscriptSegment],
        speakers: [Speaker],
        spokenLanguage: String?,
        transcriptRevision: Int
    ) async throws -> [ProcessingJobRequest] {
        guard let selection = await summaries.postCaptureSummaryProvider() else {
            return []
        }
        let request = try await summaryRequest(
            meeting: meeting,
            segments: segments,
            speakers: speakers,
            spokenLanguage: spokenLanguage)
        return [Self.summaryJobRequest(
            fingerprint: SummaryOperationFingerprint.compute(
                request: request,
                providerID: selection.providerID,
                transcriptRevision: transcriptRevision))]
    }

    static func summaryJobRequest(fingerprint: String) -> ProcessingJobRequest {
        ProcessingJobRequest(
            kind: .summary,
            inputFingerprint: fingerprint,
            priority: 10,
            maxAttempts: 3)
    }

    func ensureSpeakerNamingSettled(
        for meetingID: MeetingID,
        namingDeferred: Bool
    ) async throws {
        if namingDeferred {
            throw PostCaptureProcessingError.speakerNamingDeferred
        }
        if await naming?.resumeSpeakerNamingIfPending(meetingID) == true {
            throw PostCaptureProcessingError.speakerNamingDeferred
        }
    }

    func summaryMismatchError(
        job: ProcessingJob,
        detail: MeetingDetail,
        selection: PostCaptureSummaryProviderSelection,
        fingerprint: String
    ) async throws -> PostCaptureProcessingError {
        let replacement = Self.summaryJobRequest(fingerprint: fingerprint)
        let prior = try await store.postCaptureSummaryJobs(job.meetingID)
        let unnamed = detail.speakers.map { speaker in
            guard !speaker.isMe else { return speaker }
            var copy = speaker
            copy.displayName = nil
            return copy
        }
        let unnamedRequest = try await summaryRequest(
            meeting: detail.meeting,
            segments: detail.segments,
            speakers: unnamed,
            spokenLanguage: detail.meeting.language)
        let unnamedFingerprint = SummaryOperationFingerprint.compute(
            request: unnamedRequest,
            providerID: selection.providerID,
            transcriptRevision: detail.meeting.transcriptRevision)
        if unnamedFingerprint == job.inputFingerprint,
           !prior.contains(where: { $0.id != job.id }) {
            return .initialSpeakersNamed(replacement: replacement)
        }
        let hasPriorSummary = prior.contains {
            $0.id != job.id && (
                $0.inputFingerprint == fingerprint
                || $0.errorCode == MeetingStore.summarySpeakersChangedCode
                || $0.state == .succeeded
            )
        }
        return hasPriorSummary
            ? .speakerNamesChanged(replacement: replacement)
            : .inputSuperseded(replacement: replacement)
    }

    func renamedSpeakersFailure(_ error: any Error, job: ProcessingJob) async -> (any Error)? {
        guard case .summarySpeakersChanged? = error as? StorageError else { return nil }
        guard let replacement = try? await currentSummaryRequest(for: job.meetingID),
              replacement.inputFingerprint != job.inputFingerprint
        else { return PostCaptureProcessingError.inputSuperseded(replacement: nil) }
        return PostCaptureProcessingError.speakerNamesChanged(replacement: replacement)
    }

    func recordSummaryFailure(
        _ error: any Error,
        draft: SummaryDraft?,
        attempt: PostCaptureSummaryGenerationAttempt,
        detail: SummaryDetail
    ) async {
        let finishedAt = now()
        let category = draft == nil ? SummaryGenerationFailureCategory.classify(error) : nil
        let outcome: GenerationRunOutcome = error.isCancelledPostCaptureAttempt
            || category == .cancelled
            ? .cancelled
            : .failed
        if let category {
            onSummaryFailure?(attempt.failureEvent(detail: detail, category: category, at: finishedAt))
        }
        try? await store.savePostCaptureGenerationRun(attempt.finish(
            outcome: outcome,
            draft: draft,
            failureCategory: category,
            at: finishedAt))
    }

    func summaryRequest(
        meeting: Meeting,
        segments: [TranscriptSegment],
        speakers: [Speaker],
        spokenLanguage: String?
    ) async throws -> SummaryRequest {
        let preferences = await summaries.postCaptureSummaryPreferences(
            spokenLanguage: spokenLanguage)
        let style = try await store.postCaptureCurrentSummaryStyle(meeting.id)
        var recipe = Recipe.general
        if let style, let current = await summaries.postCaptureSummaryRecipe(id: style.recipeID) {
            recipe = current
        }
        return SummaryRequest(
            meetingID: meeting.id,
            segments: segments,
            speakers: speakers,
            recipe: recipe,
            targetLanguage: style?.outputLanguage ?? preferences.outputLanguage,
            glossary: preferences.vocabulary,
            glossaryEntries: preferences.glossaryEntries,
            contextItems: try await store.postCaptureContextItems(meeting.id),
            detail: style?.detail ?? preferences.detail,
            meetingDate: meeting.startedAt)
    }
}
