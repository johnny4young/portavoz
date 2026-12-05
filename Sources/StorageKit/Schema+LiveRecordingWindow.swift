import Foundation
import GRDB

extension StorageSchema {
    /// v69: opt-in device-local policy for exposing a bounded read-only live
    /// recording window over local stdio MCP, plus the ephemeral live caption
    /// mirror populated only while that opt-in is active during capture.
    /// Neither table syncs, and both stay separate from the finalized `segment`
    /// table so `StopRecording` keeps its untouched-shell invariant.
    static func registerLiveRecordingWindowMigration(in migrator: inout DatabaseMigrator) {
        migrator.registerMigration("v69") { db in
            try db.create(table: "mcpLiveWindowPolicy") { table in
                table.primaryKey("id", .integer).check(sql: "id = 1")
                table.column("allowLiveRecordingRead", .boolean).notNull().defaults(to: false)
                    .check(sql: "allowLiveRecordingRead IN (0, 1)")
                table.column("updatedAt", .datetime).notNull()
            }
            try db.execute(
                sql: """
                    INSERT INTO mcpLiveWindowPolicy (id, allowLiveRecordingRead, updatedAt)
                    VALUES (1, 0, ?)
                    """,
                arguments: [Date(timeIntervalSince1970: 0)])

            try db.create(table: "liveRecordingCaption") { table in
                table.primaryKey("id", .text)
                table.column("meetingID", .text).notNull()
                    .references("meeting", onDelete: .cascade)
                table.column("channel", .text).notNull()
                    .check(sql: "channel IN ('microphone', 'system')")
                table.column("speakerLabel", .text).notNull()
                    .check(sql: "length(trim(speakerLabel)) BETWEEN 1 AND 200")
                table.column("text", .text).notNull()
                    .check(sql: "length(trim(text)) > 0")
                table.column("startTime", .double).notNull()
                    .check(sql: "startTime >= 0")
                table.column("endTime", .double).notNull()
                    .check(sql: "endTime >= startTime")
                table.column("ordinal", .integer).notNull()
                    .check(sql: "ordinal >= 0")
                table.column("updatedAt", .datetime).notNull()
            }
            try db.create(
                index: "liveRecordingCaption_on_meetingID_ordinal",
                on: "liveRecordingCaption",
                columns: ["meetingID", "ordinal"])
        }
    }
}
