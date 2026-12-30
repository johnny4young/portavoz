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
    private(set) var libraryIsDamaged = false

    var keepsOtherMeetings: Bool {
        guard case .loaded(let backups) = contents else { return false }
        return backups.contains(where: \.mayHoldOtherMeetings)
    }

    @ObservationIgnored private let store: any PreMigrationBackupStore
    @ObservationIgnored private var latestRefresh = 0

    init(store: any PreMigrationBackupStore) {
        self.store = store
    }

    /// Removes expired copies and lists the rest.
    func refresh() async {
        latestRefresh += 1
        let refresh = latestRefresh
        // After a problem, wait for the next launch or the user instead of checking the whole library again.
        let expiry = removalFailed || libraryIsDamaged
            ? .finished : await store.deleteExpiredPreMigrationBackups()
        let backups = try? await store.preMigrationBackups()
        // Neither result may replace that of a deletion which finished meanwhile.
        guard refresh == latestRefresh else { return }
        record(expiry)
        contents = backups.map(Contents.loaded) ?? .unreadable
        if contents == .loaded([]) {
            removalFailed = false
            libraryIsDamaged = false
        }
    }

    func refreshAfterPurge(_ removal: PreMigrationBackupRemoval) async {
        record(removal)
        await refresh()
    }

    private func record(_ removal: PreMigrationBackupRemoval) {
        switch removal {
        case .failed: removalFailed = true
        case .keptDamagedLibrary: libraryIsDamaged = true
        // The listing already shows which copies stay for their own meetings.
        case .finished, .keptOtherMeetings: break
        }
    }

    func deleteAll() async {
        guard !isDeleting else { return }
        isDeleting = true
        defer { isDeleting = false }
        removalFailed = !(await store.deletePreMigrationBackups())
        await refresh()
    }
}
