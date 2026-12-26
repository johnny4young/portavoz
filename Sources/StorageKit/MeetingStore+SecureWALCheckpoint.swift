import Foundation
import GRDB

final class ErasureWALCheckpointState: @unchecked Sendable {
    private let lock = NSLock()
    private var pending = false
    private var retryTask: Task<Void, Never>?
    private var activeRetryToken: UInt64?
    private var nextRetryToken: UInt64 = 0
    private var storedRetryDelay: Duration = .seconds(5)

    var isPending: Bool {
        lock.withLock { pending }
    }

    var retryDelay: Duration {
        get { lock.withLock { storedRetryDelay } }
        set { lock.withLock { storedRetryDelay = newValue } }
    }

    func recordResult(completed: Bool) {
        let taskToCancel: Task<Void, Never>? = lock.withLock {
            pending = !completed
            if completed {
                let task = retryTask
                retryTask = nil
                activeRetryToken = nil
                return task
            }
            return nil
        }
        taskToCancel?.cancel()
    }

    /// Claims execution only if `token` still matches the currently tracked retry,
    /// preventing a cancelled retry from clearing a newer scheduled retry.
    @discardableResult
    func beginRetryExecution(token: UInt64) -> Bool {
        lock.withLock {
            guard activeRetryToken == token else { return false }
            retryTask = nil
            activeRetryToken = nil
            return true
        }
    }

    @discardableResult
    func scheduleRetryIfNeeded(_ makeTask: (UInt64) -> Task<Void, Never>) -> UInt64? {
        lock.withLock {
            guard pending, retryTask == nil else { return nil }
            nextRetryToken &+= 1
            let token = nextRetryToken
            activeRetryToken = token
            retryTask = makeTask(token)
            return token
        }
    }

    func cancelRetry() {
        let taskToCancel: Task<Void, Never>? = lock.withLock {
            let task = retryTask
            retryTask = nil
            activeRetryToken = nil
            return task
        }
        taskToCancel?.cancel()
    }
}

extension MeetingStore {
    var hasPendingErasureWALCheckpoint: Bool {
        erasureWALCheckpointState.isPending
    }

    /// Runs a non-blocking truncating WAL checkpoint outside any transaction so
    /// erased rows do not linger in `-wal`. Never throws; if an external reader
    /// holds `-wal`, schedules at most one coalesced delayed retry and leaves
    /// pending state for foreground/launch retries.
    @discardableResult
    public func checkpointWALForErasureIfPossible() async -> Bool {
        await checkpointWALForErasureIfPossible(scheduleDelayedRetry: true)
    }

    /// Retries a truncating WAL checkpoint only when an earlier erasure could
    /// not truncate `-wal` because another reader held a snapshot.
    @discardableResult
    public func retryPendingErasureWALCheckpointIfNeeded() async -> Bool {
        guard erasureWALCheckpointState.isPending else { return true }
        return await checkpointWALForErasureIfPossible(scheduleDelayedRetry: false)
    }

    @discardableResult
    func checkpointWALForErasureIfPossible(scheduleDelayedRetry: Bool) async -> Bool {
        guard let pool = database as? DatabasePool, !pool.configuration.readonly else {
            return true
        }
        let timeoutMilliseconds = busyTimeoutMilliseconds
        let checkpointState = erasureWALCheckpointState

        // Shield the barrier and PRAGMA busy_timeout restore from caller task
        // cancellation so GRDB never cancels the defer restore and latches 0.
        let completed = await Task<Bool, Never> {
            do {
                return try await pool.barrierWriteWithoutTransaction { db in
                    try db.execute(sql: "PRAGMA busy_timeout = 0")
                    defer {
                        try? db.execute(sql: "PRAGMA busy_timeout = \(timeoutMilliseconds)")
                    }
                    do {
                        let result = try db.checkpoint(.truncate)
                        let truncated = result.walFrameCount <= 0
                        checkpointState.recordResult(completed: truncated)
                        return truncated
                    } catch let error as DatabaseError
                        where error.resultCode == .SQLITE_BUSY || error.resultCode == .SQLITE_LOCKED {
                        checkpointState.recordResult(completed: false)
                        return false
                    } catch {
                        checkpointState.recordResult(completed: false)
                        return false
                    }
                }
            } catch {
                checkpointState.recordResult(completed: false)
                return false
            }
        }.value

        if !completed && scheduleDelayedRetry {
            let delay = checkpointState.retryDelay
            checkpointState.scheduleRetryIfNeeded { token in
                Task(priority: .utility) { [weak self, checkpointState, delay] in
                    do {
                        try await Task.sleep(for: delay)
                    } catch {
                        return
                    }
                    guard !Task.isCancelled,
                          checkpointState.beginRetryExecution(token: token),
                          let self
                    else { return }
                    _ = await self.checkpointWALForErasureIfPossible(scheduleDelayedRetry: false)
                }
            }
        }
        return completed
    }
}
