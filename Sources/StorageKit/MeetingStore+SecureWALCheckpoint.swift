import Foundation
import GRDB

extension MeetingStore {
    var hasPendingErasureWALCheckpoint: Bool {
        erasureWALCheckpointPending.withLock { $0 }
    }

    /// Truncates `-wal` so erased rows do not linger in it. Never throws. A read that outlasts the
    /// short wait, here or in another process, leaves the checkpoint pending for one retry after
    /// `delay` and for `retryPendingErasureWALCheckpointIfNeeded()`.
    @discardableResult
    public func checkpointWALForErasureIfPossible(retryAfter delay: Duration? = .seconds(5)) async -> Bool {
        guard let pool = database as? DatabasePool, !pool.configuration.readonly else {
            return true
        }
        erasureWALCheckpointPending.withLock { $0 = true }

        // Unstructured, so cancelling the caller cannot skip the checkpoint or the timeout restore.
        await Task {
            // Not a barrier: that would hold up every new read behind a long one.
            try? await pool.writeWithoutTransaction { db in
                let busyTimeout = try Int.fetchOne(db, sql: "PRAGMA busy_timeout") ?? 0
                try db.execute(sql: "PRAGMA busy_timeout = 250")
                defer { try? db.execute(sql: "PRAGMA busy_timeout = \(busyTimeout)") }
                _ = try db.checkpoint(.truncate)
                self.erasureWALCheckpointPending.withLock { $0 = false }
            }
        }.value

        let truncated = !hasPendingErasureWALCheckpoint
        if !truncated, let delay {
            Task(priority: .utility) { [weak self] in
                try? await Task.sleep(for: delay)
                await self?.retryPendingErasureWALCheckpointIfNeeded()
            }
        }
        return truncated
    }

    /// Repeats the checkpoint only while an earlier erasure is still waiting for one.
    @discardableResult
    public func retryPendingErasureWALCheckpointIfNeeded() async -> Bool {
        guard hasPendingErasureWALCheckpoint else { return true }
        return await checkpointWALForErasureIfPossible(retryAfter: nil)
    }
}
