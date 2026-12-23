import DiarizationKit
import Foundation
import IntelligenceKit
import PortavozCore
import TranscriptionKit
import XCTest

@testable import portavoz_app
@testable import PortavozTestSupport

@MainActor
final class ModelIdleReleaseTests: XCTestCase {
    func testServiceBurstCoalescesDeadlinesAndResidentAcquisitionCancelsOnlySpeech() async throws {
        let clock = ControlledModelIdleClock()
        let scheduler = AppModelIdleReleaseScheduler(sleep: { try await clock.sleep($0) })
        let services = try services(scheduler: scheduler)
        for _ in 0..<500 {
            services.scheduleRecordingEnginesRelease()
            services.scheduleWhisperRelease()
            services.scheduleMLXRelease()
        }
        XCTAssertEqual(scheduler.pendingCount, 3)
        try await eventually { await clock.delays.count == 3 }
        let delays = await clock.delays
        XCTAssertEqual(delays.filter { $0 == .seconds(600) }.count, 1)
        XCTAssertEqual(delays.filter { $0 == .seconds(120) }.count, 2)
        services.modelsState = .failed("synthetic readiness marker")
        XCTAssertNil(try services.acquireResidentLiveSpeechRuntime())
        XCTAssertEqual(scheduler.pendingCount, 2)
        await clock.resumeAll()
        try await eventually { scheduler.pendingCount == 0 }
        guard case .failed = services.modelsState else {
            return XCTFail("cancelled speech deadline must not publish readiness")
        }
    }

    func testReplacedTaskCannotReleaseOrEraseItsSuccessor() async throws {
        let clock = ControlledModelIdleClock()
        let scheduler = AppModelIdleReleaseScheduler(sleep: { try await clock.sleep($0) })
        var releases = 0
        scheduler.schedule(.quality, profile: .balanced) { releases += 100 }
        try await eventually { await clock.delays.count == 1 }
        scheduler.schedule(.quality, profile: .balanced) { releases += 1 }
        try await eventually { await clock.delays.count == 2 }
        await clock.resumeFirst()
        // The fake clock deliberately ignores cancellation. A subsequent actor
        // turn observes the fence rather than relying on cooperative Task.sleep.
        await clock.resumeAll()
        try await eventually { scheduler.pendingCount == 0 }
        XCTAssertEqual(releases, 1)
    }

    func testClockFailureCannotReleaseInEitherProfile() async throws {
        let scheduler = AppModelIdleReleaseScheduler(sleep: { _ in throw ClockFailure.failed })
        var releases = 0
        for profile in AppModelMemoryPreferences.Profile.allCases {
            scheduler.schedule(.recording, profile: profile) { releases += 1 }
            try await eventually { scheduler.pendingCount == 0 }
        }
        XCTAssertEqual(releases, 0)
    }

    func testLightweightKeepsAShortGraceBeforeEachRelease() async throws {
        let clock = ControlledModelIdleClock()
        let scheduler = AppModelIdleReleaseScheduler(sleep: { try await clock.sleep($0) })
        var released: [AppModelIdleReleaseScheduler.Slot] = []
        for slot in AppModelIdleReleaseScheduler.Slot.allCases {
            scheduler.schedule(slot, profile: .lightweight) { released.append(slot) }
        }
        try await eventually { await clock.delays.count == 3 }
        let delays = await clock.delays
        XCTAssertEqual(delays.sorted(), [.seconds(30), .seconds(30), .seconds(60)])
        XCTAssertTrue(released.isEmpty, "a burst inside the grace must reuse hot weights")
        await clock.resumeAll()
        try await eventually { scheduler.pendingCount == 0 }
        XCTAssertEqual(Set(released), Set(AppModelIdleReleaseScheduler.Slot.allCases))
    }

    func testModelWarmUpArmsTheIdleReleaseEvenWhenItStops() async throws {
        let clock = ControlledModelIdleClock()
        let scheduler = AppModelIdleReleaseScheduler(sleep: { try await clock.sleep($0) })
        let services = try services(scheduler: scheduler)
        let warmUp = Task { try await services.loadEnginesIfNeeded() }
        warmUp.cancel()
        _ = try? await warmUp.value
        XCTAssertEqual(scheduler.pendingCount, 1)
        try await eventually { await clock.delays == [.seconds(600)] }
        await clock.resumeAll()
        try await eventually { scheduler.pendingCount == 0 }
    }

    func testProfileChangeRearmsExistingServiceDeadlinesWithoutChangingModelChoice() async throws {
        let defaults = makeIsolatedDefaults().defaults
        defaults.set(false, forKey: "whisperCompact")
        defaults.set("ollama", forKey: "summaryEngine")
        let clock = ControlledModelIdleClock()
        let scheduler = AppModelIdleReleaseScheduler(sleep: { try await clock.sleep($0) })
        let services = try services(defaults: defaults, scheduler: scheduler)
        services.setModelMemoryProfile(.balanced)
        try await eventually { await clock.delays.count == 3 }
        services.modelsState = .failed("synthetic readiness marker")
        services.setModelMemoryProfile(.lightweight)
        try await eventually { await clock.delays.count == 6 }
        let allDelays = await clock.delays
        XCTAssertEqual(allDelays.suffix(3).sorted(), [.seconds(30), .seconds(30), .seconds(60)])
        await clock.resumeAll()
        try await eventually { scheduler.pendingCount == 0 }
        guard case .unknown = services.modelsState else {
            return XCTFail("the real service release must settle unloaded models")
        }
        XCTAssertEqual(services.modelMemoryPreferences.profile, .lightweight)
        XCTAssertEqual(defaults.object(forKey: "whisperCompact") as? Bool, false)
        XCTAssertEqual(defaults.string(forKey: "summaryEngine"), "ollama")
        await clock.resumeAll()
    }

    func testActualProfileActionSurvivesServiceReconstructionWithoutChangingOtherChoices() async throws {
        let isolated = makeIsolatedDefaults()
        let defaults = isolated.defaults
        defaults.set(false, forKey: "whisperCompact")
        defaults.set("ollama", forKey: "summaryEngine")
        for original: Any in ["unknown — inválido", -1, false, "balanced", "lightweight"] {
            for selected in AppModelMemoryPreferences.Profile.allCases {
                defaults.set(original, forKey: AppModelMemoryPreferences.key)
                let owner = try services(defaults: defaults, scheduler: .init(sleep: { _ in
                    throw ClockFailure.failed
                }))
                owner.setModelMemoryProfile(selected)
                let independentDefaults = isolated.reopen()
                let rebuilt = try services(defaults: independentDefaults, scheduler: .init(sleep: { _ in
                    throw ClockFailure.failed
                }))
                XCTAssertEqual(rebuilt.modelMemoryPreferences.profile, selected)
                XCTAssertEqual(independentDefaults.string(forKey: AppModelMemoryPreferences.key), selected.rawValue)
                XCTAssertEqual(independentDefaults.object(forKey: "whisperCompact") as? Bool, false)
                XCTAssertEqual(independentDefaults.string(forKey: "summaryEngine"), "ollama")
            }
        }
    }

    func testLightweightReleaseDoesNotEraseInFlightPreparationState() async throws {
        let scheduler = AppModelIdleReleaseScheduler(sleep: { _ in })
        let services = try services(scheduler: scheduler)
        let ticket = try XCTUnwrap(services.modelResidencyLedger.beginLoad(.liveSpeech))
        let generation = UUID()
        let task = Task<ParakeetEngine, Error> { throw CancellationError() }
        services.liveSpeechRuntimeLoad = .init(generation: generation, ticket: ticket, task: task)
        services.modelsState = .downloading("Synthetic preparation")
        services.setModelMemoryProfile(.lightweight)
        try await eventually { scheduler.pendingCount == 0 }
        XCTAssertEqual(services.liveSpeechRuntimeLoad?.generation, generation)
        guard case .downloading("Synthetic preparation") = services.modelsState else {
            return XCTFail("rejected release must not erase the active preparation status")
        }
        services.liveSpeechRuntimeLoad = nil
        XCTAssertTrue(services.modelResidencyLedger.failLoad(ticket))
    }

    func testLateLoadProgressCannotOverwriteASettledModelsState() async throws {
        let services = try services(scheduler: AppModelIdleReleaseScheduler(sleep: { _ in }))
        let speechTicket = try XCTUnwrap(services.modelResidencyLedger.beginLoad(.liveSpeech))
        let speechLoad = UUID()
        services.liveSpeechRuntimeLoad = .init(
            generation: speechLoad, ticket: speechTicket,
            task: Task<ParakeetEngine, Error> { throw CancellationError() })
        services.reportLiveSpeechLoadProgress(generation: speechLoad, percent: 40)
        XCTAssertEqual(services.modelsState, .downloading("Downloading transcription model… 40%"))
        services.liveSpeechRuntimeLoad = nil
        XCTAssertTrue(services.modelResidencyLedger.failLoad(speechTicket))

        services.modelsState = .ready
        services.reportLiveSpeechLoadProgress(generation: speechLoad, percent: 99)
        XCTAssertEqual(services.modelsState, .ready, "a settled speech load must not report progress")

        let diarizationTicket = try XCTUnwrap(services.modelResidencyLedger.beginLoad(.speakerDiarization))
        let diarizationLoad = UUID()
        services.diarizationRuntimeLoad = .init(
            generation: diarizationLoad, ticket: diarizationTicket,
            task: Task<PyannoteDiarizationRuntime, Error> { throw CancellationError() })
        services.reportDiarizationLoadProgress(generation: diarizationLoad, percent: 10)
        XCTAssertEqual(services.modelsState, .downloading("Downloading diarization model… 10%"))
        services.diarizationRuntimeLoad = nil
        XCTAssertTrue(services.modelResidencyLedger.failLoad(diarizationTicket))

        services.modelsState = .failed("synthetic failure")
        services.reportDiarizationLoadProgress(generation: diarizationLoad, percent: 99)
        XCTAssertEqual(
            services.modelsState, .failed("synthetic failure"),
            "a settled diarization load must not report progress")
    }

    func testMLXAcquisitionWaitsForAnAcceptedReleaseInsteadOfFailing() async throws {
        let services = try services(scheduler: AppModelIdleReleaseScheduler())
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("mlx-release-\(UUID().uuidString)")
        let ticket = try XCTUnwrap(services.modelResidencyLedger.beginLoad(.languageIntelligence))
        XCTAssertTrue(services.modelResidencyLedger.finishLoad(ticket, measuredFootprintBytes: nil))
        services.mlxRuntimeDirectoryKey = directory.standardizedFileURL.resolvingSymlinksInPath().path

        // Main-actor FIFO: the acquire runs while the release awaits the runtime.
        let release = Task { await services.releaseMLXRuntime() }
        let acquire = Task {
            try await services.acquireMLXRuntime(directory: directory, workloadClass: .userInitiated)
        }
        acquire.cancel()
        do {
            _ = try await acquire.value
            XCTFail("a cancelled caller must not load")
        } catch is CancellationError {
        } catch {
            XCTFail("acquisition during an accepted release must wait, not fail: \(error)")
        }
        let released = await release.value
        XCTAssertTrue(released)
        XCTAssertNil(services.mlxRuntimeDirectoryKey)
        XCTAssertEqual(services.modelResidencyLedger.record(for: .languageIntelligence).status, .unloaded)
    }

    func testMLXAcquisitionWaitsForAReleaseAcceptedWhileItLooksUpTheModel() async throws {
        let services = try services(scheduler: AppModelIdleReleaseScheduler())
        let directory = URL(fileURLWithPath: "/installed/compact")
        let lookup = HeldLookup(in: services)
        var refusal: (any Error)?
        let acquire = Task {
            do {
                _ = try await services.acquireMLXRuntime(directory: directory, workloadClass: .userInitiated)
            } catch {
                refusal = error
            }
        }
        await lookup.begins()
        // Another request loaded the same model meanwhile, and its idle release began.
        try makeResident(directory, in: services)
        let ticket = try XCTUnwrap(services.modelResidencyLedger.beginRelease(.languageIntelligence))
        let gate = AsyncStream<Void>.makeStream()
        services.mlxRuntimeRelease = Task { @MainActor in
            for await _ in gate.stream { break }
            services.mlxRuntimeDirectoryKey = nil
            services.mlxRuntimeRelease = nil
            return services.modelResidencyLedger.finishRelease(ticket)
        }
        await lookup.finishes()
        XCTAssertNil(refusal, "a release accepted during the lookup must be waited for")

        acquire.cancel()
        gate.continuation.yield()
        await acquire.value
        XCTAssertTrue(refusal is CancellationError, "a cancelled caller must not load: \(String(describing: refusal))")
        XCTAssertEqual(services.modelResidencyLedger.record(for: .languageIntelligence).status, .unloaded)
    }

    func testAResidentModelAnswersWithoutLookingAtTheDisk() async throws {
        let services = try services(scheduler: AppModelIdleReleaseScheduler())
        let directory = URL(fileURLWithPath: "/resident/compact")
        try makeResident(directory, in: services)
        var lookups = 0
        services.mlxDescriptorLookup = { _, _ in
            lookups += 1
            return nil
        }
        let lease = try await services.acquireMLXRuntime(directory: directory, workloadClass: .liveInteractive)
        XCTAssertEqual(lookups, 0)
        XCTAssertTrue(services.finishMLXRuntime(lease))
    }

    func testARequestForAnotherModelWaitsForTheRunningInference() async throws {
        let services = try services(scheduler: AppModelIdleReleaseScheduler())
        try makeResident(URL(fileURLWithPath: "/resident/large"), in: services)
        let running = try XCTUnwrap(services.modelResidencyLedger.beginUse(.languageIntelligence))
        let lookup = HeldLookup(in: services)
        let acquire = Task {
            try await services.acquireMLXRuntime(
                directory: URL(fileURLWithPath: "/installed/compact"), workloadClass: .postCapture)
        }
        await lookup.begins()
        await lookup.finishes()
        // Admitted and waiting. Refuses the load that follows, so no real model loads here.
        services.resourceCaptureState.update(.active)
        XCTAssertTrue(services.modelResidencyLedger.finishUse(running))
        do {
            _ = try await acquire.value
            XCTFail("nothing can load here")
        } catch {
            XCTAssertEqual(error as? AppResourceGovernorAdmissionError, .activeCaptureModelConflict, "\(error)")
        }
        XCTAssertNil(services.mlxRuntimeDirectoryKey, "the finished model made room")
    }

    func testALiveRequestKeepsTheLoadThatPostCaptureWorkStarted() async throws {
        let services = try services(scheduler: AppModelIdleReleaseScheduler())
        let directory = URL(fileURLWithPath: "/installed/compact")
        let gate = AsyncStream<Void>.makeStream()
        services.mlxRuntimeLoad = AppServices.MLXRuntimeLoad(
            generation: UUID(), directoryKey: AppServices.mlxDirectoryKey(directory),
            workloadClass: .postCapture, sizeBytes: 3_000_000_000,
            ticket: try XCTUnwrap(services.modelResidencyLedger.beginLoad(.languageIntelligence)),
            task: Task {
                for await _ in gate.stream { break }
                return nil
            })
        services.resourceCaptureState.update(.active)
        let acquire = Task {
            try await services.acquireMLXRuntime(directory: directory, workloadClass: .liveInteractive)
        }
        gate.continuation.yield()
        let lease = try await acquire.value
        XCTAssertTrue(services.finishMLXRuntime(lease))
        _ = await services.releaseMLXRuntime()
    }

    func testPendingDeadlineDoesNotRetainScheduler() async throws {
        let clock = ControlledModelIdleClock()
        var scheduler: AppModelIdleReleaseScheduler? = .init(sleep: { try await clock.sleep($0) })
        weak let observed = scheduler
        var released = false
        scheduler?.schedule(.language, profile: .balanced) { released = true }
        try await eventually { await clock.delays.count == 1 }
        scheduler = nil
        XCTAssertNil(observed)
        await clock.resumeAll()
        XCTAssertFalse(released)
    }

    func testCriticalPressureRefusesOnlyTheFirstLoadOfWorkThatRunsAgain() async throws {
        let services = try services(scheduler: AppModelIdleReleaseScheduler())
        services.resourcePressureMonitor = AppResourcePressureMonitor(processInfo: OverheatedProcessInfo()) { _ in }
        defer { services.resourcePressureMonitor = nil }
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("mlx-pressure-\(UUID().uuidString)")
        /// Nil when admitted: a load already in the ledger stops it before the real loader.
        func refusal(_ gate: AppServices.MLXFirstLoadPressureGate?) async -> AppResourceGovernorAdmissionError? {
            do {
                _ = try await services.acquireMLXRuntime(
                    directory: directory, workloadClass: .postCapture, pressureGate: gate)
            } catch AppServices.MLXRuntimeError.inconsistentResidency {
                return nil
            } catch {
                return error as? AppResourceGovernorAdmissionError
            }
            XCTFail("nothing can load here")
            return nil
        }

        let gate = AppServices.MLXFirstLoadPressureGate()
        let load = try XCTUnwrap(services.modelResidencyLedger.beginLoad(.languageIntelligence))
        let first = await refusal(gate)
        XCTAssertEqual(first, .hostPressureDeferred)
        let withoutRetry = await refusal(nil)
        XCTAssertNil(withoutRetry, "work that cannot run again is admitted")

        XCTAssertTrue(services.modelResidencyLedger.finishLoad(load, measuredFootprintBytes: nil))
        services.mlxRuntimeDirectoryKey = AppServices.mlxDirectoryKey(directory)
        let pass = try await services.acquireMLXRuntime(
            directory: directory, workloadClass: .postCapture, pressureGate: gate)
        XCTAssertTrue(services.finishMLXRuntime(pass))
        _ = await services.releaseMLXRuntime()
        XCTAssertNotNil(services.modelResidencyLedger.beginLoad(.languageIntelligence))
        let laterPass = await refusal(gate)
        XCTAssertNil(laterPass, "a running summary reloads instead of losing its passes")
    }

    func testProvidersRefuseUnderPressureOnlyWhenTheirWorkRunsAgain() async throws {
        let services = try services(scheduler: AppModelIdleReleaseScheduler())
        services.resourcePressureMonitor = AppResourcePressureMonitor(processInfo: OverheatedProcessInfo()) { _ in }
        defer { services.resourcePressureMonitor = nil }
        XCTAssertNotNil(services.modelResidencyLedger.beginLoad(.languageIntelligence))
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("mlx-provider-\(UUID().uuidString)")
        let meetingID = MeetingID()
        let speaker = Speaker(meetingID: meetingID, label: "S1", isMe: false)
        let segment = TranscriptSegment(
            meetingID: meetingID, speakerID: speaker.id, channel: .system, text: "Hello there",
            language: "en", startTime: 0, endTime: 1, confidence: 1, isFinal: true)
        for retriesLater in [true, false] {
            let expected: AppResourceGovernorAdmissionError? = retriesLater ? .hostPressureDeferred : nil
            do {
                _ = try await services.makeMLXSummaryProvider(
                    modelDirectory: directory, retriesLater: retriesLater
                ).summarize(SummaryRequest(
                    meetingID: meetingID, segments: [segment], speakers: [speaker],
                    recipe: .general, targetLanguage: "en"))
                XCTFail("nothing can load here")
            } catch {
                XCTAssertEqual(error as? AppResourceGovernorAdmissionError, expected, "\(error)")
            }
            do {
                _ = try await services.makeMLXSpeakerNamer(modelDirectory: directory, retriesLater: retriesLater)
                    .suggestNames(segments: [segment], speakers: [speaker], attendeeCandidates: ["Ana"])
                XCTFail("nothing can load here")
            } catch {
                XCTAssertEqual(error as? AppResourceGovernorAdmissionError, expected, "\(error)")
            }
        }
    }

    func testOnlyAQueuedSummaryLetsPressureHoldNamingBack() async throws {
        let services = try services(scheduler: AppModelIdleReleaseScheduler())
        let meeting = Meeting(title: "Refined", startedAt: Date(timeIntervalSince1970: 1_766_330_000), language: "en")
        try await services.store.save(meeting)
        let before = await services.hasQueuedSummary(for: meeting.id)
        XCTAssertFalse(before, "a refined cast has no summary job to run naming again")
        _ = try await services.store.enqueueProcessingJobs(
            for: meeting.id,
            requests: [ProcessingJobRequest(kind: .summary, inputFingerprint: "queued", priority: 10, maxAttempts: 3)])
        let queued = await services.hasQueuedSummary(for: meeting.id)
        XCTAssertTrue(queued)
    }

    func testARefusedRequestKeepsTheIdleDeadlineOfTheResidentModel() async throws {
        let scheduler = AppModelIdleReleaseScheduler()
        let services = try services(scheduler: scheduler)
        let load = try XCTUnwrap(services.modelResidencyLedger.beginLoad(.languageIntelligence))
        XCTAssertTrue(services.modelResidencyLedger.finishLoad(load, measuredFootprintBytes: nil))
        services.mlxRuntimeDirectoryKey = "/resident/compact"
        services.scheduleMLXRelease()
        services.mlxHandoverTimeout = .zero
        let lease = try XCTUnwrap(services.modelResidencyLedger.beginUse(.languageIntelligence))
        do {
            _ = try await services.acquireMLXRuntime(
                directory: URL(fileURLWithPath: "/another/model"), workloadClass: .userInitiated)
            XCTFail("a model in use cannot be replaced")
        } catch {}
        XCTAssertEqual(scheduler.pendingCount, 1)
        XCTAssertTrue(services.modelResidencyLedger.finishUse(lease))
        scheduler.cancel(.language)
    }

    private func makeResident(_ directory: URL, in services: AppServices) throws {
        let load = try XCTUnwrap(services.modelResidencyLedger.beginLoad(.languageIntelligence))
        XCTAssertTrue(services.modelResidencyLedger.finishLoad(load, measuredFootprintBytes: 3_000_000_000))
        services.mlxRuntimeDirectoryKey = AppServices.mlxDirectoryKey(directory)
    }

    private func services(
        defaults: UserDefaults? = nil,
        scheduler: AppModelIdleReleaseScheduler
    ) throws -> AppServices {
        try AppServices(
            arguments: ["portavoz-app", "-use-temp-store"],
            defaults: defaults ?? makeDefaults(),
            modelIdleReleaseScheduler: scheduler)
    }

    private func makeDefaults() -> UserDefaults {
        makeIsolatedDefaults().defaults
    }

    private func eventually(_ predicate: () async -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(3)
        while !(await predicate()) {
            guard ContinuousClock.now < deadline else { return XCTFail("state did not settle") }
            await Task.yield()
        }
    }
}

private enum ClockFailure: Error { case failed }

private actor ControlledModelIdleClock {
    private(set) var delays: [Duration] = []
    private var continuations: [CheckedContinuation<Void, Never>] = []

    func sleep(_ delay: Duration) async throws {
        delays.append(delay)
        await withCheckedContinuation { continuations.append($0) }
    }

    func resumeFirst() {
        guard !continuations.isEmpty else { return }
        continuations.removeFirst().resume()
    }

    func resumeAll() {
        let pending = continuations
        continuations.removeAll()
        for continuation in pending { continuation.resume() }
    }
}

/// Holds the model lookup of an acquisition. Everything runs on the main actor,
/// so once `finishes` returns the acquisition has reached its next suspension.
@MainActor
private final class HeldLookup {
    private let began = AsyncStream<Void>.makeStream()
    private let opened = AsyncStream<Void>.makeStream()
    private let ended = AsyncStream<Void>.makeStream()

    init(in services: AppServices) {
        services.mlxDescriptorLookup = { [began, opened, ended] _, _ in
            began.continuation.yield()
            for await _ in opened.stream { break }
            ended.continuation.yield()
            return nil
        }
    }

    func begins() async {
        for await _ in began.stream { break }
    }

    func finishes() async {
        opened.continuation.yield()
        for await _ in ended.stream { break }
    }
}

private final class OverheatedProcessInfo: ProcessInfo, @unchecked Sendable {
    override var thermalState: ProcessInfo.ThermalState { .critical }
}
