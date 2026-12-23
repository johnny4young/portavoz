import GRDB

extension StorageSchema {
    /// v75: local, unsynced tables for merge suggestion dismissals and
    /// time-bounded audio directory recovery holds after a crash-safe merge swap.
    static func registerMeetingMergeMigration(in migrator: inout DatabaseMigrator) {
        migrator.registerMigration("v75") { db in
            try db.create(table: "meetingMergeDismissal") { table in
                table.primaryKey("pairKey", .text).notNull()
                table.column("dismissedAt", .datetime).notNull()
            }
            try db.create(table: "audioDirectoryHold") { table in
                table.primaryKey("relativeDirectory", .text).notNull()
                // No foreign key: the hold must outlive its meeting's row until
                // the folder is really gone.
                table.column("meetingID", .text).notNull()
                table.column("expiresAt", .datetime).notNull()
            }
            try db.create(
                index: "audioDirectoryHold_on_expiresAt",
                on: "audioDirectoryHold",
                columns: ["expiresAt"])
        }
    }
}
