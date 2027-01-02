import AudioPlaybackKit
import Foundation
import PortavozCore
import StorageKit

/// Narrow storage port for global day-based audio retention.
public protocol AudioRetentionStore: Sendable {
    func audioRetentionCandidates(olderThan cutoff: Date) async throws -> [AudioRetentionCandidate]
    func countAudioRetentionCandidates(olderThan cutoff: Date) async throws -> Int
    func canClearExpiredMeetingAudio(
        meetingID: MeetingID,
        relativeAudioDirectory: String,
        olderThan cutoff: Date
    ) async throws -> Bool
    @discardableResult
    func clearExpiredMeetingAudio(
        meetingID: MeetingID,
        relativeAudioDirectory: String,
        at timestamp: Date
    ) async throws -> Bool
    func expiredAudioDirectoryHolds(at now: Date) async throws -> [String]
    func removeAudioDirectoryHold(_ relativeDirectory: String) async throws
    /// The audio that must be readable before a held folder may go, or nil when
    /// its meeting no longer keeps any.
    func audioReplacing(heldDirectory: String) async throws -> HeldAudioReplacement?
}

public extension AudioRetentionStore {
    func expiredAudioDirectoryHolds(at now: Date) async throws -> [String] { [] }
    func removeAudioDirectoryHold(_ relativeDirectory: String) async throws {}
    func audioReplacing(heldDirectory: String) async throws -> HeldAudioReplacement? { nil }
}

extension MeetingStore: AudioRetentionStore {}

/// Age-aware admission for automatic and default batch compression.
public protocol MeetingAudioAutoCompressionChecking: Sendable {
    func canAutoCompressMeetingAudio(relativeAudioDirectory: String, olderThan cutoff: Date) async throws -> Bool
}

extension MeetingStore: MeetingAudioAutoCompressionChecking {}

struct AgedCompressionAdmission: MeetingAudioCompressionChecking {
    let base: any MeetingAudioAutoCompressionChecking
    /// Nil once automatic compression is Manual.
    let cutoff: @Sendable () -> Date?

    func canCompressMeetingAudio(relativeAudioDirectory: String) async throws -> Bool {
        guard let cutoff = cutoff() else { return false }
        return try await base.canAutoCompressMeetingAudio(
            relativeAudioDirectory: relativeAudioDirectory, olderThan: cutoff)
    }
}

/// Outer audio removal and custom-root availability port for retention sweeps.
public protocol AudioRetentionFiles: Sendable {
    func unavailableCustomRootPath() async -> String?
    func removeAudioDirectory(_ relativePath: String) async throws
}

/// Folders whose maintenance failed in this process. Later sweeps skip them
/// until relaunch, so a broken meeting cannot be retried every 30 seconds.
public final class AudioMaintenanceFailureMemory: @unchecked Sendable {
    private let lock = NSLock()
    private var failed: Set<String> = []

    public init() {}

    public func contains(_ relativeAudioDirectory: String) -> Bool {
        lock.withLock { failed.contains(relativeAudioDirectory) }
    }

    func record(_ relativeAudioDirectory: String) {
        _ = lock.withLock { failed.insert(relativeAudioDirectory) }
    }
}

/// Per-sweep bounds so background storage maintenance never monopolizes CPU or I/O.
public struct AudioStorageMaintenanceBudget: Equatable, Sendable {
    public let maxMeetingsPerSweep: Int
    public let maxDurationSeconds: TimeInterval

    public static let `default` = Self(maxMeetingsPerSweep: 5, maxDurationSeconds: 180)

    public init(maxMeetingsPerSweep: Int = 5, maxDurationSeconds: TimeInterval = 180) {
        self.maxMeetingsPerSweep = max(1, maxMeetingsPerSweep)
        self.maxDurationSeconds = max(1, maxDurationSeconds)
    }
}

public struct RunAudioStorageMaintenanceRequest: Equatable, Sendable {
    public let autoCompression: AudioAutoCompressionSetting
    public let retention: AudioRetentionSetting
    public let now: Date
    public let budget: AudioStorageMaintenanceBudget

    public init(
        autoCompression: AudioAutoCompressionSetting,
        retention: AudioRetentionSetting,
        now: Date = Date(),
        budget: AudioStorageMaintenanceBudget = .default
    ) {
        self.autoCompression = autoCompression
        self.retention = retention
        self.now = now
        self.budget = budget
    }
}

public struct AudioStorageMaintenanceResult: Equatable, Sendable {
    public let compressedCount: Int
    public let deletedAudioCount: Int
    public let bytesFreed: Int64
    public let skippedCount: Int
    public let failedCount: Int
    public let pausedForCapture: Bool
    public let pausedForUnavailableRoot: Bool
    public let skippedBecauseBusy: Bool
    public let hitBudgetLimit: Bool

    public var didMutateStorage: Bool {
        compressedCount > 0 || deletedAudioCount > 0
    }

    public init(
        compressedCount: Int = 0,
        deletedAudioCount: Int = 0,
        bytesFreed: Int64 = 0,
        skippedCount: Int = 0,
        failedCount: Int = 0,
        pausedForCapture: Bool = false,
        pausedForUnavailableRoot: Bool = false,
        skippedBecauseBusy: Bool = false,
        hitBudgetLimit: Bool = false
    ) {
        self.compressedCount = compressedCount
        self.deletedAudioCount = deletedAudioCount
        self.bytesFreed = bytesFreed
        self.skippedCount = skippedCount
        self.failedCount = failedCount
        self.pausedForCapture = pausedForCapture
        self.pausedForUnavailableRoot = pausedForUnavailableRoot
        self.skippedBecauseBusy = skippedBecauseBusy
        self.hitBudgetLimit = hitBudgetLimit
    }
}

/// Counts settled meetings whose audio would be removed immediately under
/// `setting`, using the same local settled-age clock as retention execution.
public struct CountExpiredAudioCandidates: ApplicationUseCase {
    private let store: any AudioRetentionStore

    public init(store: any AudioRetentionStore) {
        self.store = store
    }

    public func execute(_ request: (setting: AudioRetentionSetting, now: Date)) async throws -> Int {
        guard let seconds = request.setting.retentionSeconds else { return 0 }
        let cutoff = request.now.addingTimeInterval(-seconds)
        return try await store.countAudioRetentionCandidates(olderThan: cutoff)
    }
}

/// Budgeted background maintenance sweep for global day-based audio retention
/// and automatic age-based AAC compression.
public struct RunAudioStorageMaintenance: ApplicationUseCase {
    private static let workloadDescriptor = ResourceWorkloadDescriptor(
        workloadClass: .maintenance,
        kind: .mediaExport,
        operation: .execute)

    private let candidates: any AudioCompressionCandidateListing
    private let scanner: any RecordingStorageFootprintScanning
    private let retentionStore: any AudioRetentionStore
    private let retentionFiles: any AudioRetentionFiles
    private let resolver: any MeetingAudioChannelResolving
    private let compressor: any MeetingAudioCompressing
    private let compressionAdmission: any MeetingAudioAutoCompressionChecking
    private let assetStore: (any MeetingCompressedAudioAssetStoring)?
    private let directoryLock: MeetingAudioDirectoryLock
    private let playbackLeases: MeetingAudioPlaybackLeaseRegistry
    private let storageMutex: RecordingStorageOperationMutex
    private let maintenanceGate: DurableMaintenanceGate
    private let telemetry: ResourceWorkloadTelemetry
    private let clock: @Sendable () -> Date
    private let currentRetention: (@Sendable () -> AudioRetentionSetting)?
    private let currentAutoCompression: (@Sendable () -> AudioAutoCompressionSetting)?
    private let failures: AudioMaintenanceFailureMemory

    /// `currentRetention` and `currentAutoCompression` are re-read before each
    /// meeting so a policy lengthened or switched off mid-sweep is honored.
    public init(
        candidates: any AudioCompressionCandidateListing,
        scanner: any RecordingStorageFootprintScanning,
        retentionStore: any AudioRetentionStore,
        retentionFiles: any AudioRetentionFiles,
        resolver: any MeetingAudioChannelResolving,
        compressor: any MeetingAudioCompressing,
        compressionAdmission: any MeetingAudioAutoCompressionChecking,
        assetStore: (any MeetingCompressedAudioAssetStoring)? = nil,
        directoryLock: MeetingAudioDirectoryLock = .shared,
        playbackLeases: MeetingAudioPlaybackLeaseRegistry,
        storageMutex: RecordingStorageOperationMutex,
        maintenanceGate: DurableMaintenanceGate = .unrestricted,
        telemetry: ResourceWorkloadTelemetry = .disabled,
        clock: @escaping @Sendable () -> Date = Date.init,
        currentRetention: (@Sendable () -> AudioRetentionSetting)? = nil,
        currentAutoCompression: (@Sendable () -> AudioAutoCompressionSetting)? = nil,
        failures: AudioMaintenanceFailureMemory = AudioMaintenanceFailureMemory()
    ) {
        self.candidates = candidates
        self.scanner = scanner
        self.retentionStore = retentionStore
        self.retentionFiles = retentionFiles
        self.resolver = resolver
        self.compressor = compressor
        self.compressionAdmission = compressionAdmission
        self.assetStore = assetStore
        self.directoryLock = directoryLock
        self.playbackLeases = playbackLeases
        self.storageMutex = storageMutex
        self.maintenanceGate = maintenanceGate
        self.telemetry = telemetry
        self.clock = clock
        self.currentRetention = currentRetention
        self.currentAutoCompression = currentAutoCompression
        self.failures = failures
    }

    public func execute(
        _ request: RunAudioStorageMaintenanceRequest
    ) async throws -> AudioStorageMaintenanceResult {
        let expiredHolds = try await retentionStore.expiredAudioDirectoryHolds(at: request.now)
        guard request.autoCompression != .manual || request.retention != .keep || !expiredHolds.isEmpty else {
            return AudioStorageMaintenanceResult()
        }
        guard maintenanceGate.disposition(for: Self.workloadDescriptor, phase: .admission) == .proceed else {
            return AudioStorageMaintenanceResult(pausedForCapture: true)
        }
        if await retentionFiles.unavailableCustomRootPath() != nil {
            return AudioStorageMaintenanceResult(pausedForUnavailableRoot: true)
        }
        // The mutex is taken per meeting so user storage actions get a turn between meetings.
        guard storageMutex.currentOperation == nil else {
            return AudioStorageMaintenanceResult(skippedBecauseBusy: true)
        }

        var state = SweepState(startedAt: clock(), budget: request.budget)
        if !expiredHolds.isEmpty {
            await reclaimExpiredHolds(expiredHolds, state: &state)
        }
        if !state.shouldStop {
            try await runRetentionPhase(request: request, state: &state)
        }
        if !state.shouldStop {
            try await runAutoCompressionPhase(request: request, state: &state)
        }
        return state.result
    }

    private func reclaimExpiredHolds(
        _ directories: [String],
        state: inout SweepState
    ) async {
        for directory in directories {
            if checkStopConditions(state: &state) { break }
            if failures.contains(directory) || playbackLeases.isLeased(directory) {
                state.skippedCount += 1
                continue
            }
            do {
                let removed = try await directoryLock.withLockIfAvailable(directory) { () -> Bool in
                    guard storageMutex.tryAcquire(.maintenance) else { return false }
                    defer { storageMutex.release(.maintenance) }
                    guard playbackLeases.reserveForRemoval(directory) else { return false }
                    defer { playbackLeases.endRemoval(directory) }
                    guard try await replacementIsReadable(heldDirectory: directory) else { return false }
                    try await retentionFiles.removeAudioDirectory(directory)
                    try await retentionStore.removeAudioDirectoryHold(directory)
                    return true
                }
                if removed == true {
                    state.deletedAudioCount += 1
                    state.processedMeetings += 1
                } else {
                    state.skippedCount += 1
                }
            } catch is CancellationError {
                state.cancelled = true
            } catch {
                recordFailure(directory, state: &state)
            }
        }
    }

    /// An original outlives its window while the merged copy is missing or
    /// unreadable: it may be the only recording left.
    private func replacementIsReadable(heldDirectory: String) async throws -> Bool {
        guard let replacement = try await retentionStore.audioReplacing(heldDirectory: heldDirectory)
        else { return true }
        let channels = try resolver.resolve(relativeAudioDirectory: replacement.relativeDirectory)
        func isReadable(_ url: URL?) -> Bool {
            AudioChannelConcatenator.maxChannelDuration(microphone: url, system: nil) != nil
        }
        return replacement.channels.allSatisfy {
            isReadable($0 == .microphone ? channels.microphone : channels.system)
        } && !channels.files.isEmpty
    }

    private func runRetentionPhase(
        request: RunAudioStorageMaintenanceRequest,
        state: inout SweepState
    ) async throws {
        guard let seconds = request.retention.retentionSeconds else { return }
        if await retentionFiles.unavailableCustomRootPath() != nil {
            state.pausedForUnavailableRoot = true
            return
        }
        let cutoff = request.now.addingTimeInterval(-seconds)
        let expired = try await retentionStore.audioRetentionCandidates(olderThan: cutoff)
        for candidate in expired {
            if checkStopConditions(state: &state) || state.retentionWithdrawn { break }
            await expireOne(candidate, cutoff: cutoff, now: request.now, state: &state)
        }
    }

    private func expireOne(
        _ candidate: AudioRetentionCandidate,
        cutoff: Date,
        now: Date,
        state: inout SweepState
    ) async {
        let directory = candidate.relativeAudioDirectory
        if failures.contains(directory) || playbackLeases.isLeased(directory) {
            state.skippedCount += 1
            return
        }
        do {
            let outcome = try await directoryLock.withLockIfAvailable(directory) {
                try await expireLocked(candidate, cutoff: cutoff, now: now)
            }
            switch outcome ?? .skipped {
            case .deleted:
                state.deletedAudioCount += 1
                state.processedMeetings += 1
            case .skipped:
                state.skippedCount += 1
            case .unavailableRoot:
                state.pausedForUnavailableRoot = true
            case .withdrawn:
                state.skippedCount += 1
                state.retentionWithdrawn = true
            case .busy:
                state.skippedBecauseBusy = true
            }
        } catch is CancellationError {
            state.cancelled = true
        } catch {
            recordFailure(directory, state: &state)
        }
    }

    /// A failed attempt spends budget; the failure memory keeps it from starving later sweeps.
    private func recordFailure(_ directory: String, state: inout SweepState) {
        failures.record(directory)
        state.failedCount += 1
        state.processedMeetings += 1
    }

    /// Runs under the meeting's folder lock.
    private func expireLocked(
        _ candidate: AudioRetentionCandidate,
        cutoff: Date,
        now: Date
    ) async throws -> ExpirationOutcome {
        let directory = candidate.relativeAudioDirectory
        guard storageMutex.tryAcquire(.maintenance) else { return .busy }
        defer { storageMutex.release(.maintenance) }
        // No playback lease may open on files this removal is deleting.
        guard playbackLeases.reserveForRemoval(directory) else { return .skipped }
        defer { playbackLeases.endRemoval(directory) }
        guard await retentionFiles.unavailableCustomRootPath() == nil else {
            return .unavailableRoot
        }
        guard let effectiveCutoff = effectiveRetentionCutoff(sweepCutoff: cutoff, now: now) else {
            return .withdrawn
        }
        guard try await retentionStore.canClearExpiredMeetingAudio(
            meetingID: candidate.meetingID,
            relativeAudioDirectory: directory,
            olderThan: effectiveCutoff)
        else { return .skipped }
        try await retentionFiles.removeAudioDirectory(directory)
        // The files are gone: record that even if the sweep is cancelled now.
        let store = retentionStore
        let cleared = try await Task {
            try await store.clearExpiredMeetingAudio(
                meetingID: candidate.meetingID,
                relativeAudioDirectory: directory,
                at: now)
        }.value
        return cleared ? .deleted : .skipped
    }

    /// The stricter of the sweep's cutoff and the current policy; nil once retention is Keep.
    private func effectiveRetentionCutoff(sweepCutoff: Date, now: Date) -> Date? {
        guard let currentRetention else { return sweepCutoff }
        guard let seconds = currentRetention().retentionSeconds else { return nil }
        return min(sweepCutoff, now.addingTimeInterval(-seconds))
    }

    private func runAutoCompressionPhase(
        request: RunAudioStorageMaintenanceRequest,
        state: inout SweepState
    ) async throws {
        guard let ageSeconds = request.autoCompression.minimumAgeSeconds else { return }
        if await retentionFiles.unavailableCustomRootPath() != nil {
            state.pausedForUnavailableRoot = true
            return
        }
        let cutoff = request.now.addingTimeInterval(-ageSeconds)
        let eligible = try await candidates.audioCompressionCandidates()
            .filter { $0.settledAnchorDate <= cutoff }
        guard !eligible.isEmpty else { return }
        let scan = try await scanner.scanAudioStorage(candidates: eligible)
        if scan.unavailableCustomRootPath != nil {
            state.pausedForUnavailableRoot = true
            return
        }
        let single = CompressMeetingAudio(
            resolver: resolver,
            compressor: compressor,
            compressionAdmission: AgedCompressionAdmission(base: compressionAdmission) { [self] in
                effectiveCompressionCutoff(sweepCutoff: cutoff, now: request.now)
            },
            assetStore: assetStore,
            lock: directoryLock,
            waitForFolderLock: false,
            playbackLeases: playbackLeases,
            storageMutex: storageMutex,
            storageOperation: .maintenance,
            telemetry: telemetry)

        for item in scan.compressibleCandidates {
            if checkStopConditions(state: &state) { break }
            guard effectiveCompressionCutoff(sweepCutoff: cutoff, now: request.now) != nil else { break }
            await compressOne(item.relativeAudioDirectory, using: single, state: &state)
        }
    }

    /// The stricter of the sweep's age cutoff and the current policy; nil once it is Manual.
    private func effectiveCompressionCutoff(sweepCutoff: Date, now: Date) -> Date? {
        guard let currentAutoCompression else { return sweepCutoff }
        guard let seconds = currentAutoCompression().minimumAgeSeconds else { return nil }
        return min(sweepCutoff, now.addingTimeInterval(-seconds))
    }

    private func compressOne(
        _ directory: String,
        using single: CompressMeetingAudio,
        state: inout SweepState
    ) async {
        if failures.contains(directory) || playbackLeases.isLeased(directory) {
            state.skippedCount += 1
            return
        }
        do {
            let outcome = try await single.execute(CompressMeetingAudioRequest(
                relativeAudioDirectory: directory,
                workloadClass: .maintenance))
            if outcome.didMutateStorage {
                state.compressedCount += 1
                state.bytesFreed += outcome.bytesFreed
                state.processedMeetings += 1
            } else {
                state.skippedCount += 1
            }
        } catch is CancellationError {
            state.cancelled = true
        } catch MeetingAudioCompressionError.inUse, MeetingAudioCompressionError.unavailable {
            state.skippedCount += 1
        } catch RecordingStorageOperationError.busy {
            state.skippedBecauseBusy = true
        } catch {
            recordFailure(directory, state: &state)
        }
    }

    private func checkStopConditions(state: inout SweepState) -> Bool {
        if Task.isCancelled {
            state.cancelled = true
            return true
        }
        if state.pausedForUnavailableRoot || state.skippedBecauseBusy { return true }
        if state.processedMeetings >= state.budget.maxMeetingsPerSweep
            || clock().timeIntervalSince(state.startedAt) >= state.budget.maxDurationSeconds {
            state.hitBudgetLimit = true
            return true
        }
        if maintenanceGate.disposition(for: Self.workloadDescriptor, phase: .checkpoint) != .proceed {
            state.pausedForCapture = true
            return true
        }
        return false
    }
}

private enum ExpirationOutcome {
    case deleted
    case skipped
    case unavailableRoot
    case withdrawn
    case busy
}

private struct SweepState {
    let startedAt: Date
    let budget: AudioStorageMaintenanceBudget
    var processedMeetings = 0
    var compressedCount = 0
    var deletedAudioCount = 0
    var bytesFreed: Int64 = 0
    var skippedCount = 0
    var failedCount = 0
    var pausedForCapture = false
    var pausedForUnavailableRoot = false
    var hitBudgetLimit = false
    var cancelled = false
    var retentionWithdrawn = false
    var skippedBecauseBusy = false

    var shouldStop: Bool {
        cancelled || pausedForCapture || pausedForUnavailableRoot || hitBudgetLimit || skippedBecauseBusy
    }

    var result: AudioStorageMaintenanceResult {
        AudioStorageMaintenanceResult(
            compressedCount: compressedCount,
            deletedAudioCount: deletedAudioCount,
            bytesFreed: bytesFreed,
            skippedCount: skippedCount,
            failedCount: failedCount,
            pausedForCapture: pausedForCapture,
            pausedForUnavailableRoot: pausedForUnavailableRoot,
            skippedBecauseBusy: skippedBecauseBusy,
            hitBudgetLimit: hitBudgetLimit)
    }
}
