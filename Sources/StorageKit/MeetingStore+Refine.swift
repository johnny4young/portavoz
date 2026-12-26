import Foundation
import GRDB
import PortavozCore

extension MeetingStore {
    /// Accepts a reviewed quality-pass draft as one revision-fenced Unit of
    /// Work. Existing summaries remain immutable history.
    public func applyRefinedCast(
        for id: MeetingID,
        expectedTranscriptRevision: Int,
        language: String?,
        speakers: [Speaker],
        segments: [TranscriptSegment],
        generationRun: GenerationRun? = nil
    ) async throws {
        let install = RefinedCastInstall(
            meetingID: id,
            expectedTranscriptRevision: expectedTranscriptRevision,
            language: language,
            speakers: speakers,
            segments: segments,
            generationRun: generationRun)
        try Self.validateRefinedCast(
            meetingID: id,
            expectedTranscriptRevision: expectedTranscriptRevision,
            speakers: speakers,
            segments: segments)
        if let generationRun {
            try Self.validateRefinedGenerationRun(
                generationRun,
                meetingID: id,
                expectedTranscriptRevision: expectedTranscriptRevision,
                language: language)
        }
        try await database.write { db in
            try Self.installRefinedCast(install, in: db)
        }
    }
}

private extension MeetingStore {
    static func installRefinedCast(
        _ install: RefinedCastInstall,
        in db: Database
    ) throws {
        let key = install.meetingID.rawValue.uuidString
        guard var meeting = try MeetingRecord
            .filter(Column("id") == key)
            .filter(Column("deletedAt") == nil)
            .fetchOne(db)
        else { throw StorageError.meetingNotFound(install.meetingID) }
        guard meeting.transcriptRevision == install.expectedTranscriptRevision else {
            throw StorageError.staleRefineDraft(
                meetingID: install.meetingID,
                expected: install.expectedTranscriptRevision,
                actual: meeting.transcriptRevision)
        }
        try validateRefinedIdentities(
            meetingID: install.meetingID,
            speakers: install.speakers,
            segments: install.segments,
            in: db)

        let timestamp = Date()
        if let generationRun = install.generationRun {
            try GenerationRunRecord(generationRun).insert(db)
        }
        let carry = try carryLiveNames(into: install, in: db)
        try tombstoneRefinedCast(meetingKey: key, at: timestamp, in: db)
        for var speaker in carry.speakers {
            // A person forgotten while the draft was under review leaves the name, not the link.
            if let personID = speaker.personID, try !livePersonExists(personID, in: db) {
                speaker.personID = nil
            }
            try SpeakerRecord(speaker, createdAt: timestamp, updatedAt: timestamp).save(db)
        }
        try moveUndos(carry, meetingID: install.meetingID, in: db)
        for segment in install.segments {
            try SegmentRecord(
                segment,
                generationRunID: install.generationRun?.id,
                createdAt: timestamp,
                updatedAt: timestamp)
                .save(db)
            try syncSegmentWords(segment, in: db)
        }
        try deleteTombstonedSegmentWords(meetingKey: key, in: db)
        meeting.language = install.language
        meeting.transcriptRevision += 1
        meeting.updatedAt = timestamp
        try meeting.update(db)
        if !install.segments.isEmpty {
            try Self.clearSupersededAttention(for: install.meetingID, at: timestamp, in: db)
        }
        // A refined cast is a new diarization: voices it did not carry a name to are owed a naming pass.
        try markSpeakerNamingPending(
            install.meetingID, transcriptRevision: meeting.transcriptRevision, at: timestamp, in: db)
        // The revision bump makes every prior correction stale; the corrected
        // search rows must leave with it.
        try refreshTranscriptCorrectionSearchProjection(
            meetingID: install.meetingID,
            in: db)
    }

    static func livePersonExists(_ id: PersonID, in db: Database) throws -> Bool {
        try Bool.fetchOne(
            db,
            sql: "SELECT EXISTS(SELECT 1 FROM person WHERE id = ? AND deletedAt IS NULL)",
            arguments: [id.rawValue.uuidString]) ?? false
    }

    /// The refined cast replaces what a failed transcription or diarization
    /// owed. Other failed jobs and pending capture assets keep their attention.
    private static func clearSupersededAttention(
        for meetingID: MeetingID,
        at timestamp: Date,
        in db: Database
    ) throws {
        let key = meetingID.rawValue.uuidString
        let superseded: [ProcessingJobKind] = [.transcription, .diarization, .refine]
        try ProcessingJobRecord
            .filter(Column("meetingID") == key)
            .filter(Column("state") == ProcessingJobState.failed.rawValue)
            .filter(superseded.map(\.rawValue).contains(Column("kind")))
            .updateAll(
                db,
                Column("state").set(to: ProcessingJobState.cancelled.rawValue),
                Column("updatedAt").set(to: timestamp))
        guard var meeting = try MeetingRecord.fetchOne(db, key: key),
              meeting.lifecycleState == MeetingLifecycleState.needsAttention.rawValue,
              ["transcription.", "processing.", "refine."].contains(where: {
                  meeting.lastProcessingError?.hasPrefix($0) ?? true
              })
        else { return }
        meeting.lifecycleState = MeetingLifecycleState.ready.rawValue
        meeting.lastProcessingError = nil
        try meeting.update(db)
        try reconcileProcessingLifecycle(for: meetingID, at: timestamp, in: db)
    }

    static func tombstoneRefinedCast(
        meetingKey: String,
        at timestamp: Date,
        in db: Database
    ) throws {
        try db.execute(
            sql: "UPDATE segment SET deletedAt = ?, updatedAt = ? "
                + "WHERE meetingID = ? AND deletedAt IS NULL",
            arguments: [timestamp, timestamp, meetingKey])
        try db.execute(
            sql: "UPDATE speaker SET deletedAt = ?, updatedAt = ? "
                + "WHERE meetingID = ? AND deletedAt IS NULL",
            arguments: [timestamp, timestamp, meetingKey])
    }

    static func validateRefinedCast(
        meetingID: MeetingID,
        expectedTranscriptRevision: Int,
        speakers: [Speaker],
        segments: [TranscriptSegment]
    ) throws {
        let speakerIDs = Set(speakers.map(\.id))
        guard expectedTranscriptRevision >= 0, !segments.isEmpty else {
            throw StorageError.invalidRefinedMeeting(
                "revision must be nonnegative and transcript must not be empty")
        }
        guard Set(speakers.map(\.id)).count == speakers.count,
            Set(segments.map(\.id)).count == segments.count,
            speakers.allSatisfy({ $0.meetingID == meetingID }),
            segments.allSatisfy({ segment in
                segment.meetingID == meetingID
                    && segment.speakerID.map(speakerIDs.contains) ?? true
                    && TranscriptContentPolicy.hasLexicalContent(segment.text)
            })
        else {
            throw StorageError.invalidRefinedMeeting(
                "children must be lexical, unique, meeting-owned, and reference the proposed cast")
        }
    }

    static func validateRefinedIdentities(
        meetingID: MeetingID,
        speakers: [Speaker],
        segments: [TranscriptSegment],
        in db: Database
    ) throws {
        let key = meetingID.rawValue.uuidString
        let speakerKeys = speakers.map(\.id.rawValue.uuidString)
        for start in stride(from: 0, to: speakerKeys.count, by: 500) {
            let chunk = Array(speakerKeys[start..<min(speakerKeys.count, start + 500)])
            let placeholders = Array(repeating: "?", count: chunk.count).joined(separator: ",")
            let conflict = try Bool.fetchOne(
                db,
                sql: "SELECT EXISTS(SELECT 1 FROM speaker WHERE id IN (\(placeholders)) AND meetingID != ?)",
                arguments: StatementArguments(chunk + [key])) ?? false
            if conflict {
                throw StorageError.invalidRefinedMeeting(
                    "cannot move an existing speaker between meetings")
            }
        }
        let segmentKeys = segments.map(\.id.uuidString)
        for start in stride(from: 0, to: segmentKeys.count, by: 500) {
            let chunk = Array(segmentKeys[start..<min(segmentKeys.count, start + 500)])
            let placeholders = Array(repeating: "?", count: chunk.count).joined(separator: ",")
            let conflict = try Bool.fetchOne(
                db,
                sql: "SELECT EXISTS(SELECT 1 FROM segment WHERE id IN (\(placeholders)) AND meetingID != ?)",
                arguments: StatementArguments(chunk + [key])) ?? false
            if conflict {
                throw StorageError.invalidRefinedMeeting(
                    "cannot move an existing segment between meetings")
            }
        }
    }

    static func validateRefinedGenerationRun(
        _ run: GenerationRun,
        meetingID: MeetingID,
        expectedTranscriptRevision: Int,
        language: String?
    ) throws {
        try validateTerminalGenerationRun(run)
        guard run.meetingID == meetingID,
              run.kind == .transcript,
              run.outcome == .succeeded,
              run.outputLanguage == language
        else {
            throw StorageError.invalidGenerationRun(
                "a linked transcript requires matching succeeded provenance")
        }
        guard let data = run.configJSON.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data),
              let config = object as? [String: Any],
              config["workflow"] as? String == "meeting-refine",
              config["sourceTranscriptRevision"] as? Int == expectedTranscriptRevision
        else {
            throw StorageError.invalidGenerationRun(
                "refine provenance does not match the source revision")
        }
    }
}

struct RefinedCastInstall {
    let meetingID: MeetingID
    let expectedTranscriptRevision: Int
    let language: String?
    let speakers: [Speaker]
    let segments: [TranscriptSegment]
    let generationRun: GenerationRun?
}
