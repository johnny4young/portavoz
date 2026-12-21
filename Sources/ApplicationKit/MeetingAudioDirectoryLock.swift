import Foundation

/// In-process exclusive lock per meeting audio folder. Compression (with its
/// reconciliation and staging sweep), tail trim and Refine hold it while they
/// read or replace channel files, so none of them interleaves with another's
/// source deletion.
public actor MeetingAudioDirectoryLock {
    public static let shared = MeetingAudioDirectoryLock()

    private var held: Set<String> = []
    private var waiters: [String: [(id: UUID, continuation: CheckedContinuation<Void, any Error>)]] = [:]

    public init() {}

    /// Runs `operation` once no other holder owns `relativeAudioDirectory`.
    /// Cancelling the caller while it waits throws `CancellationError`.
    nonisolated public func withLock<T>(
        _ relativeAudioDirectory: String,
        _ operation: () async throws -> T
    ) async throws -> T {
        let key = Self.key(relativeAudioDirectory)
        try await acquire(key)
        do {
            let value = try await operation()
            await release(key)
            return value
        } catch {
            await release(key)
            throw error
        }
    }

    /// Runs `operation` only if the folder is free; returns nil without waiting.
    nonisolated public func withLockIfAvailable<T>(
        _ relativeAudioDirectory: String,
        _ operation: () async throws -> T
    ) async throws -> T? {
        let key = Self.key(relativeAudioDirectory)
        guard await tryAcquire(key) else { return nil }
        do {
            let value = try await operation()
            await release(key)
            return value
        } catch {
            await release(key)
            throw error
        }
    }

    func waiterCount(_ relativeAudioDirectory: String) -> Int {
        waiters[Self.key(relativeAudioDirectory)]?.count ?? 0
    }

    private static func key(_ relativeAudioDirectory: String) -> String {
        relativeAudioDirectory.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func acquire(_ key: String) async throws {
        guard held.contains(key) else {
            held.insert(key)
            return
        }
        let id = UUID()
        try await withTaskCancellationHandler {
            try await wait(id, key: key)
        } onCancel: {
            Task { await self.cancelWaiter(id, key: key) }
        }
    }

    private func wait(_ id: UUID, key: String) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            guard !Task.isCancelled else {
                continuation.resume(throwing: CancellationError())
                return
            }
            waiters[key, default: []].append((id, continuation))
        }
    }

    private func cancelWaiter(_ id: UUID, key: String) {
        guard var queue = waiters[key],
              let index = queue.firstIndex(where: { $0.id == id })
        else { return }
        let waiter = queue.remove(at: index)
        waiters[key] = queue.isEmpty ? nil : queue
        waiter.continuation.resume(throwing: CancellationError())
    }

    private func tryAcquire(_ key: String) -> Bool {
        held.insert(key).inserted
    }

    /// Hands the lock straight to the next waiter so no newcomer can jump in.
    private func release(_ key: String) {
        if var queue = waiters[key], !queue.isEmpty {
            let next = queue.removeFirst()
            waiters[key] = queue.isEmpty ? nil : queue
            next.continuation.resume()
        } else {
            held.remove(key)
        }
    }
}
