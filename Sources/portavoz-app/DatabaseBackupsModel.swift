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

    /// What a confirmed deletion could lose.
    enum DeletionRisk: Equatable {
        case none, damagedLibrary, uncheckedLibrary, otherMeetings

        var message: String {
            switch self {
            case .none:
                L10n.text(
                    // swiftlint:disable:next line_length
                    "This removes automatic pre-update copies of your database from this Mac. Your current meetings stay intact.")
            case .damagedLibrary:
                L10n.text(
                    // swiftlint:disable:next line_length
                    "Your library is damaged, and one of these backups may be the only good version. You can’t undo this.")
            case .uncheckedLibrary:
                L10n.text(
                    // swiftlint:disable:next line_length
                    "Your library could not be checked. One of these backups may be the only good version. You can’t undo this.")
            case .otherMeetings:
                L10n.text("Some backups may have meetings that aren’t in this library. You can’t undo this.")
            }
        }
    }

    private(set) var contents = Contents.loading
    private(set) var isDeleting = false
    private(set) var removalFailed = false
    private(set) var libraryIsDamaged = false
    private(set) var isCheckingLibrary = false
    private(set) var deletionRisk = DeletionRisk.uncheckedLibrary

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

    /// Finds out what a deletion could lose: expiry never checks the library for recent copies alone.
    /// Returns whether there is something to confirm.
    func prepareDeletion() async -> Bool {
        guard !isDeleting, !isCheckingLibrary else { return false }
        isCheckingLibrary = true
        defer { isCheckingLibrary = false }
        let health = await store.checkLibraryHealth()
        latestRefresh += 1
        let refresh = latestRefresh
        let backups = try? await store.preMigrationBackups()
        if refresh == latestRefresh { contents = backups.map(Contents.loaded) ?? .unreadable }
        if health != .unchecked { libraryIsDamaged = health == .damaged }
        deletionRisk = if libraryIsDamaged {
            .damagedLibrary
        } else if health == .unchecked {
            .uncheckedLibrary
        } else if backups?.contains(where: \.mayHoldOtherMeetings) == true {
            .otherMeetings
        } else {
            .none
        }
        return backups?.isEmpty == false
    }

    func deleteAll() async {
        guard !isDeleting else { return }
        isDeleting = true
        defer { isDeleting = false }
        removalFailed = !(await store.deletePreMigrationBackups())
        await refresh()
    }
}
