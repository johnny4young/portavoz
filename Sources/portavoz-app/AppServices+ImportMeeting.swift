import ApplicationKit
import DiarizationKit
import Foundation
import IntelligenceKit
import ModelStoreKit
import PortavozCore
import TranscriptionKit

extension AppServices: AudioImportQueueClient {
    func observeAudioImports(offset: Int) -> AsyncThrowingStream<AudioImportQueuePage, Error> {
        store.observeAudioImportQueue(offset: offset)
    }

    func admitAudioImports(_ urls: [URL]) async throws {
        guard !urls.isEmpty, urls.count <= 1_000 else { throw AudioImportQueueError.selectionLimit }
        let preferences = audioImportPreferences
        let files = audioImportFiles
        var inputs: [AudioImportRequest] = []
        for url in urls {
            try Task.checkCancellation()
            let input: AudioImportRequest
            do {
                input = try await files.prepareSelection(
                    // Released library contract: imported meetings stay recognizable by title.
                    url, meetingID: MeetingID(), title: "Imported · " + url.deletingPathExtension().lastPathComponent,
                    preferences: preferences)
            } catch is AudioImportFileError {
                // The adapter enum has no user copy; nothing was admitted or changed.
                throw AudioImportQueueError.storage
            }
            guard AudioImportFormats.admits(input.fileExtension) else { throw AudioImportQueueError.unsupportedFormat }
            inputs.append(input)
        }
        _ = try await store.enqueueAudioImports(inputs)
    }

    func makeAudioImportWorker() -> ProcessAudioImports {
        let fixture = audioImportUITestFixture
        let summaries: any ImportMeetingSummaryProviderResolver = fixture
            ?? AppImportMeetingSummaryProviderResolver(resolver: summaryProviderResolver)
        return ProcessAudioImports(
            store: store,
            files: audioImportFiles,
            makeProcessor: { [weak self] in
                if let fixture { return fixture }
                return await AppImportMeetingProcessor(services: self)
            },
            summaries: summaries,
            now: { Date().addingTimeInterval(fixture?.clockOffset ?? 0) },
            onSummaryFailure: Self.logSummaryFailure,
            diagnostics: AppTranscriptProcessingDiagnostics())
    }

    func nextAudioImportWake() async throws -> Date? {
        try await store.nextScheduledProcessingDate(kinds: [.audioImport])
    }

    func cancelAudioImport(_ id: MeetingID) async throws {
        try await audioImportUITestFixture?.beforeCancellation()
        _ = try await store.cancelAudioImport(for: id)
    }
    func retryAudioImport(_ id: MeetingID) async throws { _ = try await store.retryAudioImport(for: id) }
    func audioImportWorkFinished() { requestSearchReconciliation() }
    func audioImportCompleted(_ id: MeetingID) { requestSearchReconciliation() }

    private var audioImportPreferences: ImportMeetingPreferencesSnapshot {
        let localeLanguage = AppLanguage.current.locale.language.languageCode?.identifier
        return ImportMeetingPreferencesSnapshot(
            transcriptLanguage: MeetingLanguagePreferences.transcript(),
            summaryLanguage: MeetingLanguagePreferences.summary(),
            summaryFallbackLanguage: LanguageCode(localeLanguage) ?? .english,
            vocabulary: LearnedVocabularyStore.mergedVocabulary(),
            glossaryEntries: LearnedVocabularyStore.loadGlossaryEntries())
    }
}

@MainActor
private final class AppImportMeetingProcessor: ImportMeetingProcessor {
    private weak var services: AppServices?
    private var whisperRuntime: AppServices.WhisperRuntimeLease?
    private var speechDetector: SileroSpeechRegionDetector?
    private var diarizationRuntime: AppServices.DiarizationRuntimeLease?
    private var diarizer: PyannoteDiarizer?

    init(services: AppServices?) {
        self.services = services
    }

    func prepareTranscriber(
        progress: @escaping ImportMeetingProgressHandler
    ) async throws {
        guard let services else { throw AppImportMeetingError.servicesUnavailable }
        if whisperRuntime != nil { return }
        let descriptor = AppServices.preferredWhisperDescriptor()
        let modelName = AppServices.qualityDisplayName(for: descriptor)
        if descriptor.id != ModelCatalog.cohereTranscribe2.id {
            speechDetector = await services.batchSpeechDetector()
        }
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

    func prepareDiarizer() async throws {
        guard let services else { throw AppImportMeetingError.servicesUnavailable }
        if diarizationRuntime != nil { return }
        let runtime = try await services.acquireDiarizationRuntime()
        let voiceprint = await services.currentDiarizationVoiceprint()
        diarizer = services.makeDiarizer(
            from: runtime,
            voiceprint: voiceprint)
        diarizationRuntime = runtime
    }

    func transcribe(
        audio: ImportedMeetingAudio,
        meetingID: MeetingID,
        languageHint: String?,
        vocabulary: [String]
    ) async throws -> FileTranscription {
        guard let services, let engine = whisperRuntime?.engine else {
            throw AppImportMeetingError.transcriberUnavailable
        }
        let hints = TranscriptionHints(
            language: languageHint,
            vocabulary: vocabulary,
            meetingID: meetingID)
        let corrections = LearnedVocabularyStore.load()
        let result = try await services.workloadTelemetry.measure(
            ResourceWorkloadDescriptor(
                workloadClass: .userInitiated,
                kind: .qualityTranscription,
                operation: .execute)
        ) {
            switch engine {
            case .whisper(let whisper):
                try await whisper.transcribeFile(
                    at: audio.fileURL,
                    hints: hints,
                    channel: .system,
                    speechDetector: speechDetector)
            case .cohereTranscribe2(let cohere):
                try await cohere.transcribeFile(
                    at: audio.fileURL,
                    hints: hints,
                    channel: .system)
            }
        }
        let glossary = LearnedVocabularyStore.loadGlossaryEntries()
        return await result.applyingLearnedCorrections(corrections, glossary: glossary)
    }

    func diarize(audio: ImportedMeetingAudio) async throws -> [SpeakerTurn] {
        guard let services, let diarizer else {
            throw AppImportMeetingError.diarizerUnavailable
        }
        return try await services.workloadTelemetry.measure(
            ResourceWorkloadDescriptor(
                workloadClass: .userInitiated,
                kind: .speakerDiarization,
                operation: .execute)
        ) {
            try await diarizer.diarizeFile(at: audio.fileURL)
        }
    }

    func scheduleIdleRelease() {
        if let whisperRuntime {
            _ = services?.finishWhisperRuntime(whisperRuntime)
            self.whisperRuntime = nil
        }
        if let diarizationRuntime {
            _ = services?.finishDiarizationRuntime(diarizationRuntime)
            self.diarizationRuntime = nil
            diarizer = nil
        }
        services?.scheduleWhisperRelease()
        services?.scheduleRecordingEnginesRelease()
    }
}

private struct AppImportMeetingSummaryProviderResolver:
    ImportMeetingSummaryProviderResolver {
    let resolver: AppSummaryRegenerationProviderResolver

    func resolveImportMeetingSummaryProvider() async
        -> ImportMeetingSummaryProviderResolution {
        switch await resolver.yieldingToCapture.resolve(override: nil) {
        case .available(let provider):
            return .available(AppImportMeetingSummaryProvider(provider: provider))
        case .unavailable:
            return .unavailable
        }
    }
}

private struct AppImportMeetingSummaryProvider: ImportMeetingSummaryProvider {
    let provider: any SummaryRegenerationProvider

    var providerID: String { provider.providerID }
    var modelID: String { provider.modelID }
    var modelRevision: String? { provider.modelRevision }

    func summarize(_ request: SummaryRequest) async throws -> SummaryDraft {
        try await provider.summarize(request)
    }
}

private enum AppImportMeetingError: Error {
    case servicesUnavailable
    case transcriberUnavailable
    case diarizerUnavailable
}
