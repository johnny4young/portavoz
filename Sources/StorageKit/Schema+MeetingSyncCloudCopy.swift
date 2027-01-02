import GRDB

extension StorageSchema {
    /// v77: an acknowledged generation no longer proves that iCloud still holds
    /// the meeting, because the private zone can be deleted or purged.
    static func registerMeetingSyncCloudCopyMigration(in migrator: inout DatabaseMigrator) {
        migrator.registerMigration("v77") { db in
            try db.alter(table: "meetingSyncState") { table in
                table.add(column: "hasCloudCopy", .boolean)
                    .notNull()
                    .defaults(to: false)
                    .check(sql: "hasCloudCopy IN (0, 1)")
            }
            try db.execute(
                sql: "UPDATE meetingSyncState SET hasCloudCopy = 1 WHERE acknowledgedGeneration > 0")
        }
    }
}
