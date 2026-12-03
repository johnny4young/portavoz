import GRDB
import PortavozCore

extension StorageSchema {
    /// Names found after capture, local to this Mac and never synced or
    /// exported. A re-diarized meeting mints new speakers, so its old
    /// proposals stop matching any live speaker on their own; declined names
    /// are kept per meeting instead, so they outlive the speakers they named.
    static func registerSpeakerNameProposalMigration(in migrator: inout DatabaseMigrator) {
        migrator.registerMigration("v68") { db in
            let sources = SpeakerNameSource.allCases.map { "'\($0.rawValue)'" }.joined(separator: ", ")
            let states = SpeakerNameProposalState.allCases.map { "'\($0.rawValue)'" }.joined(separator: ", ")
            try db.create(table: "speakerNameProposal") { table in
                table.column("meetingID", .text).notNull()
                    .references("meeting", onDelete: .cascade)
                table.column("speakerID", .text).notNull().indexed()
                    .references("speaker", onDelete: .cascade)
                table.column("speakerLabel", .text).notNull()
                    .check(sql: "length(speakerLabel) BETWEEN 1 AND 200")
                table.column("name", .text).notNull()
                    .check(sql: "length(name) BETWEEN 1 AND 200")
                table.column("source", .text).notNull().check(sql: "source IN (\(sources))")
                table.column("evidence", .text)
                    .check(sql: "evidence IS NULL OR length(evidence) <= 2000")
                table.column("state", .text).notNull().check(sql: "state IN (\(states))")
                table.column("createdAt", .datetime).notNull()
                table.primaryKey(["meetingID", "speakerID"])
                // Only deterministic evidence is ever applied without a tap.
                table.check(sql: "state <> 'applied' OR source IN ('voice', 'calendar')")
            }
            try db.create(table: "speakerNameDeclined") { table in
                table.column("meetingID", .text).notNull()
                    .references("meeting", onDelete: .cascade)
                table.column("nameKey", .text).notNull()
                    .check(sql: "length(nameKey) BETWEEN 1 AND 200")
                table.column("name", .text).notNull()
                    .check(sql: "length(name) BETWEEN 1 AND 200")
                table.column("source", .text).notNull().check(sql: "source IN (\(sources))")
                table.column("declinedAt", .datetime).notNull()
                table.primaryKey(["meetingID", "nameKey"])
            }
            // Written with the diarization it follows; meetings from before
            // naming existed have none, so nothing resumes a pass for them.
            try db.create(table: "speakerNamingPending") { table in
                table.column("meetingID", .text).notNull().primaryKey()
                    .references("meeting", onDelete: .cascade)
                table.column("transcriptRevision", .integer).notNull()
                    .check(sql: "transcriptRevision >= 0")
                table.column("deferrals", .integer).notNull().defaults(to: 0)
                    .check(sql: "deferrals >= 0")
                table.column("createdAt", .datetime).notNull()
            }
            try db.create(table: "summaryNameReadmission") { table in
                table.column("meetingID", .text).notNull().primaryKey()
                    .references("meeting", onDelete: .cascade)
                table.column("readmissions", .integer).notNull().check(sql: "readmissions >= 0")
                table.column("updatedAt", .datetime).notNull()
            }
        }
    }
}
