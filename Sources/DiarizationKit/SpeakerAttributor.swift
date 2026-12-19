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
///   temporal overlap. A segment spanning *several* turns (long batch
///   segments) is split at the turn boundaries, distributing its words
///   proportionally to time — coarse, but far better for who-said-what
///   than handing six turns of text to one speaker.
/// - Segments no turn covers keep `speakerID == nil` (better unattributed
///   than misattributed).
public enum SpeakerAttributor {
    public struct Attribution: Sendable {
        /// Segments with `speakerID` filled in where attribution held;
        /// multi-turn segments arrive split into per-speaker pieces.
        public let segments: [TranscriptSegment]
        /// One record per distinct voice, "Me" first when present.
        public let speakers: [Speaker]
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
        for segment in segments {
            if segment.channel == .microphone {
                var mine = segment
                mine.speakerID = speaker(labeled: "Me", isMe: true).id
                attributed.append(mine)
                continue
            }

            let pieces = slice(segment, across: index.window(for: segment))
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
                        isFinal: segment.isFinal
                    ))
                preservesSourceIdentity = false
            }
        }

        let speakers = speakersByLabel.values.sorted { first, second in
            if first.isMe != second.isMe { return first.isMe }
            return first.label < second.label
        }
        return Attribution(segments: attributed, speakers: speakers)
    }

    // MARK: - Multi-turn slicing

    /// Deals raw words to the pieces that show them. Words shared by both texts
    /// anchor the cut; a rewritten run ("fast api" → "FastAPI") goes with its output.
    static func rawShares(_ raw: String, of pieceTexts: [String]) -> [String] {
        let rawWords = raw.split(separator: " ").map(String.init)
        let words = pieceTexts.flatMap { $0.split(separator: " ").map(String.init) }
        let anchors = commonWordPairs(words, rawWords)
        var shares: [String] = []
        var rawStart = 0
        var wordEnd = 0
        for (offset, text) in pieceTexts.enumerated() {
            wordEnd += text.split(separator: " ").count
            let rawEnd: Int
            if offset == pieceTexts.count - 1 {
                rawEnd = rawWords.count
            } else {
                let previous = anchors.last { $0.word < wordEnd }
                let next = anchors.first { $0.word >= wordEnd }
                let rewrittenBeforeCut = (previous?.word ?? -1) + 1 < wordEnd
                rawEnd = rewrittenBeforeCut ? (next?.raw ?? rawWords.count) : (previous?.raw ?? -1) + 1
            }
            let end = max(rawStart, min(rawEnd, rawWords.count))
            shares.append(rawWords[rawStart..<end].joined(separator: " "))
            rawStart = end
        }
        return shares
    }

    /// Longest common subsequence of two word lists, as index pairs in order.
    private static func commonWordPairs(_ lhs: [String], _ rhs: [String]) -> [(word: Int, raw: Int)] {
        guard !lhs.isEmpty, !rhs.isEmpty else { return [] }
        var lengths = Array(repeating: Array(repeating: 0, count: rhs.count + 1), count: lhs.count + 1)
        for i in stride(from: lhs.count - 1, through: 0, by: -1) {
            for j in stride(from: rhs.count - 1, through: 0, by: -1) {
                lengths[i][j] = lhs[i] == rhs[j]
                    ? lengths[i + 1][j + 1] + 1
                    : max(lengths[i + 1][j], lengths[i][j + 1])
            }
        }
        var pairs: [(word: Int, raw: Int)] = []
        var i = 0
        var j = 0
        while i < lhs.count, j < rhs.count {
            if lhs[i] == rhs[j] {
                pairs.append((i, j))
                i += 1
                j += 1
            } else if lengths[i + 1][j] >= lengths[i][j + 1] {
                i += 1
            } else {
                j += 1
            }
        }
        return pairs
    }

    struct Piece: Equatable {
        /// nil = no turn covered this stretch.
        let voiceLabel: String?
        let startTime: TimeInterval
        let endTime: TimeInterval
        let text: String
    }

    /// Cuts a segment at the boundaries of the turns it spans and deals its
    /// words out proportionally to each piece's duration. One or zero
    /// overlapping turns → a single piece (whole segment, that label/nil).
    static func slice(_ segment: TranscriptSegment, across turns: [SpeakerTurn]) -> [Piece] {
        let overlapping = turns
            .filter { overlap($0, segment) > 0 }
            .sorted { $0.startTime < $1.startTime }
        let merged = mergedStretches(from: overlapping, within: segment)

        guard merged.count > 1, segment.endTime > segment.startTime else {
            return [
                Piece(
                    voiceLabel: merged.first?.label,
                    startTime: segment.startTime,
                    endTime: segment.endTime,
                    text: segment.text)
            ]
        }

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

        let words = segment.text.split(separator: " ").map(String.init)
        let totalDuration = segment.endTime - segment.startTime
        var pieces: [Piece] = []
        var dealt = 0
        for index in 0..<merged.count {
            let start = cuts[index]
            let end = max(start, cuts[index + 1])
            let isLast = index == merged.count - 1
            let share = Int((Double(words.count) * ((end - start) / totalDuration)).rounded())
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
