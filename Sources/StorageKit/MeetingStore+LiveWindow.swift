import Foundation
import GRDB
import PortavozCore

/// One read-consistent snapshot of an actively recording meeting for the
/// opt-in local MCP live window.
public struct ActiveMeetingLiveWindow: Sendable, Equatable {
    public let meetingID: MeetingID
    public let title: String
    public let startedAt: Date
    public let turns: [LiveTimelineTurn]
    public let contextItems: [ContextItem]

    public init(
        meetingID: MeetingID,
        title: String,
        startedAt: Date,
        turns: [LiveTimelineTurn],
        contextItems: [ContextItem]
    ) {
        self.meetingID = meetingID
        self.title = title
        self.startedAt = startedAt
        self.turns = turns
        self.contextItems = contextItems
    }
}

/// Result of reading the opt-in live recording window from local SQLite.
public enum ActiveMeetingLiveWindowRead: Sendable, Equatable {
    /// Opt-in toggle is off (default). No meeting tables are queried.
    case disabled
    /// Opt-in toggle is on, but no recording is currently active.
    case inactive
    /// Opt-in toggle is on and one active recording snapshot was read.
    case active(ActiveMeetingLiveWindow)
}

extension MeetingStore {
    /// Maximum number of recent confirmed live turns persisted in the
    /// ephemeral mirror for an active recording.
    public static let maximumLiveWindowCaptions = 500

    /// Reads whether local MCP clients are explicitly allowed to read the
    /// active recording window. Fails closed to `false` if the singleton is
    /// missing.
    public func isMCPLiveWindowEnabled() async throws -> Bool {
        try await database.read { db in
            try Self.readMCPLiveWindowEnabled(in: db)
        }
    }

    /// Updates the device-local opt-in toggle. Disabling atomically erases
    /// every ephemeral live caption row in the same SQLite write transaction so
    /// no stale live turn remains readable after opt-out.
    public func setMCPLiveWindowEnabled(
        _ enabled: Bool,
        at timestamp: Date = Date()
    ) async throws {
        try await database.write { db in
            try db.execute(
                sql: """
                    UPDATE mcpLiveWindowPolicy
                    SET allowLiveRecordingRead = ?, updatedAt = MAX(updatedAt, ?)
                    WHERE id = 1
                    """,
                arguments: [enabled, timestamp])
            guard db.changesCount == 1 else {
                throw StorageError.invalidPersistedValue(
                    table: "mcpLiveWindowPolicy",
                    column: "id",
                    value: "missing singleton")
            }
            if !enabled {
                try db.execute(sql: "DELETE FROM liveRecordingCaption")
            }
        }
    }

    /// Replaces the bounded ephemeral live caption mirror for an active
    /// recording. Re-checks both the opt-in policy and active recording state
    /// inside the serialized SQLite write transaction so a deferred write
    /// arriving after opt-out or stop cannot repopulate erased rows.
    public func syncLiveRecordingCaptions(
        _ turns: [LiveTimelineTurn],
        channels: [UUID: AudioChannel] = [:],
        for meetingID: MeetingID,
        at timestamp: Date = Date()
    ) async throws {
        let key = meetingID.rawValue.uuidString
        let bounded = Self.sanitizedLiveCaptionTurns(turns)
        try Task.checkCancellation()
        try await database.write { db in
            guard try Self.readMCPLiveWindowEnabled(in: db) else {
                try db.execute(sql: "DELETE FROM liveRecordingCaption")
                return
            }
            guard let meeting = try MeetingRecord.fetchOne(db, key: key),
                  meeting.deletedAt == nil,
                  meeting.endedAt == nil,
                  meeting.lifecycleState == MeetingLifecycleState.recording.rawValue
            else {
                try db.execute(
                    sql: "DELETE FROM liveRecordingCaption WHERE meetingID = ?",
                    arguments: [key])
                return
            }

            try db.execute(
                sql: "DELETE FROM liveRecordingCaption WHERE meetingID = ?",
                arguments: [key])

            for (ordinal, turn) in bounded.enumerated() {
                let channel = channels[turn.id] ?? .system
                try db.execute(
                    sql: """
                        INSERT INTO liveRecordingCaption (
                            id, meetingID, channel, speakerLabel, text,
                            startTime, endTime, ordinal, updatedAt
                        ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
                        """,
                    arguments: [
                        turn.id.uuidString,
                        key,
                        channel.rawValue,
                        turn.speakerLabel,
                        turn.text,
                        turn.startTime,
                        turn.startTime,
                        ordinal,
                        timestamp
                    ])
            }
        }
    }

    /// Removes ephemeral live caption rows for one meeting, or all meetings
    /// when `meetingID` is nil.
    public func clearLiveRecordingCaptions(for meetingID: MeetingID? = nil) async throws {
        try await database.write { db in
            if let meetingID {
                try db.execute(
                    sql: "DELETE FROM liveRecordingCaption WHERE meetingID = ?",
                    arguments: [meetingID.rawValue.uuidString])
            } else {
                try db.execute(sql: "DELETE FROM liveRecordingCaption")
            }
        }
    }

    /// Reads the active recording window in one snapshot-isolated SQLite
    /// transaction. When opt-in is disabled, returns `.disabled` immediately
    /// without querying any meeting, caption, or note rows.
    public func activeMeetingLiveWindow() async throws -> ActiveMeetingLiveWindowRead {
        try await database.read { db in
            guard try Self.readMCPLiveWindowEnabled(in: db) else {
                return .disabled
            }
            guard let meetingRecord = try MeetingRecord
                .filter(Column("lifecycleState") == MeetingLifecycleState.recording.rawValue)
                .filter(Column("deletedAt") == nil)
                .filter(Column("endedAt") == nil)
                .order(Column("startedAt").desc, Column("id").desc)
                .fetchOne(db)
            else {
                return .inactive
            }
            let meeting = try meetingRecord.meeting
            let key = meeting.id.rawValue.uuidString

            let rows = try Row.fetchAll(
                db,
                sql: """
                    SELECT id, speakerLabel, text, startTime
                    FROM liveRecordingCaption
                    WHERE meetingID = ?
                    ORDER BY ordinal ASC
                    LIMIT ?
                    """,
                arguments: [key, Self.maximumLiveWindowCaptions])
            let turns: [LiveTimelineTurn] = rows.compactMap { row in
                guard let idString: String = row["id"],
                      let id = UUID(uuidString: idString),
                      let speakerLabel: String = row["speakerLabel"],
                      let text: String = row["text"],
                      let startTime: Double = row["startTime"],
                      startTime.isFinite, startTime >= 0
                else { return nil }
                return LiveTimelineTurn(
                    id: id,
                    startTime: startTime,
                    speakerLabel: speakerLabel,
                    text: text)
            }

            let contextItems = try ContextItemRecord
                .filter(Column("meetingID") == key)
                .filter(Column("deletedAt") == nil)
                .order(Column("timestamp").asc, Column("createdAt").asc, Column("id").asc)
                .fetchAll(db)
                .map { try $0.item }

            return .active(ActiveMeetingLiveWindow(
                meetingID: meeting.id,
                title: meeting.title,
                startedAt: meeting.startedAt,
                turns: turns,
                contextItems: contextItems))
        }
    }

    private static func readMCPLiveWindowEnabled(in db: Database) throws -> Bool {
        try Bool.fetchOne(
            db,
            sql: "SELECT allowLiveRecordingRead FROM mcpLiveWindowPolicy WHERE id = 1") ?? false
    }

    private static func sanitizedLiveCaptionTurns(
        _ turns: [LiveTimelineTurn]
    ) -> [LiveTimelineTurn] {
        var seen = Set<UUID>()
        var valid: [LiveTimelineTurn] = []
        valid.reserveCapacity(min(turns.count, maximumLiveWindowCaptions))
        for turn in turns {
            guard seen.insert(turn.id).inserted else { continue }
            guard turn.startTime.isFinite, turn.startTime >= 0 else { continue }
            guard TranscriptContentPolicy.hasLexicalContent(turn.text) else { continue }
            let text = turn.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { continue }
            let rawSpeaker = turn.speakerLabel.trimmingCharacters(in: .whitespacesAndNewlines)
            // SQLite length(trim(speakerLabel)) counts Unicode scalars, not grapheme clusters.
            let scalarBounded = String(rawSpeaker.unicodeScalars.prefix(200))
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let speaker = scalarBounded.isEmpty ? "Speaker" : scalarBounded
            valid.append(LiveTimelineTurn(
                id: turn.id,
                startTime: turn.startTime,
                speakerLabel: speaker,
                text: text))
        }
        if valid.count > maximumLiveWindowCaptions {
            return Array(valid.suffix(maximumLiveWindowCaptions))
        }
        return valid
    }
}
