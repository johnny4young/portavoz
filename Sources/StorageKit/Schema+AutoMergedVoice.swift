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
            // Only the meeting is a foreign key: speakers and corrections get replaced
            // by a Refine or a sync replay, and the app must still know its own edits.
            try db.create(table: "autoMergeCorrection") { table in
                table.primaryKey("correctionID", .text)
                table.column("meetingID", .text).notNull()
                    .indexed()
                    .references("meeting", onDelete: .cascade)
            }
        }
    }
}
