import Foundation
import GRDB
import PortavozCore

extension MeetingStore {
    /// Reads the subject meeting, its nearby peers (including local
    /// `calendarEventID`), and all dismissed pair keys so
    /// `MeetingMergeCandidatePolicy` can run purely in Core.
    public func mergeCandidateInputs(
        around meetingID: MeetingID,
        syncExposure: MeetingSyncExposure,
        maxPeerCount: Int = 40
    ) async throws -> (
        subject: MeetingMergeCandidateInput,
        peers: [MeetingMergeCandidateInput],
        dismissedPairKeys: Set<String>
    )? {
        let key = meetingID.rawValue.uuidString
        return try await database.read { db in
            guard let subject = try Self.fetchMergeCandidateInput(
                meetingKey: key, syncExposure: syncExposure, in: db)
            else {
                return nil
            }
            let peerKeys = try String.fetchAll(
                db,
                sql: """
                    SELECT id FROM meeting
                    WHERE deletedAt IS NULL AND id <> ?
                    ORDER BY ABS(julianday(startedAt) - julianday(?)) ASC, id ASC
                    LIMIT ?
                    """,
                arguments: [key, subject.startedAt, max(1, maxPeerCount)])
            let peers = try peerKeys.compactMap {
                try Self.fetchMergeCandidateInput(meetingKey: $0, syncExposure: syncExposure, in: db)
            }
            let dismissed = Set(try String.fetchAll(
                db,
                sql: "SELECT pairKey FROM meetingMergeDismissal"))
            return (subject: subject, peers: peers, dismissedPairKeys: dismissed)
        }
    }

    /// Persists a local dismissal for a merge suggestion pair.
    public func dismissMergeSuggestion(
        between first: MeetingID,
        and second: MeetingID,
        at timestamp: Date = Date()
    ) async throws {
        let key = MeetingMergeCandidatePolicy.pairKey(first, second)
        try await database.write { db in
            try db.execute(
                sql: """
                    INSERT OR REPLACE INTO meetingMergeDismissal (pairKey, dismissedAt)
                    VALUES (?, ?)
                    """,
                arguments: [key, timestamp])
        }
    }

    /// Computes warnings and affected-record counts shown in the merge
    /// confirmation sheet before mutating any audio or database rows.
    public func mergePreflightSummary(
        firstID: MeetingID,
        secondID: MeetingID,
        syncExposure: MeetingSyncExposure
    ) async throws -> MeetingMergePreflightSummary {
        try await database.read { db in
            let firstMeeting = try Self.requireLiveMeeting(firstID, in: db)
            let secondMeeting = try Self.requireLiveMeeting(secondID, in: db)
            guard let ordered = MeetingMergeTimeline.canonicalPair(firstMeeting, secondMeeting) else {
                throw StorageError.meetingMergeOverlap
            }
            for id in [firstID, secondID] {
                try Self.requireNoMergeRefusal(id, syncExposure: syncExposure, in: db)
            }
            return try Self.buildPreflightSummary(target: ordered.target, source: ordered.source, in: db)
        }
    }

    private static func requireLiveMeeting(_ id: MeetingID, in db: Database) throws -> Meeting {
        guard let record = try MeetingRecord
            .filter(Column("id") == id.rawValue.uuidString)
            .filter(Column("deletedAt") == nil)
            .fetchOne(db)
        else { throw StorageError.meetingNotFound(id) }
        return try record.meeting
    }

    private static func buildPreflightSummary(
        target: Meeting,
        source: Meeting,
        in db: Database
    ) throws -> MeetingMergePreflightSummary {
        let targetKey = target.id.rawValue.uuidString
        let sourceKey = source.id.rawValue.uuidString
        let gap = max(0, source.startedAt.timeIntervalSince(target.sessionEnd))
        let count: (String, StatementArguments) throws -> Int = { sql, args in
            try Int.fetchOne(db, sql: sql, arguments: args) ?? 0
        }
        // Only the current summary's to-dos, less those that moved to Radar.
        let actionItems: (Bool) throws -> Int = { isDone in
            try count(
                """
                SELECT COUNT(*) FROM actionItem
                WHERE meetingID = ? AND deletedAt IS NULL AND isDone = ?
                  AND summaryID = (
                      SELECT id FROM summary WHERE meetingID = actionItem.meetingID AND deletedAt IS NULL
                      ORDER BY createdAt DESC, rowid DESC LIMIT 1)
                  AND NOT EXISTS (SELECT 1 FROM commitmentSource WHERE actionItemID = actionItem.id)
                """,
                [sourceKey, isDone])
        }
        let hasUnfinished = try [targetKey, sourceKey].contains { key in
            try MeetingRecord.fetchOne(db, key: key).map { try !unfinishedTranscription($0, in: db).isEmpty } ?? false
        }
        return MeetingMergePreflightSummary(
            targetID: target.id,
            sourceID: source.id,
            targetTitle: target.title,
            sourceTitle: source.title,
            gapSeconds: gap,
            hasUnfinishedTranscription: hasUnfinished,
            sourceHasEnhancedNotes: try count(
                "SELECT COUNT(*) FROM enhancedNote WHERE meetingID = ? AND deletedAt IS NULL", [sourceKey]) > 0,
            sourceHasCaptureReport: source.captureReport != nil,
            sourceOpenActionItemCount: try actionItems(false),
            sourceCompletedActionItemCount: try actionItems(true),
            targetCorrectionCount: try count(
                "SELECT COUNT(*) FROM transcriptCorrection WHERE meetingID = ? AND baseTranscriptRevision = ?",
                [targetKey, target.transcriptRevision]),
            sourceCorrectionCount: try count(
                "SELECT COUNT(*) FROM transcriptCorrection WHERE meetingID = ? AND baseTranscriptRevision = ?",
                [sourceKey, source.transcriptRevision]),
            sourceExportedIssueLinkCount: try count(
                "SELECT COUNT(*) FROM exportedIssueLink WHERE meetingID = ?", [sourceKey]),
            sourceConfirmedCommitmentCount: try count(
                "SELECT COUNT(DISTINCT commitmentID) FROM commitmentEvent WHERE sourceMeetingID = ?", [sourceKey]),
            sourceConfirmedDecisionCount: try count(
                "SELECT COUNT(DISTINCT decisionID) FROM decisionContinuitySource WHERE meetingID = ?", [sourceKey]),
            sourceConfirmedQuestionCount: try count(
                "SELECT COUNT(DISTINCT questionID) FROM meetingQuestionEvent WHERE sourceMeetingID = ?", [sourceKey]))
    }

    private static func fetchMergeCandidateInput(
        meetingKey: String,
        syncExposure: MeetingSyncExposure,
        in db: Database
    ) throws -> MeetingMergeCandidateInput? {
        guard let row = try Row.fetchOne(
            db,
            sql: """
                SELECT meeting.id, title, startedAt, COALESCE(lastSessionEndedAt, endedAt) AS sessionEndedAt,
                       lifecycleState, audioDirectory, calendarEventID, lastProcessingError, captureReport,
                       (SELECT COUNT(*) FROM segment s
                        WHERE s.meetingID = meeting.id AND s.deletedAt IS NULL) AS segmentCount
                FROM meeting
                WHERE meeting.id = ? AND meeting.deletedAt IS NULL
                """,
            arguments: [meetingKey])
        else { return nil }

        let idString: String = row["id"]
        guard let uuid = UUID(uuidString: idString) else { return nil }
        let rawState: String = row["lifecycleState"]
        guard let lifecycle = MeetingLifecycleState(rawValue: rawState) else { return nil }
        let lastError: String? = row["lastProcessingError"]
        let reportData: Data? = row["captureReport"]
        let reportAttention = reportData
            .flatMap { try? JSONDecoder().decode(CaptureReport.self, from: $0) }?
            .requiresAttention ?? false
        let hadInterruption = lifecycle == .needsAttention
            || (lastError != nil && !lastError!.isEmpty)
            || reportAttention

        let id = MeetingID(rawValue: uuid)
        return MeetingMergeCandidateInput(
            id: id,
            title: row["title"],
            startedAt: row["startedAt"],
            endedAt: row["sessionEndedAt"],
            lifecycleState: lifecycle,
            audioDirectory: row["audioDirectory"],
            segmentCount: row["segmentCount"],
            calendarEventID: row["calendarEventID"],
            hadInterruptionOrCrash: hadInterruption,
            refusesMerge: try mergeRefusal(id, syncExposure: syncExposure, in: db) != nil)
    }
}
