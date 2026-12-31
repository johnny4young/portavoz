import GRDB

extension StorageSchema {
    /// v76: tracks whether the private cloud database currently holds a copy
    /// independently of the ack fence, and records requeue-only rows after a
    /// zone reset so newer remote copies can apply cleanly without losing edits.
    static func registerMeetingSyncCloudCopyMigration(in migrator: inout DatabaseMigrator) {
        migrator.registerMigration("v76") { db in
            try db.alter(table: "meetingSyncState") { table in
                table.add(column: "hasCloudCopy", .integer)
                    .notNull()
                    .defaults(to: 0)
                    .check(sql: "hasCloudCopy IN (0, 1)")
                table.add(column: "zoneResetGeneration", .integer)
            }
            try db.execute(
                sql: "UPDATE meetingSyncState SET hasCloudCopy = 1 WHERE acknowledgedGeneration > 0")
        }
    }
}
