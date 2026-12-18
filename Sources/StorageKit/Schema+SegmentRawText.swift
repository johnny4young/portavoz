import GRDB

extension StorageSchema {
    /// v73: nullable pre-rewrite ASR text on `segment` for reversible
    /// vocabulary and learned-rule normalization. Untouched rows stay NULL.
    static func registerSegmentRawTextMigration(in migrator: inout DatabaseMigrator) {
        migrator.registerMigration("v73") { db in
            try db.alter(table: "segment") { table in
                table.add(column: "rawText", .text)
            }
        }
    }
}
