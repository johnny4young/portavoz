import Darwin
import Foundation
import GRDB
import notify

extension MeetingStore {
    /// Darwin notification posted when an external Portavoz process (such as
    /// `portavoz-cli`) commits a write to the shared SQLite library. The
    /// `user.uid` namespace keeps other users' processes out (`notify(3)`).
    public static let externalChangeNotificationName = "user.uid.\(getuid()).app.portavoz.store.didChange"

    /// Whether a path names the library the app opens.
    public static func isDefaultDatabase(_ url: URL) -> Bool {
        url.standardizedFileURL == defaultDatabaseURL.standardizedFileURL
    }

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

    /// Commits arrive without row events, which nothing here needs.
    func observes(eventsOfKind eventKind: DatabaseEventKind) -> Bool { false }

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
    private let onExternalChange: @Sendable () async -> Void
    private let queue = DispatchQueue(label: "app.portavoz.external-db-change-monitor")
    private let lock = NSLock()

    private var token: Int32 = NOTIFY_TOKEN_INVALID
    private var pendingRefresh: DispatchWorkItem?
    private var lastObservedDataVersion: Int64?
    private var isStopped = false

    /// `onExternalChange` runs after observers were told to read again.
    public init(
        store: MeetingStore,
        notificationName: String = MeetingStore.externalChangeNotificationName,
        coalesceInterval: TimeInterval = 0.15,
        onExternalChange: @escaping @Sendable () async -> Void = {}
    ) {
        self.store = store
        self.notificationName = notificationName
        self.coalesceInterval = max(0, coalesceInterval)
        self.onExternalChange = onExternalChange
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
            guard let self, let version = try? await self.store.readDataVersion() else { return }
            self.lock.withLock {
                if self.lastObservedDataVersion == nil { self.lastObservedDataVersion = version }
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

    /// Refreshes only when another connection modified the database since the
    /// last check. Without a baseline nothing proves the observers are current.
    @discardableResult
    public func refreshIfExternalChangeDetected() async -> Bool {
        guard let version = try? await store.readDataVersion(),
              lock.withLock({ lastObservedDataVersion != version })
        else { return false }
        return await refresh(observing: version)
    }

    /// The version is read before the refresh and kept only if it succeeds, so
    /// a commit in between or a failure is picked up by the next check.
    private func refresh(observing version: Int64?) async -> Bool {
        guard !lock.withLock({ isStopped }) else { return false }
        do {
            try await store.notifyExternalDatabaseChanges()
        } catch {
            return false
        }
        if let version {
            lock.withLock { lastObservedDataVersion = version }
        }
        await onExternalChange()
        return true
    }

    private func scheduleCoalescedRefresh() {
        lock.lock()
        defer { lock.unlock() }
        guard !isStopped, pendingRefresh == nil else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.lock.withLock { self.pendingRefresh = nil }
            // A notification always refreshes: the launch baseline may already
            // include the commit it announces.
            Task(priority: .utility) { [weak self] in
                guard let self else { return }
                _ = await self.refresh(observing: try? await self.store.readDataVersion())
            }
        }
        pendingRefresh = work
        queue.asyncAfter(deadline: .now() + coalesceInterval, execute: work)
    }
}
