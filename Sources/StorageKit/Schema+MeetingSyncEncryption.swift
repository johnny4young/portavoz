import GRDB

extension StorageSchema {
    /// v76: tracks the proven upload encryption format for acknowledged sync
    /// generations and marks pure format-1 asset rewrites so a real remote edit
    /// can supersede them without reporting a conflict.
    static func registerMeetingSyncEncryptionMigration(in migrator: inout DatabaseMigrator) {
        migrator.registerMigration("v76") { db in
            try db.alter(table: "meetingSyncState") { table in
                table.add(column: "acknowledgedEncryption", .text)
                    .notNull()
                    .defaults(to: "unknown")
                    .check(sql: "acknowledgedEncryption IN ('unknown', 'unencrypted-asset', 'client-encrypted')")
                table.add(column: "rewriteGeneration", .integer)
                    .check(sql: "rewriteGeneration IS NULL OR rewriteGeneration > 0")
            }
        }
    }
}
