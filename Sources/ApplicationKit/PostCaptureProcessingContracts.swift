import DiarizationKit
import Foundation
import IntelligenceKit
import PortavozCore
import StorageKit
import TranscriptionKit

/// Host conditions that hold a post-capture job back without being its failure.
public protocol PostCaptureDeferrableError: Error {
    /// Nil when another event resumes the job, which then keeps its attempt.
    /// A delay spends one, so the durable attempt count bounds the retries.
    var postCaptureRetryDelay: TimeInterval? { get }
}

/// Naming yielded to a capture, or to host pressure when it carries a delay;
/// the summary waits with it.
public struct SpeakerNamingDeferral: PostCaptureDeferrableError, LocalizedError, Equatable {
    public let postCaptureRetryDelay: TimeInterval?

    public init(postCaptureRetryDelay: TimeInterval? = nil) {
        self.postCaptureRetryDelay = postCaptureRetryDelay
    }

    public var errorDescription: String? {
        postCaptureRetryDelay == nil
            ? "Speaker naming yielded to an active capture."
            : "Speaker naming yielded to host pressure."
    }
}

/// Storage boundary for owner-leased post-capture work. Artifact publication
/// remains atomic in StorageKit; this workflow owns ordering and policy.
public protocol PostCaptureProcessingStore: Sendable {
    func claimPostCaptureJob(
        kinds: Set<ProcessingJobKind>,
        owner: String,
        leaseDuration: TimeInterval,
        at timestamp: Date
    ) async throws -> ProcessingJob?
    func heartbeatPostCaptureJob(
        _ id: ProcessingJobID,
        owner: String,
        progress: Double,
        leaseDuration: TimeInterval,
        at timestamp: Date
    ) async throws
    func suspendPostCaptureJob(
        _ id: ProcessingJobID,
        owner: String,
        at timestamp: Date
    ) async throws
    func postCaptureDetail(_ meetingID: MeetingID) async throws -> MeetingDetail?
    func postCaptureAudioAssets(_ meetingID: MeetingID) async throws -> [AudioAsset]
    func postCaptureContextItems(_ meetingID: MeetingID) async throws -> [ContextItem]
    func publishPostCaptureTranscription(
        _ jobID: ProcessingJobID,
        owner: String,
        artifact: TranscriptionArtifact,
        followUps: [ProcessingJobRequest],
        at timestamp: Date
    ) async throws -> ProcessingArtifactCommit
    func publishPostCaptureDiarization(
        _ jobID: ProcessingJobID,
        owner: String,
        artifact: DiarizationArtifact,
        followUps: [ProcessingJobRequest],
        at timestamp: Date
    ) async throws -> ProcessingArtifactCommit
    /// False when a summary asked for by hand meanwhile made this one unnecessary.
    func publishPostCaptureSummary(
        _ jobID: ProcessingJobID,
        owner: String,
        artifact: SummaryArtifact,
        at timestamp: Date
    ) async throws -> Bool
    func savePostCaptureGenerationRun(_ run: GenerationRun) async throws
    func failPostCaptureJob(
        _ jobID: ProcessingJobID,
        owner: String,
        failure: ProcessingJobFailure,
        retryAt: Date?,
        at timestamp: Date
    ) async throws
    func cancelPostCaptureJob(
        _ jobID: ProcessingJobID,
        owner: String,
        reason: ProcessingJobFailure,
        enqueue replacements: [ProcessingJobRequest],
        at timestamp: Date
    ) async throws -> ProcessingJobCancellation
    func nextPostCaptureProcessingDate(
        kinds: Set<ProcessingJobKind>,
        after timestamp: Date
    ) async throws -> Date?
    /// Cancels a summary whose speakers were renamed mid-run and admits the
    /// current cast's, even when an earlier job already had that identity.
    func supersedeRenamedPostCaptureSummary(
        _ jobID: ProcessingJobID,
        owner: String,
        replacement: ProcessingJobRequest,
        reason: ProcessingJobFailure,
        at timestamp: Date
    ) async throws -> ProcessingJobCancellation
    /// False once the meeting used its name-driven summary readmissions.
    func requeuePostCaptureSummary(
        for meetingID: MeetingID,
        request: ProcessingJobRequest,
        at timestamp: Date
    ) async throws -> Bool
    /// How the summary the meeting shows now was written; nil without one.
    func postCaptureCurrentSummaryStyle(_ meetingID: MeetingID) async throws -> PostCaptureSummaryStyle?
    func postCaptureSummaryJobs(_ meetingID: MeetingID) async throws -> [ProcessingJob]
    func clearPostCaptureSpeakerNaming(_ meetingID: MeetingID) async throws
    /// What the user had set when choosing an imported file; nil for a recording.
    func postCaptureImportPreferences(_ meetingID: MeetingID) async throws -> ImportMeetingPreferencesSnapshot?
    /// True for the first caller only, so a later retry never repeats the action,
    /// and never for an import: the action belongs to a meeting that just ended.
    func claimPostMeetingAction(for meetingID: MeetingID, at timestamp: Date) async throws -> Bool
    func postCaptureTranscriptCorrections(_ meetingID: MeetingID) async throws -> [TranscriptCorrectionEvent]
}

public extension PostCaptureProcessingStore {
    func postCaptureSummaryJobs(_ meetingID: MeetingID) async throws -> [ProcessingJob] { [] }
    func postCaptureImportPreferences(_ meetingID: MeetingID) async throws -> ImportMeetingPreferencesSnapshot? { nil }
    func clearPostCaptureSpeakerNaming(_ meetingID: MeetingID) async throws {}
    func claimPostMeetingAction(for meetingID: MeetingID, at timestamp: Date) async throws -> Bool { true }
    func postCaptureTranscriptCorrections(_ meetingID: MeetingID) async throws -> [TranscriptCorrectionEvent] { [] }
}

/// The structure, language and detail of a meeting's current summary. A
/// summary job for a meeting that already has one keeps them, so a user's 1:1
/// or Spanish summary is never replaced by a General one.
public struct PostCaptureSummaryStyle: Equatable, Sendable {
    public let recipeID: String
    public let outputLanguage: String?
    /// Nil when the run that wrote it did not record one.
    public let detail: SummaryDetail?

    public init(recipeID: String, outputLanguage: String?, detail: SummaryDetail?) {
        self.recipeID = recipeID
        self.outputLanguage = outputLanguage
        self.detail = detail
    }
}

public struct PostCaptureSummaryProviderSelection: Sendable {
    public let provider: any SummaryProvider
    public let providerID: String
    public let modelID: String
    public let modelRevision: String?

    public init(
        provider: any SummaryProvider,
        providerID: String,
        modelID: String,
        modelRevision: String?
    ) {
        self.provider = provider
        self.providerID = providerID
        self.modelID = modelID
        self.modelRevision = modelRevision
    }
}

public struct PostCaptureSummaryPreferences: Sendable {
    public let outputLanguage: String
    public let vocabulary: [String]
    public let glossaryEntries: [GlossaryEntry]
    public let detail: SummaryDetail

    public init(
        outputLanguage: String,
        vocabulary: [String],
        glossaryEntries: [GlossaryEntry] = [],
        detail: SummaryDetail = .standard
    ) {
        self.outputLanguage = outputLanguage
        self.vocabulary = vocabulary
        self.glossaryEntries = glossaryEntries
        self.detail = detail
    }
}

/// Concrete audio engines and files stay in executable composition. The
/// workflow receives only model results and explicit lifecycle effects.
public protocol PostCaptureAudioProcessing: Sendable {
    func transcribePostCaptureAudio(
        _ asset: AudioAsset,
        channel: AudioChannel,
        hints: TranscriptionHints
    ) async throws -> FileTranscription
    func currentPostCaptureVoiceprint() async -> Voiceprint?
    func diarizePostCaptureAudio(
        _ asset: AudioAsset,
        voiceprint: Voiceprint?
    ) async throws -> [SpeakerTurn]
    func schedulePostCaptureIdleRelease() async
    /// Speaker echo measured from both channel files; nil when the microphone
    /// did not hear the speakers or the measurement is unavailable.
    func postCaptureMicrophoneEchoProfile(
        microphone: AudioAsset,
        system: AudioAsset
    ) async -> MicrophoneEchoProfile?
    /// Applies learned spellings and glossary normalization after discontinuity splitting.
    func normalizePostCaptureSegments(_ segments: [TranscriptSegment]) async -> [TranscriptSegment]
}

extension PostCaptureAudioProcessing {
    public func postCaptureMicrophoneEchoProfile(
        microphone: AudioAsset,
        system: AudioAsset
    ) async -> MicrophoneEchoProfile? { nil }

    public func normalizePostCaptureSegments(
        _ segments: [TranscriptSegment]
    ) async -> [TranscriptSegment] { segments }
}

/// Samples the currently configured summary provider and output preferences
/// without exposing persistence, model paths, or platform availability.
public protocol PostCaptureSummaryConfiguration: Sendable {
    func postCaptureSummaryProvider() async -> PostCaptureSummaryProviderSelection?
    func postCaptureSummaryPreferences(
        spokenLanguage: String?
    ) async -> PostCaptureSummaryPreferences
    /// A built-in or user-authored structure by identifier.
    func postCaptureSummaryRecipe(id: String) async -> Recipe?
}

extension PostCaptureSummaryConfiguration {
    public func postCaptureSummaryRecipe(id: String) async -> Recipe? {
        Recipe.byID(id)
    }
}

/// Best-effort external automation triggered only after the durable workflow's
/// exact completion conditions have been satisfied.
public protocol PostCaptureCompletionActions: Sendable {
    /// False when the user has set no action, so none is recorded as run.
    func hasPostMeetingAction() async -> Bool
    func runPostMeetingAction(for meetingID: MeetingID) async
}

public extension PostCaptureCompletionActions {
    func hasPostMeetingAction() async -> Bool { true }
}

public enum PostCaptureProcessingCapabilityError: Error, Equatable, LocalizedError, Sendable {
    case audioUnavailable

    public var errorDescription: String? {
        "The finalized capture audio is no longer available."
    }
}

public enum PostCaptureProcessingOutcome: String, Equatable, Sendable {
    case succeeded
    case failed
    case cancelled
    case suspended
    case leaseLost
}

public enum PostCaptureProcessingIssueStage: Equatable, Sendable {
    case claim
    case failurePreservation(ProcessingJobKind)
}

public struct PostCaptureProcessingIssue: Equatable, Sendable {
    public let stage: PostCaptureProcessingIssueStage
    public let message: String

    public init(stage: PostCaptureProcessingIssueStage, message: String) {
        self.stage = stage
        self.message = message
    }
}

public enum PostCaptureProcessingEvent: Equatable, Sendable {
    case started(kind: ProcessingJobKind, attempt: Int)
    case finished(
        kind: ProcessingJobKind,
        attempt: Int,
        outcome: PostCaptureProcessingOutcome,
        durableStateChanged: Bool)
}

public typealias PostCaptureProcessingEventHandler =
    @Sendable (PostCaptureProcessingEvent) async -> Void

public struct ProcessPostCaptureJobsRequest: Sendable {
    public let owner: String
    public let progress: PostCaptureProcessingEventHandler

    public init(
        owner: String,
        progress: @escaping PostCaptureProcessingEventHandler = { _ in }
    ) {
        self.owner = owner
        self.progress = progress
    }
}

public struct ProcessPostCaptureJobsResult: Sendable {
    public let processedJobCount: Int
    public let durableStateChanged: Bool
    public let issues: [PostCaptureProcessingIssue]
    /// When to look again at work host pressure left unclaimed.
    public let heldUntil: Date?

    public init(
        processedJobCount: Int,
        durableStateChanged: Bool,
        issues: [PostCaptureProcessingIssue],
        heldUntil: Date? = nil
    ) {
        self.processedJobCount = processedJobCount
        self.durableStateChanged = durableStateChanged
        self.issues = issues
        self.heldUntil = heldUntil
    }
}
