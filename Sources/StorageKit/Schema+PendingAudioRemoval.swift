import GRDB

extension StorageSchema {
    /// v76: content-free queue of relative audio directories deferred when a
    /// user explicitly purges meeting text while a custom recordings folder is
    /// unavailable.
    static func registerPendingAudioRemovalMigration(in migrator: inout DatabaseMigrator) {
        migrator.registerMigration("v76") { db in
            try db.create(table: "pendingAudioRemoval") { table in
                table.primaryKey("relativeDirectory", .text).notNull()
                table.column("requestedAt", .datetime).notNull()
            }
        }
    }
}
