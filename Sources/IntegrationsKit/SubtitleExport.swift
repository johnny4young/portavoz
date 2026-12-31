import Foundation
import PortavozCore

/// Renders a diarized transcript as SRT or WebVTT. Cue discipline over raw
/// dumping: consecutive same-speaker rows merge only while the cue stays
/// caption-sized, oversized rows split at word or script-unit boundaries, the
/// arrow separator can never appear inside cue text, and timestamps carry
/// millisecond precision in each format's exact notation — SRT uses a comma,
/// VTT a period, and players reject the wrong one.
public enum SubtitleExport {
    public enum Format: String, Sendable {
        case srt
        case vtt
    }

    static let maximumCueSeconds: TimeInterval = 6
    static let maximumCueCharacters = 84
    static let maximumLineCharacters = 42
    static let minimumCueSeconds: TimeInterval = 1.0

    public static func render(
        _ format: Format,
        segments: [TranscriptSegment],
        speakers: [Speaker],
        correctionProvenance: TranscriptCorrectionExportProvenance? = nil,
        translationLanguage: String? = nil
    ) -> String {
        let correctedSegmentIDs = correctionProvenance.map {
            Set($0.sourceSegmentIDsByExportedSegmentID.keys)
        } ?? []
        let cues = cues(
            segments: segments,
            speakers: speakers,
            correctedSegmentIDs: correctedSegmentIDs)
        let provenanceNote = correctionProvenance.map(provenanceNote)
        switch format {
        case .srt:
            return cues.enumerated().map { index, cue in
                "\(index + 1)\n"
                    + "\(timestamp(cue.start, separator: ",")) --> "
                    + "\(timestamp(cue.end, separator: ","))\n"
                    + cue.displayText
            }.joined(separator: "\n\n") + "\n"
        case .vtt:
            let body = cues.map { cue in
                "\(timestamp(cue.start, separator: ".")) --> "
                    + "\(timestamp(cue.end, separator: "."))\n"
                    + escapeWebVTT(cue.displayText)
            }.joined(separator: "\n\n")
            let translationNote = translationLanguage.map {
                "NOTE Portavoz \(MeetingExporter.languageName($0)) translation, made on this Mac\n\n"
            } ?? ""
            let note = translationNote + (provenanceNote.map { $0 + "\n\n" } ?? "")
            return "WEBVTT\n\n" + note + body + "\n"
        }
    }

    private static func provenanceNote(
        _ provenance: TranscriptCorrectionExportProvenance
    ) -> String {
        "NOTE Portavoz transcript correction provenance\n"
            + "Accepted transcript revision: \(provenance.baseTranscriptRevision)\n"
            + "Correction revision: \(provenance.correctionRevision.rawValue)\n"
            + "Applied corrections: \(provenance.activeCorrectionIDs.count)\n"
            + "Corrected text is an overlay; original transcript and audio are unchanged."
    }

    struct Cue: Equatable {
        var start: TimeInterval
        var end: TimeInterval
        var speakerID: SpeakerID?
        var speaker: String?
        var text: String
        var isCorrected: Bool

        var prefix: String {
            SubtitleExport.cuePrefix(speaker: speaker, isCorrected: isCorrected)
        }

        var unwrappedDisplayText: String {
            prefix + text
        }

        var displayText: String {
            SubtitleCueSplitter.wrapTwoLines(prefix: prefix, text: text)
        }
    }

    /// Lexical rows only (the transcript-wide minimum bar). Consecutive rows
    /// merge while the same speaker keeps talking and the cue stays within
    /// caption limits; any single oversized row splits into caption-sized cues.
    static func cues(
        segments: [TranscriptSegment],
        speakers: [Speaker],
        correctedSegmentIDs: Set<UUID> = []
    ) -> [Cue] {
        let names = Dictionary(uniqueKeysWithValues: speakers.map {
            ($0.id, speakerName($0))
        })
        var cues: [Cue] = []
        var lastRowWasSplit = false
        for segment in segments {
            let text = inlineText(segment.text)
            guard TranscriptContentPolicy.hasLexicalContent(text) else { continue }
            let speaker = segment.speakerID.flatMap { names[$0] }
            let isCorrected = correctedSegmentIDs.contains(segment.id)
            let clampedStart = segment.startTime
            let clampedEnd = max(segment.endTime, segment.startTime)
            let firstPrefix = cuePrefix(speaker: speaker, isCorrected: isCorrected)
            let rowNeedsSplit = (clampedEnd - clampedStart) > maximumCueSeconds
                || firstPrefix.count + text.count > maximumCueCharacters

            if rowNeedsSplit {
                let continuationPrefix = cuePrefix(speaker: nil, isCorrected: isCorrected)
                let request = SubtitleCueSplitter.SplitRequest(
                    segment: segment,
                    sanitizedText: text,
                    clampedStart: clampedStart,
                    clampedEnd: clampedEnd,
                    speaker: speaker,
                    isCorrected: isCorrected,
                    firstPrefixLength: firstPrefix.count,
                    continuationPrefixLength: continuationPrefix.count)
                cues.append(contentsOf: SubtitleCueSplitter.split(request))
                lastRowWasSplit = true
                continue
            }

            if !lastRowWasSplit,
               var last = cues.last,
               last.speakerID == segment.speakerID,
               last.isCorrected == isCorrected,
               clampedEnd - last.start <= maximumCueSeconds,
               last.unwrappedDisplayText.count + text.count + 1 <= maximumCueCharacters {
                last.end = max(last.end, clampedEnd)
                last.text += " " + text
                cues[cues.count - 1] = last
            } else {
                cues.append(Cue(
                    start: clampedStart,
                    end: clampedEnd,
                    speakerID: segment.speakerID,
                    speaker: speaker,
                    text: text,
                    isCorrected: isCorrected))
            }
            lastRowWasSplit = false
        }
        return cues
    }

    static func cuePrefix(speaker: String?, isCorrected: Bool) -> String {
        let base = speaker.map { "\($0): " } ?? ""
        return isCorrected ? "[Corrected] \(base)" : base
    }

    /// Subtitle payload is line-oriented. Collapse every whitespace run so a
    /// transcript or user-assigned speaker name cannot inject a second line or
    /// cue, and neutralize the timestamp arrow in both fields.
    static func inlineText(_ value: String) -> String {
        var sanitized = value
        while sanitized.contains("-->") {
            sanitized = sanitized.replacingOccurrences(of: "-->", with: "->")
        }
        return sanitized
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
    }

    /// Escapes WebVTT cue text entities so speaker names or utterances like
    /// `R&D <sales>` are rendered literally instead of parsed as WebVTT tags.
    static func escapeWebVTT(_ value: String) -> String {
        value
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }

    private static func speakerName(_ speaker: Speaker) -> String {
        let preferred = speaker.isMe
            ? (speaker.displayName ?? "Me")
            : (speaker.displayName ?? speaker.label)
        let normalized = inlineText(preferred)
        if !normalized.isEmpty { return normalized }
        return speaker.isMe ? "Me" : inlineText(speaker.label)
    }

    /// Milliseconds from seconds without float drift at the boundary: the
    /// classic subtitle bug class is unit slippage (centiseconds read as
    /// milliseconds), so the math stays in integer milliseconds throughout.
    static func timestamp(_ seconds: TimeInterval, separator: String) -> String {
        let totalMilliseconds = Int((max(0, seconds) * 1000).rounded())
        let milliseconds = totalMilliseconds % 1000
        let totalSeconds = totalMilliseconds / 1000
        return String(
            format: "%02d:%02d:%02d%@%03d",
            totalSeconds / 3600, (totalSeconds / 60) % 60, totalSeconds % 60,
            separator, milliseconds)
    }
}

private enum SubtitleCueSplitter {
    private static let pauseBreakThreshold: TimeInterval = 0.3

    struct SplitRequest {
        let segment: TranscriptSegment
        let sanitizedText: String
        let clampedStart: TimeInterval
        let clampedEnd: TimeInterval
        let speaker: String?
        let isCorrected: Bool
        let firstPrefixLength: Int
        let continuationPrefixLength: Int
    }

    private struct Token {
        let text: String
        let hasLeadingSpace: Bool
        let startTime: TimeInterval
        let endTime: TimeInterval
    }

    private struct Metrics {
        let tokens: [Token]
        let isTimed: Bool
        let clampedStart: TimeInterval
        let clampedEnd: TimeInterval
        let totalDuration: TimeInterval
        let rawPrefix: [Int]
        let cumChars: [Int]
        let totalChars: Int
        let firstPrefixLength: Int
        let continuationPrefixLength: Int

        init(tokens: [Token], isTimed: Bool, request: SplitRequest) {
            var rawPrefix = [Int](repeating: 0, count: tokens.count + 1)
            var cumChars = [Int](repeating: 0, count: tokens.count + 1)
            for index in tokens.indices {
                let len = tokens[index].text.count
                let space = (index > 0 && tokens[index].hasLeadingSpace) ? 1 : 0
                rawPrefix[index + 1] = rawPrefix[index] + len + space
                cumChars[index + 1] = cumChars[index] + len
            }
            self.tokens = tokens
            self.isTimed = isTimed
            self.clampedStart = request.clampedStart
            self.clampedEnd = request.clampedEnd
            let rawDuration = request.clampedEnd - request.clampedStart
            let finiteBounds = request.clampedStart.isFinite
                && request.clampedEnd.isFinite
                && rawDuration.isFinite
            self.totalDuration = finiteBounds ? max(0, rawDuration) : 0
            self.rawPrefix = rawPrefix
            self.cumChars = cumChars
            self.totalChars = cumChars[tokens.count]
            self.firstPrefixLength = request.firstPrefixLength
            self.continuationPrefixLength = request.continuationPrefixLength
        }

        func pieceChars(_ start: Int, _ end: Int) -> Int {
            let leadingSpace = (start > 0 && tokens[start].hasLeadingSpace) ? 1 : 0
            return rawPrefix[end] - rawPrefix[start] - leadingSpace
        }

        func pieceDuration(_ start: Int, _ end: Int) -> TimeInterval {
            if isTimed {
                return max(0, tokens[end - 1].endTime - tokens[start].startTime)
            }
            guard totalChars > 0, totalDuration > 0 else { return 0 }
            return totalDuration * Double(cumChars[end] - cumChars[start]) / Double(totalChars)
        }

        func charBudget(isFirst: Bool) -> Int {
            max(0, SubtitleExport.maximumCueCharacters - (isFirst ? firstPrefixLength : continuationPrefixLength))
        }
    }

    private struct BalancedBreak<Position> {
        let target: Int
        private(set) var bestFit: (position: Position, diff: Int)?
        private(set) var bestAny: (position: Position, diff: Int)?

        mutating func consider(_ position: Position, line1: Int, line2: Int) {
            let diff = abs(line1 - target)
            if line1 <= SubtitleExport.maximumLineCharacters,
               line2 <= SubtitleExport.maximumLineCharacters,
               bestFit.map({ diff < $0.diff }) ?? true {
                bestFit = (position, diff)
            }
            if bestAny.map({ diff < $0.diff }) ?? true {
                bestAny = (position, diff)
            }
        }

        var chosen: Position? { bestFit?.position ?? bestAny?.position }
    }

    static func split(_ request: SplitRequest) -> [SubtitleExport.Cue] {
        let timed = timedTokens(for: request)
        let tokens = timed ?? untimedTokens(for: request.sanitizedText)
        guard !tokens.isEmpty else {
            return [SubtitleExport.Cue(
                start: request.clampedStart,
                end: request.clampedEnd,
                speakerID: request.segment.speakerID,
                speaker: request.speaker,
                text: request.sanitizedText,
                isCorrected: request.isCorrected)]
        }
        let metrics = Metrics(tokens: tokens, isTimed: timed != nil, request: request)
        var ranges = partitionRanges(metrics)
        rebalanceTrailingCue(&ranges, metrics: metrics)
        return buildCues(from: ranges, metrics: metrics, request: request)
    }

    private static func buildCues(
        from ranges: [Range<Int>],
        metrics: Metrics,
        request: SplitRequest
    ) -> [SubtitleExport.Cue] {
        var result: [SubtitleExport.Cue] = []
        result.reserveCapacity(ranges.count)
        var previousEnd: TimeInterval?
        for (index, range) in ranges.enumerated() {
            let (start, end) = cueBounds(for: range, metrics: metrics, previousEnd: previousEnd)
            previousEnd = end
            result.append(SubtitleExport.Cue(
                start: start,
                end: max(start, end),
                speakerID: request.segment.speakerID,
                speaker: index == 0 ? request.speaker : nil,
                text: joinTokens(metrics.tokens[range]),
                isCorrected: request.isCorrected))
        }
        return result
    }

    private static func cueBounds(
        for range: Range<Int>,
        metrics: Metrics,
        previousEnd: TimeInterval?
    ) -> (TimeInterval, TimeInterval) {
        if metrics.isTimed {
            let rawStart = metrics.tokens[range.lowerBound].startTime
            let start = previousEnd.map { max($0, rawStart) } ?? rawStart
            return (start, max(start, metrics.tokens[range.upperBound - 1].endTime))
        }
        guard metrics.totalChars > 0, metrics.totalDuration > 0, metrics.totalDuration.isFinite,
              metrics.clampedStart.isFinite, metrics.clampedEnd.isFinite else {
            return (metrics.clampedStart, metrics.clampedEnd)
        }
        let start = metrics.clampedStart
            + metrics.totalDuration * Double(metrics.cumChars[range.lowerBound]) / Double(metrics.totalChars)
        let end = range.upperBound == metrics.tokens.count
            ? metrics.clampedEnd
            : metrics.clampedStart
                + metrics.totalDuration * Double(metrics.cumChars[range.upperBound]) / Double(metrics.totalChars)
        guard start.isFinite, end.isFinite else {
            return (metrics.clampedStart, metrics.clampedEnd)
        }
        return (start, max(start, end))
    }

    private static func timedTokens(for request: SplitRequest) -> [Token]? {
        guard let words = request.segment.alignedWords,
              TimedWord.joinedText(words) == request.sanitizedText
        else { return nil }
        var tokens: [Token] = []
        tokens.reserveCapacity(words.count)
        var previousEnd: TimeInterval?
        for word in words {
            let cleaned = SubtitleExport.inlineText(word.text)
            guard !cleaned.isEmpty, cleaned == word.text,
                  word.startTime.isFinite, word.endTime.isFinite,
                  word.endTime >= word.startTime
            else { return nil }
            let start = min(max(word.startTime, request.clampedStart), request.clampedEnd)
            let end = min(max(word.endTime, start), request.clampedEnd)
            // Fall back to proportional timing when words overlap or go backward.
            if let previousEnd, start < previousEnd { return nil }
            previousEnd = end
            tokens.append(Token(
                text: cleaned,
                hasLeadingSpace: word.hasLeadingSpace,
                startTime: start,
                endTime: end))
        }
        return tokens.isEmpty ? nil : tokens
    }

    private static func untimedTokens(for text: String) -> [Token] {
        let spaceSeparated = text.split(separator: " ", omittingEmptySubsequences: true)
        var tokens: [Token] = []
        tokens.reserveCapacity(spaceSeparated.count)
        for (index, part) in spaceSeparated.enumerated() {
            let word = String(part)
            if TranscriptDiscontinuitySplitter.containsUnspacedScript(word) {
                let units = TranscriptDiscontinuitySplitter.unspacedUnits(for: word)
                for (unitIndex, unit) in units.enumerated() {
                    tokens.append(Token(
                        text: unit,
                        hasLeadingSpace: index > 0 && unitIndex == 0,
                        startTime: 0,
                        endTime: 0))
                }
            } else {
                tokens.append(Token(
                    text: word,
                    hasLeadingSpace: index > 0,
                    startTime: 0,
                    endTime: 0))
            }
        }
        return tokens
    }

    private static func joinTokens(_ tokens: ArraySlice<Token>) -> String {
        var result = ""
        for (offset, token) in tokens.enumerated() {
            if offset > 0 && token.hasLeadingSpace {
                result.append(" ")
            }
            result.append(token.text)
        }
        return result
    }

    private static func partitionRanges(_ metrics: Metrics) -> [Range<Int>] {
        var ranges: [Range<Int>] = []
        var start = 0
        let count = metrics.tokens.count
        while start < count {
            let charBudget = metrics.charBudget(isFirst: start == 0)
            // Always admit at least one token so oversized words or prefixes terminate.
            var limitEnd = start + 1
            while limitEnd < count {
                let candidateEnd = limitEnd + 1
                if metrics.pieceChars(start, candidateEnd) <= charBudget,
                   metrics.pieceDuration(start, candidateEnd) <= SubtitleExport.maximumCueSeconds {
                    limitEnd = candidateEnd
                } else {
                    break
                }
            }
            if limitEnd == count {
                ranges.append(start..<limitEnd)
                break
            }
            let chosenEnd = bestBreakEnd(start: start, limitEnd: limitEnd, charBudget: charBudget, metrics: metrics)
            ranges.append(start..<chosenEnd)
            start = chosenEnd
        }
        return ranges
    }

    private static func bestBreakEnd(
        start: Int,
        limitEnd: Int,
        charBudget: Int,
        metrics: Metrics
    ) -> Int {
        let windowCount = limitEnd - start
        guard windowCount > 1 else { return limitEnd }
        let lastThirdStart = start + max(1, (windowCount * 2) / 3)
        let usesTimeFloor = metrics.totalDuration > 0
        let minCharBreak = charBudget / 3

        var bestSentence: Int?
        var bestClause: Int?
        var bestPause: (end: Int, gap: TimeInterval)?

        var end = limitEnd
        while end > start + 1 {
            let meetsFloor = usesTimeFloor
                ? metrics.pieceDuration(start, end) >= SubtitleExport.minimumCueSeconds
                : metrics.pieceChars(start, end) >= minCharBreak
            if meetsFloor {
                let rank = trailingBreakRank(metrics.tokens[end - 1].text)
                if rank == 2 && bestSentence == nil {
                    bestSentence = end
                } else if rank == 1 && bestClause == nil {
                    bestClause = end
                }
            }
            if meetsFloor, metrics.isTimed, end >= lastThirdStart, end < metrics.tokens.count {
                let gap = metrics.tokens[end].startTime - metrics.tokens[end - 1].endTime
                if gap >= pauseBreakThreshold,
                   bestPause.map({ gap > $0.gap }) ?? true {
                    bestPause = (end, gap)
                }
            }
            end -= 1
        }
        return bestSentence ?? bestClause ?? bestPause?.end ?? limitEnd
    }

    private static func rebalanceTrailingCue(_ ranges: inout [Range<Int>], metrics: Metrics) {
        guard ranges.count >= 2 else { return }
        let prev = ranges[ranges.count - 2]
        let last = ranges[ranges.count - 1]
        guard prev.count > 1,
              metrics.pieceDuration(last.lowerBound, last.upperBound) < SubtitleExport.minimumCueSeconds
        else { return }
        let lastBudget = metrics.charBudget(isFirst: false)
        var candidate = prev.upperBound - 1
        while candidate > prev.lowerBound {
            let newLastDuration = metrics.pieceDuration(candidate, last.upperBound)
            if newLastDuration > SubtitleExport.maximumCueSeconds { break }
            if metrics.pieceChars(candidate, last.upperBound) > lastBudget { break }
            let newPrevDuration = metrics.pieceDuration(prev.lowerBound, candidate)
            if newPrevDuration >= SubtitleExport.minimumCueSeconds,
               newLastDuration >= SubtitleExport.minimumCueSeconds {
                ranges[ranges.count - 2] = prev.lowerBound..<candidate
                ranges[ranges.count - 1] = candidate..<last.upperBound
                return
            }
            candidate -= 1
        }
    }

    private static func trailingBreakRank(_ token: String) -> Int {
        var index = token.endIndex
        while index > token.startIndex {
            let prev = token.index(before: index)
            let char = token[prev]
            if "\"')]}»”’」』".contains(char) {
                index = prev
                continue
            }
            if ".?!…。？！".contains(char) { return 2 }
            if ",;:、，；：".contains(char) { return 1 }
            return 0
        }
        return 0
    }

    /// Wraps a cue into at most two balanced lines when it exceeds
    /// `maximumLineCharacters`. Breaks only inside `text`, never after the
    /// speaker or `[Corrected]` prefix.
    static func wrapTwoLines(prefix: String, text: String) -> String {
        let full = prefix + text
        guard full.count > SubtitleExport.maximumLineCharacters else { return full }
        let spaced = text.contains(" ")
            ? wrapSpaced(prefix: prefix, text: text, totalLen: full.count)
            : nil
        if let spaced, spaced.fits { return spaced.value }
        if TranscriptDiscontinuitySplitter.containsUnspacedScript(text) {
            let unspaced = wrapUnspaced(prefix: prefix, text: text, totalLen: full.count)
            if let unspaced, unspaced.fits { return unspaced.value }
            return spaced?.value ?? unspaced?.value ?? full
        }
        return spaced?.value ?? full
    }

    private static func wrapSpaced(prefix: String, text: String, totalLen: Int) -> (value: String, fits: Bool)? {
        var tracker = BalancedBreak<String.Index>(target: totalLen / 2)
        let prefixLen = prefix.count
        var charsBefore = 0
        var idx = text.startIndex
        while idx < text.endIndex {
            if text[idx] == " " {
                let line1 = prefixLen + charsBefore
                tracker.consider(idx, line1: line1, line2: totalLen - line1 - 1)
            }
            charsBefore += 1
            idx = text.index(after: idx)
        }
        guard let chosen = tracker.chosen else { return nil }
        return (prefix + text[..<chosen] + "\n" + text[text.index(after: chosen)...], tracker.bestFit != nil)
    }

    private static func wrapUnspaced(prefix: String, text: String, totalLen: Int) -> (value: String, fits: Bool)? {
        let units = TranscriptDiscontinuitySplitter.unspacedUnits(for: text)
        guard units.count >= 2 else { return nil }
        var tracker = BalancedBreak<Int>(target: totalLen / 2)
        let prefixLen = prefix.count
        var charsBefore = 0
        for unitIndex in 1..<units.count {
            let previous = units[unitIndex - 1]
            charsBefore += previous.count
            let dropped = previous.hasSuffix(" ") ? 1 : 0
            let line1 = prefixLen + charsBefore - dropped
            tracker.consider(unitIndex, line1: line1, line2: totalLen - prefixLen - charsBefore)
        }
        guard let chosen = tracker.chosen else { return nil }
        let left = units[..<chosen].joined()
        let trimmedLeft = left.hasSuffix(" ") ? String(left.dropLast()) : left
        return (prefix + trimmedLeft + "\n" + units[chosen...].joined(), tracker.bestFit != nil)
    }
}
