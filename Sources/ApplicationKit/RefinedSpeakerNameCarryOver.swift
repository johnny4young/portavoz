import Foundation
import PortavozCore

/// Carries confirmed names from the cast a Refine replaces to the voices it
/// finds again. A new voice inherits a name only when most of its speech sits
/// on one named voice's speech; each name goes to at most one voice.
public enum RefinedSpeakerNameCarryOver {
    /// Share of the new voice's speech that must overlap the named voice.
    public static let minimumShare = 0.6
    /// Overlap below this is too little evidence, whatever the share.
    public static let minimumOverlapSeconds: TimeInterval = 2

    public static func carry(
        from oldSpeakers: [Speaker],
        oldSegments: [TranscriptSegment],
        to newSpeakers: [Speaker],
        newSegments: [TranscriptSegment]
    ) -> [Speaker] {
        let named = oldSpeakers.filter { !$0.isMe && $0.displayName?.isEmpty == false }
        let open = newSpeakers.filter { !$0.isMe && $0.displayName == nil }
        guard !named.isEmpty, !open.isEmpty else { return newSpeakers }

        let oldRanges = ranges(of: oldSegments)
        let newRanges = ranges(of: newSegments)
        var candidates: [(new: SpeakerID, old: Speaker, overlap: TimeInterval)] = []
        for speaker in open {
            let mine = newRanges[speaker.id] ?? []
            let speech = mine.reduce(0) { $0 + $1.upperBound - $1.lowerBound }
            guard speech > 0 else { continue }
            for old in named {
                let overlap = intersection(mine, oldRanges[old.id] ?? [])
                guard overlap >= minimumOverlapSeconds, overlap / speech >= minimumShare else { continue }
                candidates.append((speaker.id, old, overlap))
            }
        }

        var takenNew = Set<SpeakerID>()
        var takenOld = Set<SpeakerID>()
        var inherited: [SpeakerID: Speaker] = [:]
        for candidate in candidates.sorted(by: { $0.overlap > $1.overlap })
        where !takenNew.contains(candidate.new) && !takenOld.contains(candidate.old.id) {
            takenNew.insert(candidate.new)
            takenOld.insert(candidate.old.id)
            inherited[candidate.new] = candidate.old
        }
        return newSpeakers.map { speaker in
            guard let old = inherited[speaker.id] else { return speaker }
            var copy = speaker
            copy.displayName = old.displayName
            copy.personID = old.personID
            return copy
        }
    }

    /// Merged, sorted speech ranges per speaker.
    static func ranges(of segments: [TranscriptSegment]) -> [SpeakerID: [ClosedRange<TimeInterval>]] {
        var grouped: [SpeakerID: [ClosedRange<TimeInterval>]] = [:]
        for segment in segments where segment.endTime > segment.startTime {
            guard let id = segment.speakerID else { continue }
            grouped[id, default: []].append(segment.startTime...segment.endTime)
        }
        return grouped.mapValues { ranges in
            ranges.sorted { $0.lowerBound < $1.lowerBound }.reduce(into: []) { merged, range in
                if let last = merged.last, range.lowerBound <= last.upperBound {
                    merged[merged.count - 1] = last.lowerBound...max(last.upperBound, range.upperBound)
                } else {
                    merged.append(range)
                }
            }
        }
    }

    static func intersection(
        _ lhs: [ClosedRange<TimeInterval>],
        _ rhs: [ClosedRange<TimeInterval>]
    ) -> TimeInterval {
        var total: TimeInterval = 0
        var i = 0, j = 0
        while i < lhs.count, j < rhs.count {
            let start = max(lhs[i].lowerBound, rhs[j].lowerBound)
            let end = min(lhs[i].upperBound, rhs[j].upperBound)
            if end > start { total += end - start }
            if lhs[i].upperBound < rhs[j].upperBound { i += 1 } else { j += 1 }
        }
        return total
    }
}
