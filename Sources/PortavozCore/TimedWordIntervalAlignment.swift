import Foundation

/// Pure word-to-interval assignment shared between discontinuity splitting and
/// future word-level speaker attribution.
public enum TimedWordIntervalAlignment {
    /// Roughly three 80 ms TDT encoder frames: real aligned words drifting this
    /// far into an adjacent gap still attach to the nearest surviving edge.
    public static let defaultEdgeToleranceSeconds: TimeInterval = 0.25

    /// Assigns each word to the index of its matching interval in `intervals`
    /// (expected sorted and disjoint), or `nil` when a word falls strictly
    /// outside every interval beyond `edgeTolerance`.
    ///
    /// Assignments are monotonically clamped so slightly inverted aligner
    /// timestamps never reorder words across interval boundaries.
    public static func assign(
        _ words: [TimedWord],
        to intervals: [Range<TimeInterval>],
        edgeTolerance: TimeInterval = defaultEdgeToleranceSeconds
    ) -> [Int?] {
        guard !words.isEmpty, !intervals.isEmpty else {
            return Array(repeating: nil, count: words.count)
        }
        let tolerance = max(0, edgeTolerance)
        var assignments: [Int?] = []
        assignments.reserveCapacity(words.count)
        var lastAssigned: Int?

        for word in words {
            guard word.startTime.isFinite, word.endTime.isFinite else {
                assignments.append(nil)
                continue
            }
            let wordStart = word.startTime
            let wordEnd = max(wordStart, word.endTime)
            let midpoint = (wordStart + wordEnd) / 2

            let candidate = bestIntervalIndex(
                wordStart: wordStart,
                wordEnd: wordEnd,
                midpoint: midpoint,
                intervals: intervals,
                edgeTolerance: tolerance)

            guard let candidate else {
                assignments.append(nil)
                continue
            }
            let clamped = lastAssigned.map { max(candidate, $0) } ?? candidate
            lastAssigned = clamped
            assignments.append(clamped)
        }
        return assignments
    }

    private static func bestIntervalIndex(
        wordStart: TimeInterval,
        wordEnd: TimeInterval,
        midpoint: TimeInterval,
        intervals: [Range<TimeInterval>],
        edgeTolerance: TimeInterval
    ) -> Int? {
        var bestOverlapIndex: Int?
        var bestOverlap: TimeInterval = 0
        var bestOverlapMidDistance: TimeInterval = .infinity

        for (index, span) in intervals.enumerated() {
            let overlap = min(wordEnd, span.upperBound) - max(wordStart, span.lowerBound)
            guard overlap > 0 else { continue }
            let midDistance = distance(from: midpoint, to: span)
            if overlap > bestOverlap
                || (overlap == bestOverlap && midDistance < bestOverlapMidDistance) {
                bestOverlap = overlap
                bestOverlapMidDistance = midDistance
                bestOverlapIndex = index
            }
        }
        if let bestOverlapIndex { return bestOverlapIndex }

        var bestEdgeIndex: Int?
        var bestEdgeDistance: TimeInterval = .infinity
        var bestEdgeMidDistance: TimeInterval = .infinity

        for (index, span) in intervals.enumerated() {
            let edgeDistance = intervalDistance(wordStart: wordStart, wordEnd: wordEnd, span: span)
            guard edgeDistance <= edgeTolerance else { continue }
            let midDistance = distance(from: midpoint, to: span)
            if edgeDistance < bestEdgeDistance
                || (edgeDistance == bestEdgeDistance && midDistance < bestEdgeMidDistance) {
                bestEdgeDistance = edgeDistance
                bestEdgeMidDistance = midDistance
                bestEdgeIndex = index
            }
        }
        return bestEdgeIndex
    }

    private static func intervalDistance(
        wordStart: TimeInterval,
        wordEnd: TimeInterval,
        span: Range<TimeInterval>
    ) -> TimeInterval {
        if wordEnd < span.lowerBound { return span.lowerBound - wordEnd }
        if wordStart > span.upperBound { return wordStart - span.upperBound }
        return 0
    }

    private static func distance(from point: TimeInterval, to span: Range<TimeInterval>) -> TimeInterval {
        if point < span.lowerBound { return span.lowerBound - point }
        if point > span.upperBound { return point - span.upperBound }
        return 0
    }
}
