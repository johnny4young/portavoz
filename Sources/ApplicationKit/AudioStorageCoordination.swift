import Foundation

/// Unique ownership token for a Meeting Detail playback session lease.
/// Passing the caller's own token into manual compression lets a detail view
/// compress its own meeting while blocking batch or background sweeps.
public struct MeetingAudioLeaseToken: Hashable, Sendable {
    public let id: UUID

    public init(id: UUID = UUID()) {
        self.id = id
    }
}

/// Refusal to open playback on a directory whose audio is being removed.
public enum MeetingAudioPlaybackLeaseError: Error, Equatable, Sendable {
    case removalInProgress
}

/// Process-wide registry of meeting audio directories currently held open by
/// prepared Meeting Detail playback sessions.
///
/// Synchronous lock-backed release guarantees `invalidatePlayback()` and
/// `deinit` release leases immediately without fire-and-forget `Task` races.
/// A removal reservation and a lease on the same directory exclude each other.
public final class MeetingAudioPlaybackLeaseRegistry: @unchecked Sendable {
    private let lock = NSLock()
    private var leases: [UUID: String] = [:]
    private var removals: Set<String> = []

    public init() {}

    /// Nil while the directory is reserved for removal.
    @discardableResult
    public func acquire(relativeAudioDirectory: String) -> MeetingAudioLeaseToken? {
        let token = MeetingAudioLeaseToken()
        let key = Self.normalize(relativeAudioDirectory)
        return lock.withLock {
            guard !removals.contains(key) else { return nil }
            leases[token.id] = key
            return token
        }
    }

    /// Reserves an unleased directory so no lease opens until `endRemoval`.
    public func reserveForRemoval(_ relativeAudioDirectory: String) -> Bool {
        let key = Self.normalize(relativeAudioDirectory)
        return lock.withLock {
            guard !removals.contains(key), !leases.values.contains(key) else { return false }
            removals.insert(key)
            return true
        }
    }

    public func endRemoval(_ relativeAudioDirectory: String) {
        let key = Self.normalize(relativeAudioDirectory)
        _ = lock.withLock { removals.remove(key) }
    }

    public func release(_ token: MeetingAudioLeaseToken) {
        _ = lock.withLock { leases.removeValue(forKey: token.id) }
    }

    public func isLeased(
        _ relativeAudioDirectory: String,
        ignoring ownerToken: MeetingAudioLeaseToken? = nil
    ) -> Bool {
        let key = Self.normalize(relativeAudioDirectory)
        return lock.withLock {
            leases.contains { tokenID, directory in
                directory == key && tokenID != ownerToken?.id
            }
        }
    }

    private static func normalize(_ relativeAudioDirectory: String) -> String {
        relativeAudioDirectory.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// Exclusive storage operations that cannot overlap on the recordings roots.
public enum RecordingStorageOperationKind: String, Equatable, Sendable {
    case folderMigration
    case batchCompression
    case meetingCompression
    case audioTrim
    case reconciliation
    case maintenance
}

/// Refusal while another storage operation holds the mutex.
public enum RecordingStorageOperationError: Error, Equatable, LocalizedError, Sendable {
    case busy

    public var errorDescription: String? {
        "Another recording storage operation is already running."
    }
}

/// Mutual exclusion shared by folder migration, batch and single-meeting
/// compression, tail trim, and open-time reconciliation. The composition root
/// owns the one instance every operation must receive.
public final class RecordingStorageOperationMutex: @unchecked Sendable {
    private let lock = NSLock()
    private var activeOperation: RecordingStorageOperationKind?

    public init() {}

    public var currentOperation: RecordingStorageOperationKind? {
        lock.withLock { activeOperation }
    }

    public func tryAcquire(_ kind: RecordingStorageOperationKind) -> Bool {
        lock.withLock {
            guard activeOperation == nil else { return false }
            activeOperation = kind
            return true
        }
    }

    public func release(_ kind: RecordingStorageOperationKind) {
        lock.withLock {
            if activeOperation == kind {
                activeOperation = nil
            }
        }
    }

    /// Runs `body` while holding the mutex, or throws `busy` without waiting.
    public func withExclusiveAccess<T: Sendable>(
        _ kind: RecordingStorageOperationKind,
        _ body: () async throws -> T
    ) async throws -> T {
        guard tryAcquire(kind) else { throw RecordingStorageOperationError.busy }
        defer { release(kind) }
        return try await body()
    }
}
