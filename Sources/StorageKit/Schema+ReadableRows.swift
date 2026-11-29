import GRDB

extension StorageSchema {
    /// Voice strips and brief lines now read the composed rows Meeting Detail
    /// shows, so text decides which lines count: a text edit drops the strip,
    /// and every cached strip and brief rebuilds once.
    static func registerReadableRowsMigration(in migrator: inout DatabaseMigrator) {
        migrator.registerMigration("v66") { db in
            let columns = ["meetingID", "speakerID", "text", "startTime", "endTime", "isFinal", "deletedAt"]
            try db.execute(sql: """
                DROP TRIGGER meetingVoiceColumns_after_segment_update;
                CREATE TRIGGER meetingVoiceColumns_after_segment_update
                AFTER UPDATE OF \(columns.joined(separator: ", ")) ON segment WHEN \(valuesChanged(columns))
                BEGIN
                    DELETE FROM meetingVoiceColumnsVoice WHERE meetingID IN (OLD.meetingID, NEW.meetingID);
                    DELETE FROM meetingVoiceColumns WHERE meetingID IN (OLD.meetingID, NEW.meetingID);
                END;
                DELETE FROM meetingVoiceColumnsVoice;
                DELETE FROM meetingVoiceColumns;
                DELETE FROM meetingBriefLine;
                UPDATE meetingBriefSource SET linesBuiltAt = NULL;
                """)
        }
    }
}
