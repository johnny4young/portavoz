import GRDB

extension StorageSchema {
    /// v74: local-only compact binary word timings for eligible remote-channel
    /// segments, hydrated only for post-capture diarization.
    static func registerSegmentWordsMigration(in migrator: inout DatabaseMigrator) {
        migrator.registerMigration("v74") { db in
            try db.create(table: "segmentWords") { table in
                table.primaryKey("segmentID", .text).notNull()
                    .references("segment", column: "id", onDelete: .cascade)
                table.column("data", .blob).notNull()
            }
        }
    }
}
