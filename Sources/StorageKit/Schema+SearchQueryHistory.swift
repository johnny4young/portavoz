import Foundation
import GRDB
import PortavozCore

extension StorageSchema {
    /// v72: device-local search query history and policy. Never synced, exported,
    /// or indexed by Spotlight; disabling persistence or clearing advances
    /// `generation` in the same transaction to fence in-flight writes.
    static func registerSearchQueryHistoryMigration(in migrator: inout DatabaseMigrator) {
        let maxCharacters = SearchQueryNormalizer.maximumQueryCharacters
        migrator.registerMigration("v72") { db in
            try db.create(table: "searchQueryHistoryPolicy") { table in
                table.primaryKey("id", .integer).check(sql: "id = 1")
                table.column("isEnabled", .boolean).notNull().defaults(to: true)
                    .check(sql: "isEnabled IN (0, 1)")
                table.column("generation", .integer).notNull().defaults(to: 0)
                    .check(sql: "generation >= 0")
                table.column("updatedAt", .datetime).notNull()
            }
            try db.execute(
                sql: """
                    INSERT INTO searchQueryHistoryPolicy (id, isEnabled, generation, updatedAt)
                    VALUES (1, 1, 0, ?)
                    """,
                arguments: [Date(timeIntervalSince1970: 0)])

            try db.create(table: "searchQueryHistory") { table in
                table.primaryKey("id", .text).check(sql: "length(id) = 36")
                table.column("scope", .text).notNull()
                    .check(sql: "scope IN ('library', 'commandPalette')")
                table.column("query", .text).notNull()
                    .check(sql: "length(trim(query)) BETWEEN 1 AND \(maxCharacters)")
                table.column("normalizedQuery", .text).notNull()
                    .check(sql: "length(trim(normalizedQuery)) BETWEEN 1 AND \(maxCharacters)")
                table.column("lastSearchedAt", .datetime).notNull()
                table.column("sequence", .integer).notNull()
                    .check(sql: "sequence >= 1")
                table.uniqueKey(["scope", "normalizedQuery"])
            }
            try db.execute(sql: """
                CREATE INDEX searchQueryHistory_on_scope_recency
                ON searchQueryHistory(scope, lastSearchedAt DESC, sequence DESC, id ASC)
                """)
        }
    }
}
