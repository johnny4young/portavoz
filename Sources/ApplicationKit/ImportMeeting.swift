import DiarizationKit
import Foundation
import PortavozCore
import StorageKit
import TranscriptionKit

/// Copied audio owned temporarily by the import workflow.
public struct ImportedMeetingAudio: Equatable, Sendable {
    public let fileURL: URL
    public let relativeDirectory: String

    public init(fileURL: URL, relativeDirectory: String) {
        self.fileURL = fileURL
        self.relativeDirectory = relativeDirectory
    }
}

/// Filesystem capability for copying and rolling back imported audio.
public protocol ImportMeetingAudioFiles: Sendable {
    func copySystemAudio(from source: URL, meetingID: MeetingID) async throws
        -> ImportedMeetingAudio
    func discardImportedAudio(_ audio: ImportedMeetingAudio) async throws
}

public typealias ImportMeetingPreferencesSnapshot = PortavozCore.ImportMeetingPreferencesSnapshot

public protocol ImportMeetingPreferences: Sendable {
    func importMeetingPreferences() async -> ImportMeetingPreferencesSnapshot
}

/// Stable phases that presentation maps to localized copy.
public enum ImportMeetingProgress: Equatable, Sendable {
    case preparingModels
    case preparingWhisper(
        size: String,
        percent: Int,
        isDownloading: Bool = true,
        modelName: String = "Whisper")
    case transcribing
    case identifyingSpeakers
}

public typealias ImportMeetingProgressHandler =
    @Sendable (ImportMeetingProgress) async -> Void

/// Model capability used by audio import without exposing shared engine state.
public protocol ImportMeetingProcessor: Sendable {
    func prepareTranscriber(progress: @escaping ImportMeetingProgressHandler) async throws
    func prepareDiarizer() async throws
    func transcribe(
        audio: ImportedMeetingAudio,
        meetingID: MeetingID,
        languageHint: String?,
        vocabulary: [String]
    ) async throws -> FileTranscription
    func diarize(audio: ImportedMeetingAudio) async throws -> [SpeakerTurn]
    func scheduleIdleRelease() async
}

/// Plans the durable summary an accepted import is owed, from what its worker
/// will read. Empty when no summary can be written.
public protocol ImportSummaryPlanning: Sendable {
    func importedSummaryJobs(
        meeting: Meeting,
        speakers: [Speaker],
        segments: [TranscriptSegment],
        transcriptRevision: Int
    ) async throws -> [ProcessingJobRequest]
}

/// Persistence boundary: the meeting, its cast and transcript, and any summary
/// work it is owed become durable together.
public protocol ImportMeetingStore: Sendable {
    func installImportedMeeting(
        _ meeting: Meeting,
        speakers: [Speaker],
        segments: [TranscriptSegment]
    ) async throws
}

extension MeetingStore: ImportMeetingStore {
    public func installImportedMeeting(
        _ meeting: Meeting,
        speakers: [Speaker],
        segments: [TranscriptSegment]
    ) async throws {
        try await saveImportedMeeting(meeting, speakers: speakers, segments: segments)
    }
}

public struct ImportMeetingRequest: Sendable {
    public let sourceURL: URL
    public let title: String
    public let recordedAt: Date?
    public let progress: ImportMeetingProgressHandler

    public init(
        sourceURL: URL,
        title: String,
        recordedAt: Date? = nil,
        progress: @escaping ImportMeetingProgressHandler = { _ in }
    ) {
        self.sourceURL = sourceURL
        self.title = title
        self.recordedAt = recordedAt
        self.progress = progress
    }
}

/// Imports one external recording with required recognition, optional speaker
/// attribution and joined release. Its summary is separate durable work.
/// Copied audio is staged until the meeting, cast, and transcript commit.
public struct ImportMeeting: ApplicationUseCase {
    private let audioFiles: any ImportMeetingAudioFiles
    private let preferences: any ImportMeetingPreferences
    private let processor: any ImportMeetingProcessor
    private let store: any ImportMeetingStore
    private let makeMeetingID: @Sendable () -> MeetingID
    private let now: @Sendable () -> Date
    private let diagnostics: any TranscriptProcessingDiagnostics

    public init(
        audioFiles: any ImportMeetingAudioFiles,
        preferences: any ImportMeetingPreferences,
        processor: any ImportMeetingProcessor,
        store: any ImportMeetingStore,
        makeMeetingID: @escaping @Sendable () -> MeetingID = { MeetingID() },
        now: @escaping @Sendable () -> Date = { Date() },
        diagnostics: any TranscriptProcessingDiagnostics = InertTranscriptProcessingDiagnostics()
    ) {
        self.audioFiles = audioFiles
        self.preferences = preferences
        self.processor = processor
        self.store = store
        self.makeMeetingID = makeMeetingID
        self.now = now
        self.diagnostics = diagnostics
    }

    public func execute(_ request: ImportMeetingRequest) async throws -> MeetingID {
        let meetingID = makeMeetingID()
        let sampledPreferences = await preferences.importMeetingPreferences()
        let audio = try await audioFiles.copySystemAudio(
            from: request.sourceURL,
            meetingID: meetingID)

        do {
            await request.progress(.preparingModels)
            try await processor.prepareTranscriber(progress: request.progress)
            do {
                let content = try await importedContent(
                    meetingID: meetingID,
                    audio: audio,
                    preferences: sampledPreferences,
                    progress: request.progress)
                // A file's modification date marks when its recording ended.
                let startedAt: Date = if let recordedAt = request.recordedAt,
                    recordedAt.timeIntervalSince1970.isFinite {
                    recordedAt.addingTimeInterval(-content.audioDuration)
                } else {
                    now()
                }
                let meeting = Meeting(
                    id: meetingID,
                    title: request.title,
                    startedAt: startedAt,
                    endedAt: startedAt.addingTimeInterval(content.audioDuration),
                    language: content.spokenLanguage,
                    audioDirectory: audio.relativeDirectory)
                try await store.installImportedMeeting(
                    meeting,
                    speakers: content.speakers,
                    segments: content.segments)
                await processor.scheduleIdleRelease()
                return meetingID
            } catch {
                await processor.scheduleIdleRelease()
                throw error
            }
        } catch {
            try? await audioFiles.discardImportedAudio(audio)
            throw error
        }
    }

    private func importedContent(
        meetingID: MeetingID,
        audio: ImportedMeetingAudio,
        preferences: ImportMeetingPreferencesSnapshot,
        progress: ImportMeetingProgressHandler
    ) async throws -> ImportedMeetingContent {
        await progress(.transcribing)
        let transcription = try await processor.transcribe(
            audio: audio,
            meetingID: meetingID,
            languageHint: preferences.transcriptLanguage.languageHint,
            vocabulary: preferences.vocabulary)
        await progress(.identifyingSpeakers)
        let turns: [SpeakerTurn]
        do {
            try Task.checkCancellation()
            try await processor.prepareDiarizer()
            try Task.checkCancellation()
            turns = try await processor.diarize(audio: audio)
        } catch {
            // Optional capability failure preserves the recognized words, but
            // cancellation is not permission to publish an unattributed result.
            try Task.checkCancellation()
            if error is CancellationError { throw error }
            turns = []
        }
        try Task.checkCancellation()
        let attribution = SpeakerAttributor.attribute(
            segments: transcription.segments.sorted { $0.startTime < $1.startTime },
            turns: turns,
            meetingID: meetingID)
        diagnostics.recordSpeakerAttribution(
            workflow: .importMeeting,
            metrics: attribution.metrics)
        return ImportedMeetingContent(
            audioDuration: transcription.audioDuration,
            segments: attribution.segments,
            speakers: attribution.speakers,
            spokenLanguage: SpokenLanguageDetector.homogeneousLanguage(
                in: attribution.segments))
    }
}

private struct ImportedMeetingContent: Sendable {
    let audioDuration: TimeInterval
    let segments: [TranscriptSegment]
    let speakers: [Speaker]
    let spokenLanguage: String?
}
