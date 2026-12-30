import Foundation
import GRDB
import PortavozCore

/// What one automatic naming write found inside its transaction.
public enum AutomaticSpeakerNameWrite: Sendable {
    /// The speaker carries the name, and its Undo is recorded with it.
    case applied(Speaker)
    /// The user already undid or dismissed this name in this meeting.
    case declined
    /// The meeting was linked to another calendar event after the name was read.
    case relinked
    /// The rename was refused; nothing was written.
    case refused(SpeakerRenameWrite)
}

/// What one Undo of an automatic name found inside its transaction.
public enum AutomaticSpeakerNameUndo: Sendable {
    /// The label is back and the name is declined for the meeting; the
    /// summary version the same transaction wrote, if any.
    case undone(SpeakerNameProposal, summaryVersion: Int?)
    /// Nothing named this speaker automatically, or it was already resolved.
    case nothingToUndo
    /// The speaker no longer shows the applied name; its stale Undo is gone.
    case changed
}

extension MeetingStore {
    /// Every stored name proposal of a live meeting, oldest first. Callers
    /// check each one against the current cast before showing it.
    public func speakerNameProposals(for meetingID: MeetingID) async throws -> [SpeakerNameProposal] {
        try await database.read { db in
            try Row.fetchAll(
                db,
                sql: """
                    SELECT proposal.*
                    FROM speakerNameProposal proposal
                    JOIN meeting ON meeting.id = proposal.meetingID AND meeting.deletedAt IS NULL
                    WHERE proposal.meetingID = ?
                    ORDER BY proposal.createdAt, proposal.speakerID
                    """,
                arguments: [meetingID.rawValue.uuidString]
            ).map(Self.speakerNameProposal)
        }
    }

    /// Names undone or dismissed in a meeting, whichever speaker they named.
    public func declinedSpeakerNames(for meetingID: MeetingID) async throws -> [String] {
        try await database.read { db in
            try String.fetchAll(
                db,
                sql: "SELECT name FROM speakerNameDeclined WHERE meetingID = ? ORDER BY declinedAt, nameKey",
                arguments: [meetingID.rawValue.uuidString])
        }
    }

    /// Names an unnamed speaker and records its Undo in one transaction, unless
    /// the name was declined in this meeting or the speaker changed meanwhile.
    /// A calendar name also needs the meeting still linked to `linkedEventID`,
    /// the link its invitees were read with.
    public func applyAutomaticSpeakerName(
        _ proposal: SpeakerNameProposal, linkedEventID: String? = nil
    ) async throws -> AutomaticSpeakerNameWrite {
        guard proposal.state == .applied, proposal.source != .transcript,
              let nameKey = PersonAliasNormalizer.normalize(proposal.name),
              nameKey.unicodeScalars.count <= 200
        else {
            throw StorageError.invalidPersistedValue(
                table: "speakerNameProposal", column: "state", value: proposal.state.rawValue)
        }
        return try await database.write { db in
            if try Self.isDeclined(nameKey, in: proposal.meetingID, db: db) { return .declined }
            if proposal.source == .calendar,
               try Self.calendarEventID(for: proposal.meetingID, in: db) != linkedEventID { return .relinked }
            // A name the speaker already carries is the user's, never an Undo.
            if let record = try SpeakerRecord.fetchOne(db, key: proposal.speakerID.rawValue.uuidString),
               record.displayName.flatMap(PersonAliasNormalizer.displayName) != nil {
                return .refused(.changed(try record.speaker))
            }
            let write = try Self.renameSpeaker(
                proposal.speakerID, in: proposal.meetingID, expectedLabel: proposal.speakerLabel,
                expectedDisplayName: nil, to: proposal.name, db: db)
            guard case .renamed(let speaker) = write else { return .refused(write) }
            try Self.upsert(proposal, in: db)
            return .applied(speaker)
        }
    }

    /// Clears an automatic name while the speaker still shows it, declines
    /// that name for the meeting and applies `summaryRewrite` to the current
    /// summary, in one transaction: a crash never splits the label from the summary.
    public func undoAutomaticSpeakerName(
        meetingID: MeetingID,
        speakerID: SpeakerID,
        at timestamp: Date = Date(),
        summaryRewrite: (@Sendable (SummaryDraft, SpeakerNameProposal) -> SummaryDraft?)? = nil
    ) async throws -> AutomaticSpeakerNameUndo {
        try await database.write { db in
            guard let applied = try Self.proposal(meetingID: meetingID, speakerID: speakerID, db: db),
                  applied.state == .applied
            else { return .nothingToUndo }
            try Self.deleteProposal(meetingID: meetingID, speakerID: speakerID, db: db)
            let write = try Self.renameSpeaker(
                speakerID, in: meetingID, expectedLabel: applied.speakerLabel,
                expectedDisplayName: applied.name, to: nil, db: db)
            guard case .renamed = write else { return .changed }
            try Self.decline(applied, at: timestamp, db: db)
            let version = try summaryRewrite.flatMap { rewrite in
                try Self.rewriteCurrentSummary(meetingID: meetingID, in: db) { rewrite($0, applied) }
            }
            return .undone(applied, summaryVersion: version)
        }
    }

    /// Replaces a meeting's pending suggestions. A speaker's applied name and
    /// any name declined in the meeting are never displaced or offered again.
    /// Calendar names are left out once the meeting is no longer linked to
    /// `linkedEventID`, the link their invitees were read with.
    public func replaceSpeakerNameSuggestions(
        _ suggestions: [SpeakerNameProposal],
        for meetingID: MeetingID,
        linkedEventID: String? = nil
    ) async throws {
        guard suggestions.allSatisfy({ $0.state == .suggested && $0.meetingID == meetingID }) else {
            throw StorageError.invalidPersistedValue(
                table: "speakerNameProposal", column: "state", value: "not-suggested")
        }
        let meetingKey = meetingID.rawValue.uuidString
        try await database.write { db in
            try db.execute(
                sql: "DELETE FROM speakerNameProposal WHERE meetingID = ? AND state = ?",
                arguments: [meetingKey, SpeakerNameProposalState.suggested.rawValue])
            let liveSpeakers = try Set(String.fetchAll(
                db,
                sql: "SELECT id FROM speaker WHERE meetingID = ? AND deletedAt IS NULL",
                arguments: [meetingKey]))
            let held = try Set(String.fetchAll(
                db,
                sql: "SELECT speakerID FROM speakerNameProposal WHERE meetingID = ?",
                arguments: [meetingKey]))
            let relinked = try Self.calendarEventID(for: meetingID, in: db) != linkedEventID
            for suggestion in suggestions where !(relinked && suggestion.source == .calendar) {
                let speakerKey = suggestion.speakerID.rawValue.uuidString
                guard liveSpeakers.contains(speakerKey), !held.contains(speakerKey),
                      suggestion.name.unicodeScalars.count <= 200,
                      let nameKey = PersonAliasNormalizer.normalize(suggestion.name),
                      nameKey.unicodeScalars.count <= 200,
                      !(try Self.isDeclined(nameKey, in: meetingID, db: db))
                else { continue }
                try Self.upsert(suggestion, in: db)
            }
        }
    }

    /// Declines a dismissed name for the meeting and removes the speaker's row for
    /// it. A name offered without a stored row is declined too.
    public func declineSpeakerNameProposal(_ proposal: SpeakerNameProposal, at timestamp: Date = Date()) async throws {
        let (meetingID, speakerID) = (proposal.meetingID, proposal.speakerID)
        try await database.write { db in
            let stored = try Self.proposal(meetingID: meetingID, speakerID: speakerID, db: db)
            if let stored,
               PersonAliasNormalizer.normalize(stored.name) == PersonAliasNormalizer.normalize(proposal.name) {
                try Self.deleteProposal(meetingID: meetingID, speakerID: speakerID, db: db)
            }
            try Self.decline(proposal, at: timestamp, db: db)
        }
    }

    /// Forgets a speaker's proposal once the user kept or accepted the name.
    public func removeSpeakerNameProposal(meetingID: MeetingID, speakerID: SpeakerID) async throws {
        try await database.write { db in
            try Self.deleteProposal(meetingID: meetingID, speakerID: speakerID, db: db)
        }
    }

    /// The transcript revision of the diarization whose naming pass has not
    /// finished yet, or nil when no pass is owed.
    public func pendingSpeakerNamingRevision(for meetingID: MeetingID) async throws -> Int? {
        try await database.read { db in
            try Int.fetchOne(
                db,
                sql: "SELECT transcriptRevision FROM speakerNamingPending WHERE meetingID = ?",
                arguments: [meetingID.rawValue.uuidString])
        }
    }

    /// Settles the pass owed for that diarization; a newer one stays owed.
    public func completeSpeakerNaming(meetingID: MeetingID, transcriptRevision: Int) async throws {
        try await database.write { db in
            try db.execute(
                sql: "DELETE FROM speakerNamingPending WHERE meetingID = ? AND transcriptRevision = ?",
                arguments: [meetingID.rawValue.uuidString, transcriptRevision])
        }
    }

    /// Drops any pending naming marker when no summary job remains to resume it.
    public func clearSpeakerNamingPending(for meetingID: MeetingID) async throws {
        try await database.write { db in
            try db.execute(
                sql: "DELETE FROM speakerNamingPending WHERE meetingID = ?",
                arguments: [meetingID.rawValue.uuidString])
        }
    }

    /// Counts a pass the resource governor held back for that diarization and
    /// returns how many there were; nil when nothing is owed for it any more.
    public func deferSpeakerNaming(meetingID: MeetingID, transcriptRevision: Int) async throws -> Int? {
        try await database.write { db in
            try Int.fetchOne(
                db,
                sql: """
                    UPDATE speakerNamingPending SET deferrals = deferrals + 1
                    WHERE meetingID = ? AND transcriptRevision = ?
                    RETURNING deferrals
                    """,
                arguments: [meetingID.rawValue.uuidString, transcriptRevision])
        }
    }

    /// Owes a naming pass for the cast a diarization just published, inside
    /// that publication's transaction.
    static func markSpeakerNamingPending(
        _ meetingID: MeetingID,
        transcriptRevision: Int,
        at timestamp: Date,
        in db: Database
    ) throws {
        try db.execute(
            sql: """
                INSERT INTO speakerNamingPending (meetingID, transcriptRevision, createdAt) VALUES (?, ?, ?)
                ON CONFLICT(meetingID) DO UPDATE SET
                    transcriptRevision = excluded.transcriptRevision,
                    deferrals = 0,
                    createdAt = excluded.createdAt
                """,
            arguments: [meetingID.rawValue.uuidString, transcriptRevision, timestamp])
    }
}

extension MeetingStore {
    static func isDeclined(_ nameKey: String, in meetingID: MeetingID, db: Database) throws -> Bool {
        try Bool.fetchOne(
            db,
            sql: "SELECT EXISTS(SELECT 1 FROM speakerNameDeclined WHERE meetingID = ? AND nameKey = ?)",
            arguments: [meetingID.rawValue.uuidString, nameKey]) ?? false
    }

    static func decline(_ proposal: SpeakerNameProposal, at timestamp: Date, db: Database) throws {
        guard let rawKey = PersonAliasNormalizer.normalize(proposal.name) else { return }
        let nameKey = String(rawKey.unicodeScalars.prefix(200))
        let name = String(proposal.name.unicodeScalars.prefix(200))
        try db.execute(
            sql: """
                INSERT INTO speakerNameDeclined (meetingID, nameKey, name, source, declinedAt)
                VALUES (?, ?, ?, ?, ?)
                ON CONFLICT(meetingID, nameKey) DO NOTHING
                """,
            arguments: [
                proposal.meetingID.rawValue.uuidString, nameKey, name,
                proposal.source.rawValue, timestamp
            ])
    }

    static func proposal(meetingID: MeetingID, speakerID: SpeakerID, db: Database) throws -> SpeakerNameProposal? {
        try Row.fetchOne(
            db,
            sql: "SELECT * FROM speakerNameProposal WHERE meetingID = ? AND speakerID = ?",
            arguments: [meetingID.rawValue.uuidString, speakerID.rawValue.uuidString]
        ).map(speakerNameProposal)
    }

    static func deleteProposal(meetingID: MeetingID, speakerID: SpeakerID, db: Database) throws {
        try db.execute(
            sql: "DELETE FROM speakerNameProposal WHERE meetingID = ? AND speakerID = ?",
            arguments: [meetingID.rawValue.uuidString, speakerID.rawValue.uuidString])
    }

    /// Applied names stay: they keep their own Undo.
    static func deleteCalendarSuggestions(of meetingKey: String, in db: Database) throws {
        try db.execute(
            sql: "DELETE FROM speakerNameProposal WHERE meetingID = ? AND state = ? AND source = ?",
            arguments: [
                meetingKey, SpeakerNameProposalState.suggested.rawValue, SpeakerNameSource.calendar.rawValue
            ])
    }

    static func upsert(_ proposal: SpeakerNameProposal, in db: Database) throws {
        try db.execute(
            sql: """
                INSERT INTO speakerNameProposal
                    (meetingID, speakerID, speakerLabel, name, source, evidence, state, createdAt)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(meetingID, speakerID) DO UPDATE SET
                    speakerLabel = excluded.speakerLabel,
                    name = excluded.name,
                    source = excluded.source,
                    evidence = excluded.evidence,
                    state = excluded.state,
                    createdAt = excluded.createdAt
                """,
            arguments: [
                proposal.meetingID.rawValue.uuidString,
                proposal.speakerID.rawValue.uuidString,
                proposal.speakerLabel,
                proposal.name,
                proposal.source.rawValue,
                proposal.evidence.map { String($0.unicodeScalars.prefix(2_000)) },
                proposal.state.rawValue,
                proposal.createdAt
            ])
    }

    static func speakerNameProposal(_ row: Row) throws -> SpeakerNameProposal {
        let table = "speakerNameProposal"
        let sourceValue: String = row["source"]
        let stateValue: String = row["state"]
        guard let source = SpeakerNameSource(rawValue: sourceValue) else {
            throw StorageError.invalidPersistedValue(table: table, column: "source", value: sourceValue)
        }
        guard let state = SpeakerNameProposalState(rawValue: stateValue) else {
            throw StorageError.invalidPersistedValue(table: table, column: "state", value: stateValue)
        }
        return SpeakerNameProposal(
            meetingID: MeetingID(rawValue: try PersistedIdentity.required(
                row["meetingID"], table: table, column: "meetingID")),
            speakerID: SpeakerID(rawValue: try PersistedIdentity.required(
                row["speakerID"], table: table, column: "speakerID")),
            speakerLabel: row["speakerLabel"],
            name: row["name"],
            source: source,
            evidence: row["evidence"],
            state: state,
            createdAt: row["createdAt"])
    }
}

extension MeetingStore {
    static func fetchSpeakerNameProposals(
        meetingID: MeetingID,
        in db: Database
    ) throws -> [SpeakerNameProposal] {
        try Row.fetchAll(
            db,
            sql: """
                SELECT * FROM speakerNameProposal
                WHERE meetingID = ?
                ORDER BY createdAt, speakerID
                """,
            arguments: [meetingID.rawValue.uuidString]
        ).map(speakerNameProposal)
    }

    static func restoreSpeakerNameProposals(
        _ proposals: [SpeakerNameProposal],
        speakers: [MeetingSyncTimed<Speaker>],
        in db: Database
    ) throws {
        let live = speakers.map(\.value)
        let taken = Set(live.compactMap { $0.displayName.flatMap(PersonAliasNormalizer.normalize) })
        for proposal in proposals {
            guard let speaker = live.first(where: {
                $0.id == proposal.speakerID && $0.label == proposal.speakerLabel && !$0.isMe
            }),
            let key = PersonAliasNormalizer.normalize(proposal.name),
            !(try isDeclined(key, in: proposal.meetingID, db: db))
            else { continue }
            let shown = speaker.displayName.flatMap(PersonAliasNormalizer.normalize)
            let matches = switch proposal.state {
            case .applied: shown == key
            case .suggested: shown == nil && !taken.contains(key)
            }
            if matches { try upsert(proposal, in: db) }
        }
    }
}
