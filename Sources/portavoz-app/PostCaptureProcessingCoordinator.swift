import ApplicationKit
import DiarizationKit
import Foundation
import IntelligenceKit
import ModelStoreKit
import OSLog
import PortavozCore
import StorageKit

/// Owns one process-level drain plus one future retry wake. Producers may
/// kick repeatedly; due work is drained serially and SQLite is never polled.
@MainActor
final class PostCaptureProcessingSupervisor {
    private weak var backgroundWork: BackgroundWorkCenterModel?
    private var drainTask: Task<Void, Never>?
    private var wakeTask: Task<Void, Never>?
    private var rerunRequested = false
    private var kickGeneration = 0
    private var failedClaims = 0
    private let owner = "post-capture-\(UUID().uuidString.lowercased())"

    init(backgroundWork: BackgroundWorkCenterModel? = nil) {
        self.backgroundWork = backgroundWork
    }

    func kick(services: AppServices) {
        kickGeneration += 1
        wakeTask?.cancel()
        wakeTask = nil
        guard drainTask == nil else {
            rerunRequested = true
            return
        }

        rerunRequested = false
        drainTask = Task { @MainActor [weak self, weak services] in
            guard let self, let services else { return }
            let telemetry = PostCaptureProcessingTelemetry(services: services)
            let result = await services.processPostCaptureJobs.execute(.init(
                owner: owner
            ) { event in
                await telemetry.receive(event)
            })
            for issue in result.issues {
                PostCaptureProcessingCoordinator.log(issue)
            }
            await self.finishedDrain(
                result: result,
                token: telemetry.workToken,
                services: services)
        }
    }

    private func finishedDrain(
        result: ProcessPostCaptureJobsResult,
        token: BackgroundWorkRunToken?,
        services: AppServices
    ) async {
        drainTask = nil
        if result.durableStateChanged, result.processedJobCount > 0 {
            Task { @MainActor [weak services] in
                guard let services else { return }
                await services.markdownVaultAutoSync.syncRecentCompletedMeetings()
                services.audioStorageMaintenance.scheduleSweep()
            }
        }
        let claimFailed = result.issues.contains { $0.stage == .claim }
        failedClaims = claimFailed ? failedClaims + 1 : 0
        if rerunRequested {
            rerunRequested = false
            backgroundWork?.finishProcessingDrain(
                token,
                result: result,
                retryAt: nil)
            kick(services: services)
            return
        }

        if claimFailed {
            let next = ProcessingWakeSchedule.retryDate(afterConsecutiveFailures: failedClaims, at: Date())
            backgroundWork?.finishProcessingDrain(token, result: result, retryAt: next)
            scheduleWake(at: next, services: services)
            return
        }

        let generation = kickGeneration
        do {
            let next = try await services.processPostCaptureJobs.nextScheduledDate(
                heldUntil: result.heldUntil)
            guard generation == kickGeneration, drainTask == nil else { return }
            backgroundWork?.finishProcessingDrain(
                token,
                result: result,
                retryAt: next)
            if let next {
                scheduleWake(at: next, services: services)
            }
        } catch {
            guard generation == kickGeneration, drainTask == nil else { return }
            backgroundWork?.finishProcessingDrain(
                token,
                result: result,
                retryAt: nil,
                schedulingFailed: true)
            PostCaptureProcessingCoordinator.logSchedulingFailure(error)
        }
    }

    private func scheduleWake(at date: Date, services: AppServices) {
        let delay = max(0, date.timeIntervalSinceNow)
        wakeTask = Task { @MainActor [weak self, weak services] in
            do {
                try await Task.sleep(for: .seconds(delay))
            } catch {
                return
            }
            guard !Task.isCancelled, let self, let services else { return }
            self.wakeTask = nil
            self.kick(services: services)
        }
    }
}

/// Process composition, test-fixture admission, and content-free telemetry for
/// the ApplicationKit durable workflow.
@MainActor
enum PostCaptureProcessingCoordinator {
    private static let logger = Logger(
        subsystem: "app.portavoz.mac", category: "post-capture-processing")

    static func resumeAfterRecovery(services: AppServices) async {
        do {
            if try await seedFixtureIfRequested(services: services) {
                services.requestSearchReconciliation()
            }
        } catch {
            logger.error("Could not prepare processing fixture: \(error.localizedDescription)")
        }
        services.postCaptureProcessing.kick(services: services)
    }

    static func log(_ issue: PostCaptureProcessingIssue) {
        switch issue.stage {
        case .claim:
            logger.error("Could not claim processing work: \(issue.message)")
        case .failurePreservation(let kind):
            logger.error(
                "Could not preserve \(kind.rawValue, privacy: .public) job: \(issue.message)")
        }
    }

    static func logSchedulingFailure(_ error: Error) {
        logger.error("Could not schedule processing wake: \(error.localizedDescription)")
    }

    static func logPostMeetingActionFailure(_ error: Error) {
        logger.error("Could not prepare post-meeting Shortcut: \(error.localizedDescription)")
    }

    private static func seedFixtureIfRequested(
        services: AppServices
    ) async throws -> Bool {
        let arguments = ProcessInfo.processInfo.arguments
        guard arguments.contains("-seed-processing") else { return false }
        guard arguments.contains("-use-temp-store") else {
            throw FixtureError.requiresTemporaryStore
        }
        guard try await services.store.meetings().isEmpty else { return false }

        let meetingID = MeetingID(rawValue: UUID(
            uuidString: "51515151-5151-5151-5151-515151515151")!)
        let meeting = Meeting(
            id: meetingID,
            title: "Durable processing recovery",
            startedAt: Date(timeIntervalSince1970: 1_783_699_200),
            endedAt: Date(timeIntervalSince1970: 1_783_699_260),
            language: "es",
            lifecycleState: .captured)
        let provisional = TranscriptSegment(
            id: UUID(uuidString: "61616161-6161-6161-6161-616161616161")!,
            meetingID: meetingID,
            channel: .microphone,
            text: "El procesamiento durable conserva este texto.",
            language: "es",
            startTime: 0,
            endTime: 4,
            confidence: 0.95,
            isFinal: true)
        let attribution = SpeakerAttributor.attribute(
            segments: [provisional], turns: [], meetingID: meetingID)

        try await services.store.save(meeting)
        try await services.store.save(attribution.speakers)
        try await services.store.save(attribution.segments)
        let request = try StopRecordingJobFactory.initialDiarizationRequest(
            meeting: meeting,
            segments: attribution.segments,
            assets: [],
            voiceprint: nil)
        _ = try await services.store.enqueueProcessingJobs(
            for: meetingID, requests: [request])
        return true
    }
}

@MainActor
private final class PostCaptureProcessingTelemetry {
    private static let signposter = OSSignposter(
        subsystem: "app.portavoz.mac", category: .pointsOfInterest)
    private weak var services: AppServices?
    private var interval: OSSignpostIntervalState?
    private(set) var workToken: BackgroundWorkRunToken?

    init(services: AppServices) {
        self.services = services
    }

    func receive(_ event: PostCaptureProcessingEvent) {
        switch event {
        case .started(let kind, let attempt):
            workToken = services?.backgroundWork.begin(
                .processing,
                stage: .processing(kind),
                attempt: attempt)
            interval = Self.signposter.beginInterval(
                "Durable processing",
                "kind=\(kind.rawValue, privacy: .public) attempt=\(attempt, privacy: .public)")
        case .finished(let kind, let attempt, let outcome, let changed):
            if let workToken {
                services?.backgroundWork.finishProcessingJob(
                    workToken,
                    kind: kind,
                    attempt: attempt,
                    outcome: outcome)
            }
            if let interval {
                Self.signposter.endInterval(
                    "Durable processing",
                    interval,
                    "outcome=\(outcome.rawValue, privacy: .public)")
                self.interval = nil
            }
            if changed { services?.requestSearchReconciliation() }
        }
    }
}

@MainActor
extension AppServices {
    var processPostCaptureJobs: ProcessPostCaptureJobs {
        ProcessPostCaptureJobs(
            store: store,
            capabilities: AppPostCaptureProcessingCapabilities(services: self),
            translation: TranscriptTranslationWorker(store: store, translator: meetingTranslator),
            naming: postCaptureSpeakerNaming,
            onSummaryFailure: Self.logSummaryFailure,
            diagnostics: AppTranscriptProcessingDiagnostics())
    }

    /// Disposable launches never reach Apple's translator.
    private var meetingTranslator: any TextTranslating {
        guard usesTemporaryMeetingStore else { return AppleTextTranslator() }
        let arguments = ProcessInfo.processInfo.arguments
        return MeetingTranslationFixture(
            isMissing: arguments.contains("-seed-meeting-translation-missing"),
            unsupportedTarget: arguments.contains("-seed-meeting-translation-unsupported") ? "en" : nil)
    }

    func kickPostCaptureProcessing() {
        postCaptureProcessing.kick(services: self)
    }

    func processingPostCaptureSummaryProviderSelection() async -> PostCaptureSummaryProviderSelection? {
        let arguments = ProcessInfo.processInfo.arguments
        if arguments.contains("-seed-processing") || arguments.contains("-simulate-clean-capture"),
           arguments.contains("-use-temp-store") {
            return PostCaptureSummaryProviderSelection(
                provider: ProcessingFixtureSummaryProvider(),
                providerID: ProcessingFixtureSummaryProvider.providerID,
                modelID: "fixture-summary",
                modelRevision: "1")
        }

        switch summaryEngine {
        case .ollama:
            guard let model = ollamaModel else { return nil }
            return PostCaptureSummaryProviderSelection(
                provider: OllamaService.summaryProvider(
                    model: model,
                    gateway: dataEgressGateway,
                    consentSource: .summaryEngineSettings),
                providerID: OllamaService.providerID(model: model),
                modelID: model,
                modelRevision: nil)
        case .mlx:
            guard let model = await installedMLXSummaryModel() else { return nil }
            let descriptor = model.descriptor
            return PostCaptureSummaryProviderSelection(
                provider: makeMLXSummaryProvider(
                    modelDirectory: model.directory,
                    modelID: descriptor.id,
                    priority: .background,
                    workloadClass: .postCapture,
                    retriesLater: true),
                providerID: MLXSummaryProvider.providerID(modelID: descriptor.id),
                modelID: descriptor.id,
                modelRevision: descriptor.revision)
        case .appleOnDevice:
            break
        }

        #if canImport(FoundationModels)
        if #available(macOS 26.0, *), foundationModelsCapability.isAvailable {
            return PostCaptureSummaryProviderSelection(
                provider: FoundationModelSummaryProvider(),
                providerID: FoundationModelSummaryProvider.providerID,
                modelID: "system-language-model",
                modelRevision: nil)
        }
        #endif
        return nil
    }
}

private struct ProcessingFixtureSummaryProvider: SummaryProvider {
    static let providerID = "uitest-summary"

    func summarize(_ request: SummaryRequest) async throws -> SummaryDraft {
        SummaryDraft(
            meetingID: request.meetingID,
            recipeID: request.recipe.id,
            language: request.targetLanguage,
            markdown: """
                Durable processing finished.

                ## Result
                - The original transcript survived the resumed worker.
                """,
            actionItems: [],
            fingerprint: SummaryFingerprint.compute(
                request: request, providerID: Self.providerID))
    }
}

private enum FixtureError: LocalizedError {
    case requiresTemporaryStore

    var errorDescription: String? {
        "The processing fixture requires -use-temp-store."
    }
}
