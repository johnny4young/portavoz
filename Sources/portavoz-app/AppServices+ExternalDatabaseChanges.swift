import AppKit
import Foundation
import StorageKit

extension AppServices {
    /// Subscribes to cross-process CLI write notifications and foreground
    /// `PRAGMA data_version` checks so the running app reflects external writes
    /// without restarting. Skipped for disposable UI-test stores.
    func startExternalDatabaseChangeMonitoring() {
        guard !usesTemporaryMeetingStore, externalDatabaseChangeMonitor == nil else { return }
        let monitor = ExternalDatabaseChangeMonitor(store: store) { [weak self] in
            await self?.requestSearchReconciliation()
        }
        monitor.start()
        externalDatabaseChangeMonitor = monitor

        let observer = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self, weak monitor, weak store] _ in
            guard let monitor else { return }
            Task(priority: .utility) {
                _ = await monitor.refreshIfExternalChangeDetected()
                _ = await store?.retryPendingErasureWALCheckpointIfNeeded()
                await self?.databaseBackups.refresh()
            }
        }
        externalDatabaseForegroundObserver = ExternalDatabaseObserverToken(observer: observer)
    }
}

private final class ExternalDatabaseObserverToken {
    private let observer: NSObjectProtocol

    init(observer: NSObjectProtocol) {
        self.observer = observer
    }

    deinit {
        NotificationCenter.default.removeObserver(observer)
    }
}
