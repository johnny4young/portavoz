import Foundation
import PortavozCore
import StorageKit

/// Narrow storage port for inspecting and removing pre-migration database backups.
public protocol PreMigrationBackupStore: Sendable {
    func preMigrationBackupSummary() async -> PreMigrationBackupSummary
    func deletePreMigrationBackups() async -> PreMigrationBackupDeletionResult
}

extension MeetingStore: PreMigrationBackupStore {}

/// Inspects and deletes automatic pre-migration SQLite backups through ApplicationKit.
public struct ManagePreMigrationBackups: Sendable {
    private let store: any PreMigrationBackupStore

    public init(store: any PreMigrationBackupStore) {
        self.store = store
    }

    public func summary() async -> PreMigrationBackupSummary {
        await store.preMigrationBackupSummary()
    }

    public func deleteAll() async -> PreMigrationBackupDeletionResult {
        await store.deletePreMigrationBackups()
    }
}
