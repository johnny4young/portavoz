import Foundation
import GRDB
import PortavozCore

/// A meeting's stored voice strip: `VoiceColumns.storedCount` columns over the
/// audio length, each an index into `voices` or `VoiceColumns.silence`.
public struct MeetingVoiceColumns: Sendable, Equatable {
    public struct Voice: Sendable, Equatable {
        public let speakerID: SpeakerID
        public let isMe: Bool
        public let label: String
        public let displayName: String?
        /// The confirmed person this speaker is linked to, while that person is live.
        public let personID: PersonID?
        public let talkSeconds: TimeInterval
        public let firstHeard: TimeInterval

        public init(
            speakerID: SpeakerID, isMe: Bool, label: String, displayName: String?,
            personID: PersonID? = nil, talkSeconds: TimeInterval, firstHeard: TimeInterval
        ) {
            self.speakerID = speakerID
            self.isMe = isMe
            self.label = label
            self.displayName = displayName
            self.personID = personID
            self.talkSeconds = talkSeconds
            self.firstHeard = firstHeard
        }
    }

    public let duration: TimeInterval
    public let columns: [UInt8]
    /// Every attributed voice in first-heard order; names resolve at read time.
    public let voices: [Voice]

    public init(duration: TimeInterval, columns: [UInt8], voices: [Voice]) {
        self.duration = duration
        self.columns = columns
        self.voices = voices
    }
}

extension MeetingStore {
    /// The voice strips for a set of meetings, rebuilding any whose cache a
    /// transcript, correction or audio change dropped, a few meetings per
    /// write. Tombstoned meetings and meetings without attributed speech are
    /// absent. A meeting whose rebuild fails is absent too, so it cannot hide
    /// every other strip in the batch.
    public func voiceColumns(
        for meetingIDs: [MeetingID]
    ) async throws -> [MeetingID: MeetingVoiceColumns] {
        try await voiceColumns(for: meetingIDs, recordingRebuildHolds: nil)
    }

    /// Meetings rebuilt per write: on a 10 000-meeting library each write holds
    /// the writer about 230 ms at p95 (D688).
    static let voiceColumnsRebuildChunk = 10

    /// `recordingRebuildHolds` receives how long each rebuild write took.
    func voiceColumns(
        for meetingIDs: [MeetingID],
        recordingRebuildHolds record: ((TimeInterval) -> Void)?
    ) async throws -> [MeetingID: MeetingVoiceColumns] {
        guard !meetingIDs.isEmpty else { return [:] }
        let stored = try await database.read { db in
            try Self.fetchVoiceColumns(in: db, for: meetingIDs)
        }
        var columns = stored.columns
        let clock = ContinuousClock()
        for start in stride(from: 0, to: stored.missing.count, by: Self.voiceColumnsRebuildChunk) {
            try Task.checkCancellation()
            let chunk = Array(stored.missing[start..<min(stored.missing.count, start + Self.voiceColumnsRebuildChunk)])
            let began = clock.now
            let rebuilt = try await database.write { db in
                for id in chunk {
                    try? db.inSavepoint {
                        try Self.refreshVoiceColumns(in: db, for: [id])
                        return .commit
                    }
                }
                return try Self.fetchVoiceColumns(in: db, for: chunk)
            }
            record?((clock.now - began) / .seconds(1))
            columns.merge(rebuilt.columns) { _, new in new }
        }
        return columns
    }

    struct StoredVoiceColumns {
        var columns: [MeetingID: MeetingVoiceColumns] = [:]
        /// Live meetings with no cached strip yet.
        var missing: [MeetingID] = []
    }

    static func fetchVoiceColumns(
        in db: Database, for meetingIDs: [MeetingID]
    ) throws -> StoredVoiceColumns {
        let ids = meetingIDs.map { $0.rawValue.uuidString }
        let placeholders = databaseQuestionMarks(count: ids.count)
        let strips = try Row.fetchAll(
            db,
            sql: """
                SELECT meeting.id AS meetingID, strip.meetingID AS cached, strip.duration, strip.columns
                FROM meeting
                LEFT JOIN meetingVoiceColumns AS strip ON strip.meetingID = meeting.id
                WHERE meeting.deletedAt IS NULL AND meeting.id IN (\(placeholders))
                """,
            arguments: StatementArguments(ids))
        let voiceRows = try Row.fetchAll(
            db,
            sql: """
                SELECT voice.meetingID, voice.speakerID, voice.talkSeconds, voice.firstHeard,
                       speaker.isMe, speaker.label, speaker.displayName, person.id AS personID
                FROM meetingVoiceColumnsVoice AS voice
                JOIN meeting ON meeting.id = voice.meetingID AND meeting.deletedAt IS NULL
                JOIN speaker ON speaker.id = voice.speakerID
                LEFT JOIN person ON person.id = speaker.personID AND person.deletedAt IS NULL
                WHERE voice.meetingID IN (\(placeholders))
                ORDER BY voice.meetingID, voice.voiceIndex
                """,
            arguments: StatementArguments(ids))
        var voices: [String: [MeetingVoiceColumns.Voice]] = [:]
        for row in voiceRows {
            let speaker = try PersistedIdentity.required(
                row["speakerID"], table: "meetingVoiceColumnsVoice", column: "speakerID")
            voices[row["meetingID"], default: []].append(MeetingVoiceColumns.Voice(
                speakerID: SpeakerID(rawValue: speaker), isMe: row["isMe"], label: row["label"],
                displayName: row["displayName"], personID: try livePersonID(row),
                talkSeconds: row["talkSeconds"], firstHeard: row["firstHeard"]))
        }
        var result = StoredVoiceColumns()
        for row in strips {
            let key: String = row["meetingID"]
            let id = MeetingID(rawValue: try PersistedIdentity.required(
                key, table: "meeting", column: "id"))
            guard (row["cached"] as String?) != nil else {
                result.missing.append(id)
                continue
            }
            guard let meetingVoices = voices[key] else { continue }
            result.columns[id] = MeetingVoiceColumns(
                duration: row["duration"], columns: [UInt8](row["columns"] as Data), voices: meetingVoices)
        }
        return result
    }

    /// Rebuilds the cached strips from the readable rows of live speakers. A
    /// malformed correction history fails the rebuild, as it fails every other
    /// correction-aware projection.
    static func refreshVoiceColumns(in db: Database, for meetingIDs: [MeetingID]) throws {
        guard !meetingIDs.isEmpty else { return }
        let built = try buildVoiceStrips(in: db, for: meetingIDs)
        let ids = meetingIDs.map { $0.rawValue.uuidString }
        // Migrations run with foreign keys off, so the child rows cannot rely on the cascade.
        for table in ["meetingVoiceColumnsVoice", "meetingVoiceColumns"] {
            try db.execute(
                sql: "DELETE FROM \(table) WHERE meetingID IN (\(databaseQuestionMarks(count: ids.count)))",
                arguments: StatementArguments(ids))
        }
        let insertStrip = try db.cachedStatement(sql: """
            INSERT INTO meetingVoiceColumns (meetingID, duration, columns, updatedAt)
            VALUES (?, ?, ?, ?)
            """)
        let insertVoice = try db.cachedStatement(sql: """
            INSERT INTO meetingVoiceColumnsVoice
                (meetingID, voiceIndex, speakerID, talkSeconds, firstHeard)
            VALUES (?, ?, ?, ?, ?)
            """)
        let timestamp = Date()
        for (id, strip) in built {
            let key = id.rawValue.uuidString
            try insertStrip.execute(arguments: [key, strip.duration, Data(strip.columns), timestamp])
            for (index, voice) in strip.voices.enumerated() {
                try insertVoice.execute(arguments: [
                    key, index, voice.speakerID.rawValue.uuidString, voice.talkSeconds, voice.firstHeard
                ])
            }
        }
    }

    /// The strip a rebuild would store, without writing, so a read-only
    /// observation can draw a recording whose cache each segment drops. A
    /// meeting whose correction history is malformed is absent.
    static func computeVoiceColumns(
        in db: Database, for meetingIDs: [MeetingID]
    ) -> [MeetingID: MeetingVoiceColumns] {
        guard !meetingIDs.isEmpty else { return [:] }
        let built = (try? buildVoiceStrips(in: db, for: meetingIDs))
            ?? meetingIDs.flatMap { (try? buildVoiceStrips(in: db, for: [$0])) ?? [] }
        return Dictionary(
            built.filter { !$0.strip.voices.isEmpty }.map { ($0.id, $0.strip) },
            uniquingKeysWith: { first, _ in first })
    }

    private struct LiveSpeaker {
        let isMe: Bool
        let label: String
        let displayName: String?
        let personID: PersonID?
    }

    /// The `personID` a left join on live people produced.
    private static func livePersonID(_ row: Row) throws -> PersonID? {
        try PersistedIdentity.optional(row["personID"], table: "speaker", column: "personID")
            .map(PersonID.init(rawValue:))
    }

    private static func buildVoiceStrips(
        in db: Database, for meetingIDs: [MeetingID]
    ) throws -> [(id: MeetingID, strip: MeetingVoiceColumns)] {
        let ids = meetingIDs.map { $0.rawValue.uuidString }
        let placeholders = databaseQuestionMarks(count: ids.count)
        let meetings = try Row.fetchAll(
            db,
            sql: """
                SELECT meeting.id AS meetingID, meeting.startedAt, meeting.endedAt,
                       (SELECT MAX(durationSeconds) FROM audioAsset
                        WHERE audioAsset.meetingID = meeting.id
                          AND audioAsset.deletedAt IS NULL
                          AND audioAsset.supersededAt IS NULL) AS audio
                FROM meeting
                WHERE meeting.deletedAt IS NULL AND meeting.id IN (\(placeholders))
                """,
            arguments: StatementArguments(ids))
        let rows = try readableRows(in: db, for: meetingIDs)
        let liveSpeakers = try fetchLiveSpeakers(in: db, placeholders: placeholders, ids: ids)
        return try meetings.map { row in
            let key: String = row["meetingID"]
            let id = MeetingID(rawValue: try PersistedIdentity.required(key, table: "meeting", column: "id"))
            let speakers = liveSpeakers[key] ?? [:]
            let turns = (rows[id] ?? []).compactMap { line in
                line.speakerID.flatMap { speaker in
                    speakers[speaker.rawValue.uuidString] != nil
                        ? (key: speaker, start: line.startTime, end: line.endTime) : nil
                }
            }
            var audio: Double = row["audio"] ?? 0
            // A tail trim shortens the meeting while leaving the asset duration;
            // after audio retention tombstones every asset, fall back to the meeting span.
            if let started: Date = row["startedAt"], let ended: Date = row["endedAt"],
                ended > started {
                let span = ended.timeIntervalSince(started)
                audio = audio > 0 ? min(audio, span) : span
            }
            let strip = VoiceColumns.strip(turns, duration: audio, count: VoiceColumns.storedCount)
            // Turns are filtered to live speakers, so every voice resolves and indexes stay aligned.
            let voices = strip.voices.compactMap { voice in
                speakers[voice.key.rawValue.uuidString].map {
                    MeetingVoiceColumns.Voice(
                        speakerID: voice.key, isMe: $0.isMe, label: $0.label,
                        displayName: $0.displayName, personID: $0.personID, talkSeconds: voice.talkSeconds,
                        firstHeard: voice.firstHeard)
                }
            }
            return (id, MeetingVoiceColumns(duration: strip.duration, columns: strip.columns, voices: voices))
        }
    }

    private static func fetchLiveSpeakers(
        in db: Database, placeholders: String, ids: [String]
    ) throws -> [String: [String: LiveSpeaker]] {
        var speakers: [String: [String: LiveSpeaker]] = [:]
        for row in try Row.fetchAll(
            db,
            sql: """
                SELECT speaker.id, speaker.meetingID, speaker.isMe, speaker.label,
                       speaker.displayName, person.id AS personID
                FROM speaker
                LEFT JOIN person ON person.id = speaker.personID AND person.deletedAt IS NULL
                WHERE speaker.deletedAt IS NULL AND speaker.meetingID IN (\(placeholders))
                """,
            arguments: StatementArguments(ids)) {
            speakers[row["meetingID"], default: [:]][row["id"]] = LiveSpeaker(
                isMe: row["isMe"], label: row["label"], displayName: row["displayName"],
                personID: try livePersonID(row))
        }
        return speakers
    }
}
