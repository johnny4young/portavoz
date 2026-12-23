import Foundation
import ModelStoreKit
import Observation
import PortavozCore
import Synchronization

/// Bytes reported by one install attempt of an embedded MLX model.
struct MLXDownloadProgress: Sendable, Equatable {
    let completedBytes: Int64
    let totalBytes: Int64
    let currentPath: String
}

enum MLXDownloadState: Equatable, Sendable {
    case idle
    case downloading(completedBytes: Int64, totalBytes: Int64)
    /// Only whole files that already passed their hash survive a pause.
    case paused(keptBytes: Int64, totalBytes: Int64)
    case failed(message: String)

    var fraction: Double {
        switch self {
        case .downloading(let done, let total) where total > 0,
             .paused(let done, let total) where total > 0:
            min(1, Double(done) / Double(total))
        default:
            0
        }
    }
}

/// The store fetches files in manifest order and keeps each one once hashed,
/// so the bytes completed when a new file starts are exactly what a pause keeps.
struct MLXDownloadProgressTracker: Sendable, Equatable {
    private(set) var keptBytes: Int64
    private(set) var completedBytes: Int64
    private(set) var totalBytes: Int64
    private var currentPath: String?

    init(keptBytes: Int64, totalBytes: Int64) {
        self.keptBytes = keptBytes
        completedBytes = keptBytes
        self.totalBytes = totalBytes
    }

    mutating func record(_ progress: MLXDownloadProgress) {
        if progress.currentPath != currentPath {
            currentPath = progress.currentPath
            keptBytes = progress.completedBytes
        }
        completedBytes = progress.completedBytes
        if progress.totalBytes > 0 { totalBytes = progress.totalBytes }
    }
}

/// Side effects of the MLX picker. Production wraps `VerifiedModelLifecycle`;
/// tests and the XCUITest fixture inject deterministic fakes.
@MainActor
struct MLXModelLibraryClient {
    /// `fresh` drops cached evidence so the store rechecks its fingerprints.
    var verify: @Sendable (ModelDescriptor, _ fresh: Bool) async -> Bool
    var install: @Sendable (
        ModelDescriptor,
        _ progress: @escaping @Sendable (MLXDownloadProgress) -> Void
    ) async throws -> Void
    var remove: @Sendable (ModelDescriptor) async throws -> Void
    /// Frees the resident runtime only when it holds this model's directory.
    var releaseRuntime: @MainActor (ModelDescriptor) async throws -> Void
}

/// Active and pending profile IDs. Disposable automation reads and writes only
/// the volatile argument domain, so the host's choice neither leaks in nor changes.
@MainActor
struct MLXModelSelectionStore {
    static let activeKey = "selectedMLXModelID"
    static let targetKey = "pendingMLXModelID"

    let defaults: UserDefaults
    let temporary: Bool

    var activeID: String? { read(Self.activeKey) }
    var targetID: String? { read(Self.targetKey) }

    func setActiveID(_ id: String?) { write(id, forKey: Self.activeKey) }
    func setTargetID(_ id: String?) { write(id, forKey: Self.targetKey) }

    private func read(_ key: String) -> String? {
        let value = temporary
            ? defaults.volatileDomain(forName: UserDefaults.argumentDomain)[key] as? String
            : defaults.string(forKey: key)
        guard let value, !value.isEmpty else { return nil }
        return value
    }

    private func write(_ value: String?, forKey key: String) {
        guard temporary else {
            if let value {
                defaults.set(value, forKey: key)
            } else {
                defaults.removeObject(forKey: key)
            }
            return
        }
        var overrides = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
        overrides[key] = value
        defaults.setVolatileDomain(overrides, forName: UserDefaults.argumentDomain)
    }
}

/// App-scoped owner of the embedded MLX profiles: which one summaries use,
/// which one is pending download, and every download's pausable state.
/// Settings rows only render this state, so leaving Settings never stops,
/// hides or blocks a download.
@MainActor
@Observable
final class MLXModelLibrary {
    private(set) var installedIDs: Set<String> = []
    private(set) var checkedIDs: Set<String> = []
    private(set) var retiredInstalled: [ModelDescriptor] = []
    private(set) var downloads: [String: MLXDownloadState] = [:]
    /// The verified model summaries use.
    private(set) var activeID: String?
    /// A chosen profile that becomes active once its download verifies.
    private(set) var targetID: String?
    private(set) var deletingIDs: Set<String> = []
    private(set) var errorMessage: String?
    let capacity: AppModelMemoryCapacity

    private enum Intent: Equatable { case download, pause, cancel }

    private struct DownloadRun {
        let generation: UUID
        var intent: Intent
        var keptBytes: Int64
        /// A resume that fails stays paused, so its kept files stay discardable.
        var resumed = false
        var task: Task<Void, Never>?
    }

    @ObservationIgnored private let client: MLXModelLibraryClient
    @ObservationIgnored private let selection: MLXModelSelectionStore
    @ObservationIgnored private var runs: [String: DownloadRun] = [:] {
        didSet {
            let intents = runs.mapValues(\.intent)
            if intents != runIntents { runIntents = intents }
        }
    }
    /// Observed mirror of `runs`, so a run that ends re-enables its row's actions.
    private var runIntents: [String: Intent] = [:]
    @ObservationIgnored private var checks: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var evidenceEpochs: [String: Int] = [:]
    @ObservationIgnored private var selectionEpoch = 0
    @ObservationIgnored private var reconciliation: Task<Void, Never>?
    @ObservationIgnored private var reconciled = false

    init(
        client: MLXModelLibraryClient,
        selection: MLXModelSelectionStore,
        capacity: AppModelMemoryCapacity
    ) {
        self.client = client
        self.selection = selection
        self.capacity = capacity
        activeID = ModelCatalog.mlxSummaryProfile(id: selection.activeID)?.id
        let target = ModelCatalog.mlxSummaryProfile(id: selection.targetID)
        targetID = target?.id == activeID ? nil : target?.id
        // A choice an earlier release allowed may no longer fit this Mac.
        if let target, !fitsMemory(target) { setTarget(nil) }
    }

    // MARK: - Derived state

    var recommendedProfile: MLXSummaryProfile {
        ModelCatalog.recommendedMLXSummaryProfile(physicalMemoryGB: capacity.wholeGiB)
    }

    var activeProfile: MLXSummaryProfile? { ModelCatalog.mlxSummaryProfile(id: activeID) }
    var targetProfile: MLXSummaryProfile? { ModelCatalog.mlxSummaryProfile(id: targetID) }

    /// The radio: a pending choice, then the model in use, then the fit for this Mac.
    var displayedProfile: MLXSummaryProfile {
        targetProfile ?? activeProfile ?? recommendedProfile
    }

    /// Summaries keep the model in use while a pending choice downloads, and
    /// prefer any model known installed over one only chosen or recommended.
    var summaryProfile: MLXSummaryProfile {
        activeProfile ?? bestInstalledProfile ?? displayedProfile
    }

    private var bestInstalledProfile: MLXSummaryProfile? {
        fallbackProfiles.first { installedIDs.contains($0.id) }
    }

    var activeIsInstalled: Bool { activeID.map(installedIDs.contains) ?? false }

    var isDownloadInFlight: Bool { runIntents.values.contains(.download) }

    func state(for id: String) -> MLXDownloadState { downloads[id] ?? .idle }

    /// False while this model's previous run is still unwinding, so a new
    /// install can never race the cleanup of a cancelled one.
    func isBusy(_ id: String) -> Bool { runIntents[id] != nil || deletingIDs.contains(id) }

    func canStartDownload(_ profile: MLXSummaryProfile) -> Bool {
        fitsMemory(profile)
            && !installedIDs.contains(profile.id)
            && !isBusy(profile.id)
            && !isDownloadInFlight
    }

    // MARK: - Verification

    /// Launch verifies what summaries will use: the stored model, else the largest
    /// installed profile that fits, else the smallest installed. A model too large
    /// for live answers also has Compact verified afterwards. Missing models cost
    /// no hashing.
    func reconcileActiveIfNeeded() async {
        if let reconciliation { return await reconciliation.value }
        guard !reconciled else { return }
        let task = Task {
            await self.reconcile(keepingMissingChoiceAsTarget: true)
            self.reconciled = true
            self.reconciliation = nil
            self.verifyCompactForCapture()
        }
        reconciliation = task
        await task.value
    }

    /// Bounded so a slow first verification never stalls a summary; on timeout
    /// `summaryProfile` still prefers a model already known installed.
    func awaitLaunchCheck(timeout: Duration) async {
        guard !reconciled else { return }
        let (signal, done) = AsyncStream<Void>.makeStream()
        Task {
            await self.reconcileActiveIfNeeded()
            done.finish()
        }
        let deadline = Task {
            try? await Task.sleep(for: timeout)
            done.finish()
        }
        for await _ in signal {}
        deadline.cancel()
    }

    /// Rechecks one model each time Settings shows it, so files removed outside
    /// the app stop reading as installed. A downloading model is never awaited.
    func refresh(_ descriptor: ModelDescriptor) async {
        let id = descriptor.id
        guard runs[id] == nil else { return }
        let installed = await check(descriptor, fresh: true)
        guard !installed, activeID == id, !isBusy(id) else { return }
        selectionEpoch += 1
        activate(nil)
        await reconcile(keepingMissingChoiceAsTarget: false)
    }

    // MARK: - Selection

    func select(_ profile: MLXSummaryProfile) {
        selectionEpoch += 1
        errorMessage = nil
        if installedIDs.contains(profile.id) {
            activate(profile.id)
            setTarget(nil)
        } else if profile.id == activeID {
            setTarget(nil)
        } else if fitsMemory(profile) {
            setTarget(profile.id)
        }
    }

    func applyRecommendation(freeDiskGB: Int? = nil) {
        select(recommendedProfile(freeDiskGB: freeDiskGB))
    }

    /// Automation pins its model so evidence never depends on this Mac's
    /// recommendation or on launch-check timing.
    func pin(_ profile: MLXSummaryProfile) {
        selectionEpoch += 1
        setTarget(nil)
        activate(profile.id)
    }

    // MARK: - Downloads

    func startDownload(_ profile: MLXSummaryProfile) {
        let id = profile.id
        guard canStartDownload(profile) else { return }
        errorMessage = nil
        let total = Int64(profile.totalSizeBytes)
        let paused = if case .paused = state(for: id) { true } else { false }
        let kept: Int64 = if case .paused(let bytes, _) = state(for: id) { bytes } else { 0 }
        selectionEpoch += 1
        if activeID != id { setTarget(id) }
        evidenceEpochs[id, default: 0] += 1
        downloads[id] = .downloading(completedBytes: kept, totalBytes: total)
        let generation = UUID()
        runs[id] = DownloadRun(
            generation: generation,
            intent: .download,
            keptBytes: kept,
            resumed: paused)
        runs[id]?.task = Task {
            await self.download(profile, keptBytes: kept, generation: generation)
        }
    }

    /// Stops the transfer; files already verified stay for Resume.
    func pause(_ profile: MLXSummaryProfile) {
        guard var run = runs[profile.id], run.intent == .download else { return }
        run.intent = .pause
        runs[profile.id] = run
        downloads[profile.id] = .paused(
            keptBytes: run.keptBytes,
            totalBytes: Int64(profile.totalSizeBytes))
        run.task?.cancel()
    }

    /// Stops the transfer, discards kept files and drops the pending choice.
    /// Kept files live in the shared store, so another app's partial download
    /// of the same model is discarded too and only costs it bandwidth.
    func cancel(_ profile: MLXSummaryProfile) {
        let id = profile.id
        selectionEpoch += 1
        if targetID == id { setTarget(nil) }
        let mayHaveKeptFiles = switch state(for: id) {
        case .paused, .failed: true
        case .idle, .downloading: false
        }
        downloads[id] = nil
        if var run = runs[id] {
            run.intent = .cancel
            runs[id] = run
            run.task?.cancel()
        } else if mayHaveKeptFiles, !installedIDs.contains(id) {
            let generation = UUID()
            runs[id] = DownloadRun(generation: generation, intent: .cancel, keptBytes: 0)
            runs[id]?.task = Task {
                await self.discardPartial(profile, generation: generation)
            }
        }
    }

    // MARK: - Removal

    func delete(_ descriptor: ModelDescriptor) async {
        let id = descriptor.id
        guard !isBusy(id) else { return }
        deletingIDs.insert(id)
        defer { deletingIDs.remove(id) }
        errorMessage = nil
        do {
            try await client.releaseRuntime(descriptor)
            try await client.remove(descriptor)
        } catch {
            errorMessage = error.localizedDescription
            return
        }
        evidenceEpochs[id, default: 0] += 1
        installedIDs.remove(id)
        checkedIDs.insert(id)
        retiredInstalled.removeAll { $0.id == id }
        downloads[id] = nil
        guard activeID == id else { return }
        selectionEpoch += 1
        activate(nil)
        await reconcile(keepingMissingChoiceAsTarget: false)
    }

    // MARK: - Internals

    private func activate(_ id: String?) {
        activeID = id
        if selection.activeID != id { selection.setActiveID(id) }
        if let id, targetID == id { setTarget(nil) }
    }

    private func setTarget(_ id: String?) {
        targetID = id
        if selection.targetID != id { selection.setTargetID(id) }
    }

    private func reconcile(keepingMissingChoiceAsTarget: Bool) async {
        let epoch = selectionEpoch
        let stored = activeProfile
        var candidates = stored.map { [$0] } ?? []
        candidates += fallbackProfiles.filter { $0.id != stored?.id }
        var found: MLXSummaryProfile?
        for candidate in candidates where runs[candidate.id] == nil {
            if await check(candidate.descriptor, fresh: false) {
                found = candidate
                break
            }
        }
        // A choice made meanwhile wins, but summaries still need a model.
        guard epoch == selectionEpoch else {
            if let found, !hasUsableActive { activate(found.id) }
            return
        }
        // An older release stored a choice it never downloaded; keep it pending.
        if keepingMissingChoiceAsTarget, let stored, found?.id != stored.id,
           targetID == nil, fitsMemory(stored) {
            setTarget(stored.id)
        }
        activate(found?.id)
    }

    @discardableResult
    private func check(_ descriptor: ModelDescriptor, fresh: Bool) async -> Bool {
        let id = descriptor.id
        if !fresh, checkedIDs.contains(id) { return isInstalled(id) }
        if let running = checks[id] {
            await running.value
            return isInstalled(id)
        }
        let epoch = evidenceEpochs[id, default: 0]
        let verify = client.verify
        let task = Task {
            let installed = await verify(descriptor, fresh)
            self.finishCheck(descriptor, installed: installed, epoch: epoch)
        }
        checks[id] = task
        await task.value
        return isInstalled(id)
    }

    private func isInstalled(_ id: String) -> Bool {
        installedIDs.contains(id) || retiredInstalled.contains { $0.id == id }
    }

    private func finishCheck(_ descriptor: ModelDescriptor, installed: Bool, epoch: Int) {
        let id = descriptor.id
        checks[id] = nil
        // A download or removal since this check began owns the newer truth.
        guard evidenceEpochs[id, default: 0] == epoch else { return }
        checkedIDs.insert(id)
        guard ModelCatalog.mlxSummaryProfile(id: id) != nil else {
            retiredInstalled.removeAll { $0.id == id }
            if installed { retiredInstalled.append(descriptor) }
            return
        }
        if installed {
            installedIDs.insert(id)
            if targetID == id { activate(id) }
        } else {
            installedIDs.remove(id)
        }
    }

    private func download(
        _ profile: MLXSummaryProfile,
        keptBytes: Int64,
        generation: UUID
    ) async {
        let (stream, continuation) = AsyncStream.makeStream(
            of: MLXDownloadProgressTracker.self,
            bufferingPolicy: .bufferingNewest(1))
        let recorder = MLXDownloadProgressRecorder(
            keptBytes: keptBytes,
            totalBytes: Int64(profile.totalSizeBytes))
        let descriptor = profile.descriptor
        let install = client.install
        async let failure = Self.install(
            descriptor,
            using: install,
            recorder: recorder,
            continuation: continuation)
        for await snapshot in stream {
            applyProgress(snapshot, to: profile.id, generation: generation)
        }
        let error = await failure
        await finishDownload(
            profile,
            generation: generation,
            keptBytes: recorder.snapshot.keptBytes,
            error: error)
    }

    nonisolated private static func install(
        _ descriptor: ModelDescriptor,
        using install: @Sendable (
            ModelDescriptor,
            @escaping @Sendable (MLXDownloadProgress) -> Void
        ) async throws -> Void,
        recorder: MLXDownloadProgressRecorder,
        continuation: AsyncStream<MLXDownloadProgressTracker>.Continuation
    ) async -> (any Error)? {
        defer { continuation.finish() }
        do {
            try await install(descriptor) { progress in
                continuation.yield(recorder.record(progress))
            }
            return nil
        } catch {
            return error
        }
    }

    private func applyProgress(
        _ snapshot: MLXDownloadProgressTracker,
        to id: String,
        generation: UUID
    ) {
        guard var run = runs[id], run.generation == generation else { return }
        run.keptBytes = snapshot.keptBytes
        runs[id] = run
        guard run.intent == .download else { return }
        let next = MLXDownloadState.downloading(
            completedBytes: snapshot.completedBytes,
            totalBytes: snapshot.totalBytes)
        // Per-mille steps are enough for the bar and keep redraws bounded.
        if Int(next.fraction * 1000) != Int(state(for: id).fraction * 1000)
            || !state(for: id).isDownloading {
            downloads[id] = next
        }
    }

    private func finishDownload(
        _ profile: MLXSummaryProfile,
        generation: UUID,
        keptBytes: Int64,
        error: (any Error)?
    ) async {
        let id = profile.id
        guard let run = runs[id], run.generation == generation else { return }
        guard let error else {
            // Past the store's commit point a late pause or cancel cannot undo it.
            runs[id] = nil
            downloads[id] = nil
            markInstalled(profile)
            return
        }
        let total = Int64(profile.totalSizeBytes)
        // An install that did not commit leaves this model not installed.
        checkedIDs.insert(id)
        installedIDs.remove(id)
        switch run.intent {
        case .download where error is CancellationError, .pause:
            runs[id] = nil
            downloads[id] = .paused(keptBytes: keptBytes, totalBytes: total)
        case .download where run.resumed:
            runs[id] = nil
            downloads[id] = .paused(keptBytes: keptBytes, totalBytes: total)
            errorMessage = Self.failureMessage(error)
        case .download:
            runs[id] = nil
            downloads[id] = .failed(message: Self.failureMessage(error))
        case .cancel:
            await discardPartial(profile, generation: generation)
        }
    }

    private func discardPartial(_ profile: MLXSummaryProfile, generation: UUID) async {
        // Unclaimed kept files are also collected by age, so a failed
        // discard only delays reclaiming that space.
        try? await client.remove(profile.descriptor)
        guard runs[profile.id]?.generation == generation else { return }
        runs[profile.id] = nil
    }

    private func markInstalled(_ profile: MLXSummaryProfile) {
        let id = profile.id
        evidenceEpochs[id, default: 0] += 1
        checkedIDs.insert(id)
        installedIDs.insert(id)
        if targetID == id || !hasUsableActive {
            activate(id)
        }
    }

    private var hasUsableActive: Bool {
        guard let activeID else { return false }
        return installedIDs.contains(activeID) || !checkedIDs.contains(activeID)
    }

    private static func failureMessage(_ error: any Error) -> String {
        if ModelStore.isOutOfSpace(error as NSError) {
            return L10n.text("Not enough free disk space to finish this download.")
        }
        return L10n.format("Download failed: %@", error.localizedDescription)
    }

    static func bytesText(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}

extension MLXDownloadState {
    var isDownloading: Bool {
        if case .downloading = self { return true }
        return false
    }
}

/// The store's progress callback runs on the install path and must not block.
private final class MLXDownloadProgressRecorder: Sendable {
    private let tracker: Mutex<MLXDownloadProgressTracker>

    init(keptBytes: Int64, totalBytes: Int64) {
        tracker = Mutex(MLXDownloadProgressTracker(keptBytes: keptBytes, totalBytes: totalBytes))
    }

    func record(_ progress: MLXDownloadProgress) -> MLXDownloadProgressTracker {
        tracker.withLock { state in
            state.record(progress)
            return state
        }
    }

    var snapshot: MLXDownloadProgressTracker { tracker.withLock { $0 } }
}

extension MLXModelLibrary {
    func memoryFit(_ profile: MLXSummaryProfile) -> MLXMemoryFit {
        profile.memoryFit(physicalMemoryBytes: capacity.bytes)
    }

    /// The largest profile up to the recommended one that is installed or whose
    /// download leaves 1 GB free. An unknown disk never limits it.
    func recommendedProfile(freeDiskGB: Int?) -> MLXSummaryProfile {
        guard let freeDiskGB else { return recommendedProfile }
        return ModelCatalog.mlxSummaryProfiles.last {
            $0.minimumRAMGB <= recommendedProfile.minimumRAMGB
                && (installedIDs.contains($0.id)
                    || Int64($0.totalSizeBytes) <= Int64(freeDiskGB - 1) * 1_000_000_000)
        } ?? (activeIsInstalled ? activeProfile : nil) ?? ModelCatalog.mlxSummaryProfiles[0]
    }

    func fitsMemory(_ profile: MLXSummaryProfile) -> Bool {
        profile.fitsMemory(physicalMemoryBytes: capacity.bytes)
    }

    /// Models small enough to run while recording, the selected one first. One
    /// being installed is skipped: asking for it waits until the download ends.
    var liveCandidates: [ModelDescriptor] {
        ([summaryProfile] + ModelCatalog.mlxSummaryProfiles).map(\.descriptor).filter {
            UInt64($0.totalSizeBytes) <= ResourceGovernorPolicy.liveCaptureMaxMLXWeightsBytes && !isBusy($0.id)
        }
    }

    /// The largest that fits first; one that no longer fits still beats none.
    var fallbackProfiles: [MLXSummaryProfile] {
        let profiles = ModelCatalog.mlxSummaryProfiles
        return profiles.reversed().filter(fitsMemory) + profiles.filter { !fitsMemory($0) }
    }

    /// Hashed now, so the first live answer does not read 3 GB while recording.
    func verifyCompactForCapture() {
        guard activeExceedsLiveCap else { return }
        Task { await check(ModelCatalog.mlxQwen35, fresh: false) }
    }

    private var activeExceedsLiveCap: Bool {
        guard let active = activeProfile, installedIDs.contains(active.id) else { return false }
        return UInt64(active.totalSizeBytes) > ResourceGovernorPolicy.liveCaptureMaxMLXWeightsBytes
    }

    /// The model in use is too large to answer while recording and Compact,
    /// which could, is not installed.
    var liveAnswersNeedCompact: Bool {
        let compact = ModelCatalog.mlxQwen35.id
        return activeExceedsLiveCap && checkedIDs.contains(compact) && !installedIDs.contains(compact)
    }

    /// The row's note is true only while nothing else answers live either.
    func showsCompactNote(answersAvailable: Bool) -> Bool {
        !answersAvailable && liveAnswersNeedCompact
    }

    /// True when the active installed model exceeds comfortable RAM and the
    /// recommended profile is not already chosen.
    func shouldSuggestMigration(freeDiskGB: Int?) -> Bool {
        guard let active = activeProfile,
              installedIDs.contains(active.id),
              ![active.id, targetID].contains(recommendedProfile(freeDiskGB: freeDiskGB).id)
        else { return false }
        return memoryFit(active) != .normal
    }
}
