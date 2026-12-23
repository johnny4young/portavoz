import DiarizationKit
import Foundation
import IntelligenceKit
import PortavozCore
import StorageKit
import TranscriptionKit

/// Drains due owner-leased work serially. It owns durable state transitions,
/// dependency ordering, retry policy, and artifact fingerprints.
public struct ProcessPostCaptureJobs: ApplicationUseCase {
    public static let supportedKinds: Set<ProcessingJobKind> = [
        .transcription, .diarization, .summary
    ]

    let store: any PostCaptureProcessingStore
    let audio: any PostCaptureAudioProcessing
    let summaries: any PostCaptureSummaryConfiguration
    let actions: any PostCaptureCompletionActions
    let translation: TranscriptTranslationWorker?
    let naming: (any PostCaptureSpeakerNaming)?
    let leaseDuration: TimeInterval
    let heartbeatInterval: Duration
    let now: @Sendable () -> Date
    let onSummaryFailure: (@Sendable (SummaryGenerationFailureEvent) -> Void)?
    let diagnostics: any TranscriptProcessingDiagnostics

    public init(
        store: any PostCaptureProcessingStore,
        audio: any PostCaptureAudioProcessing,
        summaries: any PostCaptureSummaryConfiguration,
        actions: any PostCaptureCompletionActions,
        translation: TranscriptTranslationWorker? = nil,
        naming: (any PostCaptureSpeakerNaming)? = nil,
        leaseDuration: TimeInterval = 120,
        heartbeatInterval: Duration = .seconds(30),
        now: @escaping @Sendable () -> Date = { Date() },
        onSummaryFailure: (@Sendable (SummaryGenerationFailureEvent) -> Void)? = nil,
        diagnostics: any TranscriptProcessingDiagnostics = InertTranscriptProcessingDiagnostics()
    ) {
        self.store = store
        self.audio = audio
        self.summaries = summaries
        self.actions = actions
        self.translation = translation
        self.naming = naming
        self.leaseDuration = leaseDuration
        self.heartbeatInterval = heartbeatInterval
        self.now = now
        self.onSummaryFailure = onSummaryFailure
        self.diagnostics = diagnostics
    }

    /// Composition roots may implement the three narrow ports with one
    /// process adapter without widening the workflow's internal dependencies.
    public init<Capabilities>(
        store: any PostCaptureProcessingStore,
        capabilities: Capabilities,
        translation: TranscriptTranslationWorker? = nil,
        naming: (any PostCaptureSpeakerNaming)? = nil,
        leaseDuration: TimeInterval = 120,
        heartbeatInterval: Duration = .seconds(30),
        now: @escaping @Sendable () -> Date = { Date() },
        onSummaryFailure: (@Sendable (SummaryGenerationFailureEvent) -> Void)? = nil,
        diagnostics: any TranscriptProcessingDiagnostics = InertTranscriptProcessingDiagnostics()
    ) where Capabilities: PostCaptureAudioProcessing,
        Capabilities: PostCaptureSummaryConfiguration,
        Capabilities: PostCaptureCompletionActions {
        self.init(
            store: store,
            audio: capabilities,
            summaries: capabilities,
            actions: capabilities,
            translation: translation,
            naming: naming,
            leaseDuration: leaseDuration,
            heartbeatInterval: heartbeatInterval,
            now: now,
            onSummaryFailure: onSummaryFailure,
            diagnostics: diagnostics)
    }

    public func execute(
        _ request: ProcessPostCaptureJobsRequest
    ) async -> ProcessPostCaptureJobsResult {
        var processedJobCount = 0
        var changed = false
        var issues: [PostCaptureProcessingIssue] = []
        var deferredNaming: [MeetingID: SpeakerNamingDeferral] = [:]
        while !Task.isCancelled {
            let job: ProcessingJob?
            do {
                job = try await store.claimPostCaptureJob(
                    kinds: claimKinds,
                    owner: request.owner,
                    leaseDuration: leaseDuration,
                    at: now())
            } catch {
                issues.append(PostCaptureProcessingIssue(
                    stage: .claim,
                    message: error.localizedDescription))
                break
            }
            guard let job else { break }

            processedJobCount += 1
            let execution = await execute(job, request: request, deferredNaming: deferredNaming)
            if let deferral = execution.namingDeferral {
                deferredNaming[job.meetingID] = deferral
            }
            changed = changed || execution.changed
            if let issue = execution.issue { issues.append(issue) }
            if execution.shouldStop { break }
        }
        return ProcessPostCaptureJobsResult(
            processedJobCount: processedJobCount,
            durableStateChanged: changed,
            issues: issues)
    }

    /// Translation is claimed only by a composition that can translate.
    private var claimKinds: Set<ProcessingJobKind> {
        translation == nil ? Self.supportedKinds : Self.supportedKinds.union([.transcriptTranslation])
    }

    /// Queues the summary of the meeting's current cast at the summary lane's
    /// background priority; the caller wakes the worker.
    public func requeueSummary(for meetingID: MeetingID) async throws -> Bool {
        // A structure deleted since cannot be written again; never fall back to General.
        if let style = try await store.postCaptureCurrentSummaryStyle(meetingID),
           await summaries.postCaptureSummaryRecipe(id: style.recipeID) == nil {
            return false
        }
        guard let request = try await currentSummaryRequest(for: meetingID) else { return false }
        return try await store.requeuePostCaptureSummary(for: meetingID, request: request, at: now())
    }

    public func nextScheduledDate() async throws -> Date? {
        try await store.nextPostCaptureProcessingDate(
            kinds: claimKinds,
            after: now())
    }
}

private extension ProcessPostCaptureJobs {
    struct StepExecution {
        let changed: Bool
        let issue: PostCaptureProcessingIssue?
        let shouldStop: Bool
        var namingDeferral: SpeakerNamingDeferral?
    }

    private func execute(
        _ job: ProcessingJob,
        request: ProcessPostCaptureJobsRequest,
        deferredNaming: [MeetingID: SpeakerNamingDeferral]
    ) async -> StepExecution {
        await request.progress(.started(kind: job.kind, attempt: job.attempt))
        let heartbeat = heartbeatTask(for: job, owner: request.owner)
        defer { heartbeat.cancel() }

        do {
            let deferral = try await executeOwnedJob(
                job, owner: request.owner, deferredNaming: deferredNaming)
            await request.progress(.finished(
                kind: job.kind,
                attempt: job.attempt,
                outcome: .succeeded,
                durableStateChanged: true))
            return StepExecution(
                changed: true, issue: nil, shouldStop: false, namingDeferral: deferral)
        } catch is CancellationError {
            return await suspendAfterPause(job, request: request)
        } catch let error as any PostCaptureDeferrableError where error.postCaptureRetryDelay == nil {
            return await suspendAfterPause(job, request: request)
        } catch let error as StorageError where error.isPostCaptureLeaseLoss {
            await request.progress(.finished(
                kind: job.kind,
                attempt: job.attempt,
                outcome: .leaseLost,
                durableStateChanged: false))
            return StepExecution(changed: false, issue: nil, shouldStop: false)
        } catch {
            let preservation = await preserveFailure(
                error,
                for: job,
                owner: request.owner)
            await request.progress(.finished(
                kind: job.kind,
                attempt: job.attempt,
                outcome: .failed,
                durableStateChanged: preservation.changed))
            // Under pressure the next job would only spend an attempt too; the
            // retry just scheduled wakes the worker for all of them.
            return StepExecution(
                changed: preservation.changed, issue: preservation.issue,
                shouldStop: error is any PostCaptureDeferrableError && job.attempt < job.maxAttempts)
        }
    }

    private func suspendAfterPause(
        _ job: ProcessingJob,
        request: ProcessPostCaptureJobsRequest
    ) async -> StepExecution {
        let suspension = await suspend(job, owner: request.owner)
        await request.progress(.finished(
            kind: job.kind,
            attempt: job.attempt,
            outcome: suspension.outcome,
            durableStateChanged: suspension.changed))
        return StepExecution(
            changed: suspension.changed, issue: suspension.issue, shouldStop: true)
    }

    private func executeOwnedJob(
        _ job: ProcessingJob,
        owner: String,
        deferredNaming: [MeetingID: SpeakerNamingDeferral]
    ) async throws -> SpeakerNamingDeferral? {
        switch job.kind {
        case .transcription:
            try await processTranscription(job, owner: owner)
            return nil
        case .diarization:
            return try await processDiarization(job, owner: owner)
        case .summary:
            try await processSummary(
                job, owner: owner, namingDeferral: deferredNaming[job.meetingID])
            return nil
        case .transcriptTranslation:
            guard let translation else { throw PostCaptureProcessingError.unsupportedKind(job.kind.rawValue) }
            try await translation.process(job, owner: owner, now: now)
            return nil
        default:
            throw PostCaptureProcessingError.unsupportedKind(job.kind.rawValue)
        }
    }

    private func suspend(
        _ job: ProcessingJob,
        owner: String
    ) async -> (
        outcome: PostCaptureProcessingOutcome,
        changed: Bool,
        issue: PostCaptureProcessingIssue?
    ) {
        do {
            try await store.suspendPostCaptureJob(
                job.id,
                owner: owner,
                at: now())
            return (.suspended, true, nil)
        } catch let error as StorageError where error.isPostCaptureLeaseLoss {
            return (.leaseLost, false, nil)
        } catch {
            return (.failed, false, PostCaptureProcessingIssue(
                stage: .failurePreservation(job.kind),
                message: error.localizedDescription))
        }
    }

    private func processTranscription(_ job: ProcessingJob, owner: String) async throws {
        guard let detail = try await store.postCaptureDetail(job.meetingID) else {
            throw PostCaptureProcessingError.meetingUnavailable
        }
        let assets = try await store.postCaptureAudioAssets(job.meetingID)
        guard let fingerprint = InitialTranscriptionOperationFingerprint.compute(
            meetingID: job.meetingID,
            transcriptRevision: detail.meeting.transcriptRevision,
            assets: assets)
        else { throw PostCaptureProcessingError.inputNotReady }
        guard fingerprint == job.inputFingerprint else {
            // Same contract as the summary lane: the enqueued fingerprint was
            // predicted from the producing stage's in-memory material, this one
            // is read from the durable assets the transcript will be built
            // from. Bind the replacement to what is durably true.
            throw PostCaptureProcessingError.inputSuperseded(
                replacement: Self.transcriptionJobRequest(fingerprint: fingerprint))
        }

        let segments = try await transcriptionSegments(
            assets: assets,
            meetingID: job.meetingID,
            captureReport: detail.meeting.captureReport)
        guard !segments.isEmpty else { throw PostCaptureProcessingError.emptyTranscript }
        let attribution = SpeakerAttributor.attribute(
            segments: segments,
            turns: [],
            meetingID: job.meetingID)
        // Same contract as the summary follow-up: the diarization fingerprint
        // predicts a canonically ordered durable read.
        let attributed = TranscriptSegmentOrder.canonical(attribution.segments)
        let language = SpokenLanguageDetector.homogeneousLanguage(in: attributed)
        let voiceprint = await audio.currentPostCaptureVoiceprint()
        guard let diarization = DiarizationOperationFingerprint.request(
            meetingID: job.meetingID,
            transcriptRevision: detail.meeting.transcriptRevision + 1,
            segments: attributed,
            systemAsset: Self.currentCaptures(in: assets)[.system],
            voiceprint: voiceprint)
        else { throw PostCaptureProcessingError.inputNotReady }

        _ = try await store.publishPostCaptureTranscription(
            job.id,
            owner: owner,
            artifact: TranscriptionArtifact(
                meetingID: job.meetingID,
                inputFingerprint: fingerprint,
                sourceTranscriptRevision: detail.meeting.transcriptRevision,
                language: language,
                speakers: attribution.speakers,
                segments: attributed),
            followUps: [diarization],
            at: now())
        await audio.schedulePostCaptureIdleRelease()
    }

    private func transcriptionSegments(
        assets: [AudioAsset],
        meetingID: MeetingID,
        captureReport: CaptureReport?
    ) async throws -> [TranscriptSegment] {
        let current = Self.currentCaptures(in: assets)
        let hints = TranscriptionHints(meetingID: meetingID)
        var systemSegments: [TranscriptSegment] = []
        if let system = current[.system], Self.isTranscribable(system) {
            let splitSystem = TranscriptDiscontinuitySplitter.splitWithMetrics(
                TranscriptContentPolicy.retainLexicalSegments(
                    try await audio.transcribePostCaptureAudio(
                        system,
                        channel: .system,
                        hints: hints).segments),
                captureReport: captureReport,
                channel: .system)
            diagnostics.recordDiscontinuitySplit(
                workflow: .postCapture,
                channel: .system,
                hadDiscontinuities: splitSystem.hadDiscontinuities,
                droppedWordCount: splitSystem.droppedWordCount,
                droppedSegmentCount: splitSystem.droppedSegmentCount)
            systemSegments = await audio.normalizePostCaptureSegments(splitSystem.segments)
        }

        var microphoneSegments: [TranscriptSegment] = []
        if let microphone = current[.microphone], Self.isTranscribable(microphone) {
            let raw = try await audio.transcribePostCaptureAudio(
                microphone,
                channel: .microphone,
                hints: hints).segments
            let splitMic = TranscriptDiscontinuitySplitter.splitWithMetrics(
                raw.filter {
                    !TranscriptNoiseFilter.isLikelyNoise(
                        text: $0.text,
                        confidence: $0.confidence)
                },
                captureReport: captureReport,
                channel: .microphone)
            diagnostics.recordDiscontinuitySplit(
                workflow: .postCapture,
                channel: .microphone,
                hadDiscontinuities: splitMic.hadDiscontinuities,
                droppedWordCount: splitMic.droppedWordCount,
                droppedSegmentCount: splitMic.droppedSegmentCount)
            let voiced = await audio.normalizePostCaptureSegments(splitMic.segments)
            var profile: MicrophoneEchoProfile?
            if let system = current[.system], Self.isTranscribable(system) {
                profile = await audio.postCaptureMicrophoneEchoProfile(
                    microphone: microphone,
                    system: system)
            }
            let echo = SpeakerEchoFilter.resolve(
                microphone: voiced,
                system: systemSegments,
                profile: profile)
            microphoneSegments = MicBleedFilter.filter(
                microphone: echo.microphone,
                system: systemSegments)
            systemSegments += echo.recoveredSystem
        }
        return TranscriptSegmentOrder.canonical(systemSegments + microphoneSegments)
    }

    private func processDiarization(_ job: ProcessingJob, owner: String) async throws -> SpeakerNamingDeferral? {
        guard let detail = try await store.postCaptureDetail(job.meetingID) else {
            throw PostCaptureProcessingError.meetingUnavailable
        }
        guard !detail.segments.isEmpty else {
            throw PostCaptureProcessingError.emptyTranscript
        }

        let assets = try await store.postCaptureAudioAssets(job.meetingID)
        let systemAsset = Self.currentCaptures(in: assets)[.system]
        let voiceprint = await audio.currentPostCaptureVoiceprint()
        guard let fingerprint = DiarizationOperationFingerprint.compute(
            meetingID: job.meetingID,
            transcriptRevision: detail.meeting.transcriptRevision,
            segments: detail.segments,
            systemAsset: systemAsset,
            voiceprint: voiceprint)
        else { throw PostCaptureProcessingError.inputNotReady }
        guard fingerprint == job.inputFingerprint else {
            // A voiceprint enrolled between the enqueue and this run changes
            // the fingerprint. Re-admit the work against durable truth instead
            // of leaving the meeting to reach `ready` undiarized.
            throw PostCaptureProcessingError.inputSuperseded(
                replacement: Self.diarizationJobRequest(fingerprint: fingerprint))
        }

        let rawTurns = if let systemAsset, Self.isDiarizable(systemAsset) {
            try await audio.diarizePostCaptureAudio(systemAsset, voiceprint: voiceprint)
        } else {
            [SpeakerTurn]()
        }
        let turns = TranscriptDiscontinuitySplitter.split(
            rawTurns, captureReport: detail.meeting.captureReport)
        let attribution = SpeakerAttributor.attribute(
            segments: detail.segments, turns: turns, meetingID: job.meetingID)
        diagnostics.recordSpeakerAttribution(
            workflow: .postCapture, metrics: attribution.metrics)
        // Slicing emits pieces in source position with fresh identities, so the
        // attributed order is not yet the durable one. The summary follow-up
        // fingerprint predicts what the summary worker will read back, and the
        // read is canonically ordered — predict from the same order or the only
        // automatic summary is cancelled as superseded and never replaced.
        let segments = TranscriptSegmentOrder.canonical(attribution.segments)
        let spokenLanguage = SpokenLanguageDetector.homogeneousLanguage(in: segments)
        let followUps = try await summaryFollowUp(
            meeting: detail.meeting,
            segments: segments,
            speakers: attribution.speakers,
            spokenLanguage: spokenLanguage,
            transcriptRevision: detail.meeting.transcriptRevision + 1)
        let completion = try await store.publishPostCaptureDiarization(
            job.id,
            owner: owner,
            artifact: DiarizationArtifact(
                meetingID: job.meetingID,
                inputFingerprint: fingerprint,
                sourceTranscriptRevision: detail.meeting.transcriptRevision,
                language: spokenLanguage,
                speakers: attribution.speakers,
                segments: segments),
            followUps: followUps,
            at: now())
        // The cast is settled and durable; names land before the summary job
        // reads it. A rename supersedes the enqueued summary's fingerprint, and
        // the summary lane re-admits it against the named cast.
        let namingDeferral = await naming?.nameSpeakersBeforeSummary(job.meetingID)
        if completion.enqueuedJobs.isEmpty {
            try? await store.clearPostCaptureSpeakerNaming(job.meetingID)
            await actions.runPostMeetingAction(for: job.meetingID)
        }
        await audio.schedulePostCaptureIdleRelease()
        return completion.enqueuedJobs.isEmpty ? nil : namingDeferral
    }

    private func processSummary(
        _ job: ProcessingJob,
        owner: String,
        namingDeferral: SpeakerNamingDeferral?
    ) async throws {
        try await ensureSpeakerNamingSettled(for: job.meetingID, deferral: namingDeferral)
        guard let detail = try await store.postCaptureDetail(job.meetingID) else {
            throw PostCaptureProcessingError.meetingUnavailable
        }
        guard !detail.segments.isEmpty else {
            throw PostCaptureProcessingError.emptyTranscript
        }
        guard let selection = await summaries.postCaptureSummaryProvider() else {
            throw PostCaptureProcessingError.summaryProviderUnavailable
        }
        let request = try await summaryRequest(
            meeting: detail.meeting,
            segments: detail.segments,
            speakers: detail.speakers,
            spokenLanguage: detail.meeting.language)
        let fingerprint = SummaryOperationFingerprint.compute(
            request: request,
            providerID: selection.providerID,
            transcriptRevision: detail.meeting.transcriptRevision)
        guard fingerprint == job.inputFingerprint else {
            throw try await summaryMismatchError(
                job: job, detail: detail, selection: selection, fingerprint: fingerprint)
        }

        let hadSummary = (try? await store.postCaptureCurrentSummaryStyle(job.meetingID)) != nil
        let attempt = PostCaptureSummaryGenerationAttempt(
            job: job,
            request: request,
            selection: selection,
            sourceTranscriptRevision: detail.meeting.transcriptRevision,
            sourceCorrectionRevision: .accepted,
            startedAt: now())
        var draft: SummaryDraft?
        do {
            let generated = try await selection.provider.summarize(request)
            draft = generated
            try await store.publishPostCaptureSummary(
                job.id,
                owner: owner,
                artifact: SummaryArtifact(
                    inputFingerprint: fingerprint,
                    sourceTranscriptRevision: detail.meeting.transcriptRevision,
                    draft: generated,
                    generationRun: attempt.finish(
                        outcome: .succeeded,
                        draft: generated,
                        at: now()),
                    speakerNames: SummaryArtifact.speakerNames(
                        of: detail.speakers, in: detail.segments)),
                at: now())
        } catch {
            let failure = await renamedSpeakersFailure(error, job: job) ?? error
            await recordSummaryFailure(failure, draft: draft, attempt: attempt, detail: request.detail)
            throw failure
        }
        if !hadSummary {
            await actions.runPostMeetingAction(for: job.meetingID)
        }
    }
}

private extension ProcessPostCaptureJobs {
    static func transcriptionJobRequest(fingerprint: String) -> ProcessingJobRequest {
        ProcessingJobRequest(
            kind: .transcription,
            inputFingerprint: fingerprint,
            priority: 30,
            maxAttempts: 3)
    }

    static func diarizationJobRequest(fingerprint: String) -> ProcessingJobRequest {
        ProcessingJobRequest(
            kind: .diarization,
            inputFingerprint: fingerprint,
            priority: 20,
            maxAttempts: 3)
    }

    private func preserveFailure(
        _ error: Error,
        for job: ProcessingJob,
        owner: String
    ) async -> (changed: Bool, issue: PostCaptureProcessingIssue?) {
        do {
            let timestamp = now()
            let shouldRunPostMeetingAction: Bool
            if let namedOutcome = try await preserveSpeakerNameSupersession(
                error, for: job, owner: owner, at: timestamp) {
                shouldRunPostMeetingAction = namedOutcome
            } else if error.isSupersededPostCaptureInput {
                let replacements = error.supersededPostCaptureReplacements
                let cancellation = try await store.cancelPostCaptureJob(
                    job.id,
                    owner: owner,
                    reason: ProcessingJobFailure(
                        code: "processing.input.superseded",
                        message: error.localizedDescription),
                    enqueue: replacements,
                    at: timestamp)
                // A replacement keeps the meeting in processing; the completion
                // action belongs to the attempt that actually settles it.
                shouldRunPostMeetingAction = job.kind == .summary
                    && cancellation.enqueuedJobs.isEmpty
            } else if let permanent = error as? TranscriptTranslationFailure {
                _ = try await store.cancelPostCaptureJob(
                    job.id,
                    owner: owner,
                    reason: ProcessingJobFailure(code: permanent.code, message: permanent.localizedDescription),
                    enqueue: [],
                    at: timestamp)
                shouldRunPostMeetingAction = false
            } else if job.kind == .summary, job.attempt >= job.maxAttempts,
                      !(error is any PostCaptureDeferrableError) {
                _ = try await store.cancelPostCaptureJob(
                    job.id,
                    owner: owner,
                    reason: ProcessingJobFailure(
                        code: "processing.summary.unavailable",
                        message: error.localizedDescription),
                    enqueue: [],
                    at: timestamp)
                shouldRunPostMeetingAction = true
            } else {
                try await store.failPostCaptureJob(
                    job.id,
                    owner: owner,
                    failure: ProcessingJobFailure(
                        code: Self.failureCode(for: job.kind, error: error),
                        message: error.localizedDescription),
                    retryAt: Self.retryDate(after: job.attempt, error: error, from: timestamp),
                    at: timestamp)
                shouldRunPostMeetingAction = false
            }
            if shouldRunPostMeetingAction,
               (try? await store.postCaptureCurrentSummaryStyle(job.meetingID)) == nil {
                await actions.runPostMeetingAction(for: job.meetingID)
            }
            return (true, nil)
        } catch let storageError as StorageError where storageError.isPostCaptureLeaseLoss {
            return (false, nil)
        } catch {
            return (false, PostCaptureProcessingIssue(
                stage: .failurePreservation(job.kind),
                message: error.localizedDescription))
        }
    }

    private func heartbeatTask(for job: ProcessingJob, owner: String) -> Task<Void, Never> {
        let store = store
        let leaseDuration = leaseDuration
        let heartbeatInterval = heartbeatInterval
        let now = now
        return Task {
            while !Task.isCancelled {
                do {
                    try await Task.sleep(for: heartbeatInterval)
                    try await store.heartbeatPostCaptureJob(
                        job.id,
                        owner: owner,
                        progress: 0.25,
                        leaseDuration: leaseDuration,
                        at: now())
                } catch is CancellationError {
                    return
                } catch let error as StorageError where error.isPostCaptureLeaseLoss {
                    return
                } catch {
                    // A transient store failure (a busy database) must not end
                    // the heartbeat under a still-running job; the lease would
                    // expire and a second claim would redo the work.
                    continue
                }
            }
        }
    }

    private static func currentCaptures(
        in assets: [AudioAsset]
    ) -> [AudioChannel: AudioAsset] {
        Dictionary(grouping: assets.filter {
            $0.role == .capture && $0.supersededAt == nil && $0.deletedAt == nil
        }, by: \.channel)
        .compactMapValues { candidates in
            candidates.max { $0.updatedAt < $1.updatedAt }
        }
    }

    private static func isTranscribable(_ asset: AudioAsset) -> Bool {
        [.healthy, .clipped].contains(asset.healthStatus)
            && (asset.durationSeconds ?? 0) > 1
    }

    private static func isDiarizable(_ asset: AudioAsset) -> Bool {
        [.healthy, .clipped].contains(asset.healthStatus)
            && (asset.durationSeconds ?? 0) > 1
    }

    private static func retryDate(after attempt: Int, error: any Error, from timestamp: Date) -> Date {
        if let delay = (error as? any PostCaptureDeferrableError)?.postCaptureRetryDelay {
            return timestamp.addingTimeInterval(delay * pow(10, Double(max(attempt - 1, 0))))
        }
        let delays: [TimeInterval] = [5, 30, 120]
        let index = min(max(attempt - 1, 0), delays.count - 1)
        return timestamp.addingTimeInterval(delays[index])
    }

    private static func failureCode(for kind: ProcessingJobKind, error: any Error) -> String {
        if error is any PostCaptureDeferrableError { return "processing.host.pressure" }
        return switch kind {
        case .transcription: "processing.transcription.failed"
        case .diarization: "processing.diarization.failed"
        case .summary: "processing.summary.failed"
        case .transcriptTranslation: "processing.translation.failed"
        default: "processing.worker.failed"
        }
    }
}

internal extension Error {
    var isCancelledPostCaptureAttempt: Bool {
        self is CancellationError
            || isSupersededPostCaptureInput
            || (self as? StorageError)?.isPostCaptureLeaseLoss == true
    }

    var isSupersededPostCaptureInput: Bool {
        if let worker = self as? PostCaptureProcessingError {
            switch worker {
            case .inputSuperseded, .initialSpeakersNamed, .speakerNamesChanged: return true
            default: break
            }
        }
        if let storage = self as? StorageError,
           case .processingJobInputChanged = storage {
            return true
        }
        return false
    }

    var supersededPostCaptureReplacements: [ProcessingJobRequest] {
        if let worker = self as? PostCaptureProcessingError,
           case .inputSuperseded(let replacement) = worker {
            return [replacement].compactMap { $0 }
        }
        return []
    }
}

private extension StorageError {
    var isPostCaptureLeaseLoss: Bool {
        switch self {
        case .processingJobLeaseLost, .processingJobNotFound: true
        default: false
        }
    }
}
