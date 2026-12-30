import Foundation

/// Content-free metadata for one copy of the database kept from before a migration.
public struct PreMigrationBackup: Equatable, Sendable, Identifiable {
    public let id: String
    public let createdAt: Date
    public let byteCount: Int64

    public init(id: String, createdAt: Date, byteCount: Int64) {
        self.id = id
        self.createdAt = createdAt
        self.byteCount = byteCount
    }
}
