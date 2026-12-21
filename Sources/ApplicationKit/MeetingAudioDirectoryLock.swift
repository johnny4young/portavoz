import Foundation

/// In-process exclusive lock per meeting audio folder. Compression (with its
/// reconciliation and staging sweep), tail trim and Refine hold it while they
/// read or replace channel files, so none of them interleaves with another's
/// source deletion.
public actor MeetingAudioDirectoryLock {
    public static let shared = MeetingAudioDirectoryLock()

    private var held: Set<String> = []
    private var waiters: [String: [CheckedContinuation<Void, Never>]] = [:]

    public init() {}

    /// Runs `operation` once no other holder owns `relativeAudioDirectory`.
    nonisolated public func withLock<T>(
        _ relativeAudioDirectory: String,
        _ operation: () async throws -> T
    ) async throws -> T {
        let key = Self.key(relativeAudioDirectory)
        await acquire(key)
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

    private static func key(_ relativeAudioDirectory: String) -> String {
        relativeAudioDirectory.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func acquire(_ key: String) async {
        guard held.contains(key) else {
            held.insert(key)
            return
        }
        await withCheckedContinuation { waiters[key, default: []].append($0) }
    }

    private func tryAcquire(_ key: String) -> Bool {
        held.insert(key).inserted
    }

    /// Hands the lock straight to the next waiter so no newcomer can jump in.
    private func release(_ key: String) {
        if var queue = waiters[key], !queue.isEmpty {
            let next = queue.removeFirst()
            waiters[key] = queue.isEmpty ? nil : queue
            next.resume()
        } else {
            held.remove(key)
        }
    }
}
