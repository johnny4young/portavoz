import DiarizationKit
import Foundation
import PortavozCore
import StorageKit
import TranscriptionKit

/// One persisted channel considered by the quality re-pass.
public struct RefineMeetingAudioChannel: Equatable, Sendable {
    public let fileURL: URL
    public let isSilent: Bool
    /// Digest of the exact audio bytes; raw paths never enter provenance.
    public let contentFingerprint: String

    public init(fileURL: URL, isSilent: Bool, contentFingerprint: String) {
        self.fileURL = fileURL
        self.isSilent = isSilent
        self.contentFingerprint = contentFingerprint
    }
}

/// Audio resolved outside the application layer's platform-neutral workflow.
public struct RefineMeetingAudio: Equatable, Sendable {
    public let system: RefineMeetingAudioChannel?
    public let microphone: RefineMeetingAudioChannel?

    public init(
        system: RefineMeetingAudioChannel?,
        microphone: RefineMeetingAudioChannel?
    ) {
        self.system = system
        self.microphone = microphone
    }

    public var hasStoredChannel: Bool { system != nil || microphone != nil }
}

/// Filesystem and media inspection kept in the app adapter.
public protocol RefineMeetingAudioFiles: Sendable {
    func resolveRefineAudio(
        _ relativeDirectory: String,
        meetingID: MeetingID
    ) async throws -> RefineMeetingAudio
    func resolveExternalRefineAudio(
        _ fileURL: URL,
        meetingID: MeetingID
    ) async throws -> RefineMeetingAudio
}

public extension RefineMeetingAudioFiles {
    func resolveExternalRefineAudio(
        _ fileURL: URL,
        meetingID: MeetingID
    ) async throws -> RefineMeetingAudio {
        _ = fileURL
        _ = meetingID
        throw RefineMeetingError.audioUnavailable
    }
}

public struct RefineMeetingPreferencesSnapshot: Sendable {
    public let transcriptLanguage: TranscriptLanguagePolicy
    public let vocabulary: [String]

    public init(transcriptLanguage: TranscriptLanguagePolicy, vocabulary: [String]) {
        self.transcriptLanguage = transcriptLanguage
        self.vocabulary = vocabulary
    }
}

public protocol RefineMeetingPreferences: Sendable {
    func refineMeetingPreferences() async -> RefineMeetingPreferencesSnapshot
}

/// Stable phases that presentation maps to localized copy.
public enum RefineMeetingProgress: Equatable, Sendable {
    case preparingModels
    case preparingWhisper(
        size: String,
        percent: Int,
        path: String? = nil,
        isDownloading: Bool = true,
        modelName: String = "Whisper")
    case transcribingParticipants(modelName: String = "Whisper")
    case transcribingMicrophone(modelName: String = "Whisper")
    case transcribed(
        channel: AudioChannel,
        audioDuration: TimeInterval,
        processingTime: TimeInterval,
        speedFactor: Double,
        modelName: String = "Whisper")
    case identifyingSpeakers
}

public typealias RefineMeetingProgressHandler =
    @Sendable (RefineMeetingProgress) async -> Void

/// Exact transcriber selected for one Refine use-case instance.
public struct RefineMeetingTranscriptionProvider: Equatable, Sendable {
    public let providerID: String
    public let modelID: String
    public let modelRevision: String?
    public let displayName: String

    public init(
        providerID: String,
        modelID: String,
        modelRevision: String?,
        displayName: String? = nil
    ) {
        self.providerID = providerID
        self.modelID = modelID
        self.modelRevision = modelRevision
        self.displayName = displayName ?? "Whisper"
    }
}

/// Concrete Whisper/diarizer ownership remains in the app composition root.
public protocol RefineMeetingProcessor: Sendable {
    func transcriptionProvider() async -> RefineMeetingTranscriptionProvider
    func prepare(progress: @escaping RefineMeetingProgressHandler) async throws
    func transcribe(
        fileURL: URL,
        hints: TranscriptionHints,
        channel: AudioChannel
    ) async throws -> FileTranscription
    func transcribe(
        fileURL: URL,
        hints: TranscriptionHints,
        channel: AudioChannel,
        discontinuities: [Range<TimeInterval>]
    ) async throws -> FileTranscription
    func diarize(fileURL: URL) async throws -> [SpeakerTurn]
    func scheduleIdleRelease() async
    /// Speaker echo measured from both channel files; nil when the microphone
    /// did not hear the speakers or the measurement is unavailable.
    func microphoneEchoProfile(microphone: URL, system: URL) async -> MicrophoneEchoProfile?
    /// Applies learned spellings and glossary normalization after discontinuity splitting.
    func normalizeSegments(_ segments: [TranscriptSegment]) async -> [TranscriptSegment]
}

public extension RefineMeetingProcessor {
    func transcribe(
        fileURL: URL,
        hints: TranscriptionHints,
        channel: AudioChannel,
        discontinuities: [Range<TimeInterval>]
    ) async throws -> FileTranscription {
        _ = discontinuities
        return try await transcribe(fileURL: fileURL, hints: hints, channel: channel)
    }

    func normalizeSegments(_ segments: [TranscriptSegment]) async -> [TranscriptSegment] {
        segments
    }
}

public enum RefineMeetingError: Error, Equatable, LocalizedError, Sendable {
    case audioNotRetained
    case audioUnavailable

    public var errorDescription: String? {
        switch self {
        case .audioNotRetained, .audioUnavailable:
            "the meeting has no stored audio — use --file <wav>"
        }
    }
}

public struct RefineMeetingRequest: Sendable {
    public let detail: MeetingDetail
    public let languagePolicy: TranscriptLanguagePolicy?
    public let audioOverride: RefineMeetingAudio?
    public let progress: RefineMeetingProgressHandler

    public init(
        detail: MeetingDetail,
        languagePolicy: TranscriptLanguagePolicy? = nil,
        audioOverride: RefineMeetingAudio? = nil,
        progress: @escaping RefineMeetingProgressHandler = { _ in }
    ) {
        self.detail = detail
        self.languagePolicy = languagePolicy
        self.audioOverride = audioOverride
        self.progress = progress
    }
}

/// Produces a reviewable draft without mutating the current meeting.
/// Required model/transcription failures propagate; diarization remains
/// degradable, and every model-owning exit schedules the released idle policy.
public struct RefineMeeting: ApplicationUseCase {
    private let audioFiles: any RefineMeetingAudioFiles
    private let preferences: any RefineMeetingPreferences
    private let processor: any RefineMeetingProcessor
    private let store: any RefineMeetingStore
    private let diagnostics: any TranscriptProcessingDiagnostics
    private let makeGenerationRunID: @Sendable () -> GenerationRunID
    private let now: @Sendable () -> Date
    private let lock: MeetingAudioDirectoryLock

    public init(
        audioFiles: any RefineMeetingAudioFiles,
        preferences: any RefineMeetingPreferences,
        processor: any RefineMeetingProcessor,
        store: any RefineMeetingStore,
        diagnostics: any TranscriptProcessingDiagnostics = InertTranscriptProcessingDiagnostics(),
        makeGenerationRunID: @escaping @Sendable () -> GenerationRunID = {
            GenerationRunID()
        },
        now: @escaping @Sendable () -> Date = { Date() },
        lock: MeetingAudioDirectoryLock = .shared
    ) {
        self.audioFiles = audioFiles
        self.preferences = preferences
        self.processor = processor
        self.store = store
        self.diagnostics = diagnostics
        self.makeGenerationRunID = makeGenerationRunID
        self.now = now
        self.lock = lock
    }

    public func execute(_ request: RefineMeetingRequest) async throws -> RefineDraft {
        if let audioOverride = request.audioOverride {
            guard audioOverride.hasStoredChannel else { throw RefineMeetingError.audioUnavailable }
            return try await withPreparedModels(request) {
                try await buildDraft(request: request, audio: audioOverride)
            }
        }
        guard let relativeDirectory = request.detail.meeting.audioDirectory else {
            throw RefineMeetingError.audioNotRetained
        }
        let meetingID = request.detail.meeting.id
        guard try await audioFiles.resolveRefineAudio(relativeDirectory, meetingID: meetingID)
            .hasStoredChannel
        else { throw RefineMeetingError.audioUnavailable }
        return try await withPreparedModels(request) {
            // Models load outside the folder lock; channels stay put until read.
            try await lock.withLock(relativeDirectory) {
                let audio = try await audioFiles.resolveRefineAudio(
                    relativeDirectory, meetingID: meetingID)
                guard audio.hasStoredChannel else { throw RefineMeetingError.audioUnavailable }
                return try await buildDraft(request: request, audio: audio)
            }
        }
    }

    private func withPreparedModels(
        _ request: RefineMeetingRequest,
        _ draft: () async throws -> RefineDraft
    ) async throws -> RefineDraft {
        await request.progress(.preparingModels)
        do {
            try Task.checkCancellation()
            try await processor.prepare(progress: request.progress)
            try Task.checkCancellation()
            let result = try await draft()
            await processor.scheduleIdleRelease()
            return result
        } catch {
            await processor.scheduleIdleRelease()
            throw error
        }
    }

    private func buildDraft(
        request: RefineMeetingRequest,
        audio: RefineMeetingAudio
    ) async throws -> RefineDraft {
        let preferences = await preferences.refineMeetingPreferences()
        let detail = request.detail
        let policy = request.languagePolicy ?? preferences.transcriptLanguage
        let hints = TranscriptionHints(
            language: SpokenLanguageDetector.transcriptionLanguageHint(
                policy: policy),
            vocabulary: preferences.vocabulary,
            meetingID: detail.meeting.id)
        let attempt = try await generationAttempt(
            detail: detail,
            audio: audio,
            hints: hints)
        do {
            let transcribed = try await transcribe(
                audio: audio,
                hints: hints,
                captureReport: detail.meeting.captureReport,
                modelName: attempt?.provider.displayName ?? "Whisper",
                progress: request.progress)
            let turns = TranscriptDiscontinuitySplitter.split(
                try await speakerTurns(audio: audio, progress: request.progress),
                captureReport: detail.meeting.captureReport)
            let attribution = SpeakerAttributor.attribute(
                segments: transcribed.segments,
                turns: turns,
                meetingID: detail.meeting.id)
            diagnostics.recordSpeakerAttribution(
                workflow: .refine,
                metrics: attribution.metrics)
            return refinedDraft(
                detail: detail,
                attribution: attribution,
                speechEvidence: transcribed.speechEvidence,
                discontinuityMetrics: transcribed.discontinuityMetrics,
                attempt: attempt)
        } catch {
            if let attempt {
                let outcome: GenerationRunOutcome = error is CancellationError
                    ? .cancelled
                    : .failed
                let run = attempt.finish(
                    outcome: outcome,
                    outputLanguage: hints.language,
                    segments: nil,
                    at: now())
                let store = self.store
                await persistDetachedFromCancellation {
                    try await store.saveRefineGenerationRun(run)
                }
            }
            throw error
        }
    }

    private func refinedDraft(
        detail: MeetingDetail,
        attribution: SpeakerAttributor.Attribution,
        speechEvidence: SpeechDecodeEvidence?,
        discontinuityMetrics: DiscontinuitySplitMetrics,
        attempt: RefinedTranscriptGenerationAttempt?
    ) -> RefineDraft {
        let language = SpokenLanguageDetector.homogeneousLanguage(
            in: attribution.segments)
        let oldSpeech = detail.segments.reduce(0) { $0 + ($1.endTime - $1.startTime) }
        let meetingSeconds = detail.meeting.endedAt.map {
            $0.timeIntervalSince(detail.meeting.startedAt)
        }
        // Apply names the new voices from the cast as it stands then; this only forecasts.
        let carried = RefinedSpeakerNameCarryOver.inheritance(
            from: detail.speakers,
            oldRows: detail.segments.map(TranscriptRow.init(segment:)),
            to: attribution.speakers,
            newSegments: attribution.segments)
        let speakers = attribution.speakers
        return RefineDraft(
            sourceTranscriptRevision: detail.meeting.transcriptRevision,
            language: language,
            speakers: speakers,
            segments: attribution.segments,
            oldSegmentCount: detail.segments.count,
            oldSpeakerCount: detail.speakers.count,
            oldSpeechSeconds: oldSpeech,
            meetingSeconds: meetingSeconds,
            speechEvidence: speechEvidence,
            generationRun: attempt?.finish(
                outcome: .succeeded,
                outputLanguage: language,
                segments: attribution.segments,
                discontinuityMetrics: discontinuityMetrics,
                at: now()),
            oldNamedSpeakerCount: detail.speakers.filter { !$0.isMe && $0.displayName != nil }.count,
            namedSpeakerCount: speakers.filter { !$0.isMe && $0.displayName != nil }.count + carried.count)
    }

    private func generationAttempt(
        detail: MeetingDetail,
        audio: RefineMeetingAudio,
        hints: TranscriptionHints
    ) async throws -> RefinedTranscriptGenerationAttempt? {
        let channels = [
            audio.system.map { ($0, AudioChannel.system) },
            audio.microphone.map { ($0, AudioChannel.microphone) }
        ].compactMap { value -> RefineTranscriptionChannelEvidence? in
            guard let (channel, kind) = value, !channel.isSilent else { return nil }
            return RefineTranscriptionChannelEvidence(
                channel: kind,
                contentFingerprint: channel.contentFingerprint)
        }
        guard !channels.isEmpty else { return nil }

        let provider = await processor.transcriptionProvider()
        guard let fingerprint = RefineTranscriptionOperationFingerprint.compute(.init(
            meetingID: detail.meeting.id,
            sourceTranscriptRevision: detail.meeting.transcriptRevision,
            providerID: provider.providerID,
            modelID: provider.modelID,
            modelRevision: provider.modelRevision,
            languageHint: hints.language,
            vocabulary: hints.vocabulary,
            channels: channels))
        else { throw RefineMeetingError.audioUnavailable }

        return RefinedTranscriptGenerationAttempt(
            id: makeGenerationRunID(),
            meetingID: detail.meeting.id,
            provider: provider,
            inputFingerprint: fingerprint,
            sourceTranscriptRevision: detail.meeting.transcriptRevision,
            channels: channels.map(\.channel),
            languageHint: hints.language,
            vocabularyCount: hints.vocabulary.count,
            startedAt: now())
    }

    private struct TranscriptionOutput {
        let segments: [TranscriptSegment]
        let speechEvidence: SpeechDecodeEvidence?
        let discontinuityMetrics: DiscontinuitySplitMetrics
    }

    private func transcribe(
        audio: RefineMeetingAudio,
        hints: TranscriptionHints,
        captureReport: CaptureReport?,
        modelName: String,
        progress: RefineMeetingProgressHandler
    ) async throws -> TranscriptionOutput {
        var segments: [TranscriptSegment] = []
        var results: [FileTranscription] = []
        var splitMetrics = DiscontinuitySplitMetrics()
        if let system = audio.system, !system.isSilent {
            let (systemSegments, result) = try await transcribeSystem(
                system, hints: hints, captureReport: captureReport,
                modelName: modelName, splitMetrics: &splitMetrics, progress: progress)
            results.append(result)
            segments.append(contentsOf: systemSegments)
            try Task.checkCancellation()
        }
        if let microphone = audio.microphone, !microphone.isSilent {
            let (micSegments, result) = try await transcribeMicrophone(
                microphone, systemAudio: audio.system, systemSegments: segments,
                hints: hints, captureReport: captureReport,
                modelName: modelName, splitMetrics: &splitMetrics, progress: progress)
            results.append(result)
            segments.append(contentsOf: micSegments)
            try Task.checkCancellation()
        }
        return TranscriptionOutput(
            segments: segments.sorted { $0.startTime < $1.startTime },
            speechEvidence: SpeechDecodeEvidence(results),
            discontinuityMetrics: splitMetrics)
    }

    private func transcribeSystem(
        _ system: RefineMeetingAudioChannel,
        hints: TranscriptionHints,
        captureReport: CaptureReport?,
        modelName: String,
        splitMetrics: inout DiscontinuitySplitMetrics,
        progress: RefineMeetingProgressHandler
    ) async throws -> ([TranscriptSegment], FileTranscription) {
        await progress(.transcribingParticipants(modelName: modelName))
        let result = try await processor.transcribe(
            fileURL: system.fileURL,
            hints: hints,
            channel: .system,
            discontinuities: captureReport?.discontinuityIntervals(for: .system) ?? [])
        await progress(.transcribed(
            channel: .system,
            audioDuration: result.audioDuration,
            processingTime: result.processingTime,
            speedFactor: result.speedFactor,
            modelName: modelName))
        let splitSystem = TranscriptDiscontinuitySplitter.splitWithMetrics(
            TranscriptContentPolicy.retainLexicalSegments(result.segments),
            captureReport: captureReport,
            channel: .system)
        splitMetrics.accumulate(splitSystem)
        recordDiscontinuitySplit(channel: .system, result: splitSystem)
        return (await processor.normalizeSegments(splitSystem.segments), result)
    }

    // swiftlint:disable:next function_parameter_count
    private func transcribeMicrophone(
        _ microphone: RefineMeetingAudioChannel,
        systemAudio: RefineMeetingAudioChannel?,
        systemSegments: [TranscriptSegment],
        hints: TranscriptionHints,
        captureReport: CaptureReport?,
        modelName: String,
        splitMetrics: inout DiscontinuitySplitMetrics,
        progress: RefineMeetingProgressHandler
    ) async throws -> ([TranscriptSegment], FileTranscription) {
        await progress(.transcribingMicrophone(modelName: modelName))
        let result = try await processor.transcribe(
            fileURL: microphone.fileURL,
            hints: hints,
            channel: .microphone,
            discontinuities: captureReport?.discontinuityIntervals(for: .microphone) ?? [])
        await progress(.transcribed(
            channel: .microphone,
            audioDuration: result.audioDuration,
            processingTime: result.processingTime,
            speedFactor: result.speedFactor,
            modelName: modelName))
        let splitMic = TranscriptDiscontinuitySplitter.splitWithMetrics(
            TranscriptContentPolicy.retainLexicalSegments(result.segments).filter {
                !TranscriptNoiseFilter.isLikelyNoise(
                    text: $0.text, confidence: $0.confidence, keepsNumericReplies: true)
            },
            captureReport: captureReport,
            channel: .microphone)
        splitMetrics.accumulate(splitMic)
        recordDiscontinuitySplit(channel: .microphone, result: splitMic)
        let voiced = await processor.normalizeSegments(splitMic.segments)
        var profile: MicrophoneEchoProfile?
        if let system = systemAudio, !system.isSilent {
            profile = await processor.microphoneEchoProfile(
                microphone: microphone.fileURL, system: system.fileURL)
        }
        let echo = SpeakerEchoFilter.resolve(microphone: voiced, system: systemSegments, profile: profile)
        let microphoneSegments = MicBleedFilter.filter(microphone: echo.microphone, system: systemSegments)
        return (echo.recoveredSystem + microphoneSegments, result)
    }

    private func recordDiscontinuitySplit(
        channel: AudioChannel,
        result: TranscriptDiscontinuitySplitter.SplitResult
    ) {
        diagnostics.recordDiscontinuitySplit(
            workflow: .refine,
            channel: channel,
            hadDiscontinuities: result.hadDiscontinuities,
            droppedWordCount: result.droppedWordCount,
            droppedSegmentCount: result.droppedSegmentCount)
    }

    private func speakerTurns(
        audio: RefineMeetingAudio,
        progress: RefineMeetingProgressHandler
    ) async throws -> [SpeakerTurn] {
        guard let system = audio.system, !system.isSilent else { return [] }
        await progress(.identifyingSpeakers)
        do {
            let turns = try await processor.diarize(fileURL: system.fileURL)
            try Task.checkCancellation()
            return turns
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            if Task.isCancelled { throw CancellationError() }
            return []
        }
    }
}

/// Atomic persistence used when the user accepts a reviewed draft.
public protocol RefineMeetingStore: Sendable {
    func installRefinedCast(
        meetingID: MeetingID,
        expectedTranscriptRevision: Int,
        language: String?,
        speakers: [Speaker],
        segments: [TranscriptSegment],
        generationRun: GenerationRun?
    ) async throws
    func saveRefineGenerationRun(_ run: GenerationRun) async throws
    func saveRefinedCompanionGenerationRun(
        _ run: GenerationRun,
        sourceTranscriptRevision: Int
    ) async throws
    func replaceRefinedCompanionCards(
        _ cards: [CompanionCard],
        generated artifacts: [CompanionGenerationArtifact],
        for meetingID: MeetingID
    ) async throws
}

extension MeetingStore: RefineMeetingStore {
    public func installRefinedCast(
        meetingID: MeetingID,
        expectedTranscriptRevision: Int,
        language: String?,
        speakers: [Speaker],
        segments: [TranscriptSegment],
        generationRun: GenerationRun?
    ) async throws {
        try await applyRefinedCast(
            for: meetingID,
            expectedTranscriptRevision: expectedTranscriptRevision,
            language: language,
            speakers: speakers,
            segments: segments,
            generationRun: generationRun)
    }

    public func saveRefineGenerationRun(_ run: GenerationRun) async throws {
        try await saveGenerationRun(run)
    }

    public func saveRefinedCompanionGenerationRun(
        _ run: GenerationRun,
        sourceTranscriptRevision: Int
    ) async throws {
        try await savePostRefineCompanionGenerationRun(
            run,
            sourceTranscriptRevision: sourceTranscriptRevision)
    }

    public func replaceRefinedCompanionCards(
        _ cards: [CompanionCard],
        generated artifacts: [CompanionGenerationArtifact],
        for meetingID: MeetingID
    ) async throws {
        try await replaceCompanionCards(cards, generated: artifacts, for: meetingID)
    }
}

public struct RefineMeetingCompanionRefresh: Sendable {
    public let cards: [CompanionCard]
    public let artifacts: [CompanionGenerationArtifact]
    public let terminalRuns: [GenerationRun]
    public let completed: Bool

    public init(
        cards: [CompanionCard],
        artifacts: [CompanionGenerationArtifact] = [],
        terminalRuns: [GenerationRun] = [],
        completed: Bool
    ) {
        self.cards = cards
        self.artifacts = artifacts
        self.terminalRuns = terminalRuns
        self.completed = completed
    }
}

/// Companion model capability; platform/version/preference checks stay private
/// to the app adapter.
public protocol RefineMeetingCompanion: Sendable {
    func isRefreshAvailable() async -> Bool
    func refresh(
        segments: [TranscriptSegment],
        meetingID: MeetingID,
        transcriptRevision: Int
    ) async -> RefineMeetingCompanionRefresh
}

public struct RefineMeetingUseCases: Sendable {
    public let draft: RefineMeeting
    public let apply: ApplyRefinedMeeting
    public let run: RefinePersistedMeeting

    public init(
        audioFiles: any RefineMeetingAudioFiles,
        preferences: any RefineMeetingPreferences,
        processor: any RefineMeetingProcessor,
        store: any RefineMeetingStore,
        reader: any PersistedMeetingRefineReading,
        companion: any RefineMeetingCompanion,
        naming: (any PostCaptureSpeakerNaming)? = nil,
        diagnostics: any TranscriptProcessingDiagnostics = InertTranscriptProcessingDiagnostics()
    ) {
        draft = RefineMeeting(
            audioFiles: audioFiles,
            preferences: preferences,
            processor: processor,
            store: store,
            diagnostics: diagnostics)
        apply = ApplyRefinedMeeting(store: store, companion: companion, naming: naming, reader: reader)
        run = RefinePersistedMeeting(
            audioFiles: audioFiles,
            draft: draft,
            apply: apply,
            reader: reader)
    }
}

public protocol PersistedMeetingRefineReading: Sendable {
    func persistedMeetingDetail(_ meetingID: MeetingID) async throws -> MeetingDetail?
}

extension MeetingStore: PersistedMeetingRefineReading {
    public func persistedMeetingDetail(_ meetingID: MeetingID) async throws -> MeetingDetail? {
        try await detail(meetingID)
    }
}

public enum RefinePersistedMeetingError: Error, Equatable, LocalizedError, Sendable {
    case meetingNotFound

    public var errorDescription: String? { "no such meeting" }
}

public struct RefinePersistedMeetingRequest: Sendable {
    public let meetingID: MeetingID
    public let externalAudioURL: URL?
    public let languagePolicy: TranscriptLanguagePolicy?
    public let progress: RefineMeetingProgressHandler

    public init(
        meetingID: MeetingID,
        externalAudioURL: URL? = nil,
        languagePolicy: TranscriptLanguagePolicy? = nil,
        progress: @escaping RefineMeetingProgressHandler = { _ in }
    ) {
        self.meetingID = meetingID
        self.externalAudioURL = externalAudioURL
        self.languagePolicy = languagePolicy
        self.progress = progress
    }
}

public struct RefinePersistedMeetingResult: Sendable {
    public let segmentCount: Int
    public let speakerCount: Int
    public let transcriptRevision: Int

    public init(segmentCount: Int, speakerCount: Int, transcriptRevision: Int) {
        self.segmentCount = segmentCount
        self.speakerCount = speakerCount
        self.transcriptRevision = transcriptRevision
    }
}

/// Loads one persisted meeting, builds the final transcript draft, and applies
/// it atomically. Presentation clients provide identity and optional file input
/// without coordinating storage, model, attribution, or revision policy.
public struct RefinePersistedMeeting: ApplicationUseCase {
    private let audioFiles: any RefineMeetingAudioFiles
    private let draft: RefineMeeting
    private let apply: ApplyRefinedMeeting
    private let reader: any PersistedMeetingRefineReading

    public init(
        audioFiles: any RefineMeetingAudioFiles,
        draft: RefineMeeting,
        apply: ApplyRefinedMeeting,
        reader: any PersistedMeetingRefineReading
    ) {
        self.audioFiles = audioFiles
        self.draft = draft
        self.apply = apply
        self.reader = reader
    }

    public func execute(
        _ request: RefinePersistedMeetingRequest
    ) async throws -> RefinePersistedMeetingResult {
        guard let detail = try await reader.persistedMeetingDetail(request.meetingID) else {
            throw RefinePersistedMeetingError.meetingNotFound
        }
        let audioOverride: RefineMeetingAudio?
        if let externalAudioURL = request.externalAudioURL {
            audioOverride = try await audioFiles.resolveExternalRefineAudio(
                externalAudioURL,
                meetingID: request.meetingID)
        } else {
            audioOverride = nil
        }
        let refined = try await draft.execute(RefineMeetingRequest(
            detail: detail,
            languagePolicy: request.languagePolicy,
            audioOverride: audioOverride,
            progress: request.progress))
        let applied = try await apply.execute(ApplyRefinedMeetingRequest(
            meetingID: request.meetingID,
            draft: refined))
        return RefinePersistedMeetingResult(
            segmentCount: refined.segments.count,
            speakerCount: refined.speakers.count,
            transcriptRevision: applied.transcriptRevision)
    }
}
