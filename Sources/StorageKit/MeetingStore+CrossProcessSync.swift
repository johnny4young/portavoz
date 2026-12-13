import Darwin
import Foundation
import GRDB
import notify

extension MeetingStore {
    /// Darwin notification posted when an external Portavoz process (such as
    /// `portavoz-cli`) commits a write to the shared SQLite library.
    public static let externalChangeNotificationName = "app.portavoz.store.didChange"

    /// Posts the cross-process Darwin notification so a running app instance
    /// re-evaluates its GRDB `ValueObservation` streams.
    public static func postExternalChangeNotification(
        name: String = MeetingStore.externalChangeNotificationName
    ) {
        _ = notify_post(name)
    }

    /// Reads SQLite's `PRAGMA data_version` on the single persistent writer
    /// connection so pooled reader connections cannot return inconsistent
    /// per-connection counters.
    public func readDataVersion() async throws -> Int64 {
        try await database.writeWithoutTransaction { db in
            try Int64.fetchOne(db, sql: "PRAGMA data_version") ?? 0
        }
    }

    /// Re-evaluates active `ValueObservation` instances after an external
    /// connection wrote to the database file. Uses a deferred transaction so
    /// SQLite takes no write lock while GRDB still commits and notifies observers.
    public func notifyExternalDatabaseChanges() async throws {
        try await database.writeWithoutTransaction { db in
            try db.inTransaction(.deferred) {
                try db.notifyChanges(in: .fullDatabase)
                return .commit
            }
        }
    }

    /// Registers a commit observer on this store's writer so every committed
    /// transaction posts the cross-process Darwin notification.
    public func enableExternalChangePosting(
        notificationName: String = MeetingStore.externalChangeNotificationName
    ) {
        let observer = ExternalChangePostingObserver(notificationName: notificationName)
        database.add(transactionObserver: observer, extent: .databaseLifetime)
    }
}

/// Posts a Darwin notification whenever a transaction commits on this writer.
private final class ExternalChangePostingObserver: TransactionObserver, @unchecked Sendable {
    private let notificationName: String

    init(notificationName: String) {
        self.notificationName = notificationName
    }

    func observes(eventsOfKind eventKind: DatabaseEventKind) -> Bool { true }

    func databaseDidChange(with event: DatabaseEvent) {}

    func databaseDidCommit(_ db: Database) {
        MeetingStore.postExternalChangeNotification(name: notificationName)
    }

    func databaseDidRollback(_ db: Database) {}
}

/// Observes cross-process SQLite writes via a coalesced Darwin notification
/// and a `PRAGMA data_version` fallback for foreground refreshes.
public final class ExternalDatabaseChangeMonitor: @unchecked Sendable {
    private let store: MeetingStore
    private let notificationName: String
    private let coalesceInterval: TimeInterval
    private let queue = DispatchQueue(label: "app.portavoz.external-db-change-monitor")
    private let lock = NSLock()

    private var token: Int32 = NOTIFY_TOKEN_INVALID
    private var pendingRefresh: DispatchWorkItem?
    private var lastObservedDataVersion: Int64?
    private var isStopped = false

    public init(
        store: MeetingStore,
        notificationName: String = MeetingStore.externalChangeNotificationName,
        coalesceInterval: TimeInterval = 0.15
    ) {
        self.store = store
        self.notificationName = notificationName
        self.coalesceInterval = max(0, coalesceInterval)
    }

    deinit {
        stop()
    }

    /// Starts listening for Darwin notifications and captures the initial
    /// `PRAGMA data_version` baseline.
    public func start() {
        lock.lock()
        guard !isStopped, token == NOTIFY_TOKEN_INVALID else {
            lock.unlock()
            return
        }
        var registeredToken: Int32 = NOTIFY_TOKEN_INVALID
        let status = notify_register_dispatch(notificationName, &registeredToken, queue) { [weak self] _ in
            self?.scheduleCoalescedRefresh()
        }
        if status == NOTIFY_STATUS_OK {
            token = registeredToken
        }
        lock.unlock()

        Task(priority: .utility) { [weak self] in
            guard let self else { return }
            if let version = try? await self.store.readDataVersion() {
                self.lock.withLock {
                    if self.lastObservedDataVersion == nil {
                        self.lastObservedDataVersion = version
                    }
                }
            }
        }
    }

    public func stop() {
        lock.lock()
        isStopped = true
        pendingRefresh?.cancel()
        pendingRefresh = nil
        let activeToken = token
        token = NOTIFY_TOKEN_INVALID
        lock.unlock()

        if activeToken != NOTIFY_TOKEN_INVALID {
            _ = notify_cancel(activeToken)
        }
    }

    /// Checks `PRAGMA data_version` and triggers GRDB observation refresh only
    /// when another connection modified the database since the last check.
    @discardableResult
    public func refreshIfExternalChangeDetected() async -> Bool {
        guard let currentVersion = try? await store.readDataVersion() else { return false }
        let action: (shouldNotify: Bool, shouldSeedBaseline: Bool) = lock.withLock {
            guard !isStopped else { return (false, false) }
            guard let previous = lastObservedDataVersion else {
                lastObservedDataVersion = currentVersion
                return (false, true)
            }
            return (currentVersion != previous, false)
        }
        guard !action.shouldSeedBaseline, action.shouldNotify else { return false }
        do {
            try await store.notifyExternalDatabaseChanges()
            lock.withLock {
                if !isStopped {
                    lastObservedDataVersion = currentVersion
                }
            }
            return true
        } catch {
            return false
        }
    }

    private func scheduleCoalescedRefresh() {
        lock.lock()
        guard !isStopped, pendingRefresh == nil else {
            lock.unlock()
            return
        }
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.lock.withLock { self.pendingRefresh = nil }
            Task(priority: .utility) { [weak self] in
                guard let self else { return }
                let stopped = self.lock.withLock { self.isStopped }
                guard !stopped else { return }
                let version = try? await self.store.readDataVersion()
                let shouldNotify: Bool = self.lock.withLock {
                    guard !self.isStopped else { return false }
                    guard let version else { return true }
                    guard let previous = self.lastObservedDataVersion else { return true }
                    return version != previous
                }
                guard shouldNotify else { return }
                do {
                    try await self.store.notifyExternalDatabaseChanges()
                    self.lock.withLock {
                        if !self.isStopped, let version {
                            if let previous = self.lastObservedDataVersion {
                                self.lastObservedDataVersion = max(previous, version)
                            } else {
                                self.lastObservedDataVersion = version
                            }
                        }
                    }
                } catch {
                    // Leave lastObservedDataVersion unchanged so foreground fallback retries.
                }
            }
        }
        pendingRefresh = work
        let delay = coalesceInterval
        lock.unlock()

        if delay == 0 {
            queue.async(execute: work)
        } else {
            queue.asyncAfter(deadline: .now() + delay, execute: work)
        }
    }
}
