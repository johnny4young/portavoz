import PortavozCore
import StorageKit

/// Storage port for the copies of the database kept from before each migration.
public protocol PreMigrationBackupStore: Sendable {
    func preMigrationBackups() async throws -> [PreMigrationBackup]
    func deleteExpiredPreMigrationBackups() async -> PreMigrationBackupRemoval
    /// Reads the whole library, which can take seconds.
    func checkLibraryHealth() async -> LibraryHealth
    /// Returns whether no copy is left.
    func deletePreMigrationBackups() async -> Bool
}

extension MeetingStore: PreMigrationBackupStore {}
