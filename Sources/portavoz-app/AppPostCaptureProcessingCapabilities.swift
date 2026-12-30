import ApplicationKit
import DiarizationKit
import Foundation
import IntegrationsKit
import PortavozCore
import StorageKit
import TranscriptionKit

/// Concrete model, filesystem, preference, and automation adapter for the
/// application-owned durable post-capture workflow.
@MainActor
final class AppPostCaptureProcessingCapabilities:
    PostCaptureAudioProcessing,
    PostCaptureSummaryConfiguration,
    PostCaptureCompletionActions {
    private weak var services: AppServices?

    init(services: AppServices) {
        self.services = services
    }

    func transcribePostCaptureAudio(
        _ asset: AudioAsset,
        channel: AudioChannel,
        hints: TranscriptionHints
    ) async throws -> FileTranscription {
        guard let services else { throw CancellationError() }
        let url = services.recordingsLocation.resolve(asset.relativePath)
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw PostCaptureProcessingCapabilityError.audioUnavailable
        }
        let runtime = try await services.acquireLiveSpeechRuntime(
            workloadClass: .postCapture)
        defer { _ = services.finishLiveSpeechRuntime(runtime) }
        return try await services.transcriptionScheduler.batch {
            try await runtime.engine.transcribeFile(
                at: url,
                hints: hints,
                channel: channel)
        }
    }

    func normalizePostCaptureSegments(_ segments: [TranscriptSegment]) async -> [TranscriptSegment] {
        guard !segments.isEmpty else { return segments }
        let corrections = LearnedVocabularyStore.load()
        let glossary = LearnedVocabularyStore.loadGlossaryEntries()
        return await VocabularyNormalizer.applyAsync(
            glossary: glossary,
            corrections: corrections,
            to: segments)
    }

    func currentPostCaptureVoiceprint() async -> Voiceprint? {
        guard !Self.isSafeProcessingFixture, let services else { return nil }
        let store = services.voiceprintStore
        return await Task.detached(priority: .utility) {
            try? store.load()
        }.value
    }

    func diarizePostCaptureAudio(
        _ asset: AudioAsset,
        voiceprint: Voiceprint?
    ) async throws -> [SpeakerTurn] {
        guard let services else { throw CancellationError() }
        let url = services.recordingsLocation.resolve(asset.relativePath)
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw PostCaptureProcessingCapabilityError.audioUnavailable
        }

        // Attribution remains degradable: unavailable model preparation or
        // inference yields an unattributed system channel, but missing durable
        // audio remains a workflow failure.
        let runtime: AppServices.DiarizationRuntimeLease? = try await Self.degradingModelFailure(to: nil) {
            try await services.acquireDiarizationRuntime(workloadClass: .postCapture)
        }
        guard let runtime else { return [] }
        defer {
            _ = services.finishDiarizationRuntime(runtime)
        }
        let diarizer = services.makeDiarizer(
            from: runtime,
            voiceprint: voiceprint)
        return try await Self.degradingModelFailure(to: []) {
            try await services.workloadTelemetry.measure(
                ResourceWorkloadDescriptor(
                    workloadClass: .postCapture,
                    kind: .speakerDiarization,
                    operation: .execute)
            ) {
                try await diarizer.diarizeFile(at: url)
            }
        }
    }

    /// A cancelled pass committed as "no speakers" would lose attribution for
    /// good, so cancellation always propagates and only model failures degrade.
    static func degradingModelFailure<Value>(
        to fallback: Value,
        _ operation: () async throws -> Value
    ) async throws -> Value {
        do {
            return try await operation()
        } catch {
            if error is CancellationError || Task.isCancelled { throw CancellationError() }
            return fallback
        }
    }

    func postCaptureMicrophoneEchoProfile(
        microphone: AudioAsset,
        system: AudioAsset
    ) async -> MicrophoneEchoProfile? {
        guard let services else { return nil }
        return await AppServices.measureMicrophoneEcho(
            microphone: services.recordingsLocation.resolve(microphone.relativePath),
            system: services.recordingsLocation.resolve(system.relativePath))
    }

    func postCaptureSummaryProvider() async -> PostCaptureSummaryProviderSelection? {
        await services?.processingPostCaptureSummaryProviderSelection()
    }

    func postCaptureSummaryPreferences(
        spokenLanguage: String?
    ) -> PostCaptureSummaryPreferences {
        PostCaptureSummaryPreferences(
            outputLanguage: MeetingLanguagePreferences.resolvedSummaryLanguage(
                spokenLanguage: spokenLanguage).identifier,
            vocabulary: LearnedVocabularyStore.mergedVocabulary(),
            glossaryEntries: LearnedVocabularyStore.loadGlossaryEntries(),
            detail: SummaryDetailPreference.current())
    }

    func postCaptureSummaryRecipe(id: String) -> Recipe? {
        CustomRecipeStore.byID(id)
    }

    func hasPostMeetingAction() async -> Bool {
        !ProcessInfo.processInfo.arguments.contains("-use-temp-store") && PostMeetingShortcut.configuredName != nil
    }

    func runPostMeetingAction(for meetingID: MeetingID) async {
        guard let services else { return }
        do {
            guard let markdown = try await Self.postMeetingMarkdown(for: meetingID, store: services.store)
            else { return }
            PostMeetingShortcut.runIfConfigured(markdown: markdown)
        } catch {
            PostCaptureProcessingCoordinator.logPostMeetingActionFailure(error)
        }
    }

    /// The transcript with the corrections the summary beside it was written from.
    static func postMeetingMarkdown(for meetingID: MeetingID, store: MeetingStore) async throws -> String? {
        guard let detail = try await QueryMeetingLibrary.local(store: store).detail(meetingID)?.asSummarized()
        else { return nil }
        return MeetingExporter.markdown(
            meeting: detail.meeting,
            speakers: detail.activeSpeakers,
            segments: try detail.transcriptGenerationMaterial().segments,
            summary: detail.summary,
            actionItemOwners: detail.speakers)
    }

    func schedulePostCaptureIdleRelease() {
        services?.scheduleRecordingEnginesRelease()
    }

    private static var isSafeProcessingFixture: Bool {
        let arguments = ProcessInfo.processInfo.arguments
        return arguments.contains("-seed-processing")
            && arguments.contains("-use-temp-store")
    }
}
