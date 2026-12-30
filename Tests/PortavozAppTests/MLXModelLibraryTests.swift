import ApplicationKit
import Foundation
import ModelStoreKit
import Observation
import Synchronization
import XCTest

@testable import portavoz_app
@testable import PortavozTestSupport

@MainActor
final class MLXModelLibraryTests: XCTestCase {
    private let compact = ModelCatalog.mlxQwen35
    private let balanced = ModelCatalog.mlxQwen35NineB
    private let large = ModelCatalog.mlxGemma4TwentySixB
    private let maximum = ModelCatalog.mlxQwen35ThirtyFiveB

    // The argument domain is process-wide; disposable AppServices may write it.
    override func setUp() async throws {
        let original = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)
        var isolated = original
        isolated[MLXModelSelectionStore.activeKey] = nil
        isolated[MLXModelSelectionStore.targetKey] = nil
        UserDefaults.standard.setVolatileDomain(isolated, forName: UserDefaults.argumentDomain)
        addTeardownBlock { @MainActor in
            UserDefaults.standard.setVolatileDomain(original, forName: UserDefaults.argumentDomain)
        }
    }

    // MARK: - Launch and selection

    func testLaunchVerifiesOnlyTheActiveModel() async {
        let fake = FakeMLXModelStore(installed: [compact.id, balanced.id, large.id, maximum.id])
        let (library, _) = makeLibrary(fake, memoryGiB: 36, active: balanced.id)

        await library.reconcileActiveIfNeeded()

        XCTAssertEqual(fake.verified.first, balanced.id)
        XCTAssertFalse(fake.verified.contains(large.id) || fake.verified.contains(maximum.id))
        XCTAssertEqual(library.activeID, balanced.id)
        XCTAssertTrue(library.activeIsInstalled)
    }

    func testExistingUserWithoutStoredChoiceKeepsTheInstalledModelAndHashesOnlyIt() async {
        let fake = FakeMLXModelStore(installed: [compact.id])
        let (library, defaults) = makeLibrary(fake, memoryGiB: 36)

        await library.reconcileActiveIfNeeded()

        XCTAssertEqual(fake.verified.filter(fake.isInstalled), [compact.id])
        XCTAssertEqual(library.activeID, compact.id)
        XCTAssertEqual(defaults.string(forKey: MLXModelSelectionStore.activeKey), compact.id)
        XCTAssertNil(library.targetID)
    }

    func testNewInstallWithNothingDownloadedDefaultsToTheRecommendedProfile() async {
        let fake = FakeMLXModelStore(installed: [])
        let (library, defaults) = makeLibrary(fake, memoryGiB: 16)

        await library.reconcileActiveIfNeeded()

        XCTAssertNil(library.activeID)
        XCTAssertEqual(library.displayedProfile.id, library.recommendedProfile.id)
        XCTAssertEqual(library.summaryProfile.id, library.recommendedProfile.id)
        XCTAssertNil(defaults.string(forKey: MLXModelSelectionStore.activeKey))
    }

    func testUnknownStoredIDRendersTheEffectiveFallbackSelection() async {
        let fake = FakeMLXModelStore(installed: [compact.id])
        let (library, _) = makeLibrary(fake, memoryGiB: 16, active: "retired-model-id")
        XCTAssertNil(library.activeID)
        XCTAssertEqual(library.displayedProfile.id, library.recommendedProfile.id)

        await library.reconcileActiveIfNeeded()

        XCTAssertEqual(library.displayedProfile.id, compact.id)
        XCTAssertEqual(library.activeID, compact.id)
        XCTAssertNil(library.targetID)
    }

    func testAnEarlierUndownloadedChoiceStaysPendingWhileTheInstalledModelSummarizes() async {
        let fake = FakeMLXModelStore(installed: [compact.id])
        let (library, _) = makeLibrary(fake, memoryGiB: 36, active: maximum.id)

        await library.reconcileActiveIfNeeded()

        XCTAssertEqual(library.activeID, compact.id)
        XCTAssertEqual(library.targetID, maximum.id)
        XCTAssertEqual(library.displayedProfile.id, maximum.id)
        XCTAssertEqual(library.summaryProfile.id, compact.id)
    }

    func testChoosingAnUndownloadedProfileKeepsSummariesOnTheActiveModel() async {
        let fake = FakeMLXModelStore(installed: [compact.id])
        let (library, defaults) = makeLibrary(fake, memoryGiB: 16, active: compact.id)
        await library.reconcileActiveIfNeeded()

        library.select(profile(balanced))

        XCTAssertEqual(library.targetID, balanced.id)
        XCTAssertEqual(library.displayedProfile.id, balanced.id)
        XCTAssertEqual(library.summaryProfile.id, compact.id)
        XCTAssertTrue(library.activeIsInstalled)
        XCTAssertEqual(library.state(for: balanced.id), .idle)
        XCTAssertTrue(fake.installs.isEmpty)
        XCTAssertEqual(defaults.string(forKey: MLXModelSelectionStore.activeKey), compact.id)
        XCTAssertEqual(defaults.string(forKey: MLXModelSelectionStore.targetKey), balanced.id)

        library.select(profile(compact))
        XCTAssertNil(library.targetID)
        XCTAssertEqual(library.displayedProfile.id, compact.id)
    }

    func testApplyRecommendationTargetsTheRecommendedProfile() async {
        let fake = FakeMLXModelStore(installed: [compact.id])
        let (library, _) = makeLibrary(fake, memoryGiB: 24, active: compact.id)
        await library.reconcileActiveIfNeeded()

        library.applyRecommendation()

        XCTAssertEqual(library.targetID, balanced.id)
        XCTAssertEqual(library.activeID, compact.id)
    }

    func testPendingTargetActivatesWhenItsDownloadVerifies() async throws {
        let fake = FakeMLXModelStore(installed: [compact.id])
        let (library, defaults) = makeLibrary(fake, memoryGiB: 16, active: compact.id)
        await library.reconcileActiveIfNeeded()
        library.select(profile(balanced))

        library.startDownload(profile(balanced))
        XCTAssertTrue(library.state(for: balanced.id).isDownloading)
        XCTAssertEqual(library.summaryProfile.id, compact.id)
        try await eventually { fake.installs == [self.balanced.id] }

        fake.finish(balanced.id)
        try await eventually { library.activeID == self.balanced.id }

        XCTAssertNil(library.targetID)
        XCTAssertEqual(library.state(for: balanced.id), .idle)
        XCTAssertEqual(defaults.string(forKey: MLXModelSelectionStore.activeKey), balanced.id)
        XCTAssertNil(defaults.string(forKey: MLXModelSelectionStore.targetKey))
    }

    // MARK: - Download state machine

    func testVerifyingOtherModelsNeverWaitsForAnInstallInFlight() async throws {
        let fake = FakeMLXModelStore(installed: [compact.id])
        let (library, _) = makeLibrary(fake, memoryGiB: 36, active: compact.id)
        library.startDownload(profile(maximum))
        try await eventually { fake.installs == [self.maximum.id] }

        // A recreated Settings view refreshes every row while the download runs.
        await library.refresh(maximum)
        await library.refresh(compact)
        await library.refresh(balanced)

        XCTAssertFalse(fake.verified.contains(maximum.id))
        XCTAssertTrue(library.installedIDs.contains(compact.id))
        XCTAssertTrue(library.checkedIDs.contains(balanced.id))
        XCTAssertTrue(library.state(for: maximum.id).isDownloading)
        library.cancel(profile(maximum))
    }

    func testPauseKeepsVerifiedFilesAndResumeInstallsAgainFromThem() async throws {
        let fake = FakeMLXModelStore(installed: [compact.id])
        let total = Int64(maximum.totalSizeBytes)
        let kept = total / 2
        let completed = total * 6 / 10
        fake.script = [
            MLXDownloadProgress(completedBytes: 0, totalBytes: total, currentPath: "a"),
            MLXDownloadProgress(completedBytes: total / 10, totalBytes: total, currentPath: "a"),
            MLXDownloadProgress(completedBytes: kept, totalBytes: total, currentPath: "b"),
            MLXDownloadProgress(completedBytes: completed, totalBytes: total, currentPath: "b")
        ]
        let (library, _) = makeLibrary(fake, memoryGiB: 36, active: compact.id)
        library.startDownload(profile(maximum))
        try await eventually {
            library.state(for: self.maximum.id) == .downloading(completedBytes: completed, totalBytes: total)
        }

        library.pause(profile(maximum))

        XCTAssertEqual(library.state(for: maximum.id), .paused(keptBytes: kept, totalBytes: total))
        try await eventually { !library.isBusy(self.maximum.id) }
        XCTAssertEqual(library.state(for: maximum.id), .paused(keptBytes: kept, totalBytes: total))
        XCTAssertTrue(fake.removed.isEmpty, "pause must keep verified files")
        XCTAssertEqual(library.targetID, maximum.id)
        XCTAssertEqual(library.activeID, compact.id)

        fake.script = [
            MLXDownloadProgress(completedBytes: kept, totalBytes: total, currentPath: "c")
        ]
        library.startDownload(profile(maximum))
        XCTAssertEqual(library.state(for: maximum.id), .downloading(completedBytes: kept, totalBytes: total))
        try await eventually { fake.installs == [self.maximum.id, self.maximum.id] }
        fake.finish(maximum.id)
        try await eventually { library.activeID == self.maximum.id }
    }

    func testCancelDiscardsKeptFilesAndReturnsTheRowToDownload() async throws {
        let fake = FakeMLXModelStore(installed: [compact.id])
        let (library, _) = makeLibrary(fake, memoryGiB: 36, active: compact.id)
        library.startDownload(profile(maximum))
        try await eventually { fake.installs == [self.maximum.id] }

        library.cancel(profile(maximum))

        XCTAssertEqual(library.state(for: maximum.id), .idle)
        XCTAssertNil(library.targetID)
        XCTAssertEqual(library.displayedProfile.id, compact.id)
        XCTAssertFalse(library.canStartDownload(profile(maximum)), "cleanup must finish first")
        try await eventually { fake.removed == [self.maximum.id] }
        try await eventually { !library.isBusy(self.maximum.id) }
        XCTAssertTrue(library.canStartDownload(profile(maximum)))
        XCTAssertFalse(library.installedIDs.contains(maximum.id))
    }

    func testCancelWhilePausedDiscardsKeptFiles() async throws {
        let fake = FakeMLXModelStore(installed: [compact.id])
        let (library, _) = makeLibrary(fake, memoryGiB: 36, active: compact.id)
        library.startDownload(profile(maximum))
        try await eventually { fake.installs == [self.maximum.id] }
        library.pause(profile(maximum))
        try await eventually { !library.isBusy(self.maximum.id) }

        library.cancel(profile(maximum))

        try await eventually { fake.removed == [self.maximum.id] && !library.isBusy(self.maximum.id) }
        XCTAssertEqual(library.state(for: maximum.id), .idle)
        XCTAssertNil(library.targetID)
    }

    func testOnlyOneDownloadRunsAtATime() async throws {
        let fake = FakeMLXModelStore(installed: [compact.id])
        let (library, _) = makeLibrary(fake, memoryGiB: 36, active: compact.id)
        library.startDownload(profile(maximum))

        XCTAssertFalse(library.canStartDownload(profile(balanced)))
        library.startDownload(profile(balanced))
        try await eventually { fake.installs == [self.maximum.id] }
        XCTAssertEqual(library.state(for: balanced.id), .idle)
        library.cancel(profile(maximum))
    }

    func testAFailedInstallReportsItAndOffersRetry() async throws {
        let fake = FakeMLXModelStore(installed: [compact.id])
        fake.failure = URLError(.notConnectedToInternet)
        let (library, _) = makeLibrary(fake, memoryGiB: 36, active: compact.id)
        library.startDownload(profile(balanced))

        try await eventually {
            if case .failed = library.state(for: self.balanced.id) { return true }
            return false
        }
        XCTAssertTrue(library.canStartDownload(profile(balanced)))
        XCTAssertEqual(library.activeID, compact.id)
    }

    func testProgressTrackerKeepsOnlyFilesThatFinished() async {
        var tracker = MLXDownloadProgressTracker(keptBytes: 40, totalBytes: 1000)
        XCTAssertEqual(tracker.keptBytes, 40)
        tracker.record(.init(completedBytes: 40, totalBytes: 1000, currentPath: "a"))
        tracker.record(.init(completedBytes: 390, totalBytes: 1000, currentPath: "a"))
        XCTAssertEqual(tracker.keptBytes, 40)
        tracker.record(.init(completedBytes: 400, totalBytes: 1000, currentPath: "b"))
        tracker.record(.init(completedBytes: 650, totalBytes: 1000, currentPath: "b"))
        XCTAssertEqual(tracker.keptBytes, 400)
        XCTAssertEqual(tracker.completedBytes, 650)
    }

    // MARK: - Removal

    func testDeletingTheActiveModelFallsBackToTheBestInstalledProfileThatFits() async throws {
        let fake = FakeMLXModelStore(installed: [compact.id, balanced.id, large.id, maximum.id])
        let (library, _) = makeLibrary(fake, memoryGiB: 24, active: large.id)
        await library.reconcileActiveIfNeeded()
        for model in [compact, balanced, maximum] { await library.refresh(model) }

        await library.delete(large)

        XCTAssertEqual(fake.released, [large.id])
        XCTAssertEqual(fake.removed, [large.id])
        // Maximum is installed but its weights do not fit 24 GB.
        XCTAssertEqual(library.activeID, balanced.id)
    }

    func testDeletingTheOnlyModelLeavesNoActiveModel() async {
        let fake = FakeMLXModelStore(installed: [compact.id])
        let (library, defaults) = makeLibrary(fake, memoryGiB: 16, active: compact.id)
        await library.reconcileActiveIfNeeded()

        await library.delete(compact)

        XCTAssertNil(library.activeID)
        XCTAssertFalse(library.activeIsInstalled)
        XCTAssertNil(defaults.string(forKey: MLXModelSelectionStore.activeKey))
        XCTAssertNil(library.targetID, "a deleted model must not come back as pending")
    }

    func testDeleteShowsTheRuntimeErrorInPlainWords() async {
        let fake = FakeMLXModelStore(installed: [compact.id])
        fake.releaseError = AppServices.MLXRuntimeError.modelInUse
        let (library, _) = makeLibrary(fake, memoryGiB: 16, active: compact.id)
        await library.reconcileActiveIfNeeded()

        await library.delete(compact)

        XCTAssertEqual(
            library.errorMessage,
            L10n.text("A summary is using this model. Try again when it finishes."))
        XCTAssertTrue(library.installedIDs.contains(compact.id))
        XCTAssertTrue(fake.removed.isEmpty)
    }

    func testOtherModelsCanBeDeletedWhileOneDownloads() async throws {
        let fake = FakeMLXModelStore(installed: [compact.id, balanced.id])
        let (library, _) = makeLibrary(fake, memoryGiB: 36, active: balanced.id)
        await library.reconcileActiveIfNeeded()
        await library.refresh(compact)
        library.startDownload(profile(maximum))
        try await eventually { fake.installs == [self.maximum.id] }

        await library.delete(compact)
        await library.delete(maximum)

        XCTAssertEqual(fake.removed, [compact.id], "only the downloading model is locked")
        XCTAssertTrue(library.state(for: maximum.id).isDownloading)
        library.cancel(profile(maximum))
    }

    // MARK: - Memory

    func testDownloadGuardAndRecommendationFollowPhysicalMemory() async {
        let gib = AppModelMemoryCapacity.gibibyte
        // RAM -> (recommended, profiles whose weights are <= 55% of RAM)
        let expectations: [(UInt64, ModelDescriptor, [ModelDescriptor])] = [
            (8 * gib - 1, compact, [compact]),
            (8 * gib, compact, [compact]),
            (16 * gib, balanced, [compact, balanced]),
            (18 * gib, balanced, [compact, balanced]),
            (24 * gib, balanced, [compact, balanced]),
            (32 * gib, balanced, [compact, balanced, large]),
            (36 * gib, balanced, [compact, balanced, large, maximum]),
            (48 * gib, large, [compact, balanced, large, maximum]),
            (64 * gib, maximum, [compact, balanced, large, maximum])
        ]
        for (bytes, recommended, fitting) in expectations {
            let library = MLXModelLibrary(
                client: FakeMLXModelStore(installed: []).client,
                selection: MLXModelSelectionStore(defaults: makeDefaults(), temporary: false),
                capacity: AppModelMemoryCapacity(bytes: bytes))
            XCTAssertEqual(library.recommendedProfile.id, recommended.id, "\(bytes)")
            XCTAssertEqual(
                ModelCatalog.mlxSummaryProfiles.filter(library.fitsMemory).map(\.id),
                fitting.map(\.id),
                "\(bytes)")
            XCTAssertTrue(library.fitsMemory(library.recommendedProfile), "\(bytes)")
            for profile in ModelCatalog.mlxSummaryProfiles where !library.fitsMemory(profile) {
                XCTAssertFalse(library.canStartDownload(profile), "\(bytes) \(profile.id)")
            }
        }
    }

    func testHighMemoryActiveModelSuggestsMigrationWhileBlockedInstalledRemainsUsable() async {
        let fake36 = FakeMLXModelStore(installed: [maximum.id])
        let (library36, _) = makeLibrary(fake36, memoryGiB: 36, active: maximum.id)
        await library36.reconcileActiveIfNeeded()

        XCTAssertEqual(library36.memoryFit(profile(maximum)), .selectableWithWarning)
        XCTAssertTrue(library36.shouldSuggestMigration(freeDiskGB: nil))
        XCTAssertEqual(library36.recommendedProfile.id, balanced.id)
        library36.applyRecommendation()
        XCTAssertFalse(library36.shouldSuggestMigration(freeDiskGB: nil), "the pending row takes over once chosen")

        // Already-installed blocked model on 32 GiB stays selectable for post-capture
        // while prompting migration, and cannot be freshly downloaded when uninstalled.
        let fake32Installed = FakeMLXModelStore(installed: [maximum.id])
        let (library32Installed, _) = makeLibrary(fake32Installed, memoryGiB: 32, active: maximum.id)
        await library32Installed.reconcileActiveIfNeeded()
        XCTAssertEqual(library32Installed.memoryFit(profile(maximum)), .blocked)
        XCTAssertEqual(library32Installed.activeID, maximum.id)
        XCTAssertTrue(library32Installed.shouldSuggestMigration(freeDiskGB: nil))

        let fake32Fresh = FakeMLXModelStore(installed: [])
        let (library32Fresh, _) = makeLibrary(fake32Fresh, memoryGiB: 32)
        XCTAssertFalse(library32Fresh.canStartDownload(profile(maximum)))
    }

    func testALargeActiveModelHasCompactVerifiedBeforeAnyRecording() async throws {
        let fake = FakeMLXModelStore(installed: [compact.id, balanced.id])
        let (library, _) = makeLibrary(fake, memoryGiB: 36, active: balanced.id)
        await library.reconcileActiveIfNeeded()
        try await eventually { fake.verified == [self.balanced.id, self.compact.id] }
        XCTAssertEqual(library.activeID, balanced.id)
    }

    func testAnInstalledModelThatNoLongerFitsBeatsNone() async {
        let fake = FakeMLXModelStore(installed: [maximum.id])
        let (library, _) = makeLibrary(fake, memoryGiB: 16)
        await library.reconcileActiveIfNeeded()
        XCTAssertEqual(library.activeID, maximum.id)
    }

    func testAFullDiskKeepsTheInstalledModelRecommended() async {
        let fake = FakeMLXModelStore(installed: [maximum.id])
        let (library, _) = makeLibrary(fake, memoryGiB: 36, active: maximum.id)
        await library.reconcileActiveIfNeeded()
        XCTAssertEqual(library.recommendedProfile(freeDiskGB: 1).id, maximum.id)
        XCTAssertFalse(library.shouldSuggestMigration(freeDiskGB: 1))
        XCTAssertTrue(library.shouldSuggestMigration(freeDiskGB: 100))
    }

    // MARK: - Persistence and presentation

    func testDisposableAutomationNeverWritesTheHostPreferences() async {
        // Every instance shares the process argument domain, including `.standard`.
        let original = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)
        defer { UserDefaults.standard.setVolatileDomain(original, forName: UserDefaults.argumentDomain) }
        let isolated = makeIsolatedDefaults()
        let defaults = isolated.defaults
        defaults.set(compact.id, forKey: MLXModelSelectionStore.activeKey)
        let store = MLXModelSelectionStore(defaults: defaults, temporary: true)
        XCTAssertNil(store.activeID, "automation must not inherit the host's choice")

        store.setActiveID(maximum.id)
        XCTAssertEqual(store.activeID, maximum.id)
        store.setActiveID(nil)
        XCTAssertNil(store.activeID, "a cleared value must not expose the host's choice")
        store.setTargetID(balanced.id)
        XCTAssertEqual(store.targetID, balanced.id)

        let persisted = defaults.persistentDomain(forName: isolated.suiteName) ?? [:]
        XCTAssertEqual(persisted[MLXModelSelectionStore.activeKey] as? String, compact.id)
        XCTAssertNil(persisted[MLXModelSelectionStore.targetKey])
    }

    func testBuiltInRecommendationNamesTheRecommendedProfileDownload() async {
        let recommendation = LocalSummaryProviderPolicy.recommendation(for: LocalSummaryProviderProfile(
            memoryGB: 16, freeDiskGB: 100, appleOnDeviceAvailable: false, ollama: .unavailable))
        let reasons = recommendation.localizedReasons(builtInProfile: profile(balanced))
        let size = MLXModelLibrary.bytesText(Int64(balanced.totalSizeBytes))
        XCTAssertTrue(reasons.contains { $0.contains(size) }, "\(reasons)")
    }

    // MARK: - Runtime ownership

    func testDeleteReleasesTheRuntimeOnlyForItsOwnModel() async throws {
        let services = try AppServices(
            arguments: ["portavoz-app", "-use-temp-store"],
            defaults: makeDefaults())
        let ticket = try XCTUnwrap(services.modelResidencyLedger.beginLoad(.languageIntelligence))
        XCTAssertTrue(services.modelResidencyLedger.finishLoad(ticket, measuredFootprintBytes: nil))
        let directory = try await services.modelStore.directory(for: compact)
        services.mlxRuntimeDirectoryKey = AppServices.mlxDirectoryKey(directory)

        try await services.releaseMLXRuntime(ifHolding: balanced)
        XCTAssertEqual(services.mlxRuntimeDirectoryKey, AppServices.mlxDirectoryKey(directory))

        try await services.releaseMLXRuntime(ifHolding: compact)
        XCTAssertNil(services.mlxRuntimeDirectoryKey)
        XCTAssertEqual(services.modelResidencyLedger.record(for: .languageIntelligence).status, .unloaded)
    }

    func testRuntimeErrorsDescribeThemselves() async {
        let error: any Error = AppServices.MLXRuntimeError.modelInUse
        XCTAssertEqual(
            error.localizedDescription,
            L10n.text("A summary is using this model. Try again when it finishes."))
    }

    func testTheRecommendationFitsTheFreeDisk() async {
        for (installed, free, expected) in [
            ([], 5, compact), ([], 7, balanced), ([], nil, balanced), ([balanced.id], 5, balanced), ([], 1, compact)
        ] as [([String], Int?, ModelDescriptor)] {
            let (library, _) = makeLibrary(FakeMLXModelStore(installed: Set(installed)), memoryGiB: 16)
            await library.reconcileActiveIfNeeded()
            XCTAssertEqual(library.recommendedProfile(freeDiskGB: free).id, expected.id, "\(String(describing: free))")
            library.applyRecommendation(freeDiskGB: free)
            XCTAssertEqual(library.displayedProfile.id, expected.id)
        }
    }

    func testAPendingChoiceThatNoLongerFitsIsDropped() async {
        let (library, defaults) = makeLibrary(FakeMLXModelStore(installed: []), memoryGiB: 24, target: large.id)
        XCTAssertNil(library.targetID)
        XCTAssertNil(defaults.string(forKey: MLXModelSelectionStore.targetKey))
        XCTAssertEqual(library.displayedProfile.id, balanced.id)
        let (roomy, _) = makeLibrary(FakeMLXModelStore(installed: []), memoryGiB: 48, target: large.id)
        XCTAssertEqual(roomy.targetID, large.id)
    }

    // MARK: - Helpers

    private func profile(_ descriptor: ModelDescriptor) -> MLXSummaryProfile {
        ModelCatalog.mlxSummaryProfile(id: descriptor.id)!
    }

    private func makeLibrary(
        _ fake: FakeMLXModelStore,
        memoryGiB: UInt64,
        active: String? = nil,
        target: String? = nil
    ) -> (MLXModelLibrary, UserDefaults) {
        let defaults = makeDefaults()
        if let active { defaults.set(active, forKey: MLXModelSelectionStore.activeKey) }
        if let target { defaults.set(target, forKey: MLXModelSelectionStore.targetKey) }
        let library = MLXModelLibrary(
            client: fake.client,
            selection: MLXModelSelectionStore(defaults: defaults, temporary: false),
            capacity: AppModelMemoryCapacity(bytes: memoryGiB * AppModelMemoryCapacity.gibibyte))
        return (library, defaults)
    }

    private func makeDefaults() -> UserDefaults {
        makeIsolatedDefaults().defaults
    }

    private func eventually(_ predicate: @MainActor () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while !predicate() {
            guard ContinuousClock.now < deadline else { return XCTFail("state did not settle") }
            try await Task.sleep(for: .milliseconds(2))
        }
    }
}

// MARK: - Launch races, recheck and failure recovery

extension MLXModelLibraryTests {
    func testLaunchCheckStillActivatesTheInstalledModelWhenADownloadStartsMidway() async throws {
        let fake = FakeMLXModelStore(installed: [compact.id])
        fake.holdsVerification = true
        let (library, _) = makeLibrary(fake, memoryGiB: 36, active: balanced.id)
        let launch = Task { await library.reconcileActiveIfNeeded() }
        try await eventually { fake.verified == [self.balanced.id] }

        library.startDownload(profile(maximum))
        fake.holdsVerification = false
        await launch.value

        XCTAssertEqual(library.activeID, compact.id)
        XCTAssertEqual(library.targetID, maximum.id)
        XCTAssertEqual(library.summaryProfile.id, compact.id)
        library.cancel(profile(maximum))
    }

    func testSummariesWaitForTheLaunchCheckInsteadOfUsingAPendingChoice() async throws {
        let fake = FakeMLXModelStore(installed: [compact.id])
        fake.holdsVerification = true
        let (library, _) = makeLibrary(fake, memoryGiB: 36, target: large.id)
        let summary = Task { () -> String in
            await library.awaitLaunchCheck(timeout: .seconds(5))
            return library.summaryProfile.id
        }
        try await eventually { !fake.verified.isEmpty }
        fake.holdsVerification = false

        let resolved = await summary.value
        XCTAssertEqual(resolved, compact.id)
        XCTAssertEqual(library.targetID, large.id)
    }

    func testWaitingForTheLaunchCheckIsBounded() async {
        let fake = FakeMLXModelStore(installed: [compact.id])
        fake.holdsVerification = true
        let (library, _) = makeLibrary(fake, memoryGiB: 36, active: compact.id)
        let start = ContinuousClock.now

        await library.awaitLaunchCheck(timeout: .milliseconds(50))

        XCTAssertLessThan(ContinuousClock.now - start, .seconds(3))
        fake.holdsVerification = false
        await library.reconcileActiveIfNeeded()
        XCTAssertEqual(library.summaryProfile.id, compact.id)
    }

    func testAutomationPinSurvivesTheLaunchCheck() async throws {
        let fake = FakeMLXModelStore(installed: [compact.id, balanced.id])
        fake.holdsVerification = true
        let (library, _) = makeLibrary(fake, memoryGiB: 16)
        let launch = Task { await library.reconcileActiveIfNeeded() }
        try await eventually { !fake.verified.isEmpty }

        library.pin(profile(compact))
        fake.holdsVerification = false
        await launch.value

        XCTAssertEqual(library.summaryProfile.id, compact.id)
    }

    func testSettingsRefreshNoticesAModelRemovedOutsideTheApp() async {
        let fake = FakeMLXModelStore(installed: [compact.id, balanced.id])
        let (library, _) = makeLibrary(fake, memoryGiB: 36, active: balanced.id)
        await library.reconcileActiveIfNeeded()
        XCTAssertTrue(library.activeIsInstalled)

        fake.uninstall(balanced.id)
        await library.refresh(balanced)

        XCTAssertFalse(library.installedIDs.contains(balanced.id))
        XCTAssertEqual(library.activeID, compact.id)
        XCTAssertTrue(library.activeIsInstalled)
    }

    func testOutOfSpaceReadsInPlainWordsAndCancelDiscardsKeptFiles() async throws {
        let fake = FakeMLXModelStore(installed: [compact.id])
        fake.failure = NSError(domain: NSCocoaErrorDomain, code: NSFileWriteOutOfSpaceError)
        let (library, _) = makeLibrary(fake, memoryGiB: 36, active: compact.id)
        library.startDownload(profile(maximum))

        try await eventually {
            library.state(for: self.maximum.id)
                == .failed(message: L10n.text("Not enough free disk space to finish this download."))
        }

        library.cancel(profile(maximum))
        try await eventually { fake.removed == [self.maximum.id] && !library.isBusy(self.maximum.id) }
        XCTAssertEqual(library.state(for: maximum.id), .idle)
        XCTAssertNil(library.targetID)
    }

    func testLiveCandidatesAreCompactAndSkipAModelStillDownloading() async throws {
        let fake = FakeMLXModelStore(installed: [maximum.id])
        let (library, _) = makeLibrary(fake, memoryGiB: 64, active: maximum.id)
        XCTAssertFalse(library.liveCandidates.contains { $0.id == self.maximum.id })
        XCTAssertTrue(library.liveCandidates.contains { $0.id == self.compact.id })

        library.startDownload(profile(compact))
        try await eventually { fake.installs == [self.compact.id] }
        XCTAssertFalse(library.liveCandidates.contains { $0.id == self.compact.id })

        library.pause(profile(compact))
        try await eventually { !library.isBusy(self.compact.id) }
        XCTAssertTrue(library.liveCandidates.contains { $0.id == self.compact.id })
    }

    func testLiveAnswersNeedCompactOnlyWithAHeavyModelAndNoCompact() async throws {
        for (active, installed, needed) in [
            (maximum.id, [maximum.id], true), (maximum.id, [maximum.id, compact.id], false),
            (compact.id, [compact.id], false)
        ] {
            let (library, _) = makeLibrary(FakeMLXModelStore(installed: Set(installed)), memoryGiB: 64, active: active)
            XCTAssertFalse(library.liveAnswersNeedCompact, "nothing is known before the check")
            await library.reconcileActiveIfNeeded()
            for profile in ModelCatalog.mlxSummaryProfiles { await library.refresh(profile.descriptor) }
            XCTAssertEqual(
                library.showsCompactNote(answersAvailable: false), needed, "\(active) with \(installed)")
            XCTAssertFalse(library.showsCompactNote(answersAvailable: true), "something else answers live")
        }
    }

    func testFinishingADiscardRedrawsTheRowSoDownloadReenables() async throws {
        let fake = FakeMLXModelStore(installed: [compact.id])
        let (library, _) = makeLibrary(fake, memoryGiB: 36, active: compact.id)
        library.startDownload(profile(maximum))
        try await eventually { fake.installs == [self.maximum.id] }
        library.pause(profile(maximum))
        try await eventually { !library.isBusy(self.maximum.id) }
        library.cancel(profile(maximum))
        XCTAssertFalse(library.canStartDownload(profile(maximum)))

        let redrawn = Mutex(false)
        withObservationTracking {
            _ = library.canStartDownload(profile(maximum))
        } onChange: {
            redrawn.withLock { $0 = true }
        }
        try await eventually { !library.isBusy(self.maximum.id) }

        XCTAssertTrue(redrawn.withLock { $0 }, "a finished run must invalidate views reading it")
        XCTAssertTrue(library.canStartDownload(profile(maximum)))
    }

    func testAFailedResumeStaysPausedSoCancelCanStillDiscardKeptFiles() async throws {
        let fake = FakeMLXModelStore(installed: [compact.id])
        let total = Int64(maximum.totalSizeBytes)
        let kept = total / 2
        fake.script = [
            MLXDownloadProgress(completedBytes: 0, totalBytes: total, currentPath: "a"),
            MLXDownloadProgress(completedBytes: kept, totalBytes: total, currentPath: "b")
        ]
        let (library, _) = makeLibrary(fake, memoryGiB: 36, active: compact.id)
        library.startDownload(profile(maximum))
        try await eventually {
            library.state(for: self.maximum.id) == .downloading(completedBytes: kept, totalBytes: total)
        }
        library.pause(profile(maximum))
        try await eventually { !library.isBusy(self.maximum.id) }

        fake.script = []
        fake.failure = URLError(.notConnectedToInternet)
        library.startDownload(profile(maximum))
        try await eventually { !library.isBusy(self.maximum.id) && library.errorMessage != nil }

        XCTAssertEqual(library.state(for: maximum.id), .paused(keptBytes: kept, totalBytes: total))
        XCTAssertEqual(library.targetID, maximum.id)
        library.cancel(profile(maximum))
        try await eventually { fake.removed == [self.maximum.id] && !library.isBusy(self.maximum.id) }
    }
}

/// Deterministic store: installs report a scripted progress and then wait
/// until the test finishes them or the caller cancels.
private final class FakeMLXModelStore: Sendable {
    private struct State {
        var installed: Set<String>
        var verified: [String] = []
        var installs: [String] = []
        var removed: [String] = []
        var released: [String] = []
        var finished: Set<String> = []
        var script: [MLXDownloadProgress] = []
        var failure: (any Error)?
        var releaseError: (any Error)?
        var holdsVerification = false
    }

    private let state: Mutex<State>

    init(installed: Set<String>) {
        state = Mutex(State(installed: installed))
    }

    var verified: [String] { state.withLock { $0.verified } }
    var installs: [String] { state.withLock { $0.installs } }
    var removed: [String] { state.withLock { $0.removed } }
    var released: [String] { state.withLock { $0.released } }
    var script: [MLXDownloadProgress] {
        get { state.withLock { $0.script } }
        set { state.withLock { $0.script = newValue } }
    }
    var failure: (any Error)? {
        get { state.withLock { $0.failure } }
        set { state.withLock { $0.failure = newValue } }
    }
    var releaseError: (any Error)? {
        get { state.withLock { $0.releaseError } }
        set { state.withLock { $0.releaseError = newValue } }
    }
    var holdsVerification: Bool {
        get { state.withLock { $0.holdsVerification } }
        set { state.withLock { $0.holdsVerification = newValue } }
    }

    func isInstalled(_ id: String) -> Bool { state.withLock { $0.installed.contains(id) } }
    func uninstall(_ id: String) { state.withLock { _ = $0.installed.remove(id) } }
    func finish(_ id: String) { state.withLock { _ = $0.finished.insert(id) } }

    @MainActor
    var client: MLXModelLibraryClient {
        MLXModelLibraryClient(
            verify: { descriptor, _ in
                self.state.withLock { $0.verified.append(descriptor.id) }
                while self.holdsVerification {
                    try? await Task.sleep(for: .milliseconds(2))
                }
                return self.isInstalled(descriptor.id)
            },
            install: { descriptor, progress in
                let (script, failure) = self.state.withLock { state in
                    state.installs.append(descriptor.id)
                    state.finished.remove(descriptor.id)
                    return (state.script, state.failure)
                }
                for event in script { progress(event) }
                if let failure { throw failure }
                while !self.state.withLock({ $0.finished.contains(descriptor.id) }) {
                    try await Task.sleep(for: .milliseconds(2))
                }
                self.state.withLock { _ = $0.installed.insert(descriptor.id) }
            },
            remove: { descriptor in
                self.state.withLock { state in
                    state.removed.append(descriptor.id)
                    state.installed.remove(descriptor.id)
                }
            },
            releaseRuntime: { descriptor in
                if let error = self.releaseError { throw error }
                self.state.withLock { $0.released.append(descriptor.id) }
            })
    }
}
