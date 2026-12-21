import Foundation
import PortavozCore

/// Deterministic post-diarization turn consolidation that absorbs brief
/// mid-sentence speaker glitches bracketed by the same remote voice without
/// altering `"Me"` (voiceprint identity) or crossing capture discontinuities.
public enum SpeakerTurnConsolidator {
    /// Conservative upper bound for an isolated remote speaker glitch.
    public static let defaultMaxIslandDuration: TimeInterval = 1.0
    /// Maximum silence gap on either side of a bracketed island.
    public static let defaultMaxBoundaryGap: TimeInterval = 0.4
    /// Maximum frame-rounding overlap tolerated at an island boundary; larger
    /// overlaps represent genuine crosstalk and are never absorbed.
    public static let defaultMaxBoundaryOverlap: TimeInterval = 0.05
    /// Maximum gap across which adjacent same-label turns coalesce after relabeling.
    public static let defaultCoalesceGap: TimeInterval = 0.1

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
        captureReport: CaptureReport? = nil,
        maxIslandDuration: TimeInterval = defaultMaxIslandDuration,
        maxBoundaryGap: TimeInterval = defaultMaxBoundaryGap,
        maxBoundaryOverlap: TimeInterval = defaultMaxBoundaryOverlap,
        coalesceGap: TimeInterval = defaultCoalesceGap
    ) -> Result {
        guard turns.count >= 3 else {
            return Result(turns: turns, islandsMerged: 0)
        }
        let discontinuities = captureReport?.discontinuityIntervals(for: .system) ?? []
        var sorted = turns.sorted(by: chronologicalOrder)
        let originalLabels = Set(sorted.map(\.voiceLabel).filter { $0 != PyannoteDiarizer.enrolledLabel })

        let bounds = IslandBounds(
            maxDuration: maxIslandDuration,
            maxGap: maxBoundaryGap,
            maxOverlap: maxBoundaryOverlap)
        // Evaluate candidates against the immutable snapshot so left-to-right
        // order never picks a longer opening turn over an adjacent shorter glitch.
        var candidateIndices = Set<Int>()
        for index in 1..<(sorted.count - 1) where isAbsorbableIsland(
            previous: sorted[index - 1],
            current: sorted[index],
            next: sorted[index + 1],
            discontinuities: discontinuities,
            bounds: bounds) {
            candidateIndices.insert(index)
        }
        let absorbedIndices = candidateIndices.filter { index in
            let currentDuration = sorted[index].endTime - sorted[index].startTime
            if candidateIndices.contains(index - 1) {
                let leftDuration = sorted[index - 1].endTime - sorted[index - 1].startTime
                if leftDuration <= currentDuration { return false }
            }
            if candidateIndices.contains(index + 1) {
                let rightDuration = sorted[index + 1].endTime - sorted[index + 1].startTime
                if rightDuration <= currentDuration { return false }
            }
            return true
        }
        guard !absorbedIndices.isEmpty else {
            return Result(turns: turns, islandsMerged: 0)
        }

        for index in absorbedIndices.sorted() {
            let current = sorted[index]
            sorted[index] = SpeakerTurn(
                voiceLabel: sorted[index - 1].voiceLabel,
                startTime: current.startTime,
                endTime: current.endTime,
                confidence: current.confidence)
        }

        var consolidated = coalesceAbsorbedRuns(
            sorted,
            absorbedIndices: absorbedIndices,
            discontinuities: discontinuities,
            coalesceGap: coalesceGap)
        let remainingLabels = Set(
            consolidated.map(\.voiceLabel).filter { $0 != PyannoteDiarizer.enrolledLabel })
        if remainingLabels.count < originalLabels.count {
            consolidated = PyannoteDiarizer.renumberedByFirstAppearance(consolidated)
        }
        return Result(turns: consolidated, islandsMerged: absorbedIndices.count)
    }

    private struct IslandBounds {
        let maxDuration: TimeInterval
        let maxGap: TimeInterval
        let maxOverlap: TimeInterval
    }

    private static func isAbsorbableIsland(
        previous: SpeakerTurn,
        current: SpeakerTurn,
        next: SpeakerTurn,
        discontinuities: [Range<TimeInterval>],
        bounds: IslandBounds
    ) -> Bool {
        let enrolled = PyannoteDiarizer.enrolledLabel
        guard previous.voiceLabel != enrolled,
              current.voiceLabel != enrolled,
              previous.voiceLabel == next.voiceLabel,
              current.voiceLabel != previous.voiceLabel
        else { return false }
        guard previous.startTime.isFinite,
              previous.endTime.isFinite,
              current.startTime.isFinite,
              current.endTime.isFinite,
              next.startTime.isFinite,
              next.endTime.isFinite
        else { return false }
        let duration = current.endTime - current.startTime
        guard duration.isFinite, duration > 0, duration <= bounds.maxDuration else {
            return false
        }
        let gapBefore = current.startTime - previous.endTime
        let gapAfter = next.startTime - current.endTime
        let minGap = -max(0, bounds.maxOverlap)
        guard gapBefore.isFinite, gapAfter.isFinite,
              gapBefore >= minGap, gapAfter >= minGap,
              gapBefore <= bounds.maxGap, gapAfter <= bounds.maxGap
        else { return false }
        return !crossesDiscontinuity(
            start: min(previous.endTime, current.startTime),
            end: max(current.endTime, next.startTime),
            discontinuities: discontinuities)
    }

    /// Coalesces only adjacent same-label remote turns that touch an absorbed
    /// island, leaving `"Me"` and unrelated remote turns untouched.
    private static func coalesceAbsorbedRuns(
        _ turns: [SpeakerTurn],
        absorbedIndices: Set<Int>,
        discontinuities: [Range<TimeInterval>],
        coalesceGap: TimeInterval
    ) -> [SpeakerTurn] {
        var result: [SpeakerTurn] = []
        result.reserveCapacity(turns.count)
        var lastTouchedAbsorbed = false
        for (index, turn) in turns.enumerated() {
            let isAbsorbed = absorbedIndices.contains(index)
            let touchesAbsorbed = isAbsorbed
                || absorbedIndices.contains(index - 1)
                || absorbedIndices.contains(index + 1)
            guard let previous = result.last,
                  previous.voiceLabel != PyannoteDiarizer.enrolledLabel,
                  previous.voiceLabel == turn.voiceLabel,
                  lastTouchedAbsorbed && touchesAbsorbed,
                  previous.startTime.isFinite,
                  previous.endTime.isFinite,
                  turn.startTime.isFinite,
                  turn.endTime.isFinite
            else {
                result.append(turn)
                lastTouchedAbsorbed = touchesAbsorbed
                continue
            }
            let gap = turn.startTime - previous.endTime
            let crosses = crossesDiscontinuity(
                start: min(previous.endTime, turn.startTime),
                end: max(previous.endTime, turn.startTime),
                discontinuities: discontinuities)
            if gap.isFinite, gap <= coalesceGap, !crosses {
                result[result.count - 1] = SpeakerTurn(
                    voiceLabel: previous.voiceLabel,
                    startTime: min(previous.startTime, turn.startTime),
                    endTime: max(previous.endTime, turn.endTime),
                    confidence: [previous.confidence, turn.confidence].compactMap { $0 }.max())
                lastTouchedAbsorbed = lastTouchedAbsorbed || touchesAbsorbed
            } else {
                result.append(turn)
                lastTouchedAbsorbed = touchesAbsorbed
            }
        }
        return result
    }

    private static func crossesDiscontinuity(
        start: TimeInterval,
        end: TimeInterval,
        discontinuities: [Range<TimeInterval>]
    ) -> Bool {
        guard !discontinuities.isEmpty, start.isFinite, end.isFinite else { return false }
        let low = min(start, end)
        let high = max(start, end)
        return discontinuities.contains { gap in
            gap.lowerBound <= high && gap.upperBound >= low
        }
    }

    private static func chronologicalOrder(_ lhs: SpeakerTurn, _ rhs: SpeakerTurn) -> Bool {
        switch compareTime(lhs.startTime, rhs.startTime) {
        case .orderedAscending: return true
        case .orderedDescending: return false
        case .orderedSame: break
        }
        switch compareTime(lhs.endTime, rhs.endTime) {
        case .orderedAscending: return true
        case .orderedDescending: return false
        case .orderedSame: break
        }
        return lhs.voiceLabel < rhs.voiceLabel
    }

    /// Strict total order across finite and non-finite timestamps so `sorted(by:)`
    /// never violates strict weak ordering when `NaN`, `-inf`, and `+inf` coexist.
    private static func compareTime(_ lhs: TimeInterval, _ rhs: TimeInterval) -> ComparisonResult {
        let leftRank = timeSortRank(lhs)
        let rightRank = timeSortRank(rhs)
        if leftRank != rightRank {
            return leftRank < rightRank ? .orderedAscending : .orderedDescending
        }
        guard leftRank == 0 else { return .orderedSame }
        if lhs < rhs { return .orderedAscending }
        if lhs > rhs { return .orderedDescending }
        return .orderedSame
    }

    private static func timeSortRank(_ value: TimeInterval) -> Int {
        if value.isFinite { return 0 }
        if value == -.infinity { return 1 }
        if value == .infinity { return 2 }
        return 3
    }
}
