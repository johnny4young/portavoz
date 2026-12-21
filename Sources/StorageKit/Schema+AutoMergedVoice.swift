import GRDB

extension StorageSchema {
    static func registerAutoMergedVoiceMigration(in migrator: inout DatabaseMigrator) {
        migrator.registerMigration("v75") { db in
            try db.create(table: "autoMergedVoice") { table in
                table.column("meetingID", .text).notNull()
                    .references("meeting", onDelete: .cascade)
                table.column("voiceID", .text).notNull()
                    .references("speaker", onDelete: .cascade)
                table.column("intoID", .text).notNull()
                    .references("speaker", onDelete: .cascade)
                table.column("createdAt", .datetime).notNull()
                table.primaryKey(["meetingID", "voiceID"])
                table.check(sql: "voiceID <> intoID")
            }
            try db.create(
                index: "idx_autoMergedVoice_voiceID",
                on: "autoMergedVoice",
                columns: ["voiceID"])
            try db.create(
                index: "idx_autoMergedVoice_intoID",
                on: "autoMergedVoice",
                columns: ["intoID"])
        }
    }
}
