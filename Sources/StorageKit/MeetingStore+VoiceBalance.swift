import Foundation
import GRDB
import PortavozCore

extension MeetingStore {
    /// How much you talk vs each named person across the meetings you share
    /// (design system 3a, the "who you talk with" panel): amber = you, violet
    /// = them. Also carries your overall share of all attributed speech in the
    /// library, for the talk-balance tile. All from local segment durations.
    public struct ParticipantVoice: Sendable, Equatable, Identifiable {
        public let name: String
        public let meetings: Int
        /// This person's total attributed speech, seconds.
        public let theirSeconds: TimeInterval
        /// Your share of talk vs THIS person across your shared meetings,
        /// 0…1 (amber). 0.5 = even; > 0.5 = you dominate.
        public let myShareWithThem: Double
        public var id: String { name }
    }

    public struct VoiceBalance: Sendable, Equatable {
        public let participants: [ParticipantVoice]
        /// Your share of ALL attributed speech across the library, 0…1.
        public let myOverallShare: Double
        /// Whether there was any attributed, named speech to measure.
        public let hasData: Bool
    }

    /// One aggregate query over every attributed segment → per-person talk
    /// split and the overall balance. Names are grouped case-insensitively.
    /// The query plus the fold-into-per-person pass is one cohesive unit.
    public func voiceBalance(
        topLimit: Int = 6
    ) async throws -> VoiceBalance {
        try await database.read { db in
            try Self.fetchVoiceBalance(in: db, topLimit: topLimit)
        }
    }

    static func fetchVoiceBalance( // swiftlint:disable:this function_body_length
        in database: Database,
        topLimit: Int
    ) throws -> VoiceBalance {
        let rows = try Row.fetchAll(
            database,
            sql: """
                SELECT segment.meetingID AS meetingID,
                       speaker.isMe AS isMe,
                       speaker.displayName AS displayName,
                       SUM(segment.endTime - segment.startTime) AS seconds
                FROM segment
                JOIN meeting ON meeting.id = segment.meetingID
                    AND meeting.deletedAt IS NULL
                JOIN speaker ON speaker.id = segment.speakerID
                    AND speaker.deletedAt IS NULL
                WHERE segment.deletedAt IS NULL
                  AND segment.speakerID IS NOT NULL
                  AND segment.endTime > segment.startTime
                GROUP BY segment.meetingID, segment.speakerID
                """)

        // Per meeting: your seconds, and each named person's seconds. Two
        // voices sharing a name in one meeting are one person there.
        var mineByMeeting: [String: Double] = [:]
        var namedByMeeting: [String: [String: (name: String, seconds: Double)]] = [:]
        var overallMine = 0.0
        var overallTotal = 0.0
        for row in rows {
            let meetingID: String = row["meetingID"]
            let isMe: Bool = row["isMe"]
            let seconds: Double = row["seconds"]
            overallTotal += seconds
            if isMe {
                overallMine += seconds
                mineByMeeting[meetingID, default: 0] += seconds
            } else if let raw = row["displayName"] as String?,
                !raw.trimmingCharacters(in: .whitespaces).isEmpty {
                let key = raw.trimmingCharacters(in: .whitespaces).lowercased()
                namedByMeeting[meetingID, default: [:]][key, default: (raw, 0)].seconds += seconds
            }
        }

        // Fold into per-person totals, carrying your time in each of their
        // meetings so the amber/violet split is truthful.
        struct Acc {
            var name: String
            var meetings = 0
            var theirs = 0.0
            var mineWith = 0.0
        }
        var byPerson: [String: Acc] = [:]
        for (meetingID, people) in namedByMeeting {
            let mine = mineByMeeting[meetingID] ?? 0
            for (key, person) in people {
                var acc = byPerson[key] ?? Acc(name: person.name)
                acc.meetings += 1
                acc.theirs += person.seconds
                acc.mineWith += mine
                byPerson[key] = acc
            }
        }

        let participants = byPerson
            .sorted { ($0.value.theirs, $1.key) > ($1.value.theirs, $0.key) }
            .prefix(topLimit)
            .map { _, acc -> ParticipantVoice in
                let denominator = acc.mineWith + acc.theirs
                return ParticipantVoice(
                    name: acc.name,
                    meetings: acc.meetings,
                    theirSeconds: acc.theirs,
                    myShareWithThem: denominator > 0 ? acc.mineWith / denominator : 0)
            }

        return VoiceBalance(
            participants: Array(participants),
            myOverallShare: overallTotal > 0 ? overallMine / overallTotal : 0,
            hasData: overallTotal > 0)
    }
}
