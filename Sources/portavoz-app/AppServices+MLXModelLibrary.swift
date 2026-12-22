import Foundation
import ModelStoreKit
import PortavozCore
import Synchronization

@MainActor
extension AppServices {
    /// The model summaries use; a pending choice never replaces it until verified.
    var selectedMLXProfile: MLXSummaryProfile { mlxModels.summaryProfile }

    var selectedMLXDescriptor: ModelDescriptor { selectedMLXProfile.descriptor }

    var recommendedMLXProfile: MLXSummaryProfile { mlxModels.recommendedProfile }

    var mlxDownloaded: Bool { mlxModels.activeIsInstalled }

    /// The verified model summaries run on. Waits for the launch check so a
    /// pending or recommended model is never mistaken for the one in use.
    func installedMLXSummaryModel() async -> AppMLXSummaryModel? {
        await mlxModels.awaitLaunchCheck(timeout: Self.mlxLaunchCheckTimeout)
        let descriptor = selectedMLXDescriptor
        guard let installation = await modelLifecycle.installation(for: descriptor) else {
            return nil
        }
        return AppMLXSummaryModel(descriptor: descriptor, directory: installation.directory)
    }

    /// The verified model allowed during active capture (<= 4.5 GB weights).
    /// When the selected post-capture model exceeds the live cap, falls back to
    /// an already-installed compact model without triggering any download.
    func installedLiveMLXSummaryModel() async -> AppMLXSummaryModel? {
        await mlxModels.awaitLaunchCheck(timeout: Self.mlxLaunchCheckTimeout)
        let selected = selectedMLXDescriptor
        if UInt64(selected.totalSizeBytes) <= ResourceGovernorPolicy.liveCaptureMaxMLXWeightsBytes {
            guard let installation = await modelLifecycle.installation(for: selected) else {
                return nil
            }
            return AppMLXSummaryModel(descriptor: selected, directory: installation.directory)
        }
        for profile in ModelCatalog.mlxSummaryProfiles
        where UInt64(profile.totalSizeBytes) <= ResourceGovernorPolicy.liveCaptureMaxMLXWeightsBytes {
            if let installation = await modelLifecycle.installation(for: profile.descriptor) {
                return AppMLXSummaryModel(
                    descriptor: profile.descriptor,
                    directory: installation.directory)
            }
        }
        return nil
    }

    static let mlxLaunchCheckTimeout: Duration = .seconds(30)

    @discardableResult
    func refreshMLXReadiness() async -> Bool {
        await mlxModels.reconcileActiveIfNeeded()
        return mlxModels.activeIsInstalled
    }

    /// Releases the resident runtime only when it holds (or is loading) this
    /// model's verified directory; another model's runtime stays warm.
    func releaseMLXRuntime(ifHolding descriptor: ModelDescriptor) async throws {
        guard let holder = mlxRuntimeLoad?.directoryKey ?? mlxRuntimeDirectoryKey else { return }
        let directory = try await modelStore.directory(for: descriptor)
        guard Self.mlxDirectoryKey(directory) == holder else { return }
        guard mlxRuntimeLoad == nil, await releaseMLXRuntime() else {
            throw MLXRuntimeError.modelInUse
        }
    }

    func makeMLXModelLibrary() -> MLXModelLibrary {
        MLXModelLibrary(
            client: enablesMLXDownloadUITestFixture
                ? .uiTestFixture()
                : makeMLXModelLibraryClient(),
            selection: MLXModelSelectionStore(
                defaults: defaults,
                temporary: usesTemporaryMeetingStore),
            // Automation must not inherit the host's RAM.
            capacity: usesTemporaryMeetingStore
                ? .disposableAutomation
                : modelMemoryPreferences.capacity)
    }

    private func makeMLXModelLibraryClient() -> MLXModelLibraryClient {
        let lifecycle = modelLifecycle
        return MLXModelLibraryClient(
            verify: { descriptor, fresh in
                if fresh { await lifecycle.invalidate(descriptor) }
                return await lifecycle.installation(for: descriptor) != nil
            },
            install: { descriptor, progress in
                _ = try await lifecycle.install(descriptor) { update in
                    progress(MLXDownloadProgress(
                        completedBytes: Int64(update.completedBytes),
                        totalBytes: Int64(update.totalBytes),
                        currentPath: update.currentPath))
                }
            },
            remove: { descriptor in
                try await lifecycle.remove(descriptor)
            },
            releaseRuntime: { [weak self] descriptor in
                guard let self else { throw MLXRuntimeError.servicesUnavailable }
                try await self.releaseMLXRuntime(ifHolding: descriptor)
            })
    }
}

struct AppMLXSummaryModel: Sendable {
    let descriptor: ModelDescriptor
    let directory: URL
}

extension AppServices.MLXRuntimeError: LocalizedError {
    var errorDescription: String? {
        switch self {
        case .modelInUse:
            L10n.text("A summary is using this model. Try again when it finishes.")
        case .inconsistentResidency:
            L10n.text("The built-in model could not be loaded safely. Try again.")
        case .servicesUnavailable:
            L10n.text("The built-in model is unavailable right now. Try again.")
        }
    }
}

extension MLXModelLibraryClient {
    static let uiTestFixtureArgument = "-enable-mlx-download-fixture"

    /// XCUITest-only: Compact is installed and any other download reports a
    /// quarter of its bytes, then waits until paused or cancelled. No network.
    static func uiTestFixture() -> MLXModelLibraryClient {
        let state = UITestFixtureState(installed: [ModelCatalog.mlxQwen35.id])
        return MLXModelLibraryClient(
            verify: { descriptor, _ in state.contains(descriptor.id) },
            install: { descriptor, progress in
                let total = Int64(descriptor.totalSizeBytes)
                progress(MLXDownloadProgress(
                    completedBytes: total / 4,
                    totalBytes: total,
                    currentPath: descriptor.artifacts.last?.path ?? ""))
                try await Task.sleep(for: .seconds(86_400))
            },
            remove: { descriptor in state.remove(descriptor.id) },
            releaseRuntime: { _ in })
    }
}

private final class UITestFixtureState: Sendable {
    private let installed: Mutex<Set<String>>

    init(installed: Set<String>) {
        self.installed = Mutex(installed)
    }

    func contains(_ id: String) -> Bool { installed.withLock { $0.contains(id) } }
    func remove(_ id: String) { installed.withLock { _ = $0.remove(id) } }
}
