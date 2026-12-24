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

    /// Everything one summary attempt reads, from the transcript as corrected now.
    struct SummaryInput {
        let detail: MeetingDetail
        /// Whether the user ever corrected this transcript, undone corrections included.
        let wasCorrected: Bool
        let material: MeetingTranscriptGenerationMaterial
        let selection: PostCaptureSummaryProviderSelection
        let request: SummaryRequest
        let fingerprint: String
    }

    func summaryInput(for meetingID: MeetingID) async throws -> SummaryInput {
        guard let detail = try await store.postCaptureDetail(meetingID) else {
            throw PostCaptureProcessingError.meetingUnavailable
        }
        let corrections = try await store.postCaptureTranscriptCorrections(meetingID)
        let material = try MeetingTranscriptGenerationMaterial.corrected(
            meeting: detail.meeting,
            segments: detail.segments,
            corrections: corrections)
        guard !TranscriptContentPolicy.retainLexicalSegments(material.segments).isEmpty else {
            throw PostCaptureProcessingError.emptyTranscript
        }
        guard let selection = await summaries.postCaptureSummaryProvider() else {
            throw PostCaptureProcessingError.summaryProviderUnavailable
        }
        let request = try await summaryRequest(
            meeting: detail.meeting,
            segments: material.segments,
            speakers: detail.speakers.speaking(
                in: material.segments.map(\.speakerID), accepted: detail.segments),
            spokenLanguage: detail.meeting.language)
        return SummaryInput(
            detail: detail,
            wasCorrected: corrections.contains {
                $0.baseTranscriptRevision == detail.meeting.transcriptRevision
            },
            material: material,
            selection: selection,
            request: request,
            fingerprint: SummaryOperationFingerprint.compute(
                request: request,
                providerID: selection.providerID,
                transcriptRevision: detail.meeting.transcriptRevision))
    }

    /// The prompt still holds, but the voices its tasks were matched against do not.
    struct SummaryCastChanged: LocalizedError {
        let current: SummaryInput
        var errorDescription: String? { "Voices changed while the summary was being written." }
    }

    /// Generates and publishes one summary, again when the voices its tasks belong to
    /// changed meanwhile. Each round needs another correction, and rounds are capped.
    func writeSummary(from first: SummaryInput, job: ProcessingJob, owner: String) async throws {
        var input = first
        for remaining in (0 ..< Self.summaryPublicationAttempts).reversed() {
            let startedAt = now()
            var draft: SummaryDraft?
            do {
                let generated = try await input.selection.provider.summarize(input.request)
                draft = generated
                return try await publishSummary(generated, from: input, job: job, owner: owner, startedAt: startedAt)
            } catch {
                await recordSummaryFailure(
                    error, draft: draft,
                    attempt: PostCaptureSummaryGenerationAttempt(job: job, input: input, startedAt: startedAt),
                    detail: input.request.detail)
                guard remaining > 0, let changed = error as? SummaryCastChanged else { throw error }
                input = changed.current
            }
        }
    }

    /// A correction or rename landing while the summary was written only costs
    /// the draft when it changes what the prompt said: otherwise the same draft
    /// is published again against the state it now describes.
    func publishSummary(
        _ generated: SummaryDraft,
        from input: SummaryInput,
        job: ProcessingJob,
        owner: String,
        startedAt: Date
    ) async throws {
        // The draft cites the rows it read; a later edit gives those rows new identities.
        let draft = input.material.projectingEvidence(in: generated)
        var current = input
        for remaining in (0 ..< Self.summaryPublicationAttempts).reversed() {
            do {
                let attempt = PostCaptureSummaryGenerationAttempt(job: job, input: current, startedAt: startedAt)
                let isSaved = try await store.publishPostCaptureSummary(
                    job.id,
                    owner: owner,
                    artifact: SummaryArtifact(
                        inputFingerprint: current.fingerprint,
                        sourceTranscriptRevision: current.detail.meeting.transcriptRevision,
                        draft: draft,
                        generationRun: attempt.finish(outcome: .succeeded, draft: draft, at: now()),
                        speakerNames: SummaryArtifact.speakerNames(
                            of: current.detail.speakers, in: current.material.segments)),
                    at: now())
                if !isSaved {
                    try? await store.savePostCaptureGenerationRun(
                        attempt.finish(outcome: .cancelled, draft: draft, at: now()))
                }
                return
            } catch StorageError.summarySpeakersChanged where remaining > 0 {
                current = try await summaryInput(for: job.meetingID)
                guard current.fingerprint == job.inputFingerprint else {
                    throw PostCaptureProcessingError.speakerNamesChanged(
                        replacement: Self.summaryJobRequest(
                            fingerprint: current.fingerprint, priority: job.priority))
                }
                // Merging two voices called "Ana" leaves the prompt alone, not who owns a task.
                guard generated.actionItems.isEmpty
                    || Set(current.request.speakers.map(\.id)) == Set(input.request.speakers.map(\.id))
                else { throw SummaryCastChanged(current: current) }
            }
        }
    }

    /// Each extra attempt needs another edit between one read and its write.
    private static let summaryPublicationAttempts = 3

    func summaryFollowUp(
        meeting: Meeting,
        segments: [TranscriptSegment],
        speakers: [Speaker],
        spokenLanguage: String?,
        transcriptRevision: Int,
        priority: Int = Self.recordedSummaryPriority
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
                transcriptRevision: transcriptRevision),
            priority: priority)]
    }

    static let recordedSummaryPriority = 10
    /// A batch of files never delays the meeting that was just recorded.
    static let importedSummaryPriority = 5

    static func summaryJobRequest(
        fingerprint: String, priority: Int = recordedSummaryPriority
    ) -> ProcessingJobRequest {
        ProcessingJobRequest(
            kind: .summary,
            inputFingerprint: fingerprint,
            priority: priority,
            maxAttempts: 3)
    }

    func ensureSpeakerNamingSettled(
        for meetingID: MeetingID,
        deferral: SpeakerNamingDeferral?
    ) async throws {
        if let deferral { throw deferral }
        if let deferral = await naming?.resumeSpeakerNamingIfPending(meetingID) { throw deferral }
    }

    func summaryMismatchError(
        job: ProcessingJob,
        input: SummaryInput
    ) async throws -> PostCaptureProcessingError {
        let detail = input.detail
        let replacement = Self.summaryJobRequest(fingerprint: input.fingerprint, priority: job.priority)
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
            providerID: input.selection.providerID,
            transcriptRevision: detail.meeting.transcriptRevision)
        if unnamedFingerprint == job.inputFingerprint,
           !prior.contains(where: { $0.id != job.id }) {
            return .initialSpeakersNamed(replacement: replacement)
        }
        // A correction may have caused the mismatch, so it is never dropped as a repeated drift.
        let followsTheUser = input.wasCorrected || prior.contains {
            $0.id != job.id && (
                $0.inputFingerprint == input.fingerprint
                || $0.errorCode == MeetingStore.summarySpeakersChangedCode
                || $0.state == .succeeded
            )
        }
        return followsTheUser
            ? .speakerNamesChanged(replacement: replacement)
            : .inputSuperseded(replacement: replacement)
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
            || category?.outcome == .cancelled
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
        let style = try await store.postCaptureCurrentSummaryStyle(meeting.id)
        let preferences: PostCaptureSummaryPreferences
        if style == nil, let chosen = try await store.postCaptureImportPreferences(meeting.id) {
            // The first summary of an import keeps what was set when the file was chosen.
            preferences = PostCaptureSummaryPreferences(importing: chosen, spokenLanguage: spokenLanguage)
        } else {
            preferences = await summaries.postCaptureSummaryPreferences(spokenLanguage: spokenLanguage)
        }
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

extension ProcessPostCaptureJobs: ImportSummaryPlanning {
    public func importedSummaryJobs(
        meeting: Meeting,
        speakers: [Speaker],
        segments: [TranscriptSegment],
        transcriptRevision: Int
    ) async throws -> [ProcessingJobRequest] {
        try await summaryFollowUp(
            meeting: meeting,
            segments: segments,
            speakers: speakers,
            spokenLanguage: meeting.language,
            transcriptRevision: transcriptRevision,
            priority: Self.importedSummaryPriority)
    }
}

private extension PostCaptureSummaryPreferences {
    init(importing chosen: ImportMeetingPreferencesSnapshot, spokenLanguage: String?) {
        self.init(
            outputLanguage: chosen.summaryLanguage.resolve(
                spokenLanguage: spokenLanguage,
                fallbackLanguage: chosen.summaryFallbackLanguage.identifier).identifier,
            vocabulary: chosen.vocabulary,
            glossaryEntries: chosen.glossaryEntries ?? [])
    }
}

extension PostCaptureSummaryGenerationAttempt {
    init(job: ProcessingJob, input: ProcessPostCaptureJobs.SummaryInput, startedAt: Date) {
        self.init(
            job: job,
            request: input.request,
            selection: input.selection,
            sourceTranscriptRevision: input.detail.meeting.transcriptRevision,
            sourceCorrectionRevision: input.material.correctionRevision,
            startedAt: startedAt)
    }
}
