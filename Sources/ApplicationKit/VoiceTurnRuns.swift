import Foundation

/// Each voice's turns: runs of its rows, optionally bridging across a brief
/// enclosed or tight user backchannel without splitting an ongoing remote turn.
public enum VoiceTurnRuns {
    /// Longest user backchannel that does not split a remote turn.
    static let maxBackchannelDuration: TimeInterval = 1.5
    /// Maximum silence gap on either side of a bridging backchannel.
    static let maxBridgeGap: TimeInterval = 0.6

    /// Live captions share this rule.
    public static func isShortBackchannelDuration(start: TimeInterval, end: TimeInterval) -> Bool {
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
                // Hold open the run already bridged, else the other voice's last run.
                let current = suspended ?? previous.flatMap { prev in
                    prev == row.key ? nil : turns[prev]?.last.map {
                        SuspendedRun(key: prev, runEnd: $0.upperBound, bridgeEnd: $0.upperBound)
                    }
                }
                suspended = current.flatMap { current in
                    let enclosed = row.end <= current.runEnd
                    let boundedTail = row.start - current.bridgeEnd <= maxBridgeGap
                        && row.end - current.runEnd <= maxBackchannelDuration + maxBridgeGap
                    return enclosed || boundedTail
                        ? SuspendedRun(
                            key: current.key,
                            runEnd: current.runEnd,
                            bridgeEnd: max(current.bridgeEnd, row.end))
                        : nil
                }
                appendOrExtend(row, previous: previous, order: &order, turns: &turns)
                previous = row.key
                continue
            }

            // Inside the remote row a backchannel is transparent; past its end the gap is bounded.
            if let pending = suspended,
               pending.key == row.key,
               pending.bridgeEnd <= pending.runEnd || row.start - pending.bridgeEnd <= maxBridgeGap,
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
