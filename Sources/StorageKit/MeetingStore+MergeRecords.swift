import Foundation
import GRDB
import PortavozCore

/// What the merged meeting inherits from both parts besides its transcript:
/// privacy records, evidence and speaker names.
extension MeetingStore {
    /// The receipt of the merged meeting must name everywhere either part was
    /// sent. Copies leave the source's own receipt whole in Recently Deleted.
    /// Returns the copied run of each source run.
    static func copyPrivacyRecords(
        from sourceKey: String, to targetKey: String, in db: Database
    ) throws -> [String: String] {
        var runs: [String: String] = [:]
        for var run in try GenerationRunRecord
            .filter(Column("meetingID") == sourceKey).order(Column.rowID).fetchAll(db) {
            let copyID = UUID().uuidString
            runs[run.id] = copyID
            run.id = copyID
            run.meetingID = targetKey
            try run.insert(db)
        }
        for var event in try DataEgressEventRecord
            .filter(Column("meetingID") == sourceKey).order(Column.rowID).fetchAll(db) {
            event.id = UUID().uuidString
            event.meetingID = targetKey
            try event.insert(db)
        }
        return runs
    }

    /// Lines a correction replaces. The merge retires corrections, but what was
    /// confirmed on the text they fixed must not count as current again.
    static func correctedSegmentIDs(in meetingKeys: [String], db: Database) throws -> Set<String> {
        try Set(meetingKeys.flatMap { key in
            try String.fetchAll(
                db,
                sql: "SELECT id FROM segment WHERE meetingID = ? AND NOT \(acceptedSegmentHasNoActiveCorrectionSQL)",
                arguments: [key])
        })
    }

    /// Card evidence follows the new revision. Other Macs reject a card that
    /// cites an old one, so evidence on a corrected line is dropped instead.
    static func renewCardEvidence(_ ctx: MergeContext, corrected: Set<String>, in db: Database) throws {
        let ownEvidence = """
            SELECT companionCardEvidence.id FROM companionCardEvidence
            JOIN companionCard ON companionCard.id = companionCardEvidence.cardID
            WHERE companionCard.meetingID = ?
            """
        let correctedIDs = try jsonArray(corrected)
        try db.execute(
            sql: """
                DELETE FROM companionCardEvidence
                WHERE id IN (\(ownEvidence)) AND (sourceTranscriptRevision <> ? OR EXISTS (
                    SELECT 1 FROM companionCardEvidenceSegment
                    WHERE evidenceID = companionCardEvidence.id
                      AND (segmentID IS NULL OR segmentID IN (SELECT value FROM json_each(?)))))
                """,
            arguments: [ctx.targetKey, ctx.targetRevision, correctedIDs])
        try db.execute(
            sql: "UPDATE companionCardEvidence SET sourceTranscriptRevision = ? WHERE id IN (\(ownEvidence))",
            arguments: [ctx.newRevision, ctx.targetKey])
    }

    static func jsonArray(_ values: Set<String>) throws -> String {
        String(bytes: try JSONEncoder().encode(values.sorted()), encoding: .utf8) ?? "[]"
    }

    /// A voice named only by hand has no person to match; its name does, unless
    /// either part uses that name for two voices or both already have a person.
    static func speakersSharingAName(
        _ source: [SpeakerRecord], _ target: [SpeakerRecord]
    ) -> [String: SpeakerRecord] {
        func byUniqueName(_ speakers: [SpeakerRecord]) -> [String: SpeakerRecord] {
            Dictionary(grouping: speakers.filter { !$0.isMe }) {
                $0.displayName.flatMap(PersonAliasNormalizer.normalize) ?? ""
            }.filter { !$0.key.isEmpty && $0.value.count == 1 }.compactMapValues(\.first)
        }
        let targetByName = byUniqueName(target)
        var matches: [String: SpeakerRecord] = [:]
        for (name, speaker) in byUniqueName(source) {
            guard let match = targetByName[name], match.personID == nil || speaker.personID == nil else { continue }
            matches[speaker.id] = match
        }
        return matches
    }

    /// Audio still owed a transcript or voices. A retry after the merge would redo
    /// the whole file and drop what the other part already has. A transcription
    /// that ended without finding speech owes nothing.
    static func transcriptionIsUnfinished(_ meeting: MeetingRecord, in db: Database) throws -> Bool {
        let kinds = [ProcessingJobKind.audioImport, .transcription, .diarization].map(\.rawValue)
        let finished = [ProcessingJobState.succeeded, .cancelled].map(\.rawValue)
        let jobs = try ProcessingJobRecord.filter(Column("meetingID") == meeting.id).fetchAll(db)
        if jobs.contains(where: {
            kinds.contains($0.kind) && !finished.contains($0.state)
                && !($0.state == ProcessingJobState.failed.rawValue
                    && $0.errorCode == ProcessingJobFailure.transcriptionFoundNoSpeechCode)
        }) { return true }
        if meeting.lifecycleState == MeetingLifecycleState.captured.rawValue { return true }
        guard meeting.lifecycleState == MeetingLifecycleState.needsAttention.rawValue,
              try failedLifecycleJobs(meeting.id).fetchCount(db) == 0
        else { return false }
        // No job explains it. Capture says the same of silence and of audio nobody transcribed.
        guard ["transcription.empty", "transcription.recovery.unavailable"].contains(meeting.lastProcessingError)
        else { return true }
        return try meeting.audioDirectory != nil && !hasOnlySilentAudio(meeting.id, in: db)
    }

    private static func hasOnlySilentAudio(_ meetingKey: String, in db: Database) throws -> Bool {
        let captures = try AudioAssetRecord
            .filter(Column("meetingID") == meetingKey)
            .filter(Column("role") == AudioAssetRole.capture.rawValue)
            .filter(Column("deletedAt") == nil)
            .filter(Column("supersededAt") == nil)
            .fetchAll(db)
        let audible = [AudioAssetHealthStatus.healthy, .clipped].map(\.rawValue)
        // As short as this, durable transcription skips the channel.
        return !captures.isEmpty && !captures.contains {
            audible.contains($0.healthStatus) && ($0.durationSeconds ?? .infinity) > 1
        }
    }

    /// A retry of a part without speech would redo the whole merged file. A failed
    /// summary waits for the new one, whose commit settles it.
    static func settleFinishedTranscription(
        of target: inout MeetingRecord, at timestamp: Date, in db: Database
    ) throws {
        let failed = failedLifecycleJobs(target.id)
        try failed
            .filter(Column("kind") == ProcessingJobKind.transcription.rawValue)
            .updateAll(
                db,
                Column("state").set(to: ProcessingJobState.cancelled.rawValue),
                Column("updatedAt").set(to: timestamp))
        guard target.lifecycleState == MeetingLifecycleState.needsAttention.rawValue,
              try failed.fetchCount(db) == 0
        else { return }
        target.lifecycleState = MeetingLifecycleState.ready.rawValue
        target.lastProcessingError = nil
    }

    /// Translations never change a meeting's lifecycle.
    private static func failedLifecycleJobs(_ meetingKey: String) -> QueryInterfaceRequest<ProcessingJobRecord> {
        ProcessingJobRecord
            .filter(Column("meetingID") == meetingKey)
            .filter(Column("state") == ProcessingJobState.failed.rawValue)
            .filter(Column("kind") != ProcessingJobKind.transcriptTranslation.rawValue)
    }

    /// A target without a link takes the source's, and forgets the names it
    /// suggested before: they came from another event's guests.
    static func adoptCalendarLink(from sourceKey: String, to targetKey: String, in db: Database) throws {
        guard let link = try calendarLink(of: sourceKey, in: db), try calendarLink(of: targetKey, in: db) == nil
        else { return }
        try db.execute(
            sql: "UPDATE meeting SET calendarEventID = ? WHERE id = ?", arguments: [link, targetKey])
        try deleteCalendarSuggestions(of: targetKey, in: db)
    }

    /// Reads the source too, which the merge has already moved to Recently Deleted.
    private static func calendarLink(of meetingKey: String, in db: Database) throws -> String? {
        try String.fetchOne(db, sql: "SELECT calendarEventID FROM meeting WHERE id = ?", arguments: [meetingKey])
    }

    /// Suggested and automatic names keep their Undo, and a declined name stays declined.
    /// Names suggested from a link the merged meeting does not keep are left behind.
    static func carrySpeakerNaming(
        from sourceID: MeetingID,
        to targetID: MeetingID,
        newSpeakers: [String: SpeakerRecord],
        revision: Int,
        at timestamp: Date,
        in db: Database
    ) throws {
        let keys = [sourceID, targetID].map(\.rawValue.uuidString)
        try db.execute(
            sql: """
                INSERT OR IGNORE INTO speakerNameDeclined (meetingID, nameKey, name, source, declinedAt)
                SELECT ?, nameKey, name, source, declinedAt FROM speakerNameDeclined WHERE meetingID = ?
                """,
            arguments: [keys[1], keys[0]])
        func isWithdrawn(_ proposal: SpeakerNameProposal) throws -> Bool {
            guard proposal.state == .suggested, let key = PersonAliasNormalizer.normalize(proposal.name)
            else { return false }
            return try isDeclined(key, in: targetID, db: db)
        }
        for proposal in try fetchSpeakerNameProposals(meetingID: targetID, in: db) where try isWithdrawn(proposal) {
            try deleteProposal(meetingID: targetID, speakerID: proposal.speakerID, db: db)
        }
        let sharesLink = try calendarLink(of: keys[0], in: db) == calendarLink(of: keys[1], in: db)
        for proposal in try fetchSpeakerNameProposals(meetingID: sourceID, in: db) where try !isWithdrawn(proposal) {
            guard sharesLink || proposal.state != .suggested || proposal.source != .calendar,
                  let speaker = newSpeakers[proposal.speakerID.rawValue.uuidString],
                  let speakerID = UUID(uuidString: speaker.id)
            else { continue }
            try upsert(
                SpeakerNameProposal(
                    meetingID: targetID, speakerID: SpeakerID(rawValue: speakerID), speakerLabel: speaker.label,
                    name: proposal.name, source: proposal.source, evidence: proposal.evidence,
                    state: proposal.state, createdAt: proposal.createdAt),
                in: db)
        }
        let isOwed = try Bool.fetchOne(
            db, sql: "SELECT EXISTS(SELECT 1 FROM speakerNamingPending WHERE meetingID IN (?, ?))",
            arguments: [keys[0], keys[1]]) ?? false
        if isOwed { try markSpeakerNamingPending(targetID, transcriptRevision: revision, at: timestamp, in: db) }
    }
}
