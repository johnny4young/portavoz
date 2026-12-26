import Foundation

/// Content-free metadata for one automatic pre-migration database backup on disk.
public struct PreMigrationBackupInfo: Equatable, Sendable, Identifiable {
    public let id: String
    public let createdAt: Date?
    public let byteCount: UInt64

    public init(id: String, createdAt: Date?, byteCount: UInt64) {
        self.id = id
        self.createdAt = createdAt
        self.byteCount = byteCount
    }
}

/// Summary of Portavoz-managed files inside the `pre-migration/` backup folder.
public struct PreMigrationBackupSummary: Equatable, Sendable {
    public let backups: [PreMigrationBackupInfo]
    public let leftoverFileCount: Int
    public let leftoverBytes: UInt64
    public let isReadable: Bool

    public init(
        backups: [PreMigrationBackupInfo],
        leftoverFileCount: Int = 0,
        leftoverBytes: UInt64 = 0,
        isReadable: Bool = true
    ) {
        self.backups = backups
        self.leftoverFileCount = max(0, leftoverFileCount)
        self.leftoverBytes = leftoverBytes
        self.isReadable = isReadable
    }

    public var count: Int { backups.count }

    public var totalBytes: UInt64 {
        backups.reduce(leftoverBytes) { total, backup in
            let added = total.addingReportingOverflow(backup.byteCount)
            return added.overflow ? UInt64.max : added.partialValue
        }
    }

    public var hasManagedFiles: Bool {
        !backups.isEmpty || leftoverFileCount > 0
    }

    public var isEmpty: Bool {
        isReadable && !hasManagedFiles
    }

    public var oldestDate: Date? {
        backups.compactMap(\.createdAt).min()
    }

    public var newestDate: Date? {
        backups.compactMap(\.createdAt).max()
    }

    public static let empty = PreMigrationBackupSummary(backups: [])
}

/// Outcome of deleting Portavoz-managed files in `pre-migration/`.
public struct PreMigrationBackupDeletionResult: Equatable, Sendable {
    public let removedCount: Int
    public let failedCount: Int

    public var succeeded: Bool { failedCount == 0 }

    public init(removedCount: Int, failedCount: Int) {
        self.removedCount = max(0, removedCount)
        self.failedCount = max(0, failedCount)
    }

    public static let none = PreMigrationBackupDeletionResult(removedCount: 0, failedCount: 0)
}
