import Foundation
import GRDB
import PortavozCore

/// What the merged meeting inherits from both parts besides its transcript:
/// privacy records, evidence, unfinished work and speaker names.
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

    /// The private cloud already holds part of this text. Runs after the merge
    /// raised the generation, so the merged meeting is still sent.
    static func carryCloudDisclosure(from sourceKey: String, to targetKey: String, in db: Database) throws {
        try db.execute(
            sql: """
                UPDATE meetingSyncState SET acknowledgedGeneration = 1
                WHERE meetingID = ? AND acknowledgedGeneration = 0 AND localGeneration > 1
                  AND EXISTS (SELECT 1 FROM meetingSyncState WHERE meetingID = ? AND acknowledgedGeneration > 0)
                """,
            arguments: [targetKey, sourceKey])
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

    /// Work that left part of the audio without a transcript or voices, by the
    /// kind of job that would redo it.
    static func unfinishedTranscription(
        _ meeting: MeetingRecord, in db: Database
    ) throws -> [(kind: ProcessingJobKind, errorCode: String?)] {
        let failed = try ProcessingJobRecord
            .filter(Column("meetingID") == meeting.id)
            .filter(Column("state") == ProcessingJobState.failed.rawValue)
            .fetchAll(db)
        var unfinished: [(kind: ProcessingJobKind, errorCode: String?)] = []
        for kind in [ProcessingJobKind.transcription, .diarization] {
            guard let job = failed.first(where: { $0.kind == kind.rawValue }) else { continue }
            unfinished.append((kind, job.errorCode))
        }
        let isExplained = failed.contains { $0.kind != ProcessingJobKind.audioImport.rawValue }
        if meeting.lifecycleState == MeetingLifecycleState.needsAttention.rawValue, !isExplained {
            unfinished.append((.transcription, meeting.lastProcessingError))
        }
        return unfinished
    }

    /// Keeps the merged meeting retryable while either part is unfinished. The
    /// retry finds that the audio changed and transcribes the merged file.
    static func carryUnfinishedTranscription(
        _ unfinished: [(kind: ProcessingJobKind, errorCode: String?)],
        to meetingID: MeetingID,
        at timestamp: Date,
        in db: Database
    ) throws {
        for work in unfinished {
            let exists = try ProcessingJobRecord
                .filter(Column("meetingID") == meetingID.rawValue.uuidString)
                .filter(Column("kind") == work.kind.rawValue)
                .filter(Column("state") == ProcessingJobState.failed.rawValue)
                .fetchCount(db) > 0
            guard !exists else { continue }
            try ProcessingJobRecord(ProcessingJob(
                meetingID: meetingID, kind: work.kind, inputFingerprint: "merge:\(UUID().uuidString)",
                state: .failed, errorCode: work.errorCode ?? "processing.\(work.kind.rawValue).failed",
                createdAt: timestamp, updatedAt: timestamp)).insert(db)
        }
        if !unfinished.isEmpty { try reconcileProcessingLifecycle(for: meetingID, at: timestamp, in: db) }
    }

    /// Suggested and automatic names keep their Undo, and a declined name stays declined.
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
        for proposal in try fetchSpeakerNameProposals(meetingID: sourceID, in: db) where try !isWithdrawn(proposal) {
            guard let speaker = newSpeakers[proposal.speakerID.rawValue.uuidString],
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
