import Foundation
import PortavozCore

/// The Voices table of a finished meeting: each voice of the cast that spoke,
/// with its turns on the meeting's time axis.
public struct MeetingVoiceTable: Sendable, Equatable {
    public struct Row: Sendable, Equatable, Identifiable {
        public let speakerID: SpeakerID
        public let voice: VoiceCast.Voice
        /// This voice's turns in time order: runs of its segments that nobody
        /// else's segment starts inside.
        public let turns: [ClosedRange<TimeInterval>]
        public var id: String { voice.key }

        /// The first turn starting after `time`, wrapping to the first turn.
        public func nextTurn(after time: TimeInterval) -> TimeInterval? {
            let later = turns.first { $0.lowerBound > time + MeetingVoiceTable.stepTolerance }
            return (later ?? turns.first)?.lowerBound
        }

        /// The start of the turn drawn closest to `fraction` of the row's width.
        public func turn(nearest fraction: Double, on axis: Axis) -> TimeInterval? {
            turns.min { lhs, rhs in
                Self.distance(fraction, lhs, axis) < Self.distance(fraction, rhs, axis)
            }?.lowerBound
        }

        private static func distance(_ fraction: Double, _ turn: ClosedRange<TimeInterval>, _ axis: Axis) -> Double {
            let left = axis.fraction(at: turn.lowerBound), right = axis.fraction(at: turn.upperBound)
            return fraction < left ? left - fraction : max(0, fraction - right)
        }
    }

    /// A seek that lands a frame short of a turn counts as being on it.
    static let stepTolerance: TimeInterval = 0.1

    /// You and the promoted voices, in cast order.
    public let rows: [Row]
    /// Voices folded into "Others · n", by talk share.
    public let others: [Row]
    /// Seconds the rows' time axis spans.
    public let duration: TimeInterval

    /// Where a moment sits along a row: on the player's axis, which draws long
    /// silences short, once audio covers every turn; on `duration` otherwise.
    public enum Axis: Sendable, Equatable {
        case meeting(TimeInterval)
        case playback(PlaybackTimeline)

        public func fraction(at time: TimeInterval) -> Double {
            switch self {
            case .meeting(let duration): duration > 0 ? min(1, max(0, time / duration)) : 0
            case .playback(let timeline): timeline.fraction(at: time)
            }
        }
    }

    /// A transcript may run up to a speech margin past the audio; that tail
    /// clamps to the strip's end instead of vanishing.
    public func axis(playback timeline: PlaybackTimeline?) -> Axis {
        guard let timeline, timeline.duration + PlaybackTimeline.speechMargin >= lastTurnEnd else {
            return .meeting(duration)
        }
        return .playback(timeline)
    }

    private let lastTurnEnd: TimeInterval

    public var count: Int { rows.count + others.count }
    public var isEmpty: Bool { rows.isEmpty && others.isEmpty }
    public var othersShare: Double { others.reduce(0) { $0 + $1.voice.share } }
    public var othersTalkSeconds: TimeInterval { others.reduce(0) { $0 + $1.voice.talkSeconds } }

    /// - Parameter meetingLength: wall-clock length; the axis stretches to the
    ///   last turn when the meeting is shorter or still unknown.
    public init<Line: AttributedTranscriptLine>(cast: VoiceCast, lines: [Line], meetingLength: TimeInterval = 0) {
        let attributed = lines
            .filter { $0.endTime > $0.startTime }
            .sorted { $0.startTime < $1.startTime }
            .compactMap { segment in
                segment.speakerID.map { (key: $0, start: segment.startTime, end: segment.endTime) }
            }
        let meKeys = Set((cast.voices + cast.others).filter(\.isMe).map(\.key))
        let merged = VoiceTurnRuns.merge(attributed) { key, start, end in
            meKeys.contains(VoiceCast.key(key))
                && VoiceTurnRuns.isShortBackchannelDuration(start: start, end: end)
        }
        let turns = Dictionary(
            merged.turns.map { (VoiceCast.key($0.key), (id: $0.key, turns: $0.value)) },
            uniquingKeysWith: { first, _ in first })
        let lastTurn = turns.values.flatMap(\.turns).map(\.upperBound).max() ?? 0
        duration = max(meetingLength.isFinite ? meetingLength : 0, lastTurn)
        func row(_ voice: VoiceCast.Voice) -> Row? {
            turns[voice.key].map {
                Row(speakerID: $0.id, voice: voice, turns: $0.turns)
            }
        }
        rows = cast.voices.compactMap(row)
        others = cast.others.compactMap(row)
        lastTurnEnd = (rows + others).compactMap(\.turns.last?.upperBound).max() ?? 0
    }
}
