import ApplicationKit
import AudioCaptureKit
import DiarizationKit
import Foundation
import IntelligenceKit
import ModelStoreKit
import PlatformKit
import PortavozCore
import StorageKit
import TranscriptionKit

extension AppServices {
    /// Refine draft/apply workflows composed from the shared local engines and
    /// private platform adapters.
    var refineMeeting: RefineMeetingUseCases {
        RefineMeetingUseCases(
            audioFiles: AppRefineMeetingAudioFiles(
                store: store,
                location: recordingsLocation),
            preferences: AppRefineMeetingPreferences(
                snapshot: RefineMeetingPreferencesSnapshot(
                    transcriptLanguage: MeetingLanguagePreferences.transcript(),
                    vocabulary: LearnedVocabularyStore.mergedVocabulary())),
            processor: AppRefineMeetingProcessor(services: self),
            store: store,
            reader: store,
            companion: AppRefineMeetingCompanion(services: self),
            naming: postCaptureSpeakerNaming,
            diagnostics: AppTranscriptProcessingDiagnostics())
    }
}

struct AppRefineMeetingAudioFiles: RefineMeetingAudioFiles {
    let store: MeetingStore
    let location: RecordingsLocation

    func resolveRefineAudio(
        _ relativeDirectory: String,
        meetingID: MeetingID
    ) async throws -> RefineMeetingAudio {
        let assets = (try? await store.audioAssets(for: meetingID)) ?? []
        let base = location.resolve(relativeDirectory)
        return try await Task.detached(priority: .utility) {
            let systemURL = MeetingAudioLayout.channelFile(named: "system", in: base)
            let microphoneURL = MeetingAudioLayout.channelFile(named: "microphone", in: base)
            return RefineMeetingAudio(
                system: try Self.channel(
                    .system,
                    fileURL: systemURL,
                    relativeDirectory: relativeDirectory,
                    assets: assets),
                microphone: try Self.channel(
                    .microphone,
                    fileURL: microphoneURL,
                    relativeDirectory: relativeDirectory,
                    assets: assets))
        }.value
    }

    func resolveExternalRefineAudio(
        _ fileURL: URL,
        meetingID: MeetingID
    ) async throws -> RefineMeetingAudio {
        _ = meetingID
        return try await Task.detached(priority: .utility) {
            RefineMeetingAudio(
                system: RefineMeetingAudioChannel(
                    fileURL: fileURL,
                    isSilent: AudioSilence.fileIsSilent(at: fileURL),
                    contentFingerprint: try FileContentDigest.sha256(of: fileURL)),
                microphone: nil)
        }.value
    }

    private static func channel(
        _ channel: AudioChannel,
        fileURL: URL?,
        relativeDirectory: String,
        assets: [AudioAsset]
    ) throws -> RefineMeetingAudioChannel? {
        guard let fileURL else { return nil }
        let relativePath = "\(relativeDirectory)/\(fileURL.lastPathComponent)"
        let asset = assets.last {
            $0.channel == channel
                && ($0.role == .compressed || $0.role == .capture)
                && $0.deletedAt == nil
                && $0.supersededAt == nil
                && $0.relativePath == relativePath
        }
        let contentFingerprint = try trustedChecksum(asset, fileURL: fileURL)
            ?? FileContentDigest.sha256(of: fileURL)
        return RefineMeetingAudioChannel(
            fileURL: fileURL,
            isSilent: AudioSilence.fileIsSilent(at: fileURL),
            contentFingerprint: contentFingerprint)
    }

    private static func trustedChecksum(
        _ asset: AudioAsset?,
        fileURL: URL
    ) throws -> String? {
        guard let asset,
              let sha256 = asset.sha256,
              !sha256.isEmpty,
              let expectedBytes = asset.byteCount
        else { return nil }
        let values = try fileURL.resourceValues(forKeys: [.fileSizeKey])
        guard values.fileSize.map(Int64.init) == expectedBytes else { return nil }
        return sha256
    }
}

private struct AppRefineMeetingPreferences: RefineMeetingPreferences {
    let snapshot: RefineMeetingPreferencesSnapshot

    func refineMeetingPreferences() -> RefineMeetingPreferencesSnapshot { snapshot }
}

@MainActor
private final class AppRefineMeetingProcessor: RefineMeetingProcessor {
    private weak var services: AppServices?
    private let descriptor: ModelDescriptor
    private var whisperRuntime: AppServices.WhisperRuntimeLease?
    private var speechDetector: SileroSpeechRegionDetector?

    init(services: AppServices) {
        self.services = services
        descriptor = AppServices.preferredWhisperDescriptor()
    }

    func transcriptionProvider() -> RefineMeetingTranscriptionProvider {
        RefineMeetingTranscriptionProvider(
            providerID: AppServices.qualityProviderID(for: descriptor),
            modelID: descriptor.id,
            modelRevision: descriptor.revision,
            displayName: AppServices.qualityDisplayName(for: descriptor))
    }

    func prepare(progress: @escaping RefineMeetingProgressHandler) async throws {
        guard let services else { throw AppRefineMeetingError.servicesUnavailable }
        if whisperRuntime != nil { return }
        if descriptor.id != ModelCatalog.cohereTranscribe2.id {
            speechDetector = await services.batchSpeechDetector()
        }
        let modelName = AppServices.qualityDisplayName(for: descriptor)
        whisperRuntime = try await services.acquireWhisperRuntime(
            descriptor: descriptor,
            progress: { _ in },
            preparationProgress: { size, percent, isDownloading in
                Task {
                    await progress(.preparingWhisper(
                        size: size,
                        percent: percent,
                        isDownloading: isDownloading,
                        modelName: modelName))
                }
            })
    }

    func transcribe(
        fileURL: URL,
        hints: TranscriptionHints,
        channel: AudioChannel
    ) async throws -> FileTranscription {
        try await transcribe(fileURL: fileURL, hints: hints, channel: channel, discontinuities: [])
    }

    func transcribe(
        fileURL: URL,
        hints: TranscriptionHints,
        channel: AudioChannel,
        discontinuities: [Range<TimeInterval>]
    ) async throws -> FileTranscription {
        guard let services, let engine = whisperRuntime?.engine else {
            throw AppRefineMeetingError.transcriberUnavailable
        }
        return try await services.workloadTelemetry.measure(
            ResourceWorkloadDescriptor(
                workloadClass: .userInitiated,
                kind: .qualityTranscription,
                operation: .execute)
        ) {
            switch engine {
            case .whisper(let whisper):
                try await whisper.transcribeFile(
                    at: fileURL,
                    hints: hints,
                    channel: channel,
                    speechDetector: speechDetector,
                    discontinuities: discontinuities)
            case .cohereTranscribe2(let cohere):
                try await cohere.transcribeFile(
                    at: fileURL,
                    hints: hints,
                    channel: channel)
            }
        }
    }

    func normalizeSegments(_ segments: [TranscriptSegment]) async -> [TranscriptSegment] {
        guard !segments.isEmpty else { return segments }
        let corrections = LearnedVocabularyStore.load()
        let glossary = LearnedVocabularyStore.loadGlossaryEntries()
        return await VocabularyNormalizer.applyAsync(
            glossary: glossary,
            corrections: corrections,
            to: segments)
    }

    func diarize(fileURL: URL) async throws -> [SpeakerTurn] {
        guard let services else { throw AppRefineMeetingError.servicesUnavailable }
        let runtime = try await services.acquireDiarizationRuntime()
        defer {
            _ = services.finishDiarizationRuntime(runtime)
        }
        let voiceprint = await services.currentDiarizationVoiceprint()
        let diarizer = services.makeDiarizer(
            from: runtime,
            voiceprint: voiceprint)
        return try await services.workloadTelemetry.measure(
            ResourceWorkloadDescriptor(
                workloadClass: .userInitiated,
                kind: .speakerDiarization,
                operation: .execute)
        ) {
            try await diarizer.diarizeFile(at: fileURL)
        }
    }

    func microphoneEchoProfile(microphone: URL, system: URL) async -> MicrophoneEchoProfile? {
        await AppServices.measureMicrophoneEcho(microphone: microphone, system: system)
    }

    func scheduleIdleRelease() {
        if let whisperRuntime {
            _ = services?.finishWhisperRuntime(whisperRuntime)
            self.whisperRuntime = nil
        }
        services?.scheduleWhisperRelease()
        services?.scheduleRecordingEnginesRelease()
    }
}

@MainActor
private final class AppRefineMeetingCompanion: RefineMeetingCompanion {
    private weak var services: AppServices?

    init(services: AppServices) {
        self.services = services
    }

    func isRefreshAvailable() -> Bool {
        guard FoundationModelsCapability.current().isAvailable else { return false }
        #if canImport(FoundationModels)
        guard #available(macOS 26.0, *) else { return false }
        return UserDefaults.standard.bool(forKey: "companionEnabled")
        #else
        return false
        #endif
    }

    func refresh(
        segments: [TranscriptSegment],
        meetingID: MeetingID,
        transcriptRevision: Int
    ) async -> RefineMeetingCompanionRefresh {
        #if canImport(FoundationModels)
        guard #available(macOS 26.0, *) else {
            return RefineMeetingCompanionRefresh(cards: [], completed: false)
        }
        guard let services else {
            return RefineMeetingCompanionRefresh(cards: [], completed: false)
        }
        let result = await CompanionRefresh.regenerate(
            from: MeetingTranscriptGenerationMaterial(
                segments: segments,
                sourceSegmentIDsByGeneratedID: Dictionary(
                    uniqueKeysWithValues: segments.map { ($0.id, [$0.id]) }),
                baseTranscriptRevision: transcriptRevision,
                correctionRevision: .accepted),
            meetingID: meetingID,
            workflow: .postRefine,
            byok: await services.companionBYOKClient())
        return RefineMeetingCompanionRefresh(
            cards: [],
            artifacts: result.artifacts,
            terminalRuns: result.terminalRuns,
            completed: result.completed)
        #else
        return RefineMeetingCompanionRefresh(cards: [], completed: false)
        #endif
    }
}

private enum AppRefineMeetingError: Error {
    case servicesUnavailable
    case transcriberUnavailable
}
