import AppKit
import ApplicationKit
import Foundation
import OSLog
import PortavozCore

/// Process-scoped background maintenance owner for global day-based audio
/// retention and automatic age-based AAC compression.
///
/// Coalesces triggers (launch, system wake, post-capture completion, capture
/// end, policy change, and a long periodic interval) into one budgeted sweep at
/// a time. Completely inert when running against `-use-temp-store`.
@MainActor
final class AudioStorageMaintenanceModel {
    static let defaultPeriodicInterval: Duration = .seconds(6 * 3_600)
    static let defaultContinuationDelay: Duration = .seconds(30)

    private static let logger = Logger(subsystem: "app.portavoz.mac", category: "audio-storage-maintenance")

    private let isDisabled: Bool
    private let runSweep: @Sendable () async throws -> AudioStorageMaintenanceResult
    private let onStorageMutated: @MainActor () -> Void
    private let periodicInterval: Duration
    private let continuationDelay: Duration
    private let observesWake: Bool

    private var started = false
    nonisolated(unsafe) private var sweepTask: Task<Void, Never>?
    nonisolated(unsafe) private var periodicLoop: Task<Void, Never>?
    nonisolated(unsafe) private var continuationTask: Task<Void, Never>?
    private var rerunRequested = false
    private var resumeAfterYield = false
    nonisolated(unsafe) private var wakeObserver: (any NSObjectProtocol)?

    init(
        isDisabled: Bool,
        periodicInterval: Duration = AudioStorageMaintenanceModel.defaultPeriodicInterval,
        continuationDelay: Duration = AudioStorageMaintenanceModel.defaultContinuationDelay,
        observesWake: Bool = true,
        runSweep: @escaping @Sendable () async throws -> AudioStorageMaintenanceResult,
        onStorageMutated: @escaping @MainActor () -> Void = {}
    ) {
        self.isDisabled = isDisabled
        self.periodicInterval = periodicInterval
        self.continuationDelay = continuationDelay
        self.observesWake = observesWake
        self.runSweep = runSweep
        self.onStorageMutated = onStorageMutated
    }

    /// Starts wake/periodic triggers and runs an initial coalesced sweep.
    func start() {
        guard !isDisabled, !started else { return }
        started = true
        if observesWake {
            wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.didWakeNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.scheduleSweep() }
            }
        }
        startPeriodicLoop()
        scheduleSweep()
    }

    private var sweepGeneration: UInt64 = 0

    deinit {
        if let wakeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver)
        }
        periodicLoop?.cancel()
        continuationTask?.cancel()
        sweepTask?.cancel()
    }

    /// Cancels timers and removes the wake observer.
    func stop() {
        started = false
        rerunRequested = false
        resumeAfterYield = false
        sweepGeneration &+= 1
        if let wakeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver)
            self.wakeObserver = nil
        }
        periodicLoop?.cancel()
        periodicLoop = nil
        continuationTask?.cancel()
        continuationTask = nil
        sweepTask?.cancel()
        sweepTask = nil
    }

    /// Wakes a coalesced sweep after launch, wake, post-capture drain, or policy change.
    /// A no-op before `start()` and after `stop()`.
    func scheduleSweep() {
        guard !isDisabled, started else { return }
        continuationTask?.cancel()
        continuationTask = nil
        guard sweepTask == nil else {
            rerunRequested = true
            return
        }
        startSweepTask()
    }

    /// Cancels the running sweep when capture starts, so an in-flight AAC
    /// encode stops before publishing and its lossless originals stay.
    func suspendForCapture() {
        rerunRequested = false
        resumeAfterYield = false
        continuationTask?.cancel()
        continuationTask = nil
        sweepTask?.cancel()
    }

    /// Cancels the running sweep so a user storage action can take the mutex,
    /// then resumes after the continuation delay.
    func yieldToUserStorageAction() {
        guard sweepTask != nil else { return }
        resumeAfterYield = true
        rerunRequested = false
        continuationTask?.cancel()
        continuationTask = nil
        sweepTask?.cancel()
    }

    /// Resumes after recording capture returns to inactive.
    func maintenanceMayResume() {
        guard !isDisabled, started else { return }
        scheduleSweep()
    }

    /// Awaits any active sweep (for deterministic unit tests).
    func waitForSweep() async {
        await sweepTask?.value
    }

    private func startSweepTask() {
        rerunRequested = false
        sweepGeneration &+= 1
        let generation = sweepGeneration
        let execute = runSweep
        sweepTask = Task(priority: .utility) { @MainActor [weak self] in
            guard let self else { return }
            let result: AudioStorageMaintenanceResult?
            do {
                let detached = Task.detached(priority: .utility) {
                    try await execute()
                }
                result = try await withTaskCancellationHandler {
                    try await detached.value
                } onCancel: {
                    detached.cancel()
                }
            } catch is CancellationError {
                result = nil
            } catch {
                Self.logger.error(
                    "Audio storage maintenance sweep failed: \(error.localizedDescription, privacy: .private)")
                result = nil
            }
            self.finishSweep(result: result, generation: generation)
        }
    }

    private func finishSweep(result: AudioStorageMaintenanceResult?, generation: UInt64) {
        guard sweepGeneration == generation else { return }
        sweepTask = nil
        if let result, result.didMutateStorage {
            onStorageMutated()
        }
        if resumeAfterYield {
            resumeAfterYield = false
            scheduleContinuation()
            return
        }
        if rerunRequested {
            rerunRequested = false
            startSweepTask()
            return
        }
        // A busy mutex or a spent budget retries after the delay instead of
        // waiting for the next wake, capture end, or periodic tick.
        if let result,
           result.skippedBecauseBusy
            || (result.hitBudgetLimit && !result.pausedForCapture && !result.pausedForUnavailableRoot) {
            scheduleContinuation()
        }
    }

    private func scheduleContinuation() {
        guard started else { return }
        continuationTask?.cancel()
        let delay = continuationDelay
        continuationTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: delay)
            } catch {
                return
            }
            guard !Task.isCancelled, let self else { return }
            self.continuationTask = nil
            self.scheduleSweep()
        }
    }

    private func startPeriodicLoop() {
        periodicLoop?.cancel()
        let interval = periodicInterval
        periodicLoop = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                do {
                    try await Task.sleep(for: interval)
                } catch {
                    return
                }
                guard !Task.isCancelled, let self else { return }
                self.scheduleSweep()
            }
        }
    }
}
