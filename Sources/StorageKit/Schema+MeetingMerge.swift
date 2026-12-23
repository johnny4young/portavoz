import GRDB

extension StorageSchema {
    /// v75: merge suggestion dismissals, recovery holds on replaced audio, the
    /// real end of a merged meeting, the dated Spotlight exclusion, and the one
    /// exception that lets a merge move confirmed history to the merged meeting.
    static func registerMeetingMergeMigration(in migrator: inout DatabaseMigrator) {
        migrator.registerMigration("v75") { db in
            try db.create(table: "meetingMergeDismissal") { table in
                table.primaryKey("pairKey", .text).notNull()
                table.column("dismissedAt", .datetime).notNull()
            }
            try db.create(table: "audioDirectoryHold") { table in
                table.primaryKey("relativeDirectory", .text).notNull()
                // No foreign key: the hold must outlive its meeting's row until
                // the folder is really gone.
                table.column("meetingID", .text).notNull()
                table.column("expiresAt", .datetime).notNull()
            }
            try db.create(
                index: "audioDirectoryHold_on_expiresAt",
                on: "audioDirectoryHold",
                columns: ["expiresAt"])
            try addMergedMeetingColumns(in: db)
            try createMergeRelinkException(in: db)
        }
    }

    private static func addMergedMeetingColumns(in db: Database) throws {
        try db.alter(table: "meeting") { table in
            table.add(column: "lastSessionEndedAt", .datetime)
            table.add(column: "systemIndexExclusionChangedAt", .datetime)
            // Local: when the oldest part of a merged meeting was stored here.
            table.add(column: "contentStoredSince", .datetime)
        }
        // Exclusions chosen before this version must win over an unknown peer.
        try db.execute(sql: """
            UPDATE meeting SET systemIndexExclusionChangedAt = updatedAt
            WHERE excludeFromSystemIndex = 1
            """)
        try createMeetingExclusionSyncTrigger(in: db)
    }

    /// Confirmed history stays immutable except while a merge holds rows in
    /// `meetingMergeRelink`, and then only from a mapped identity to its copy.
    private static func createMergeRelinkException(in db: Database) throws {
        try db.create(table: "meetingMergeRelink") { table in
            table.primaryKey("oldID", .text).notNull()
            table.column("newID", .text).notNull()
        }
        for history in MeetingMergeHistory.all {
            try history.redefineImmutability(in: db)
        }
    }
}

/// One table of confirmed history that names a meeting and its evidence.
struct MeetingMergeHistory {
    let table: String
    let meetingColumn: String
    var revisionColumn: String?
    /// Other columns naming a copied row: a segment or a note.
    var copiedColumns: [String] = []
    var evidence: (table: String, ownerColumn: String, message: String)?
    let message: String
    /// Columns an identity trigger guards; nil when every update is refused.
    var identityColumns: [String]?

    static let all: [MeetingMergeHistory] = [
        MeetingMergeHistory(
            table: "commitmentSource", meetingColumn: "meetingID", revisionColumn: "transcriptRevision",
            copiedColumns: ["contextItemID"],
            evidence: ("commitmentEvidenceSegment", "sourceID", "commitment history is immutable"),
            message: "commitment history is immutable"),
        MeetingMergeHistory(
            table: "commitmentEvent", meetingColumn: "sourceMeetingID", revisionColumn: "sourceTranscriptRevision",
            evidence: ("commitmentEventEvidenceSegment", "eventID", "commitment event evidence is immutable"),
            message: "commitment history is immutable"),
        MeetingMergeHistory(
            table: "decisionContinuitySource", meetingColumn: "meetingID",
            revisionColumn: "sourceTranscriptRevision",
            evidence: ("decisionContinuityEvidenceSegment", "sourceID", "decision history is immutable"),
            message: "decision history is immutable"),
        MeetingMergeHistory(
            table: "decisionTopicLinkSource", meetingColumn: "meetingID", revisionColumn: "sourceTranscriptRevision",
            message: "decision-topic link history is immutable"),
        MeetingMergeHistory(
            table: "topicMeetingEvidence", meetingColumn: "meetingID", revisionColumn: "sourceTranscriptRevision",
            copiedColumns: ["segmentID"], message: "topic continuity history is immutable"),
        MeetingMergeHistory(
            table: "meetingQuestion", meetingColumn: "sourceMeetingID", revisionColumn: "sourceTranscriptRevision",
            copiedColumns: ["primarySegmentID"],
            evidence: ("meetingQuestionEvidenceSegment", "questionID", "meeting question history is immutable"),
            message: "meeting question identity is immutable",
            identityColumns: [
                "id", "topicID", "text", "sourceMeetingID", "sourceTranscriptRevision", "primarySegmentID", "openedAt"
            ]),
        MeetingMergeHistory(
            table: "meetingQuestionEvent", meetingColumn: "sourceMeetingID",
            revisionColumn: "sourceTranscriptRevision", copiedColumns: ["primarySegmentID"],
            evidence: ("meetingQuestionEventEvidenceSegment", "eventID", "meeting question history is immutable"),
            message: "meeting question history is immutable"),
        MeetingMergeHistory(
            table: "decisionCommitmentBlocker", meetingColumn: "sourceMeetingID",
            revisionColumn: "sourceTranscriptRevision", copiedColumns: ["primarySegmentID"],
            evidence: (
                "decisionCommitmentBlockerEvidenceSegment", "blockerID",
                "decision commitment blocker history is immutable"),
            message: "decision commitment blocker identity is immutable",
            identityColumns: [
                "id", "decisionID", "commitmentID", "sourceMeetingID", "sourceTranscriptRevision",
                "primarySegmentID", "confirmedAt"
            ]),
        MeetingMergeHistory(
            table: "decisionCommitmentBlockerEvent", meetingColumn: "sourceMeetingID",
            revisionColumn: "sourceTranscriptRevision", copiedColumns: ["primarySegmentID"],
            evidence: (
                "decisionCommitmentBlockerEventEvidenceSegment", "eventID",
                "decision commitment blocker history is immutable"),
            message: "decision commitment blocker history is immutable")
    ]

    func redefineImmutability(in db: Database) throws {
        try redefine(
            table, message: message, mapped: [meetingColumn] + copiedColumns,
            revision: revisionColumn, identityColumns: identityColumns, in: db)
        if let evidence {
            try redefine(
                evidence.table, message: evidence.message, mapped: ["segmentID"],
                revision: nil, identityColumns: nil, in: db)
        }
    }

    private func redefine(
        _ table: String,
        message: String,
        mapped: [String],
        revision: String?,
        identityColumns: [String]?,
        in db: Database
    ) throws {
        let name = identityColumns == nil ? "\(table)_immutable_bu" : "\(table)_immutable_identity_bu"
        try db.execute(sql: "DROP TRIGGER \(name)")
        let guarded = try identityColumns ?? db.columns(in: table).map(\.name)
        let fixed = guarded.filter { !mapped.contains($0) && $0 != revision }
        var refusals = ["(\(StorageSchema.valuesChanged(fixed)))"]
        refusals += mapped.map { column in
            "(OLD.\(column) IS NOT NEW.\(column) AND NOT EXISTS (SELECT 1 FROM meetingMergeRelink "
                + "WHERE oldID = OLD.\(column) AND newID = NEW.\(column)))"
        }
        if let revision {
            refusals.append(
                "(OLD.\(revision) IS NOT NEW.\(revision) AND NOT EXISTS (SELECT 1 FROM meetingMergeRelink "
                    + "WHERE oldID = OLD.\(meetingColumn) AND newID = NEW.\(meetingColumn)))")
        }
        if identityColumns == nil {
            refusals.append("NOT EXISTS (SELECT 1 FROM meetingMergeRelink)")
        }
        let columns = identityColumns.map { " OF \($0.joined(separator: ", "))" } ?? ""
        try StorageSchema.createTrigger(
            name,
            timing: "BEFORE UPDATE\(columns)",
            table: table,
            body: "SELECT RAISE(ABORT, '\(message)');",
            when: refusals.joined(separator: " OR "),
            in: db)
    }

    /// Moves every row of one part to the merged meeting; the earlier part maps
    /// to itself. Evidence goes first, while its owners still name their part.
    /// `correctedIDs` is a JSON array of the corrected lines and their copies.
    func relink(
        from sourceKey: String,
        revision sourceRevision: Int,
        to targetKey: String,
        revision targetRevision: Int,
        correctedIDs: String,
        in db: Database
    ) throws {
        let mappedID = "(SELECT newID FROM meetingMergeRelink WHERE oldID = "
        if let evidence {
            try db.execute(
                sql: """
                    UPDATE \(evidence.table) SET segmentID = \(mappedID)segmentID)
                    WHERE segmentID IN (SELECT oldID FROM meetingMergeRelink)
                      AND \(evidence.ownerColumn) IN (SELECT id FROM \(table) WHERE \(meetingColumn) = ?)
                    """,
                arguments: [sourceKey])
        }
        var assignments = ["\(meetingColumn) = :target"]
        assignments += copiedColumns.map { "\($0) = COALESCE(\(mappedID)\($0)), \($0))" }
        var arguments: StatementArguments = ["target": targetKey, "source": sourceKey]
        if let revisionColumn {
            // Evidence that was already stale, or that a correction replaced,
            // keeps its old revision and so stays stale.
            let isCorrected = "IN (SELECT value FROM json_each(:corrected))"
            var kept = ["\(revisionColumn) IS NOT :old"] + copiedColumns.map { "\($0) \(isCorrected)" }
            if let evidence {
                kept.append(
                    "EXISTS (SELECT 1 FROM \(evidence.table) "
                        + "WHERE \(evidence.ownerColumn) = \(table).id AND segmentID \(isCorrected))")
            }
            assignments.append(
                "\(revisionColumn) = CASE WHEN \(kept.joined(separator: " OR ")) THEN \(revisionColumn) ELSE :new END")
            arguments += ["old": sourceRevision, "new": targetRevision]
            if kept.count > 1 { arguments += ["corrected": correctedIDs] }
        }
        try db.execute(
            sql: "UPDATE \(table) SET \(assignments.joined(separator: ", ")) WHERE \(meetingColumn) = :source",
            arguments: arguments)
    }
}
