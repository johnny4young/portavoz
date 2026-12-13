import GRDB

extension StorageSchema {
    static func registerSpotlightExclusionMigration(in migrator: inout DatabaseMigrator) {
        migrator.registerMigration("v71") { db in
            try db.alter(table: "meeting") { t in
                t.add(column: "excludeFromSystemIndex", .boolean)
                    .notNull()
                    .defaults(to: false)
            }
        }
    }
}
