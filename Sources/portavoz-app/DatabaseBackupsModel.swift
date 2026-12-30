import ApplicationKit
import Observation
import PortavozCore

/// Settings owner for the copies of the database kept from before each migration.
@MainActor
@Observable
final class DatabaseBackupsModel {
    enum Contents: Equatable {
        case loading
        case unreadable
        case loaded([PreMigrationBackup])
    }

    private(set) var contents = Contents.loading
    private(set) var isDeleting = false
    private(set) var removalFailed = false

    @ObservationIgnored private let store: any PreMigrationBackupStore
    @ObservationIgnored private var latestRefresh = 0

    init(store: any PreMigrationBackupStore) {
        self.store = store
    }

    /// Removes expired copies, which the app would otherwise do only at launch, and lists the rest.
    func refresh() async {
        latestRefresh += 1
        let refresh = latestRefresh
        // After a failure, wait for the next launch or the user instead of checking the whole library again.
        if !removalFailed, !(await store.deleteExpiredPreMigrationBackups()) { removalFailed = true }
        let backups = try? await store.preMigrationBackups()
        // A listing that started before a deletion must not bring the files back.
        guard refresh == latestRefresh else { return }
        contents = backups.map(Contents.loaded) ?? .unreadable
        if contents == .loaded([]) { removalFailed = false }
    }

    func refreshAfterPurge(backupRemovalSucceeded: Bool) async {
        if !backupRemovalSucceeded { removalFailed = true }
        await refresh()
    }

    func deleteAll() async {
        guard !isDeleting else { return }
        isDeleting = true
        defer { isDeleting = false }
        removalFailed = !(await store.deletePreMigrationBackups())
        await refresh()
    }
}
