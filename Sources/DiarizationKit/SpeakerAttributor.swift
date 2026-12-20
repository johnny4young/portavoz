import Foundation
import PortavozCore

/// Merges transcript segments with diarization turns into a speaker-
/// attributed transcript. Pure functions — the core of "who said what":
///
/// - `.microphone` segments are the user by hardware truth (D5): they get
///   the "Me" speaker with zero ML involved.
/// - System-channel turns the diarizer matched against the enrolled
///   voiceprint arrive labeled "Me" too (M6): same speaker record, so the
///   user's voice through a room mic still counts as theirs.
/// - `.system`/`.room` segments take the diarization turn with the largest
///   temporal overlap. A segment spanning *several* turns is sliced across
///   contiguous turn-boundary tiles using word timings when aligned, falling
///   back to proportional word distribution otherwise.
/// - Segments no turn covers keep `speakerID == nil` (better unattributed
///   than misattributed).
public enum SpeakerAttributor {
    /// Content-free counters for multi-turn speaker attribution paths.
    public struct AttributionMetrics: Equatable, Sendable {
        public var multiTurnSegmentCount: Int
        public var wordTimedCount: Int
        public var fallbackNoWordsCount: Int
        public var fallbackInterpolatedCount: Int
        public var fallbackRewrittenCount: Int
        public var fallbackTextMismatchCount: Int
        public var fallbackNonFiniteCount: Int

        public init(
            multiTurnSegmentCount: Int = 0,
            wordTimedCount: Int = 0,
            fallbackNoWordsCount: Int = 0,
            fallbackInterpolatedCount: Int = 0,
            fallbackRewrittenCount: Int = 0,
            fallbackTextMismatchCount: Int = 0,
            fallbackNonFiniteCount: Int = 0
        ) {
            self.multiTurnSegmentCount = multiTurnSegmentCount
            self.wordTimedCount = wordTimedCount
            self.fallbackNoWordsCount = fallbackNoWordsCount
            self.fallbackInterpolatedCount = fallbackInterpolatedCount
            self.fallbackRewrittenCount = fallbackRewrittenCount
            self.fallbackTextMismatchCount = fallbackTextMismatchCount
            self.fallbackNonFiniteCount = fallbackNonFiniteCount
        }

        mutating func recordFallback(_ reason: SegmentWordAlignment.UnavailableReason) {
            switch reason {
            case .noWords: fallbackNoWordsCount += 1
            case .interpolated: fallbackInterpolatedCount += 1
            case .rewritten: fallbackRewrittenCount += 1
            case .textMismatch: fallbackTextMismatchCount += 1
            case .nonFinite: fallbackNonFiniteCount += 1
            }
        }
    }

    public struct Attribution: Sendable {
        /// Segments with `speakerID` filled in where attribution held;
        /// multi-turn segments arrive split into per-speaker pieces.
        public let segments: [TranscriptSegment]
        /// One record per distinct voice, "Me" first when present.
        public let speakers: [Speaker]
        /// Multi-turn word-timed vs fallback attribution counters.
        public let metrics: AttributionMetrics

        public init(
            segments: [TranscriptSegment],
            speakers: [Speaker],
            metrics: AttributionMetrics = AttributionMetrics()
        ) {
            self.segments = segments
            self.speakers = speakers
            self.metrics = metrics
        }
    }

    public static func attribute(
        segments: [TranscriptSegment],
        turns: [SpeakerTurn],
        meetingID: MeetingID
    ) -> Attribution {
        var speakersByLabel: [String: Speaker] = [:]

        func speaker(labeled label: String, isMe: Bool) -> Speaker {
            if let existing = speakersByLabel[label] { return existing }
            let created = Speaker(meetingID: meetingID, label: label, isMe: isMe)
            speakersByLabel[label] = created
            return created
        }

        let index = TurnIndex(turns)
        var attributed: [TranscriptSegment] = []
        var metrics = AttributionMetrics()
        for segment in segments {
            if segment.channel == .microphone {
                var mine = segment
                mine.speakerID = speaker(labeled: "Me", isMe: true).id
                attributed.append(mine)
                continue
            }

            let pieces = sliceWithMetrics(
                segment,
                across: index.window(for: segment),
                metrics: &metrics)
            if pieces.count <= 1 {
                var copy = segment
                copy.speakerID = pieces.first?.voiceLabel.map {
                    speaker(labeled: $0, isMe: $0 == "Me").id
                }
                attributed.append(copy)
                continue
            }
            let rawPieces = segment.rawText.map { rawShares($0, of: pieces.map(\.text)) } ?? []
            var preservesSourceIdentity = true
            for (offset, piece) in pieces.enumerated() where !piece.text.isEmpty {
                let rawText = rawPieces.indices.contains(offset) ? rawPieces[offset] : nil
                attributed.append(
                    TranscriptSegment(
                        id: preservesSourceIdentity ? segment.id : UUID(),
                        meetingID: segment.meetingID,
                        speakerID: piece.voiceLabel.map {
                            speaker(labeled: $0, isMe: $0 == "Me").id
                        },
                        channel: segment.channel,
                        text: piece.text,
                        rawText: rawText == piece.text ? nil : rawText,
                        language: segment.language,
                        startTime: piece.startTime,
                        endTime: piece.endTime,
                        confidence: segment.confidence,
                        isFinal: segment.isFinal,
                        words: piece.words
                    ))
                preservesSourceIdentity = false
            }
        }

        let speakers = speakersByLabel.values.sorted { first, second in
            if first.isMe != second.isMe { return first.isMe }
            return first.label < second.label
        }
        return Attribution(segments: attributed, speakers: speakers, metrics: metrics)
    }

    // MARK: - Multi-turn slicing

    /// Deals raw words to the pieces that show them. Words shared by both texts
    /// anchor the cut; a rewritten run ("fast api" → "FastAPI") goes with its output.
    static func rawShares(_ raw: String, of pieceTexts: [String]) -> [String] {
        TranscriptWordAlignment.rawShares(raw, of: pieceTexts)
    }

    struct Piece: Equatable {
        /// nil = no turn covered this stretch.
        let voiceLabel: String?
        let startTime: TimeInterval
        let endTime: TimeInterval
        let text: String
        let words: [TimedWord]?

        init(
            voiceLabel: String?,
            startTime: TimeInterval,
            endTime: TimeInterval,
            text: String,
            words: [TimedWord]? = nil
        ) {
            self.voiceLabel = voiceLabel
            self.startTime = startTime
            self.endTime = endTime
            self.text = text
            self.words = words
        }
    }

    /// Cuts a segment at the boundaries of the turns it spans, assigning words
    /// by timestamp when aligned or proportionally otherwise. One or zero
    /// overlapping turns → a single piece (whole segment, that label/nil).
    static func slice(_ segment: TranscriptSegment, across turns: [SpeakerTurn]) -> [Piece] {
        var ignored = AttributionMetrics()
        return sliceWithMetrics(segment, across: turns, metrics: &ignored)
    }

    private static func sliceWithMetrics(
        _ segment: TranscriptSegment,
        across turns: [SpeakerTurn],
        metrics: inout AttributionMetrics
    ) -> [Piece] {
        let overlapping = turns
            .filter { overlap($0, segment) > 0 }
            .sorted { $0.startTime < $1.startTime }
        let merged = mergedStretches(from: overlapping, within: segment)

        guard merged.count > 1,
              segment.startTime.isFinite,
              segment.endTime.isFinite,
              segment.endTime > segment.startTime
        else {
            return [
                Piece(
                    voiceLabel: merged.first?.label,
                    startTime: segment.startTime,
                    endTime: segment.endTime,
                    text: segment.text,
                    words: segment.words)
            ]
        }

        metrics.multiTurnSegmentCount += 1

        // Cut midway through the space between consecutive turns (also the
        // right answer when turns overlap: the midpoint of the overlap). A cut
        // never passes the next entry's end nor falls behind the previous cut,
        // so pieces stay ordered when three voices overlap.
        var cuts: [TimeInterval] = [segment.startTime]
        for index in 0..<(merged.count - 1) {
            let midpoint = (merged[index].end + merged[index + 1].start) / 2
            cuts.append(max(cuts[index], min(midpoint, merged[index + 1].end)))
        }
        cuts.append(segment.endTime)

        switch segment.wordAlignment {
        case .aligned(let words):
            if let wordPieces = sliceByWordTimings(words, merged: merged, cuts: cuts) {
                metrics.wordTimedCount += 1
                return wordPieces
            }
            metrics.recordFallback(.nonFinite)
            return sliceProportionally(segment, merged: merged, cuts: cuts)
        case .unavailable(let reason):
            metrics.recordFallback(reason)
            return sliceProportionally(segment, merged: merged, cuts: cuts)
        }
    }

    private static func sliceByWordTimings(
        _ words: [TimedWord],
        merged: [Stretch],
        cuts: [TimeInterval]
    ) -> [Piece]? {
        guard cuts.count == merged.count + 1, cuts.allSatisfy(\.isFinite) else { return nil }
        let tiles = (0..<merged.count).map { cuts[$0]..<max(cuts[$0], cuts[$0 + 1]) }
        let activeIndices = (0..<merged.count).filter { cuts[$0] < cuts[$0 + 1] }
        guard !activeIndices.isEmpty else { return nil }
        let activeTiles = activeIndices.map { tiles[$0] }
        let assignments = TimedWordIntervalAlignment.assign(words, to: activeTiles, edgeTolerance: .infinity)
        var buckets = Array(repeating: [TimedWord](), count: merged.count)
        for (word, assignment) in zip(words, assignments) {
            guard let activeIndex = assignment else { return nil }
            buckets[activeIndices[activeIndex]].append(word)
        }

        var pieces: [Piece] = []
        pieces.reserveCapacity(merged.count)
        var pendingLeadingStart: TimeInterval?

        for index in 0..<merged.count {
            let tile = tiles[index]
            let bucket = buckets[index]
            if bucket.isEmpty {
                if let last = pieces.last {
                    pieces[pieces.count - 1] = Piece(
                        voiceLabel: last.voiceLabel,
                        startTime: last.startTime,
                        endTime: max(last.endTime, tile.upperBound),
                        text: last.text,
                        words: last.words)
                } else if pendingLeadingStart == nil {
                    pendingLeadingStart = tile.lowerBound
                }
                continue
            }

            let label = merged[index].label
            let start = pendingLeadingStart ?? tile.lowerBound
            pendingLeadingStart = nil
            let end = max(start, tile.upperBound)

            if let last = pieces.last, last.voiceLabel == label {
                let combinedWords = (last.words ?? []) + bucket
                pieces[pieces.count - 1] = Piece(
                    voiceLabel: label,
                    startTime: last.startTime,
                    endTime: max(last.endTime, end),
                    text: TimedWord.joinedText(combinedWords),
                    words: combinedWords)
            } else {
                pieces.append(Piece(
                    voiceLabel: label,
                    startTime: start,
                    endTime: end,
                    text: TimedWord.joinedText(bucket),
                    words: bucket))
            }
        }
        return pieces.isEmpty ? nil : pieces
    }

    private static func sliceProportionally(
        _ segment: TranscriptSegment,
        merged: [Stretch],
        cuts: [TimeInterval]
    ) -> [Piece] {
        let words = segment.text.split(separator: " ").map(String.init)
        let totalDuration = segment.endTime - segment.startTime
        let hasFiniteDuration = totalDuration.isFinite && totalDuration > 0
        var pieces: [Piece] = []
        var dealt = 0
        for index in 0..<merged.count {
            let start = cuts[index]
            let end = max(start, cuts[index + 1])
            let isLast = index == merged.count - 1
            let ratio = hasFiniteDuration ? (end - start) / totalDuration : 0
            let share = ratio.isFinite ? Int((Double(words.count) * ratio).rounded()) : 0
            let count = isLast ? words.count - dealt : min(max(share, 0), words.count - dealt)
            let text = words[dealt..<(dealt + count)].joined(separator: " ")
            dealt += count
            pieces.append(
                Piece(voiceLabel: merged[index].label, startTime: start, endTime: end, text: text))
        }
        return pieces
    }

    private typealias Stretch = (label: String, start: TimeInterval, end: TimeInterval)

    /// Builds an ordered timeline of voice stretches. Overlap-aware turns can
    /// nest several levels deep, so each turn splits or joins the stretch
    /// enclosing its start while keeping trailing outer pieces ordered.
    private static func mergedStretches(
        from overlapping: [SpeakerTurn],
        within segment: TranscriptSegment
    ) -> [Stretch] {
        var merged: [Stretch] = []
        for turn in overlapping {
            let start = max(turn.startTime, segment.startTime)
            let end = min(turn.endTime, segment.endTime)
            guard end > start else { continue }
            insert((turn.voiceLabel, start, end), into: &merged)
        }
        return compactAdjacent(merged)
    }

    private static func insert(_ stretch: Stretch, into merged: inout [Stretch]) {
        guard let hostIndex = merged.lastIndex(where: { $0.start <= stretch.start }) else {
            merged.append(stretch)
            return
        }
        let host = merged[hostIndex]
        if stretch.end < host.end {
            guard host.label != stretch.label else { return }
            var replacement: [Stretch] = []
            if stretch.start > host.start {
                replacement.append((host.label, host.start, stretch.start))
            }
            replacement.append(stretch)
            replacement.append((host.label, stretch.end, host.end))
            merged.replaceSubrange(hostIndex...hostIndex, with: replacement)
            return
        }
        let targetIndex: Int
        if host.label == stretch.label {
            merged[hostIndex].end = max(host.end, stretch.end)
            targetIndex = hostIndex
        } else {
            targetIndex = hostIndex + 1
            merged.insert(stretch, at: targetIndex)
        }
        trimTrailing(after: targetIndex, in: &merged)
    }

    private static func trimTrailing(after targetIndex: Int, in merged: inout [Stretch]) {
        let after = targetIndex + 1
        while after < merged.count, merged[after].end <= merged[targetIndex].end {
            merged.remove(at: after)
        }
        guard after < merged.count, merged[after].start < merged[targetIndex].end else { return }
        if merged[after].label == merged[targetIndex].label {
            merged[targetIndex].end = max(merged[targetIndex].end, merged[after].end)
            merged.remove(at: after)
        } else {
            merged[after].start = merged[targetIndex].end
        }
    }

    private static func compactAdjacent(_ stretches: [Stretch]) -> [Stretch] {
        var compacted: [Stretch] = []
        for entry in stretches {
            if var last = compacted.last, last.label == entry.label {
                last.end = max(last.end, entry.end)
                compacted[compacted.count - 1] = last
            } else {
                compacted.append(entry)
            }
        }
        return compacted
    }

    static func overlap(_ turn: SpeakerTurn, _ segment: TranscriptSegment) -> TimeInterval {
        max(0, min(turn.endTime, segment.endTime) - max(turn.startTime, segment.startTime))
    }
}

public extension TranscriptDiscontinuitySplitter {
    /// Subtracts recorded `.system` capture discontinuities from diarization
    /// turns so speaker attribution never stretches across padded silence.
    static func split(
        _ turns: [SpeakerTurn],
        captureReport: CaptureReport?
    ) -> [SpeakerTurn] {
        guard let captureReport else { return turns }
        let systemGaps = captureReport.discontinuityIntervals(for: .system)
        guard !systemGaps.isEmpty else { return turns }

        var output: [SpeakerTurn] = []
        output.reserveCapacity(turns.count)
        for turn in turns {
            guard turn.endTime > turn.startTime else { continue }
            for span in survivingIntervals(
                for: turn.startTime..<turn.endTime,
                subtracting: systemGaps) {
                output.append(SpeakerTurn(
                    voiceLabel: turn.voiceLabel,
                    startTime: span.lowerBound,
                    endTime: span.upperBound,
                    confidence: turn.confidence))
            }
        }
        return output
    }
}

/// Turn lookup for attribution.
///
/// `slice` filters every turn for every segment, which made live relabeling
/// O(segments x turns) per new turn and O(turns^2 x segments) over a meeting.
/// Turns sorted by start, plus their running maximum end, give each segment a
/// window that provably contains every overlapping turn, so `slice` sees the
/// same set it always did.
private struct TurnIndex {
    private let ordered: [SpeakerTurn]
    private let maximumEnd: [TimeInterval]

    init(_ turns: [SpeakerTurn]) {
        let ordered = turns.sorted { $0.startTime < $1.startTime }
        var maximumEnd: [TimeInterval] = []
        maximumEnd.reserveCapacity(ordered.count)
        var running = -Double.infinity
        for turn in ordered {
            running = max(running, turn.endTime)
            maximumEnd.append(running)
        }
        self.ordered = ordered
        self.maximumEnd = maximumEnd
    }

    /// A turn before the first index whose running maximum end passes the
    /// segment's start ends at or before it, and a turn whose start reaches the
    /// segment's end begins after it; neither can overlap.
    func window(for segment: TranscriptSegment) -> [SpeakerTurn] {
        guard !ordered.isEmpty else { return [] }
        let lower = Self.lowerBound(in: maximumEnd.indices) {
            maximumEnd[$0] > segment.startTime
        }
        let upper = Self.lowerBound(in: ordered.indices) {
            ordered[$0].startTime >= segment.endTime
        }
        guard lower < upper else { return [] }
        return Array(ordered[lower..<upper])
    }

    /// First index in `range` satisfying a predicate that is false then true.
    private static func lowerBound(
        in range: Range<Int>,
        where predicate: (Int) -> Bool
    ) -> Int {
        var low = range.lowerBound
        var high = range.upperBound
        while low < high {
            let middle = low + (high - low) / 2
            if predicate(middle) {
                high = middle
            } else {
                low = middle + 1
            }
        }
        return low
    }
}
