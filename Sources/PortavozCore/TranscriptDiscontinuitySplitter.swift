import Foundation

/// Safety-net splitter that prevents any transcript segment or system speaker
/// turn from stretching across recorded capture-discontinuity silence intervals.
public enum TranscriptDiscontinuitySplitter {
    private static let epsilon: TimeInterval = 1e-4

    public static func split(
        _ segments: [TranscriptSegment],
        captureReport: CaptureReport?,
        preservedIDs: Set<UUID> = []
    ) -> [TranscriptSegment] {
        guard let captureReport else { return segments }
        var gapsByChannel: [AudioChannel: [Range<TimeInterval>]] = [:]
        for channelReport in captureReport.channels {
            let merged = merged(captureReport.discontinuityIntervals(for: channelReport.channel))
            if !merged.isEmpty {
                gapsByChannel[channelReport.channel] = merged
            }
        }
        guard !gapsByChannel.isEmpty else { return segments }

        var output: [TranscriptSegment] = []
        output.reserveCapacity(segments.count)
        for segment in segments {
            // Preserve live segments cited by Companion evidence intact so
            // provenance lookups never break or observe zero-width spans.
            if preservedIDs.contains(segment.id) {
                output.append(segment)
                continue
            }
            guard let gaps = gapsByChannel[segment.channel], !gaps.isEmpty else {
                output.append(segment)
                continue
            }
            output.append(contentsOf: split(segment, subtracting: gaps))
        }
        return output
    }

    /// Subtracts merged discontinuity intervals from `range`, returning only
    /// surviving spans wider than `epsilon`.
    public static func survivingIntervals(
        for range: Range<TimeInterval>,
        subtracting intervals: [Range<TimeInterval>]
    ) -> [Range<TimeInterval>] {
        let gaps = merged(intervals)
        guard !gaps.isEmpty else {
            return range.upperBound > range.lowerBound + epsilon ? [range] : []
        }
        return subtract(range: range, gaps: gaps)
    }

    private static func split(
        _ segment: TranscriptSegment,
        subtracting gaps: [Range<TimeInterval>]
    ) -> [TranscriptSegment] {
        guard segment.endTime > segment.startTime else {
            let insideGap = gaps.contains {
                segment.startTime >= $0.lowerBound + epsilon && segment.startTime <= $0.upperBound - epsilon
            }
            return insideGap ? [] : [segment]
        }

        let surviving = subtract(range: segment.startTime..<segment.endTime, gaps: gaps)
        guard !surviving.isEmpty else { return [] }

        if surviving.count == 1 {
            let span = surviving[0]
            if abs(span.lowerBound - segment.startTime) <= epsilon,
               abs(span.upperBound - segment.endTime) <= epsilon {
                return [segment]
            }
            return [
                TranscriptSegment(
                    id: segment.id,
                    meetingID: segment.meetingID,
                    speakerID: segment.speakerID,
                    channel: segment.channel,
                    text: segment.text,
                    rawText: segment.rawText,
                    language: segment.language,
                    startTime: span.lowerBound,
                    endTime: span.upperBound,
                    confidence: segment.confidence,
                    isFinal: segment.isFinal,
                    liveUpdateMode: segment.liveUpdateMode)
            ]
        }

        return distribute(segment, across: surviving)
    }

    private static func distribute(
        _ segment: TranscriptSegment,
        across spans: [Range<TimeInterval>]
    ) -> [TranscriptSegment] {
        let words = segment.text.split(separator: " ").map(String.init)
        guard !words.isEmpty else { return [] }

        let counts = allocateWordCounts(totalWords: words.count, spans: spans)
        var nonEmptySpans: [(span: Range<TimeInterval>, text: String)] = []
        var cursor = 0
        for (span, count) in zip(spans, counts) where count > 0 {
            let pieceText = words[cursor..<(cursor + count)].joined(separator: " ")
            cursor += count
            nonEmptySpans.append((span, pieceText))
        }
        guard !nonEmptySpans.isEmpty else { return [] }

        let rawPieces = segment.rawText.map {
            TranscriptWordAlignment.rawShares($0, of: nonEmptySpans.map(\.text))
        } ?? []

        var pieces: [TranscriptSegment] = []
        pieces.reserveCapacity(nonEmptySpans.count)
        for (offset, entry) in nonEmptySpans.enumerated() {
            let rawText = rawPieces.indices.contains(offset) ? rawPieces[offset] : nil
            pieces.append(TranscriptSegment(
                id: offset == 0 ? segment.id : UUID(),
                meetingID: segment.meetingID,
                speakerID: segment.speakerID,
                channel: segment.channel,
                text: entry.text,
                rawText: rawText == entry.text ? nil : rawText,
                language: segment.language,
                startTime: entry.span.lowerBound,
                endTime: entry.span.upperBound,
                confidence: segment.confidence,
                isFinal: segment.isFinal,
                liveUpdateMode: segment.liveUpdateMode))
        }
        return pieces
    }

    private static func allocateWordCounts(
        totalWords: Int,
        spans: [Range<TimeInterval>]
    ) -> [Int] {
        let durations = spans.map { max(0, $0.upperBound - $0.lowerBound) }
        let totalDuration = durations.reduce(0, +)
        guard totalDuration > 0 else {
            var counts = Array(repeating: 0, count: spans.count)
            counts[0] = totalWords
            return counts
        }
        let exact = durations.map { Double(totalWords) * ($0 / totalDuration) }
        var counts = exact.map { Int($0.rounded(.down)) }
        let remainder = totalWords - counts.reduce(0, +)
        if remainder > 0 {
            let order = exact.indices.sorted { lhs, rhs in
                let lhsFrac = exact[lhs] - floor(exact[lhs])
                let rhsFrac = exact[rhs] - floor(exact[rhs])
                if lhsFrac != rhsFrac { return lhsFrac > rhsFrac }
                return lhs < rhs
            }
            for index in order.prefix(remainder) {
                counts[index] += 1
            }
        }
        return counts
    }

    /// Sorted, finite, non-empty intervals with overlapping or touching ones joined.
    public static func merged(_ intervals: [Range<TimeInterval>]) -> [Range<TimeInterval>] {
        let valid = intervals
            .filter { $0.lowerBound.isFinite && $0.upperBound.isFinite && $0.upperBound > $0.lowerBound }
            .sorted { $0.lowerBound < $1.lowerBound }
        var merged: [Range<TimeInterval>] = []
        for interval in valid {
            if let last = merged.last, interval.lowerBound <= last.upperBound + epsilon {
                merged[merged.count - 1] = last.lowerBound..<max(last.upperBound, interval.upperBound)
            } else {
                merged.append(interval)
            }
        }
        return merged
    }

    private static func subtract(
        range: Range<TimeInterval>,
        gaps: [Range<TimeInterval>]
    ) -> [Range<TimeInterval>] {
        var result: [Range<TimeInterval>] = []
        var cursor = range.lowerBound
        for gap in gaps {
            if gap.upperBound <= cursor + epsilon { continue }
            if gap.lowerBound >= range.upperBound - epsilon { break }
            if gap.lowerBound > cursor + epsilon {
                result.append(cursor..<min(gap.lowerBound, range.upperBound))
            }
            cursor = max(cursor, gap.upperBound)
        }
        if range.upperBound > cursor + epsilon {
            result.append(cursor..<range.upperBound)
        }
        return result
    }
}
