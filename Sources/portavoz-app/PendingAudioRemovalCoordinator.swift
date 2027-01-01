import ApplicationKit
import Foundation

/// Formats a missing custom recordings folder for user-facing copy. External
/// volumes under `/Volumes/<name>` show their volume name; other folders show
/// their raw path.
enum RecordingRootDisplay {
    static func label(for path: String) -> String {
        let prefix = "/Volumes/"
        guard path.hasPrefix(prefix) else { return path }
        let remainder = path.dropFirst(prefix.count)
        let volume = remainder.split(separator: "/", maxSplits: 1).first.map(String.init)
        guard let volume, !volume.isEmpty else { return path }
        return volume
    }
}

/// Process-scoped single-flight coordinator that drains deferred audio
/// removals and retries expired tombstones when the recordings folder returns.
/// Overlapping triggers coalesce into one rerun; a busy storage lock schedules
/// one delayed, cancellable retry without waiting for a new activation.
@MainActor
final class PendingAudioRemovalCoordinator {
    struct Outcome: Equatable, Sendable {
        let wasBusy: Bool
        let trashStatus: TrashDriveStatus?

        init(wasBusy: Bool = false, trashStatus: TrashDriveStatus? = nil) {
            self.wasBusy = wasBusy
            self.trashStatus = trashStatus
        }
    }

    private let retryDelay: Duration
    private let maxRetryDelay: Duration
    private let maxRetries: Int
    private let runPass: @MainActor () async -> Outcome
    private let onStatusUpdate: (@MainActor (TrashDriveStatus) -> Void)?
    private var inFlightTask: Task<Void, Never>?
    private var retryTask: Task<Void, Never>?
    private var needsRerun = false
    private var consecutiveBusyRetries = 0
    private var activeObserverCount = 0
    private(set) var lastRetryScheduledCount = 0

    init(
        retryDelay: Duration = .seconds(5),
        maxRetryDelay: Duration = .seconds(60),
        maxRetries: Int = 5,
        runPass: @escaping @MainActor () async -> Outcome,
        onStatusUpdate: (@MainActor (TrashDriveStatus) -> Void)? = nil
    ) {
        self.retryDelay = retryDelay
        self.maxRetryDelay = maxRetryDelay
        self.maxRetries = maxRetries
        self.runPass = runPass
        self.onStatusUpdate = onStatusUpdate
    }

    func beginObserving() {
        activeObserverCount += 1
    }

    func endObserving() {
        activeObserverCount = max(0, activeObserverCount - 1)
        if activeObserverCount == 0 {
            stop()
        }
    }

    func trigger() {
        trigger(isRetry: false)
    }

    private func trigger(isRetry: Bool) {
        retryTask?.cancel()
        retryTask = nil
        if !isRetry {
            consecutiveBusyRetries = 0
        }
        guard inFlightTask == nil else {
            needsRerun = true
            return
        }
        inFlightTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.inFlightTask = nil }
            var lastWasBusy = false
            repeat {
                self.needsRerun = false
                let outcome = await self.runPass()
                guard !Task.isCancelled else { return }
                if let status = outcome.trashStatus {
                    self.onStatusUpdate?(status)
                }
                lastWasBusy = outcome.wasBusy
                if !outcome.wasBusy {
                    self.consecutiveBusyRetries = 0
                }
            } while self.needsRerun && !Task.isCancelled
            if lastWasBusy && !Task.isCancelled {
                self.scheduleRetry()
            }
        }
    }

    func waitForIdle() async {
        while let task = inFlightTask {
            await task.value
        }
    }

    func stop() {
        needsRerun = false
        consecutiveBusyRetries = 0
        retryTask?.cancel()
        retryTask = nil
        inFlightTask?.cancel()
        inFlightTask = nil
    }

    private func scheduleRetry() {
        guard consecutiveBusyRetries < maxRetries else { return }
        retryTask?.cancel()
        let delay = retryDelayForAttempt(consecutiveBusyRetries)
        consecutiveBusyRetries += 1
        lastRetryScheduledCount += 1
        retryTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: delay)
            } catch {
                return
            }
            guard let self, !Task.isCancelled else { return }
            self.retryTask = nil
            self.trigger(isRetry: true)
        }
    }

    private func retryDelayForAttempt(_ attempt: Int) -> Duration {
        let multiplier = 1 << min(attempt, 10)
        return min(retryDelay * multiplier, maxRetryDelay)
    }
}
