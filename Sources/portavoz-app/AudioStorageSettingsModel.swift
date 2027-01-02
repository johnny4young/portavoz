import ApplicationKit
import Foundation
import Observation
import PortavozCore

@MainActor
protocol AudioStorageSettingsClient: Sendable {
    func loadLocation() async -> RecordingStorageLocation
    func loadFootprint() async throws -> RecordingStorageFootprint
    func moveStorage(
        to destination: URL?,
        progress: @escaping @MainActor (RecordingStorageProgress) -> Void
    ) async throws -> (location: RecordingStorageLocation, recordingCount: Int)
    func forgetUnavailableRoot() async throws -> RecordingStorageLocation
    func compressBatch(
        directories: [String]?,
        includeRecent: Bool,
        progress: @escaping @MainActor (AudioBatchCompressionProgress) -> Void
    ) async throws -> AudioBatchCompressionResult
    func cleanOrphanAudioDirectories(_ confirmed: Set<String>) async throws -> CleanOrphanAudioResult
    func loadAutoCompression() -> AudioAutoCompressionSetting
    func saveAutoCompression(_ setting: AudioAutoCompressionSetting)
    func loadRetention() -> AudioRetentionSetting
    func saveRetention(_ setting: AudioRetentionSetting)
    func countExpiredAudioCandidates(for setting: AudioRetentionSetting) async throws -> Int
    func scheduleMaintenanceSweep()
    func notifyStorageChanged()
}

/// Pending confirmation details when enabling or shortening automatic audio deletion.
struct RetentionConfirmationRequest: Equatable, Sendable {
    let target: AudioRetentionSetting
    let affectedMeetingCount: Int
}

/// Process-scoped Settings owner for recording storage location, audio
/// footprint, automatic compression/retention policies, folder migration, and
/// cancellable batch compression. Lives on `AppServices` so closing Settings
/// never cancels an active batch or move.
@MainActor
@Observable
final class AudioStorageSettingsModel {
    private(set) var location: RecordingStorageLocation?
    private(set) var footprint: RecordingStorageFootprint?
    private(set) var isLoadingFootprint = false
    private(set) var footprintFailed = false
    private(set) var isMigrating = false
    private(set) var migrationStatus: String?
    /// Path of the disconnected folder the open "use default folder" dialog describes.
    private(set) var disconnectedRootToForget: String?
    private(set) var isCompressingBatch = false
    private(set) var batchProgress: AudioBatchCompressionProgress?
    private(set) var batchStatus: String?
    private(set) var isShowingRecentBatchConfirmation = false
    /// Snapshot of the recent meetings the confirmation dialog described.
    private(set) var recentBatchOffer: RecordingStorageFootprint?
    private(set) var autoCompression: AudioAutoCompressionSetting
    private(set) var retention: AudioRetentionSetting
    private(set) var pendingRetentionConfirmation: RetentionConfirmationRequest?
    private(set) var isCountingRetentionImpact = false
    private(set) var retentionStatus: String?
    private(set) var isCleaningOrphans = false
    private(set) var isShowingOrphanCleanupConfirmation = false
    /// What the dialog showed; a refresh behind it must not widen the deletion.
    private(set) var orphanCleanupOffer: RecordingStorageFootprint?
    private(set) var orphanCleanupStatus: String?

    @ObservationIgnored private let client: any AudioStorageSettingsClient
    @ObservationIgnored private var refreshTask: Task<Void, Never>?
    @ObservationIgnored private var batchTask: Task<Void, Never>?
    @ObservationIgnored private var migrationTask: Task<Void, Never>?
    @ObservationIgnored private var orphanCleanupTask: Task<Void, Never>?
    @ObservationIgnored private var retentionCountTask: Task<Void, Never>?
    @ObservationIgnored private var retentionCountGeneration = 0

    init(client: any AudioStorageSettingsClient) {
        self.client = client
        self.autoCompression = client.loadAutoCompression()
        self.retention = client.loadRetention()
    }

    var isBusy: Bool { isMigrating || isCompressingBatch || isCleaningOrphans }
    var unavailableCustomRootPath: String? {
        location?.unavailableCustomRootPath ?? footprint?.unavailableCustomRootPath
    }
    var isCustomRootUnavailable: Bool { unavailableCustomRootPath != nil }
    var canChangeLocation: Bool { !isBusy && location != nil && !isCustomRootUnavailable }
    var showsUseDefaultLocationAction: Bool {
        location?.isCustom == true || isCustomRootUnavailable
    }

    /// Runs in its own task, so a cancelled batch still gets a fresh footprint.
    func refresh() async {
        if let refreshTask {
            await refreshTask.value
            return
        }
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.performRefresh()
        }
        refreshTask = task
        await task.value
    }

    /// A scan that started before the change holds old numbers: let it finish,
    /// then scan again.
    func refreshAfterChange() async {
        await refreshTask?.value
        await refresh()
    }

    func setAutoCompression(_ setting: AudioAutoCompressionSetting) {
        guard setting != autoCompression else { return }
        autoCompression = setting
        client.saveAutoCompression(setting)
        if setting != .manual {
            client.scheduleMaintenanceSweep()
        }
    }

    func requestRetentionChange(to setting: AudioRetentionSetting) {
        guard setting != retention else { return }
        retentionStatus = nil
        retentionCountTask?.cancel()
        retentionCountTask = nil
        retentionCountGeneration += 1

        guard setting.requiresConfirmation(changingFrom: retention) else {
            pendingRetentionConfirmation = nil
            isCountingRetentionImpact = false
            retention = setting
            client.saveRetention(setting)
            if setting != .keep {
                client.scheduleMaintenanceSweep()
            }
            return
        }

        let generation = retentionCountGeneration
        isCountingRetentionImpact = true
        retentionCountTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                if self.retentionCountGeneration == generation {
                    self.isCountingRetentionImpact = false
                    self.retentionCountTask = nil
                }
            }
            do {
                let count = try await self.client.countExpiredAudioCandidates(for: setting)
                guard !Task.isCancelled, self.retentionCountGeneration == generation else { return }
                self.pendingRetentionConfirmation = RetentionConfirmationRequest(
                    target: setting,
                    affectedMeetingCount: count)
            } catch is CancellationError {
                return
            } catch {
                guard self.retentionCountGeneration == generation else { return }
                self.retentionStatus = UseCaseErrorMessages.describe(error)
            }
        }
    }

    func confirmPendingRetentionChange() {
        guard let pending = pendingRetentionConfirmation else { return }
        pendingRetentionConfirmation = nil
        retentionStatus = nil
        retention = pending.target
        client.saveRetention(pending.target)
        client.scheduleMaintenanceSweep()
    }

    func cancelPendingRetentionChange() {
        retentionCountGeneration += 1
        retentionCountTask?.cancel()
        retentionCountTask = nil
        isCountingRetentionImpact = false
        pendingRetentionConfirmation = nil
    }

    /// Awaits any in-flight retention impact count (for deterministic tests).
    func waitForRetentionCount() async {
        await retentionCountTask?.value
    }

    func startBatchCompression() {
        guard !isBusy else { return }
        if footprint?.isCustomRootUnavailable == true { return }
        isCompressingBatch = true
        batchStatus = nil
        let initialTotal = footprint?.compressibleMeetingCount ?? 0
        batchProgress = AudioBatchCompressionProgress(
            completed: 0, total: initialTotal, compressedCount: 0, bytesFreed: 0)

        batchTask = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.performBatchCompression(directories: nil, includeRecent: false)
        }
    }

    func requestRecentBatchCompression() {
        guard !isBusy else { return }
        guard let footprint,
              !footprint.isCustomRootUnavailable,
              footprint.recentUncompressedMeetingCount > 0,
              !footprint.recentUncompressedDirectories.isEmpty
        else { return }
        recentBatchOffer = footprint
        isShowingRecentBatchConfirmation = true
    }

    func cancelRecentBatchCompression() {
        isShowingRecentBatchConfirmation = false
        recentBatchOffer = nil
    }

    func confirmRecentBatchCompression() {
        isShowingRecentBatchConfirmation = false
        guard !isBusy, let offer = recentBatchOffer else { return }
        recentBatchOffer = nil
        if footprint?.isCustomRootUnavailable == true { return }
        let directories = offer.recentUncompressedDirectories
        guard !directories.isEmpty else { return }
        isCompressingBatch = true
        batchStatus = nil
        batchProgress = AudioBatchCompressionProgress(
            completed: 0, total: directories.count, compressedCount: 0, bytesFreed: 0)

        batchTask = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.performBatchCompression(directories: directories, includeRecent: true)
        }
    }

    func cancelBatchCompression() {
        batchTask?.cancel()
    }

    func requestOrphanCleanup() {
        guard !isBusy else { return }
        guard let footprint,
              !footprint.isCustomRootUnavailable,
              footprint.orphanDirectoryCount > 0
        else { return }
        orphanCleanupStatus = nil
        orphanCleanupOffer = footprint
        isShowingOrphanCleanupConfirmation = true
    }

    func cancelOrphanCleanupConfirmation() {
        isShowingOrphanCleanupConfirmation = false
    }

    func confirmOrphanCleanup() {
        isShowingOrphanCleanupConfirmation = false
        guard !isBusy, let offer = orphanCleanupOffer else { return }
        orphanCleanupOffer = nil
        if footprint?.isCustomRootUnavailable == true { return }
        isCleaningOrphans = true
        orphanCleanupStatus = nil

        orphanCleanupTask = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.performOrphanCleanup(offer.orphanDirectories)
        }
    }

    /// Awaits any in-flight orphan cleanup task (for deterministic tests).
    func waitForOrphanCleanup() async {
        await orphanCleanupTask?.value
    }

    func moveRecordings(to destination: URL?) {
        guard !isBusy else { return }
        isMigrating = true
        migrationStatus = L10n.text("Preparing…")

        migrationTask = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.performMigration(to: destination)
        }
    }

    /// Checks the disk first: the drive may have come or gone since the last refresh.
    func requestDefaultFolder() {
        guard !isBusy else { return }
        isMigrating = true
        let showedDisconnectedRoot = isCustomRootUnavailable
        migrationTask = Task { @MainActor [weak self] in
            guard let self else { return }
            location = await client.loadLocation()
            if location?.unavailableCustomRootPath == nil, !showedDisconnectedRoot {
                migrationStatus = L10n.text("Preparing…")
                await performMigration(to: nil)
                return
            }
            disconnectedRootToForget = location?.unavailableCustomRootPath
            isMigrating = false
            migrationTask = nil
            if (disconnectedRootToForget != nil) != showedDisconnectedRoot { await refreshAfterChange() }
        }
    }

    func cancelDefaultFolder() {
        disconnectedRootToForget = nil
    }

    func confirmDefaultFolder() {
        disconnectedRootToForget = nil
        guard !isBusy else { return }
        isMigrating = true
        migrationTask = Task { @MainActor [weak self] in
            await self?.performForgetRoot()
        }
    }

    /// Cheap check for a drive that was connected or disconnected; rescans only when that changed.
    func refreshIfRootAvailabilityChanged() async {
        await refreshTask?.value
        let known = unavailableCustomRootPath
        guard await client.loadLocation().unavailableCustomRootPath != known else { return }
        await refreshAfterChange()
    }

    /// Awaits any in-flight batch task (primarily for deterministic tests).
    func waitForBatch() async {
        await batchTask?.value
    }

    /// Awaits any in-flight migration task (primarily for deterministic tests).
    func waitForMigration() async {
        await migrationTask?.value
    }

    private func performRefresh() async {
        defer { refreshTask = nil }
        isLoadingFootprint = true
        defer { isLoadingFootprint = false }
        location = await client.loadLocation()
        if location?.unavailableCustomRootPath == nil { disconnectedRootToForget = nil }
        do {
            footprint = try await client.loadFootprint()
            footprintFailed = false
        } catch {
            // A stale or missing figure must not look like a scan in progress.
            footprint = nil
            footprintFailed = true
        }
        withdrawStaleOrphanOffer()
        withdrawStaleRecentBatchOffer()
    }

    /// An open confirmation must not outlive the leftovers it describes, nor
    /// come back later with the old offer.
    private func withdrawStaleOrphanOffer() {
        if let footprint, !footprint.isCustomRootUnavailable, footprint.orphanDirectoryCount > 0 { return }
        isShowingOrphanCleanupConfirmation = false
        orphanCleanupOffer = nil
    }

    private func withdrawStaleRecentBatchOffer() {
        if let offer = recentBatchOffer,
           let footprint,
           !footprint.isCustomRootUnavailable,
           footprint.recentUncompressedMeetingCount > 0,
           !Set(offer.recentUncompressedDirectories).isDisjoint(with: footprint.recentUncompressedDirectories) {
            return
        }
        isShowingRecentBatchConfirmation = false
        recentBatchOffer = nil
    }

    private func performBatchCompression(directories: [String]?, includeRecent: Bool) async {
        defer {
            isCompressingBatch = false
            batchProgress = nil
            batchTask = nil
        }
        do {
            let result = try await client.compressBatch(
                directories: directories,
                includeRecent: includeRecent
            ) { [weak self] update in
                self?.batchProgress = update
            }
            batchStatus = Self.formatBatchResult(result)
            client.notifyStorageChanged()
            await refreshAfterChange()
        } catch is CancellationError {
            batchStatus = L10n.text("Compression cancelled.")
            await refreshAfterChange()
        } catch {
            batchStatus = UseCaseErrorMessages.describe(error)
        }
    }

    private func performOrphanCleanup(_ confirmed: Set<String>) async {
        defer {
            isCleaningOrphans = false
            orphanCleanupTask = nil
        }
        do {
            let result = try await client.cleanOrphanAudioDirectories(confirmed)
            orphanCleanupStatus = Self.formatOrphanCleanupResult(result)
            client.notifyStorageChanged()
            await refreshAfterChange()
        } catch is CancellationError {
            await refreshAfterChange()
        } catch {
            orphanCleanupStatus = UseCaseErrorMessages.describe(error)
        }
    }

    private func performMigration(to destination: URL?) async {
        defer {
            isMigrating = false
            migrationTask = nil
        }
        do {
            let update = try await client.moveStorage(to: destination) { [weak self] progress in
                self?.migrationStatus = L10n.format(
                    "Moving recording %d of %d…",
                    progress.completed,
                    progress.total)
            }
            location = update.location
            migrationStatus = update.recordingCount > 0
                ? L10n.format("Done: moved %d recording(s).", update.recordingCount)
                : L10n.text("Done: folder updated.")
            client.notifyStorageChanged()
            await refreshAfterChange()
        } catch ManageRecordingStorageError.recordingsStranded(let count, let path) {
            migrationStatus = L10n.format(
                // swiftlint:disable:next line_length
                "%d recording(s) were moved to %@ and could not be put back. They are safe there: move them into the Audio folder of your recordings location, or point Portavoz at that folder.",
                count, path)
        } catch {
            migrationStatus = L10n.format(
                // swiftlint:disable:next line_length
                "Migration failed: %@. Nothing was lost — recordings that were not moved are still read from the previous folder; you can retry.",
                UseCaseErrorMessages.describe(error))
            await refreshIfRootAvailabilityChanged()
        }
    }

    private func performForgetRoot() async {
        defer {
            isMigrating = false
            migrationTask = nil
        }
        do {
            let updated = try await client.forgetUnavailableRoot()
            location = updated
            migrationStatus = updated.isCustom ? nil : L10n.text("Done: folder updated.")
            client.notifyStorageChanged()
            await refreshAfterChange()
        } catch {
            migrationStatus = UseCaseErrorMessages.describe(error)
        }
    }
}

extension AudioStorageSettingsModel {
    static func formatOrphanCleanupResult(_ result: CleanOrphanAudioResult) -> String {
        var parts: [String] = []
        let size = ByteCountFormatter.string(fromByteCount: result.trashedBytes, countStyle: .file)
        if result.trashedCount == 1 {
            parts.append(L10n.format(
                "Moved 1 leftover audio folder (%@) to the macOS Trash. Empty it to free the space.", size))
        } else if result.trashedCount > 1 {
            parts.append(L10n.format(
                "Moved %d leftover audio folders (%@) to the macOS Trash. Empty it to free the space.",
                result.trashedCount,
                size))
        }
        if result.skippedCount == 1 {
            parts.append(L10n.text("1 folder skipped."))
        } else if result.skippedCount > 1 {
            parts.append(L10n.format("%d folders skipped.", result.skippedCount))
        }
        if result.failedCount == 1 {
            parts.append(L10n.text(
                "1 folder couldn't be moved to the macOS Trash and stays where it was."))
        } else if result.failedCount > 1 {
            parts.append(L10n.format(
                "%d folders couldn't be moved to the macOS Trash and stay where they were.",
                result.failedCount))
        }
        return parts.isEmpty
            ? L10n.text("No leftover audio folders to clean up.")
            : parts.joined(separator: " ")
    }

    static func forgetRootMessage(path: String, retention: AudioRetentionSetting) -> String {
        let message = L10n.format(
            // swiftlint:disable:next line_length
            "Recordings stored on %@ won't be found until you reconnect that folder and choose it again. New recordings will be saved in the default folder.",
            path)
        guard retention != .keep else { return message }
        return message + " " + L10n.text(
            // swiftlint:disable:next line_length
            "Automatic audio deletion is on: Portavoz will stop tracking recordings there that pass its limit, even after you reconnect it.")
    }

    static func formatBatchResult(_ result: AudioBatchCompressionResult) -> String {
        var parts = batchSummary(result).map { [$0] } ?? []
        if result.skippedCount == 1 {
            parts.append(L10n.text("1 meeting skipped."))
        } else if result.skippedCount > 1 {
            parts.append(L10n.format("%d meetings skipped.", result.skippedCount))
        }
        if result.failedCount == 1 {
            parts.append(L10n.text("1 meeting couldn't be compressed."))
        } else if result.failedCount > 1 {
            parts.append(L10n.format("%d meetings couldn't be compressed.", result.failedCount))
        }
        return parts.isEmpty
            ? L10n.text("No recordings older than 7 days are ready to compress.")
            : parts.joined(separator: " ")
    }

    private static func batchSummary(_ result: AudioBatchCompressionResult) -> String? {
        let freed = ByteCountFormatter.string(fromByteCount: result.bytesFreed, countStyle: .file)
        if result.wasCancelled {
            return L10n.format(
                "Cancelled — meetings compressed: %d of %d (%@ freed).",
                result.compressedCount,
                result.totalCandidates,
                freed)
        }
        if result.stoppedForRecording {
            return L10n.format(
                "Paused for recording — meetings compressed: %d of %d (%@ freed).",
                result.compressedCount,
                result.totalCandidates,
                freed)
        }
        if result.compressedCount == 0 { return nil }
        if result.compressedCount == 1 {
            return L10n.format("Compressed 1 meeting — %@ freed.", freed)
        }
        return L10n.format("Compressed %d meetings — %@ freed.", result.compressedCount, freed)
    }
}
