import Foundation
import PortavozCore

/// Deterministic post-diarization turn consolidation that absorbs brief
/// mid-sentence speaker glitches bracketed by the same remote voice without
/// altering `"Me"` (voiceprint identity) or crossing capture discontinuities.
public enum SpeakerTurnConsolidator {
    /// Conservative upper bound for an isolated remote speaker glitch.
    static let maxIslandDuration: TimeInterval = 1.0
    /// Maximum silence gap on either side of a bracketed island.
    static let maxBoundaryGap: TimeInterval = 0.4
    /// Frame-rounding overlap tolerated at an island boundary; more is genuine crosstalk.
    static let maxBoundaryOverlap: TimeInterval = 0.05
    /// Maximum gap across which same-voice turns coalesce around an absorbed island.
    static let coalesceGap: TimeInterval = 0.1

    public struct Result: Sendable {
        public let turns: [SpeakerTurn]
        public let islandsMerged: Int

        public init(turns: [SpeakerTurn], islandsMerged: Int) {
            self.turns = turns
            self.islandsMerged = islandsMerged
        }
    }

    public static func consolidate(
        _ turns: [SpeakerTurn],
        captureReport: CaptureReport? = nil
    ) -> Result {
        // A non-finite timestamp has no order to reason about: leave the turns alone.
        guard turns.count >= 3,
              turns.allSatisfy({ $0.startTime.isFinite && $0.endTime.isFinite })
        else { return Result(turns: turns, islandsMerged: 0) }
        let discontinuities = captureReport?.discontinuityIntervals(for: .system) ?? []
        var sorted = turns.sorted {
            ($0.startTime, $0.endTime, $0.voiceLabel) < ($1.startTime, $1.endTime, $1.voiceLabel)
        }
        let originalLabels = remoteLabels(in: sorted)

        // Judge every candidate against the original turns, so of two adjacent
        // ones the shorter is the glitch whatever the reading order.
        let candidates = Set((1..<(sorted.count - 1)).filter { index in
            isAbsorbableIsland(
                previous: sorted[index - 1], current: sorted[index], next: sorted[index + 1],
                discontinuities: discontinuities)
        })
        let absorbed = candidates.filter { index in
            [index - 1, index + 1].allSatisfy {
                !candidates.contains($0) || duration(of: sorted[index]) < duration(of: sorted[$0])
            }
        }
        guard !absorbed.isEmpty else { return Result(turns: turns, islandsMerged: 0) }

        for index in absorbed {
            let current = sorted[index]
            sorted[index] = SpeakerTurn(
                voiceLabel: sorted[index - 1].voiceLabel,
                startTime: current.startTime,
                endTime: current.endTime,
                confidence: current.confidence)
        }

        var consolidated = coalesceAbsorbedRuns(sorted, absorbed: absorbed, discontinuities: discontinuities)
        if remoteLabels(in: consolidated).count < originalLabels.count {
            consolidated = PyannoteDiarizer.renumberedByFirstAppearance(consolidated)
        }
        return Result(turns: consolidated, islandsMerged: absorbed.count)
    }

    private static func remoteLabels(in turns: [SpeakerTurn]) -> Set<String> {
        Set(turns.map(\.voiceLabel)).subtracting([PyannoteDiarizer.enrolledLabel])
    }

    private static func duration(of turn: SpeakerTurn) -> TimeInterval {
        turn.endTime - turn.startTime
    }

    private static func isAbsorbableIsland(
        previous: SpeakerTurn,
        current: SpeakerTurn,
        next: SpeakerTurn,
        discontinuities: [Range<TimeInterval>]
    ) -> Bool {
        let enrolled = PyannoteDiarizer.enrolledLabel
        let gaps = -maxBoundaryOverlap...maxBoundaryGap
        return previous.voiceLabel != enrolled
            && current.voiceLabel != enrolled
            && previous.voiceLabel == next.voiceLabel
            && current.voiceLabel != previous.voiceLabel
            && duration(of: current) > 0
            && duration(of: current) <= maxIslandDuration
            && gaps.contains(current.startTime - previous.endTime)
            && gaps.contains(next.startTime - current.endTime)
            && !crossesDiscontinuity(
                from: min(previous.endTime, current.startTime),
                to: max(current.endTime, next.startTime),
                discontinuities: discontinuities)
    }

    /// Coalesces only same-voice turns that touch an absorbed island, leaving
    /// `"Me"` and unrelated remote turns untouched.
    private static func coalesceAbsorbedRuns(
        _ turns: [SpeakerTurn],
        absorbed: Set<Int>,
        discontinuities: [Range<TimeInterval>]
    ) -> [SpeakerTurn] {
        var result: [SpeakerTurn] = []
        result.reserveCapacity(turns.count)
        for (index, turn) in turns.enumerated() {
            guard absorbed.contains(index) || absorbed.contains(index - 1),
                  let previous = result.last,
                  previous.voiceLabel == turn.voiceLabel,
                  turn.startTime - previous.endTime <= coalesceGap,
                  !crossesDiscontinuity(
                    from: min(previous.endTime, turn.startTime),
                    to: max(previous.endTime, turn.startTime),
                    discontinuities: discontinuities)
            else {
                result.append(turn)
                continue
            }
            result[result.count - 1] = SpeakerTurn(
                voiceLabel: previous.voiceLabel,
                startTime: previous.startTime,
                endTime: max(previous.endTime, turn.endTime),
                confidence: [previous.confidence, turn.confidence].compactMap { $0 }.max())
        }
        return result
    }

    private static func crossesDiscontinuity(
        from start: TimeInterval,
        to end: TimeInterval,
        discontinuities: [Range<TimeInterval>]
    ) -> Bool {
        discontinuities.contains { $0.lowerBound <= end && $0.upperBound >= start }
    }
}
