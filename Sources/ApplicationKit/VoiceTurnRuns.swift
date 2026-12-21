import Foundation

/// Each voice's turns: runs of its rows, optionally bridging across a brief
/// enclosed or tight user backchannel without splitting an ongoing remote turn.
enum VoiceTurnRuns {
    /// Maximum duration of a user mic backchannel that does not split an active
    /// remote speaker's turn run.
    static let maxBackchannelDuration: TimeInterval = 1.5
    /// Maximum silence gap on either side of a bridging backchannel.
    static let maxBridgeGap: TimeInterval = 0.6

    static func isShortBackchannelDuration(start: TimeInterval, end: TimeInterval) -> Bool {
        let duration = end - start
        return duration.isFinite && duration >= 0 && duration <= maxBackchannelDuration
    }

    private struct SuspendedRun<Key: Hashable> {
        let key: Key
        let runEnd: TimeInterval
        let bridgeEnd: TimeInterval
    }

    /// - Parameters:
    ///   - rows: sorted by start.
    ///   - isBackchannel: optional predicate identifying short user backchannel
    ///     rows that should not fracture a same-speaker remote turn.
    /// - Returns: voices in first-heard order and their turns in time order.
    static func merge<Key: Hashable>(
        _ rows: [(key: Key, start: TimeInterval, end: TimeInterval)],
        isBackchannel: ((Key, TimeInterval, TimeInterval) -> Bool)? = nil
    ) -> (order: [Key], turns: [Key: [ClosedRange<TimeInterval>]]) {
        var order: [Key] = []
        var turns: [Key: [ClosedRange<TimeInterval>]] = [:]
        var previous: Key?
        var suspended: SuspendedRun<Key>?

        for row in rows {
            let backchannel = isBackchannel?(row.key, row.start, row.end) == true
            if backchannel, suspended?.key != row.key {
                if let current = suspended {
                    let enclosed = row.end <= current.runEnd
                    let boundedTail = row.start - current.bridgeEnd <= maxBridgeGap
                        && row.end - current.runEnd <= maxBackchannelDuration + maxBridgeGap
                    suspended = (enclosed || boundedTail)
                        ? SuspendedRun(
                            key: current.key,
                            runEnd: current.runEnd,
                            bridgeEnd: max(current.bridgeEnd, row.end))
                        : nil
                } else if let prev = previous, prev != row.key, let prevRun = turns[prev]?.last {
                    let enclosed = row.start >= prevRun.lowerBound && row.end <= prevRun.upperBound
                    let tight = row.start - prevRun.upperBound <= maxBridgeGap
                        && row.end - prevRun.upperBound <= maxBackchannelDuration + maxBridgeGap
                    if enclosed || tight {
                        suspended = SuspendedRun(
                            key: prev,
                            runEnd: prevRun.upperBound,
                            bridgeEnd: max(prevRun.upperBound, row.end))
                    }
                }
                appendOrExtend(row, previous: previous, order: &order, turns: &turns)
                previous = row.key
                continue
            }

            if let pending = suspended,
               pending.key == row.key,
               row.start - pending.bridgeEnd <= maxBridgeGap,
               let last = turns[row.key]?.indices.last {
                let run = turns[row.key]![last]
                turns[row.key]![last] = run.lowerBound...max(run.upperBound, row.end)
            } else {
                appendOrExtend(row, previous: previous, order: &order, turns: &turns)
            }
            suspended = nil
            previous = row.key
        }
        return (order, turns)
    }

    private static func appendOrExtend<Key: Hashable>(
        _ row: (key: Key, start: TimeInterval, end: TimeInterval),
        previous: Key?,
        order: inout [Key],
        turns: inout [Key: [ClosedRange<TimeInterval>]]
    ) {
        if previous == row.key, let last = turns[row.key]?.indices.last {
            let run = turns[row.key]![last]
            turns[row.key]![last] = run.lowerBound...max(run.upperBound, row.end)
        } else {
            if turns[row.key] == nil { order.append(row.key) }
            turns[row.key, default: []].append(row.start...row.end)
        }
    }
}
