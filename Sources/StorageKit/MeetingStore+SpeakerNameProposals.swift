import Foundation
import GRDB
import PortavozCore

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

    /// Records a name applied without a tap, replacing anything that speaker held.
    public func saveAutomaticSpeakerName(_ proposal: SpeakerNameProposal) async throws {
        guard proposal.state == .applied, proposal.source != .transcript else {
            throw StorageError.invalidPersistedValue(
                table: "speakerNameProposal", column: "state", value: proposal.state.rawValue)
        }
        try await database.write { db in
            try Self.upsert(proposal, in: db)
        }
    }

    /// Replaces a meeting's pending suggestions. A speaker's applied name, or a
    /// name the user already declined for it, is never displaced.
    public func replaceSpeakerNameSuggestions(
        _ suggestions: [SpeakerNameProposal],
        for meetingID: MeetingID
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
            let existing = try Dictionary(
                Row.fetchAll(
                    db,
                    sql: "SELECT * FROM speakerNameProposal WHERE meetingID = ?",
                    arguments: [meetingKey]
                ).map(Self.speakerNameProposal).map { ($0.speakerID, $0) },
                uniquingKeysWith: { first, _ in first })
            for suggestion in suggestions where liveSpeakers.contains(suggestion.speakerID.rawValue.uuidString) {
                if let held = existing[suggestion.speakerID] {
                    let sameName = PersonAliasNormalizer.normalize(held.name)
                        == PersonAliasNormalizer.normalize(suggestion.name)
                    if held.state == .applied || (held.state == .declined && sameName) { continue }
                }
                try Self.upsert(suggestion, in: db)
            }
        }
    }

    /// Marks a speaker's proposal undone or dismissed, so automation never
    /// applies or offers that name to that speaker again.
    public func declineSpeakerNameProposal(meetingID: MeetingID, speakerID: SpeakerID) async throws {
        try await database.write { db in
            try db.execute(
                sql: "UPDATE speakerNameProposal SET state = ? WHERE meetingID = ? AND speakerID = ?",
                arguments: [
                    SpeakerNameProposalState.declined.rawValue,
                    meetingID.rawValue.uuidString,
                    speakerID.rawValue.uuidString
                ])
        }
    }

    /// Forgets a speaker's proposal once the user kept or accepted the name.
    public func removeSpeakerNameProposal(meetingID: MeetingID, speakerID: SpeakerID) async throws {
        try await database.write { db in
            try db.execute(
                sql: "DELETE FROM speakerNameProposal WHERE meetingID = ? AND speakerID = ?",
                arguments: [meetingID.rawValue.uuidString, speakerID.rawValue.uuidString])
        }
    }

    private static func upsert(_ proposal: SpeakerNameProposal, in db: Database) throws {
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
                proposal.evidence.map { String($0.prefix(2_000)) },
                proposal.state.rawValue,
                proposal.createdAt
            ])
    }

    private static func speakerNameProposal(_ row: Row) throws -> SpeakerNameProposal {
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
