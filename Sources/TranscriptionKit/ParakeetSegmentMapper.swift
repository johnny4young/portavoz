import FluidAudio
import Foundation
import PortavozCore

/// Pure mapping from FluidAudio results to domain `TranscriptSegment`s.
/// Kept side-effect free so the shapes (timing fallbacks, pause splitting)
/// are unit-testable without models.
enum ParakeetSegmentMapper {
    /// A new segment starts after this much silence between tokens. Note:
    /// TDT timings rarely show real gaps (a token's end extends to the next
    /// token's start), so in practice punctuation does most of the cutting.
    static let pauseSplitSeconds: TimeInterval = 0.5
    /// …or when the current segment grows past this duration.
    static let maxSegmentSeconds: TimeInterval = 15
    /// …or right after sentence-final punctuation (Parakeet v3 emits it).
    /// Sentence-sized segments are what makes speaker attribution work:
    /// a multi-sentence segment usually spans several diarization turns.
    static let sentenceTerminators: Set<Character> = [".", "?", "!", "…"]

    enum RevisionFailure: Error { case mismatchedJobOrChannel }

    /// Serving path: only producer positions decide ownership. The older
    /// LiveStream remains a characterization of the rejected timestamp adapter.
    struct RevisionStream: Sendable {
        private var reducer = ParakeetTokenRevisionReducer()
        private let previewID = UUID()
        private var jobID: UUID?
        private var binding: (MeetingID, AudioChannel)?

        func finish() throws { try reducer.finish() }

        mutating func segments(
            from update: SlidingWindowTokenUpdate, meetingID: MeetingID,
            channel: AudioChannel, language: String?
        ) throws -> [TranscriptSegment] {
            let revision = update.revision
            guard jobID == nil || jobID == revision.jobID,
                  binding == nil || (binding?.0 == meetingID && binding?.1 == channel) else {
                throw RevisionFailure.mismatchedJobOrChannel
            }
            let tokens = update.tokens.map {
                ParakeetTokenRevisionReducer.Token(
                    id: $0.tokenId, piece: $0.token, start: $0.startTime,
                    end: $0.endTime, confidence: $0.confidence)
            }
            let projection = try reducer.apply(tokens, revision: .init(
                ordinal: revision.ordinal, previousTokenCount: revision.previousTokenCount,
                retainedTokenCount: revision.retainedTokenCount,
                stableTokenCount: revision.stableTokenCount,
                window: revision.window, center: revision.center, isTerminal: revision.isTerminal))
            jobID = revision.jobID
            binding = (meetingID, channel)
            var segments: [TranscriptSegment] = []
            if let first = projection.committed.first {
                segments.append(segment(
                    projection.committed, first: first, meetingID: meetingID,
                    channel: channel, language: language, preview: false))
            }
            // Empty preview is an explicit clear, even when no tokens commit.
            let empty = ParakeetTokenRevisionReducer.Token(
                id: 0, piece: "", start: Double(revision.center.upperBound) / Double(ASRConstants.sampleRate),
                end: Double(revision.center.upperBound) / Double(ASRConstants.sampleRate), confidence: 0)
            segments.append(segment(
                projection.provisional, first: projection.provisional.first ?? empty,
                meetingID: meetingID, channel: channel, language: language, preview: true))
            return segments
        }

        private func segment(
            _ tokens: [ParakeetTokenRevisionReducer.Token],
            first: ParakeetTokenRevisionReducer.Token, meetingID: MeetingID,
            channel: AudioChannel, language: String?, preview: Bool
        ) -> TranscriptSegment {
            let startsWord = first.piece.hasPrefix("▁") || first.piece.first?.isWhitespace == true
            let body = tokens.map(\.piece).joined().replacingOccurrences(of: "▁", with: " ")
                .split(separator: " ").joined(separator: " ")
            let confidence: Double? = tokens.isEmpty ? nil
                : Double(tokens.reduce(Float(0)) { $0 + $1.confidence }) / Double(tokens.count)
            return TranscriptSegment(
                id: preview ? previewID : UUID(), meetingID: meetingID, channel: channel,
                text: preview && startsWord && !body.isEmpty ? " " + body : body,
                language: language, startTime: first.start,
                endTime: tokens.reduce(first.end) { max($0, $1.end) },
                confidence: confidence,
                isFinal: !preview,
                liveUpdateMode: preview ? .tokenPreview : (startsWord ? .tokenDelta : .tokenContinuation))
        }
    }

    // Stable internal signature: every parameter is a distinct batch datum.
    /// Splits a batch result into segments at pauses (or a max duration),
    /// rebuilding each segment's text and transient word timings from its
    /// SentencePiece tokens. With no timings available the whole file becomes
    /// a single segment.
    static func segments( // swiftlint:disable:this function_parameter_count
        fromBatchText text: String,
        tokenTimings: [TokenTiming],
        audioDuration: TimeInterval,
        confidence: Double,
        meetingID: MeetingID,
        channel: AudioChannel,
        language: String?,
        interpolatedTokenIndices: Set<Int> = []
    ) -> [TranscriptSegment] {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        guard !tokenTimings.isEmpty else {
            return [
                TranscriptSegment(
                    meetingID: meetingID,
                    channel: channel,
                    text: trimmed,
                    language: language,
                    startTime: 0,
                    endTime: audioDuration,
                    confidence: confidence,
                    isFinal: true
                )
            ]
        }

        let indexed = tokenTimings.enumerated().map { (index: $0.offset, timing: $0.element) }
        var groups: [[(index: Int, timing: TokenTiming)]] = []
        var current: [(index: Int, timing: TokenTiming)] = []
        for entry in indexed {
            // TDT often times a sentence's closing mark after a pause; it still closes that sentence.
            if !current.isEmpty, punctuation(entry.timing) == .closing {
                current.append(entry)
                continue
            }
            if let last = current.last?.timing,
                punctuation(last) != .opening,
                let first = current.first?.timing,
                entry.timing.startTime - last.endTime > pauseSplitSeconds
                    || entry.timing.endTime - first.startTime > maxSegmentSeconds
                    || endsSentence(last) {
                groups.append(current)
                current = []
            }
            current.append(entry)
        }
        if !current.isEmpty { groups.append(current) }

        return groups.compactMap { group in
            let timings = group.map(\.timing)
            let text = joinedText(of: timings)
            // Marks are not speech, so they do not stretch the row's span.
            guard let first = timings.first(where: { punctuation($0) == nil }),
                  let last = timings.last(where: { punctuation($0) == nil })
            else { return nil }
            let meanConfidence =
                timings.map { Double($0.confidence) }.reduce(0, +) / Double(timings.count)
            let words = timedWords(
                from: group,
                interpolatedTokenIndices: interpolatedTokenIndices)
            return TranscriptSegment(
                meetingID: meetingID,
                channel: channel,
                text: text,
                language: language,
                startTime: first.startTime,
                endTime: max(first.startTime, last.endTime),
                confidence: meanConfidence,
                isFinal: true,
                words: words.isEmpty ? nil : words
            )
        }
    }

    static func timedWords(
        from timings: [TokenTiming],
        interpolatedTokenIndices: Set<Int> = []
    ) -> [TimedWord] {
        timedWords(
            from: timings.enumerated().map { (index: $0.offset, timing: $0.element) },
            interpolatedTokenIndices: interpolatedTokenIndices)
    }

    private struct PendingOpening {
        var text: String
        var hasLeadingSpace: Bool
        var isInterpolated: Bool
    }

    // swiftlint:disable:next cyclomatic_complexity function_body_length
    private static func timedWords(
        from group: [(index: Int, timing: TokenTiming)],
        interpolatedTokenIndices: Set<Int>
    ) -> [TimedWord] {
        var words: [TimedWord] = []
        var pendingOpening: PendingOpening?
        var pendingSpace = false

        for entry in group {
            let raw = entry.timing.token
            let hasBoundary = raw.hasPrefix("▁") || raw.first?.isWhitespace == true
            let endsWithBoundary = raw.hasSuffix("▁") || raw.last?.isWhitespace == true
            let piece = raw.replacingOccurrences(of: "▁", with: " ")
                .split(whereSeparator: \.isWhitespace)
                .joined(separator: " ")
            guard !piece.isEmpty else {
                if hasBoundary || endsWithBoundary { pendingSpace = true }
                continue
            }

            let startsWord = hasBoundary || pendingSpace
            let isInterpolated = interpolatedTokenIndices.contains(entry.index)
            pendingSpace = endsWithBoundary

            switch punctuation(entry.timing) {
            case .opening:
                if var opening = pendingOpening {
                    opening.text += (startsWord ? " " : "") + piece
                    opening.isInterpolated = opening.isInterpolated || isInterpolated
                    pendingOpening = opening
                } else {
                    pendingOpening = PendingOpening(
                        text: piece,
                        hasLeadingSpace: startsWord,
                        isInterpolated: isInterpolated)
                }
            case .closing:
                if let last = words.popLast() {
                    words.append(TimedWord(
                        text: last.text + (startsWord ? " " : "") + piece,
                        startTime: last.startTime,
                        endTime: last.endTime,
                        hasLeadingSpace: last.hasLeadingSpace,
                        isInterpolated: last.isInterpolated || isInterpolated))
                } else if var opening = pendingOpening {
                    opening.text += (startsWord ? " " : "") + piece
                    opening.isInterpolated = opening.isInterpolated || isInterpolated
                    pendingOpening = opening
                } else {
                    pendingOpening = PendingOpening(
                        text: piece,
                        hasLeadingSpace: startsWord,
                        isInterpolated: isInterpolated)
                }
            case nil:
                let start = entry.timing.startTime
                let end = max(start, entry.timing.endTime)
                if let opening = pendingOpening {
                    words.append(TimedWord(
                        text: opening.text + (startsWord ? " " : "") + piece,
                        startTime: start,
                        endTime: end,
                        hasLeadingSpace: opening.hasLeadingSpace,
                        isInterpolated: opening.isInterpolated || isInterpolated))
                    pendingOpening = nil
                } else if startsWord || words.isEmpty || isHanOrKana(piece) {
                    words.append(TimedWord(
                        text: piece,
                        startTime: start,
                        endTime: end,
                        hasLeadingSpace: startsWord,
                        isInterpolated: isInterpolated))
                } else if let last = words.popLast() {
                    words.append(TimedWord(
                        text: last.text + piece,
                        startTime: last.startTime,
                        endTime: max(last.endTime, end),
                        hasLeadingSpace: last.hasLeadingSpace,
                        isInterpolated: last.isInterpolated || isInterpolated))
                }
            }
        }

        if let trailing = pendingOpening, let last = words.popLast() {
            words.append(TimedWord(
                text: last.text + (trailing.hasLeadingSpace ? " " : "") + trailing.text,
                startTime: last.startTime,
                endTime: last.endTime,
                hasLeadingSpace: last.hasLeadingSpace,
                isInterpolated: last.isInterpolated || trailing.isInterpolated))
        }
        return words
    }

    /// Matches FluidAudio's unspaced script set (`ja` / `zh` — Han, Hiragana,
    /// Katakana). Korean Hangul uses spaces and is intentionally excluded.
    private static func isHanOrKana(_ text: String) -> Bool {
        text.unicodeScalars.contains { scalar in
            switch scalar.value {
            case 0x3040...0x309F, 0x30A0...0x30FF, 0x31F0...0x31FF, 0xFF65...0xFF9F,
                 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF,
                 0x20000...0x2EBEF, 0x30000...0x323AF:
                true
            default:
                false
            }
        }
    }

    enum Punctuation { case opening, closing }

    /// Inverted question and exclamation marks, brackets and opening quotes.
    static let openingMarks: Set<Character> = ["\u{BF}", "\u{A1}", "(", "[", "{", "\"", "\u{201C}", "\u{AB}"]

    /// `nil` for a piece that carries letters or digits.
    static func punctuation(_ timing: TokenTiming) -> Punctuation? {
        let piece = timing.token.replacingOccurrences(of: "▁", with: "")
            .trimmingCharacters(in: .whitespaces)
        guard !TranscriptContentPolicy.hasLexicalContent(piece) else { return nil }
        return piece.contains(where: openingMarks.contains) ? .opening : .closing
    }

    static func endsSentence(_ timing: TokenTiming) -> Bool {
        guard let last = timing.token.trimmingCharacters(in: .whitespaces).last else {
            return false
        }
        return sentenceTerminators.contains(last)
    }

    /// SentencePiece pieces use "▁" as the word boundary; some FluidAudio
    /// paths pre-normalize it to a space. Handle both, then collapse runs.
    static func joinedText(of timings: [TokenTiming]) -> String {
        timings.map(\.token).joined()
            .replacingOccurrences(of: "▁", with: " ")
            .split(separator: " ")
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
