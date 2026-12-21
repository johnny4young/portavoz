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

/// Process-wide registry of meeting audio directories currently held open by
/// prepared Meeting Detail playback sessions.
///
/// Synchronous lock-backed release guarantees `invalidatePlayback()` and
/// `deinit` release leases immediately without fire-and-forget `Task` races.
public final class MeetingAudioPlaybackLeaseRegistry: @unchecked Sendable {
    public static let shared = MeetingAudioPlaybackLeaseRegistry()

    private let lock = NSLock()
    private var leases: [UUID: String] = [:]

    public init() {}

    @discardableResult
    public func acquire(relativeAudioDirectory: String) -> MeetingAudioLeaseToken {
        let token = MeetingAudioLeaseToken()
        let key = Self.normalize(relativeAudioDirectory)
        lock.withLock { leases[token.id] = key }
        return token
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
    case maintenance
    case orphanCleanup
}

/// Process-wide mutual exclusion shared by folder migration, batch compression,
/// background storage maintenance, and orphan cleanup.
public final class RecordingStorageOperationMutex: @unchecked Sendable {
    public static let shared = RecordingStorageOperationMutex()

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
}
