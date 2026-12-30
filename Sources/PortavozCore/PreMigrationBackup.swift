import Foundation

/// Content-free metadata for one copy of the database kept from before a migration.
public struct PreMigrationBackup: Equatable, Sendable, Identifiable {
    public let id: String
    public let createdAt: Date
    public let byteCount: Int64
    /// True when it has meetings this library never had, or cannot be read. Only the user deletes those.
    public let mayHoldOtherMeetings: Bool

    public init(id: String, createdAt: Date, byteCount: Int64, mayHoldOtherMeetings: Bool = false) {
        self.id = id
        self.createdAt = createdAt
        self.byteCount = byteCount
        self.mayHoldOtherMeetings = mayHoldOtherMeetings
    }
}

public enum PreMigrationBackupRemoval: Equatable, Sendable {
    /// Nothing that had to go is left.
    case finished
    case failed
    /// The library is damaged, so a copy may be the only good version.
    case keptDamagedLibrary
    /// A copy that may hold the purged meeting also has meetings this library never had.
    case keptOtherMeetings
}
