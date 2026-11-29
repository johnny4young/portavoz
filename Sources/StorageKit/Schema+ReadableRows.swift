import GRDB

extension StorageSchema {
    /// Voice strips and brief lines now read the composed rows Meeting Detail
    /// shows, so text, channel and confidence decide which rows compose: a
    /// change to any of them drops both caches, and every cached strip and
    /// brief rebuilds once.
    static func registerReadableRowsMigration(in migrator: inout DatabaseMigrator) {
        migrator.registerMigration("v66") { db in
            let columns = [
                "meetingID", "speakerID", "channel", "text", "confidence", "startTime", "endTime", "isFinal",
                "deletedAt"
            ]
            let watch = "AFTER UPDATE OF \(columns.joined(separator: ", ")) ON segment WHEN \(valuesChanged(columns))"
            try db.execute(sql: """
                DROP TRIGGER meetingVoiceColumns_after_segment_update;
                CREATE TRIGGER meetingVoiceColumns_after_segment_update
                \(watch)
                BEGIN
                    DELETE FROM meetingVoiceColumnsVoice WHERE meetingID IN (OLD.meetingID, NEW.meetingID);
                    DELETE FROM meetingVoiceColumns WHERE meetingID IN (OLD.meetingID, NEW.meetingID);
                END;
                DROP TRIGGER meetingBriefLine_after_segment_update;
                CREATE TRIGGER meetingBriefLine_after_segment_update
                \(watch)
                BEGIN
                    DELETE FROM meetingBriefLine WHERE sourceID IN (
                        SELECT id FROM meetingBriefSource WHERE sourceMeetingID IN (OLD.meetingID, NEW.meetingID));
                    UPDATE meetingBriefSource SET linesBuiltAt = NULL
                    WHERE linesBuiltAt IS NOT NULL AND sourceMeetingID IN (OLD.meetingID, NEW.meetingID);
                END;
                DELETE FROM meetingVoiceColumnsVoice;
                DELETE FROM meetingVoiceColumns;
                DELETE FROM meetingBriefLine;
                UPDATE meetingBriefSource SET linesBuiltAt = NULL;
                """)
        }
    }
}
