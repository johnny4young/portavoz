import Foundation
import NaturalLanguage

/// Safety-net splitter that trims edge discontinuities and prevents any
/// transcript segment from stretching across recorded capture-discontinuity
/// silence intervals of at least `CaptureDiscontinuity.significantGapSeconds`.
public enum TranscriptDiscontinuitySplitter {
    /// Content-free outcome of splitting a transcript batch across capture gaps.
    public struct SplitResult: Sendable {
        public let segments: [TranscriptSegment]
        /// True when the capture report had at least one discontinuity on the
        /// scoped `channel` (or any evaluated segment's channel), or on any
        /// channel when `channel` is `nil`.
        public let hadDiscontinuities: Bool
        /// Exact count of real-timed words dropped inside significant capture gaps.
        public let droppedWordCount: Int
        /// Input segments that produced zero surviving output segments.
        public let droppedSegmentCount: Int

        public init(
            segments: [TranscriptSegment],
            hadDiscontinuities: Bool,
            droppedWordCount: Int,
            droppedSegmentCount: Int
        ) {
            self.segments = segments
            self.hadDiscontinuities = hadDiscontinuities
            self.droppedWordCount = droppedWordCount
            self.droppedSegmentCount = droppedSegmentCount
        }
    }

    private struct SegmentSplit {
        let segments: [TranscriptSegment]
        let droppedWordCount: Int
        let droppedSegmentCount: Int
    }

    private static let epsilon: TimeInterval = 1e-4
    private static let durationRoundingTolerance: TimeInterval = 1e-9

    public static func split(
        _ segments: [TranscriptSegment],
        captureReport: CaptureReport?,
        preservedIDs: Set<UUID> = []
    ) -> [TranscriptSegment] {
        splitWithMetrics(segments, captureReport: captureReport, preservedIDs: preservedIDs).segments
    }

    public static func splitWithMetrics(
        _ segments: [TranscriptSegment],
        captureReport: CaptureReport?,
        channel: AudioChannel? = nil,
        preservedIDs: Set<UUID> = []
    ) -> SplitResult {
        guard let captureReport else {
            return SplitResult(
                segments: segments,
                hadDiscontinuities: false,
                droppedWordCount: 0,
                droppedSegmentCount: 0)
        }
        var gapsByChannel: [AudioChannel: [Range<TimeInterval>]] = [:]
        for channelReport in captureReport.channels {
            let merged = merged(captureReport.discontinuityIntervals(for: channelReport.channel))
            if !merged.isEmpty {
                gapsByChannel[channelReport.channel] = merged
            }
        }
        guard !gapsByChannel.isEmpty else {
            return SplitResult(
                segments: segments,
                hadDiscontinuities: false,
                droppedWordCount: 0,
                droppedSegmentCount: 0)
        }

        let hadDiscontinuities: Bool
        if let channel {
            hadDiscontinuities = gapsByChannel[channel] != nil
                || segments.contains { gapsByChannel[$0.channel] != nil }
        } else {
            hadDiscontinuities = true
        }

        var output: [TranscriptSegment] = []
        output.reserveCapacity(segments.count)
        var droppedWords = 0
        var droppedSegments = 0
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
            let result = splitSegment(segment, subtracting: gaps)
            output.append(contentsOf: result.segments)
            droppedWords += result.droppedWordCount
            droppedSegments += result.droppedSegmentCount
        }
        return SplitResult(
            segments: output,
            hadDiscontinuities: hadDiscontinuities,
            droppedWordCount: droppedWords,
            droppedSegmentCount: droppedSegments)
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

    /// Returns merged discontinuity intervals that meet the shared split threshold.
    public static func significantGaps(
        in intervals: [Range<TimeInterval>]
    ) -> [Range<TimeInterval>] {
        merged(intervals).filter {
            ($0.upperBound - $0.lowerBound) + durationRoundingTolerance
                >= CaptureDiscontinuity.significantGapSeconds
        }
    }

    private static func splitSegment(
        _ segment: TranscriptSegment,
        subtracting gaps: [Range<TimeInterval>]
    ) -> SegmentSplit {
        guard segment.endTime > segment.startTime else {
            let insideGap = gaps.contains {
                segment.startTime >= $0.lowerBound + epsilon && segment.startTime <= $0.upperBound - epsilon
            }
            if insideGap {
                let realWordCount = eligibleTimedWords(for: segment)?.count ?? 0
                return SegmentSplit(segments: [], droppedWordCount: realWordCount, droppedSegmentCount: 1)
            }
            return SegmentSplit(segments: [segment], droppedWordCount: 0, droppedSegmentCount: 0)
        }

        guard let trimmedRange = trimEdges(of: segment.startTime..<segment.endTime, gaps: gaps) else {
            let realWordCount = eligibleTimedWords(for: segment)?.count ?? 0
            return SegmentSplit(segments: [], droppedWordCount: realWordCount, droppedSegmentCount: 1)
        }

        let interiorGaps = gaps.filter { gap in
            gap.lowerBound > trimmedRange.lowerBound + epsilon
                && gap.upperBound < trimmedRange.upperBound - epsilon
                && (gap.upperBound - gap.lowerBound) + durationRoundingTolerance
                    >= CaptureDiscontinuity.significantGapSeconds
        }

        if interiorGaps.isEmpty {
            if abs(trimmedRange.lowerBound - segment.startTime) <= epsilon,
               abs(trimmedRange.upperBound - segment.endTime) <= epsilon {
                return SegmentSplit(segments: [segment], droppedWordCount: 0, droppedSegmentCount: 0)
            }
            if let timedWords = eligibleTimedWords(for: segment) {
                return distributeByWordTimings(segment, words: timedWords, across: [trimmedRange])
            }
            let trimmed = TranscriptSegment(
                id: segment.id,
                meetingID: segment.meetingID,
                speakerID: segment.speakerID,
                channel: segment.channel,
                text: segment.text,
                rawText: segment.rawText,
                language: segment.language,
                startTime: trimmedRange.lowerBound,
                endTime: trimmedRange.upperBound,
                confidence: segment.confidence,
                isFinal: segment.isFinal,
                liveUpdateMode: segment.liveUpdateMode,
                words: nil)
            return SegmentSplit(segments: [trimmed], droppedWordCount: 0, droppedSegmentCount: 0)
        }

        let surviving = subtract(range: trimmedRange, gaps: interiorGaps)
        guard !surviving.isEmpty else {
            let realWordCount = eligibleTimedWords(for: segment)?.count ?? 0
            return SegmentSplit(segments: [], droppedWordCount: realWordCount, droppedSegmentCount: 1)
        }

        if let timedWords = eligibleTimedWords(for: segment) {
            return distributeByWordTimings(segment, words: timedWords, across: surviving)
        }
        let pieces = distributeProportionally(segment, across: surviving)
        return SegmentSplit(
            segments: pieces,
            droppedWordCount: 0,
            droppedSegmentCount: pieces.isEmpty ? 1 : 0)
    }

    private static func trimEdges(
        of range: Range<TimeInterval>,
        gaps: [Range<TimeInterval>]
    ) -> Range<TimeInterval>? {
        var start = range.lowerBound
        var end = range.upperBound
        for gap in gaps {
            if gap.upperBound <= start + epsilon { continue }
            if gap.lowerBound <= start + epsilon {
                start = max(start, gap.upperBound)
            }
        }
        for gap in gaps.reversed() {
            if gap.lowerBound >= end - epsilon { continue }
            if gap.upperBound >= end - epsilon {
                end = min(end, gap.lowerBound)
            }
        }
        return end > start + epsilon ? start..<end : nil
    }

    private static func eligibleTimedWords(for segment: TranscriptSegment) -> [TimedWord]? {
        // Pre-normalized segments (rawText != nil) or interpolated Cohere timings
        // fall back to proportional splitting so real text is never dropped or reverted.
        guard segment.rawText == nil,
              let words = segment.words,
              !words.isEmpty,
              !words.contains(where: \.isInterpolated)
        else { return nil }
        let trimmedText = segment.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard TimedWord.joinedText(words) == trimmedText else { return nil }
        return words
    }

    private static func distributeByWordTimings(
        _ segment: TranscriptSegment,
        words: [TimedWord],
        across spans: [Range<TimeInterval>]
    ) -> SegmentSplit {
        let assignments = TimedWordIntervalAlignment.assign(words, to: spans)
        var buckets = Array(repeating: [TimedWord](), count: spans.count)
        var droppedWords = 0
        for (word, assignment) in zip(words, assignments) {
            guard let index = assignment else {
                droppedWords += 1
                continue
            }
            buckets[index].append(word)
        }

        var pieces: [TranscriptSegment] = []
        pieces.reserveCapacity(spans.count)
        for (span, bucket) in zip(spans, buckets) where !bucket.isEmpty {
            let pieceText = TimedWord.joinedText(bucket)
            guard !pieceText.isEmpty else { continue }
            let rawStart = bucket.map(\.startTime).min() ?? span.lowerBound
            let rawEnd = bucket.map { max($0.startTime, $0.endTime) }.max() ?? span.upperBound
            let clampedRange = clampedPieceRange(rawStart: rawStart, rawEnd: rawEnd, within: span)
            pieces.append(TranscriptSegment(
                id: pieces.isEmpty ? segment.id : UUID(),
                meetingID: segment.meetingID,
                speakerID: segment.speakerID,
                channel: segment.channel,
                text: pieceText,
                rawText: nil,
                language: segment.language,
                startTime: clampedRange.lowerBound,
                endTime: clampedRange.upperBound,
                confidence: segment.confidence,
                isFinal: segment.isFinal,
                liveUpdateMode: segment.liveUpdateMode,
                words: bucket))
        }
        return SegmentSplit(
            segments: pieces,
            droppedWordCount: droppedWords,
            droppedSegmentCount: pieces.isEmpty ? 1 : 0)
    }

    private static func clampedPieceRange(
        rawStart: TimeInterval,
        rawEnd: TimeInterval,
        within span: Range<TimeInterval>
    ) -> Range<TimeInterval> {
        let clampedStart = max(span.lowerBound, min(span.upperBound, rawStart))
        let clampedEnd = max(clampedStart, min(span.upperBound, rawEnd))
        if clampedEnd > clampedStart + epsilon {
            return clampedStart..<clampedEnd
        }
        // Edge-attached words strictly outside `span` anchor tightly to the
        // nearest boundary rather than inflating across the whole span.
        let desiredWidth = max(rawEnd - rawStart, epsilon * 2)
        if rawEnd <= span.lowerBound + epsilon {
            return span.lowerBound..<min(span.upperBound, span.lowerBound + desiredWidth)
        }
        return max(span.lowerBound, span.upperBound - desiredWidth)..<span.upperBound
    }
}

extension TranscriptDiscontinuitySplitter {
    private static func distributeProportionally(
        _ segment: TranscriptSegment,
        across spans: [Range<TimeInterval>]
    ) -> [TranscriptSegment] {
        let words = segment.text.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !words.isEmpty else { return [] }

        let units: [String]
        let separator: String
        if words.count > 1 {
            units = words
            separator = " "
        } else if containsUnspacedScript(words[0]) {
            units = unspacedUnits(for: words[0])
            separator = ""
        } else {
            units = words
            separator = " "
        }

        var nonEmptySpans: [(span: Range<TimeInterval>, text: String)] = []
        if units.count == 1, let longest = spans.max(by: {
            ($0.upperBound - $0.lowerBound) < ($1.upperBound - $1.lowerBound)
        }) {
            nonEmptySpans.append((longest, units[0]))
        } else {
            let counts = allocateWordCounts(totalWords: units.count, spans: spans)
            var cursor = 0
            for (span, count) in zip(spans, counts) where count > 0 {
                let pieceText = units[cursor..<(cursor + count)].joined(separator: separator)
                cursor += count
                nonEmptySpans.append((span, pieceText))
            }
        }
        guard !nonEmptySpans.isEmpty else { return [] }

        let rawPieces = rawTextShares(
            segment.rawText,
            separator: separator,
            entries: nonEmptySpans)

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

    private static func rawTextShares(
        _ rawText: String?,
        separator: String,
        entries: [(span: Range<TimeInterval>, text: String)]
    ) -> [String] {
        guard let raw = rawText else { return [] }
        if separator == " " || raw.contains(" ") {
            return TranscriptWordAlignment.rawShares(raw, of: entries.map(\.text))
        }
        let rawUnits = unspacedUnits(for: raw)
        let rawCounts = allocateWordCounts(totalWords: rawUnits.count, spans: entries.map(\.span))
        var rawCursor = 0
        return rawCounts.map { count in
            let slice = rawUnits[rawCursor..<(rawCursor + count)].joined()
            rawCursor += count
            return slice
        }
    }

    private static func containsUnspacedScript(_ text: String) -> Bool {
        text.unicodeScalars.contains { scalar in
            switch scalar.value {
            case 0x0E00...0x0E7F, 0x0E80...0x0EFF, 0x0F00...0x0FFF,
                 0x1000...0x109F, 0x1780...0x17FF,
                 0x3040...0x309F, 0x30A0...0x30FF, 0x31F0...0x31FF, 0xFF65...0xFF9F,
                 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF,
                 0x20000...0x2EBEF, 0x30000...0x323AF:
                true
            default:
                false
            }
        }
    }

    /// Splits unspaced scripts (e.g. Japanese/Chinese) into word units via
    /// `NLTokenizer`, preserving every character and falling back to graphemes
    /// when the tokenizer yields fewer than two units.
    private static func unspacedUnits(for text: String) -> [String] {
        guard text.count > 1 else { return [text] }
        let tokenizer = NLTokenizer(unit: .word)
        tokenizer.string = text
        var tokens: [String] = []
        var pendingPrefix = ""
        var cursor = text.startIndex
        tokenizer.enumerateTokens(in: text.startIndex..<text.endIndex) { range, _ in
            if range.lowerBound > cursor {
                let gap = String(text[cursor..<range.lowerBound])
                if !tokens.isEmpty {
                    tokens[tokens.count - 1] += gap
                } else {
                    pendingPrefix += gap
                }
            }
            tokens.append(pendingPrefix + String(text[range]))
            pendingPrefix = ""
            cursor = range.upperBound
            return true
        }
        if cursor < text.endIndex {
            let tail = String(text[cursor..<text.endIndex])
            if !tokens.isEmpty {
                tokens[tokens.count - 1] += tail
            } else {
                pendingPrefix += tail
            }
        }
        if tokens.isEmpty && !pendingPrefix.isEmpty {
            tokens.append(pendingPrefix)
        }
        if tokens.count >= 2 { return tokens }
        return text.map(String.init)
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
