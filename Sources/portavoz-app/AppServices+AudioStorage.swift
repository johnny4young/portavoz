import ApplicationKit
import AudioPlaybackKit
import AVFoundation
import Foundation
import PortavozCore
import StorageKit

/// Device-local preference store for automatic audio compression and retention.
/// Reads volatile `PORTAVOZ_UI_TEST_DEFAULTS` overrides and avoids writing to
/// `UserDefaults.standard` when running against `-use-temp-store`.
struct AppAudioStoragePolicyStore: Sendable {
    private let usesTemporaryStore: Bool

    init(usesTemporaryStore: Bool) {
        self.usesTemporaryStore = usesTemporaryStore
    }

    func autoCompression(defaults: UserDefaults = .standard) -> AudioAutoCompressionSetting {
        AudioAutoCompressionSetting.decode(
            rawValue: readString(forKey: AudioAutoCompressionSetting.defaultsKey, defaults: defaults))
    }

    func setAutoCompression(
        _ setting: AudioAutoCompressionSetting,
        defaults: UserDefaults = .standard
    ) {
        guard !usesTemporaryStore else { return }
        defaults.set(setting.rawValue, forKey: AudioAutoCompressionSetting.defaultsKey)
    }

    func retention(defaults: UserDefaults = .standard) -> AudioRetentionSetting {
        AudioRetentionSetting.decode(
            rawValue: readString(forKey: AudioRetentionSetting.defaultsKey, defaults: defaults))
    }

    func setRetention(
        _ setting: AudioRetentionSetting,
        defaults: UserDefaults = .standard
    ) {
        guard !usesTemporaryStore else { return }
        defaults.set(setting.rawValue, forKey: AudioRetentionSetting.defaultsKey)
    }

    private func readString(forKey key: String, defaults: UserDefaults) -> String? {
        if usesTemporaryStore {
            return defaults.volatileDomain(forName: UserDefaults.argumentDomain)[key] as? String
        }
        return defaults.string(forKey: key)
    }
}

/// Filesystem adapter for day-based audio retention across active roots.
struct AppAudioRetentionFiles: AudioRetentionFiles {
    private let location: RecordingsLocation

    init(location: RecordingsLocation) {
        self.location = location
    }

    func unavailableCustomRootPath() async -> String? {
        location.unavailableConfiguredRoot()?.path
    }

    func removeAudioDirectory(_ relativePath: String) async throws {
        try location.removeAudioDirectory(relativePath)
    }
}

/// Filesystem adapter for orphan audio folder auditing and moves to the Trash.
struct AppOrphanAudioFiles: OrphanAudioFiles {
    private let location: RecordingsLocation
    private let trash: @Sendable (URL) throws -> Void

    init(
        location: RecordingsLocation,
        trash: @escaping @Sendable (URL) throws -> Void = {
            try FileManager.default.trashItem(at: $0, resultingItemURL: nil)
        }
    ) {
        self.location = location
        self.trash = trash
    }

    /// UI automation must never fill the user's real Trash.
    static func moveToScratchTrash(_ folder: URL) throws {
        let trash = folder.deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("scratch-trash", isDirectory: true)
        try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: folder, to: trash.appendingPathComponent(folder.lastPathComponent))
    }

    /// A disposable database references none of the real library's audio, so
    /// every recording there would look like a leftover.
    static func canAudit(usesTemporaryStore: Bool, location: RecordingsLocation) -> Bool {
        let libraryRoot = MeetingStore.defaultDatabaseURL.deletingLastPathComponent()
        return !usesTemporaryStore
            || location.defaultRoot.standardizedFileURL.path != libraryRoot.standardizedFileURL.path
    }

    func unavailableCustomRootPath() async -> String? {
        location.unavailableConfiguredRoot()?.path
    }

    func auditOrphanAudioDirectories(
        referencedDirectories: Set<String>,
        now: Date,
        graceInterval: TimeInterval
    ) async throws -> OrphanAudioAudit {
        try Task.checkCancellation()
        let currentLocation = location
        let auditTask = Task.detached(priority: .utility) {
            try Task.checkCancellation()
            return try currentLocation.auditOrphanAudioDirectories(
                referencedDirectories: referencedDirectories,
                now: now,
                graceInterval: graceInterval)
        }
        return try await withTaskCancellationHandler {
            try await auditTask.value
        } onCancel: {
            auditTask.cancel()
        }
    }

    func moveAudioDirectoryToTrash(_ relativePath: String) async throws -> AudioTrashOutcome {
        try Task.checkCancellation()
        let currentLocation = location
        let trash = trash
        return try await Task.detached(priority: .utility) {
            try currentLocation.trashAudioDirectory(relativePath, using: trash)
        }.value
    }
}

extension AppServices {
    var audioStoragePolicyStore: AppAudioStoragePolicyStore {
        AppAudioStoragePolicyStore(usesTemporaryStore: usesTemporaryMeetingStore)
    }

    func inspectRecordingStorageFootprint() async throws -> RecordingStorageFootprint {
        try await InspectRecordingStorageFootprint(
            candidates: store,
            scanner: AppRecordingStorageFootprintScanner(location: recordingsLocation),
            referencedDirectories: store,
            orphanFiles: AppOrphanAudioFiles.canAudit(
                usesTemporaryStore: usesTemporaryMeetingStore,
                location: recordingsLocation)
                ? AppOrphanAudioFiles(location: recordingsLocation) : nil,
            now: { [orphanAuditDate] in orphanAuditDate }
        ).execute(())
    }

    /// XCUITest cannot backdate a file's change time, so a disposable library
    /// moves the audit clock instead.
    private var orphanAuditDate: Date {
        let ages = usesTemporaryMeetingStore
            && ProcessInfo.processInfo.arguments.contains("-age-leftover-audio")
        return Date().addingTimeInterval(ages ? 2 * RecordingsLocation.defaultOrphanGraceInterval : 0)
    }

    func cleanOrphanAudioDirectories(_ confirmed: Set<String>) async throws -> CleanOrphanAudioResult {
        guard AppOrphanAudioFiles.canAudit(
            usesTemporaryStore: usesTemporaryMeetingStore,
            location: recordingsLocation) else {
            return CleanOrphanAudioResult()
        }
        return try await CleanOrphanAudioDirectories(
            referencedDirectories: store,
            files: usesTemporaryMeetingStore
                ? AppOrphanAudioFiles(
                    location: recordingsLocation,
                    trash: AppOrphanAudioFiles.moveToScratchTrash)
                : AppOrphanAudioFiles(location: recordingsLocation),
            activity: AppRecordingStorageActivity(recording: recording),
            playbackLeases: audioPlaybackLeases,
            storageMutex: recordingStorageMutex
        ).execute(CleanOrphanAudioRequest(confirmedDirectories: confirmed, now: orphanAuditDate))
    }

    func countExpiredAudioCandidates(
        for setting: AudioRetentionSetting,
        now: Date = Date()
    ) async throws -> Int {
        try await CountExpiredAudioCandidates(store: store).execute((setting, now))
    }

    func compressMeetingLibraryBatch(
        progress: @escaping @MainActor (AudioBatchCompressionProgress) -> Void
    ) async throws -> AudioBatchCompressionResult {
        try await CompressMeetingLibraryBatch(
            candidates: store,
            scanner: AppRecordingStorageFootprintScanner(location: recordingsLocation),
            resolver: AppMeetingAudioChannelResolver(location: recordingsLocation),
            compressor: AudioTranscoderMeetingCompressor(),
            compressionAdmission: store,
            assetStore: store,
            activity: AppRecordingStorageActivity(recording: recording),
            playbackLeases: audioPlaybackLeases,
            storageMutex: recordingStorageMutex,
            telemetry: workloadTelemetry
        ).execute(CompressMeetingLibraryBatchRequest(
            workloadClass: .userInitiated,
            progress: { update in
                await MainActor.run { progress(update) }
            }))
    }

    func noteTrashDriveStatusUpdated() {
        trashDriveStatusRevision &+= 1
    }

    func pendingAudioRemovalCount() async -> Int {
        guard let pending = try? await store.pendingAudioRemovals() else { return 0 }
        guard let referenced = try? await store.referencedAudioDirectories() else { return pending.count }
        return pending.count { !isAudioDirectoryReferenced($0, in: referenced) }
    }

    func makePendingAudioRemovalCoordinator() -> PendingAudioRemovalCoordinator {
        PendingAudioRemovalCoordinator(
            runPass: { [weak self] in
                guard let self else { return .init() }
                return await self.runPendingAudioRemovalAndExpiredPurgePass()
            },
            onStatusUpdate: { [weak self] _ in
                self?.noteTrashDriveStatusUpdated()
            })
    }

    func makeAudioStorageMaintenanceModel() -> AudioStorageMaintenanceModel {
        let store = self.store
        let recordingsLocation = self.recordingsLocation
        let playbackLeases = self.audioPlaybackLeases
        let storageMutex = self.recordingStorageMutex
        let captureState = self.resourceCaptureState
        let telemetry = self.workloadTelemetry
        let policyStore = self.audioStoragePolicyStore
        let isDisabled = self.usesTemporaryMeetingStore
        let failures = AudioMaintenanceFailureMemory()
        let model = AudioStorageMaintenanceModel(
            isDisabled: isDisabled,
            runSweep: {
                let autoCompression = policyStore.autoCompression()
                let retention = policyStore.retention()
                let gate = AppResourceGovernorMaintenanceGate.make(captureState: captureState)
                return try await RunAudioStorageMaintenance(
                    candidates: store,
                    scanner: AppRecordingStorageFootprintScanner(location: recordingsLocation),
                    retentionStore: store,
                    retentionFiles: AppAudioRetentionFiles(location: recordingsLocation),
                    resolver: AppMeetingAudioChannelResolver(location: recordingsLocation),
                    compressor: AudioTranscoderMeetingCompressor(),
                    compressionAdmission: store,
                    assetStore: store,
                    playbackLeases: playbackLeases,
                    storageMutex: storageMutex,
                    maintenanceGate: gate,
                    telemetry: telemetry,
                    currentRetention: { policyStore.retention() },
                    currentAutoCompression: { policyStore.autoCompression() },
                    failures: failures
                ).execute(RunAudioStorageMaintenanceRequest(
                    autoCompression: autoCompression,
                    retention: retention))
            },
            onStorageMutated: { [weak self] in
                guard let self else { return }
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    await self.audioStorage.refreshAfterChange()
                    await self.localDataLedger.load()
                }
            })
        storageMutex.setMaintenancePreemption { [weak model] in
            Task { @MainActor in model?.yieldToUserStorageAction() }
        }
        return model
    }
}

/// Filesystem scanner for recording storage footprint across both active roots.
/// Never follows symlinks and prefers persisted `audioAsset` durations before
/// inspecting lightweight audio headers.
struct AppRecordingStorageFootprintScanner: RecordingStorageFootprintScanning {
    private let location: RecordingsLocation

    init(location: RecordingsLocation) {
        self.location = location
    }

    func unavailableCustomRootPath() async -> String? {
        location.unavailableConfiguredRoot()?.path
    }

    func scanAudioStorage(
        candidates: [AudioCompressionCandidate]
    ) async throws -> RecordingStorageRawScan {
        try Task.checkCancellation()
        let currentLocation = location
        let scan = Task.detached(priority: .utility) {
            try Task.checkCancellation()
            let unavailable = currentLocation.unavailableConfiguredRoot()?.path
            let totalBytes = Self.totalAudioBytes(in: currentLocation.activeRoots())

            var scanned: [ScannedCompressibleCandidate] = []
            for candidate in candidates {
                try Task.checkCancellation()
                let directory = currentLocation.resolve(candidate.relativeAudioDirectory)
                let channels = Self.losslessChannels(
                    in: directory,
                    knownAssets: candidate.channelAssets)
                if !channels.isEmpty {
                    scanned.append(ScannedCompressibleCandidate(
                        meetingID: candidate.meetingID,
                        relativeAudioDirectory: candidate.relativeAudioDirectory,
                        losslessChannels: channels))
                }
            }

            return RecordingStorageRawScan(
                totalAudioBytes: totalBytes,
                unavailableCustomRootPath: unavailable,
                compressibleCandidates: scanned)
        }
        // A detached scan does not inherit the caller's cancellation.
        return try await withTaskCancellationHandler {
            try await scan.value
        } onCancel: {
            scan.cancel()
        }
    }

    private static func totalAudioBytes(in roots: [URL]) -> Int64 {
        let manager = FileManager.default
        let keys: [URLResourceKey] = [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]
        var total: Int64 = 0
        for root in roots {
            let audioRoot = root.appendingPathComponent("Audio", isDirectory: true)
            guard let enumerator = manager.enumerator(
                at: audioRoot,
                includingPropertiesForKeys: keys,
                options: [])
            else { continue }
            for case let fileURL as URL in enumerator {
                guard let values = try? fileURL.resourceValues(forKeys: Set(keys)),
                      values.isSymbolicLink != true,
                      values.isRegularFile == true,
                      let size = values.fileSize
                else { continue }
                total += Int64(size)
            }
        }
        return total
    }

    private static func losslessChannels(
        in directory: URL,
        knownAssets: [AudioCompressionCandidateChannel]
    ) -> [ScannedLosslessChannel] {
        var result: [ScannedLosslessChannel] = []
        for channel in [AudioChannel.system, .microphone] {
            guard let url = MeetingAudioLayout.channelFile(named: channel.rawValue, in: directory),
                  MeetingAudioLayout.losslessChannelExtensions.contains(url.pathExtension.lowercased()),
                  let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
                  values.isSymbolicLink != true,
                  values.isRegularFile == true,
                  let size = values.fileSize, size > 0
            else { continue }

            let known = knownAssets.last { $0.channel == channel }
            var duration = known?.durationSeconds
            var sampleRate = known?.sampleRate
            var channelCount = known?.channelCount
            if duration == nil || sampleRate == nil || channelCount == nil,
               let file = try? AVAudioFile(forReading: url) {
                let format = file.fileFormat
                let rate = format.sampleRate
                if duration == nil, file.processingFormat.sampleRate > 0 {
                    duration = Double(file.length) / file.processingFormat.sampleRate
                }
                if sampleRate == nil, rate.isFinite, rate > 0 { sampleRate = rate }
                if channelCount == nil, format.channelCount > 0 {
                    channelCount = Int(format.channelCount)
                }
            }

            result.append(ScannedLosslessChannel(
                channel: channel,
                byteCount: Int64(size),
                durationSeconds: duration,
                sampleRate: sampleRate,
                channelCount: channelCount))
        }
        return result
    }
}

@MainActor
struct AppAudioStorageSettingsClient: AudioStorageSettingsClient {
    unowned let services: AppServices

    func loadLocation() async -> RecordingStorageLocation {
        await services.recordingStorageLocation()
    }

    func loadFootprint() async throws -> RecordingStorageFootprint {
        try await services.inspectRecordingStorageFootprint()
    }

    func moveStorage(
        to destination: URL?,
        progress: @escaping @MainActor (RecordingStorageProgress) -> Void
    ) async throws -> (location: RecordingStorageLocation, recordingCount: Int) {
        try await services.updateRecordingStorage(.move(to: destination), progress: progress)
    }

    func forgetUnavailableRoot() async throws -> RecordingStorageLocation {
        try await services.updateRecordingStorage(.forgetUnavailableRoot, progress: { _ in }).location
    }

    func compressBatch(
        progress: @escaping @MainActor (AudioBatchCompressionProgress) -> Void
    ) async throws -> AudioBatchCompressionResult {
        try await services.compressMeetingLibraryBatch(progress: progress)
    }

    func cleanOrphanAudioDirectories(_ confirmed: Set<String>) async throws -> CleanOrphanAudioResult {
        try await services.cleanOrphanAudioDirectories(confirmed)
    }

    func loadAutoCompression() -> AudioAutoCompressionSetting {
        services.audioStoragePolicyStore.autoCompression()
    }

    func saveAutoCompression(_ setting: AudioAutoCompressionSetting) {
        services.audioStoragePolicyStore.setAutoCompression(setting)
    }

    func loadRetention() -> AudioRetentionSetting {
        services.audioStoragePolicyStore.retention()
    }

    func saveRetention(_ setting: AudioRetentionSetting) {
        services.audioStoragePolicyStore.setRetention(setting)
    }

    func countExpiredAudioCandidates(for setting: AudioRetentionSetting) async throws -> Int {
        try await services.countExpiredAudioCandidates(for: setting)
    }

    func scheduleMaintenanceSweep() {
        services.audioStorageMaintenance.scheduleSweep()
    }

    func pendingAudioRemovalCount() async -> Int {
        await services.pendingAudioRemovalCount()
    }

    func expiredTrashWaitingCount() async -> Int {
        await services.loadTrashDriveStatus().waitingForDriveCount
    }

    func notifyStorageChanged() {
        services.pendingAudioRemovalCoordinator.trigger()
        Task { @MainActor [services] in
            await services.localDataLedger.load()
        }
    }
}
