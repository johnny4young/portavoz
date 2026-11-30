import GRDB

extension StorageSchema {
    static func registerSummaryActionMetadataMigration(in migrator: inout DatabaseMigrator) {
        migrator.registerMigration("v67") { db in
            try db.alter(table: "actionItem") { t in
                t.add(column: "ownerHint", .text)
                t.add(column: "deadlineText", .text)
                t.add(column: "suggestedDueDate", .datetime)
            }
            try db.create(table: "summarySectionEvidence") { t in
                t.primaryKey("id", .text)
                t.column("summaryID", .text).notNull().indexed()
                    .references("summary", onDelete: .cascade)
                t.column("sectionOrdinal", .integer).notNull().check(
                    sql: "sectionOrdinal >= 0")
                t.column("bulletOrdinal", .integer).notNull().check(
                    sql: "bulletOrdinal >= 0")
                t.column("sourceTranscriptRevision", .integer).notNull().check(
                    sql: "sourceTranscriptRevision >= 0")
                t.column("createdAt", .datetime).notNull()
                t.uniqueKey(["summaryID", "sectionOrdinal", "bulletOrdinal"])
            }
            try db.create(table: "summarySectionEvidenceSegment") { t in
                t.primaryKey("id", .text)
                t.column("sectionEvidenceID", .text).notNull().indexed()
                    .references("summarySectionEvidence", onDelete: .cascade)
                t.column("segmentID", .text).indexed()
                    .references("segment", onDelete: .setNull)
                t.column("ordinal", .integer).notNull().check(sql: "ordinal >= 0")
                t.column("createdAt", .datetime).notNull()
                t.uniqueKey(["sectionEvidenceID", "ordinal"])
                t.uniqueKey(["sectionEvidenceID", "segmentID"])
            }
            try registerV67SyncTriggers(in: db)
        }
    }

    private static func registerV67SyncTriggers(in db: Database) throws {
        // Recreate actionItem update trigger so metadata mutations advance sync generation.
        try db.execute(sql: "DROP TRIGGER IF EXISTS actionItem_sync_au")
        let actionColumns = [
            "text", "ownerSpeakerID", "ownerHint", "deadlineText",
            "suggestedDueDate", "isDone", "deletedAt"
        ]
        try createTrigger(
            "actionItem_sync_au",
            timing: "AFTER UPDATE OF \(actionColumns.joined(separator: ", "))",
            table: "actionItem",
            body: childSyncUpsert(meetingID: "NEW.meetingID", changedAt: "NEW.updatedAt"),
            when: valuesChanged(actionColumns),
            in: db)

        try registerSectionEvidenceTriggers(
            table: "summarySectionEvidence",
            columns: ["sectionOrdinal", "bulletOrdinal", "sourceTranscriptRevision"],
            meetingNew: "(SELECT meetingID FROM summary WHERE id = NEW.summaryID)",
            meetingOld: "(SELECT meetingID FROM summary WHERE id = OLD.summaryID)",
            in: db)
        let segmentMeetingNew = """
            (SELECT summary.meetingID
               FROM summarySectionEvidence
               JOIN summary ON summary.id = summarySectionEvidence.summaryID
              WHERE summarySectionEvidence.id = NEW.sectionEvidenceID)
            """
        let segmentMeetingOld = """
            (SELECT summary.meetingID
               FROM summarySectionEvidence
               JOIN summary ON summary.id = summarySectionEvidence.summaryID
              WHERE summarySectionEvidence.id = OLD.sectionEvidenceID)
            """
        try registerSectionEvidenceTriggers(
            table: "summarySectionEvidenceSegment",
            columns: ["segmentID", "ordinal"],
            meetingNew: segmentMeetingNew,
            meetingOld: segmentMeetingOld,
            in: db)
    }

    private static func registerSectionEvidenceTriggers(
        table: String,
        columns: [String],
        meetingNew: String,
        meetingOld: String,
        in db: Database
    ) throws {
        try createTrigger(
            "\(table)_sync_ai",
            timing: "AFTER INSERT",
            table: table,
            body: childSyncUpsert(meetingID: meetingNew, changedAt: "CURRENT_TIMESTAMP"),
            in: db)
        try createTrigger(
            "\(table)_sync_au",
            timing: "AFTER UPDATE OF \(columns.joined(separator: ", "))",
            table: table,
            body: childSyncUpsert(meetingID: meetingNew, changedAt: "CURRENT_TIMESTAMP"),
            when: valuesChanged(columns),
            in: db)
        try createTrigger(
            "\(table)_sync_ad",
            timing: "AFTER DELETE",
            table: table,
            body: childSyncUpsert(meetingID: meetingOld, changedAt: "CURRENT_TIMESTAMP"),
            in: db)
    }
}
