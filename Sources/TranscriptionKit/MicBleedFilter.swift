import Foundation
import PortavozCore

/// Removes speaker bleed from the refined microphone channel.
///
/// With speakers, the microphone hears the room while the system tap records
/// the same remote speech directly. The microphone copy can be loud enough for
/// Whisper's batch pass to transcribe. Every such segment lands on the "Me"
/// speaker and poisons who-said-what (field evidence, Jul 10: a user who barely
/// spoke showed 52% talk time after refine).
///
/// The tell is textual: a mic segment whose words already appear in the
/// system channel around the same instant is the room, not the user — the
/// system tap records the meeting audio directly, so bleed is always a
/// (noisier) copy of something the system channel has.
public enum MicBleedFilter {
    /// Fraction of a mic segment's words that must appear in the
    /// overlapping system text for a long (>= 5 words) segment to count as bleed.
    static let containmentThreshold = 0.6
    /// Minimum word count for the broad unordered bag-of-words fallback.
    static let longFallbackMinWords = 5
    /// Seconds of slack around the mic segment when collecting system text
    /// (transcription timestamps drift a little between engines).
    static let overlapSlackSeconds: TimeInterval = 3

    /// Maximum gap between adjacent nearby system segments that may still form
    /// a contiguous phrase for 3–4 word echo matching across chunk boundaries.
    static let maxStreamJoinGapSeconds: TimeInterval = 1.0

    public static func filter(
        microphone: [TranscriptSegment],
        system: [TranscriptSegment]
    ) -> [TranscriptSegment] {
        guard !system.isEmpty else { return microphone }
        return microphone.filter { !isBleed($0, system: system) }
    }

    static func isBleed(_ mic: TranscriptSegment, system: [TranscriptSegment]) -> Bool {
        guard mic.startTime.isFinite, mic.endTime.isFinite else { return false }
        let micWords = words(mic.text)
        let nearby = system.filter {
            $0.startTime.isFinite && $0.endTime.isFinite
                && $0.startTime < mic.endTime + overlapSlackSeconds
                && $0.endTime > mic.startTime - overlapSlackSeconds
        }
        let copiesFigure = repeatsRemoteFigure(mic, in: nearby)
        // A single word is too little evidence ("yes", "no", a name). Two
        // words are admitted only when both channels cover the same instant
        // and the normalized phrases are exact copies.
        guard !copiesFigure, micWords.count >= 2 else { return copiesFigure }
        var foundDivergentCrossTalk = false

        for segment in nearby {
            let remoteWords = words(segment.text)
            guard !remoteWords.isEmpty else { continue }
            let actuallyOverlaps =
                min(mic.endTime, segment.endTime) > max(mic.startTime, segment.startTime)

            if actuallyOverlaps, micWords == remoteWords {
                return true
            }

            // Live engines report overlapping rolling windows. A direct
            // system row may therefore contain only the trailing edge of the
            // noisier microphone copy ("...do it right now" / "it right
            // now"). Three contiguous edge words plus real time overlap are
            // stronger evidence than bag-of-words containment alone.
            if actuallyOverlaps,
                longestContiguousEdgeOverlap(micWords, remoteWords) >= 3 {
                return true
            }

            // A large shared opener or conclusion can still be two people
            // disagreeing at the same instant ("ship Friday" / "ship
            // Monday"). Remember that evidence until every direct row has
            // been checked for an exact or directional echo match; the broad
            // bag-of-words fallback below must never erase the disagreement.
            if actuallyOverlaps,
                hasDivergentSameEdgeOverlap(micWords, remoteWords) {
                foundDivergentCrossTalk = true
            }
        }

        // The broader containment fallback is intentionally reserved for
        // three or more words. Batch ASR timestamps can drift enough that two
        // copies no longer overlap exactly.
        guard micWords.count >= 3 else { return false }
        guard !foundDivergentCrossTalk else { return false }
        if micWords.count < longFallbackMinWords {
            let sortedNearby = nearby.sorted { ($0.startTime, $0.endTime) < ($1.startTime, $1.endTime) }
            return contiguousStreams(from: sortedNearby).contains { stream in
                matchesCompactOrderedSpan(micWords, in: stream)
            }
        }
        var systemWords = Set<String>()
        for segment in nearby {
            systemWords.formUnion(words(segment.text))
        }
        guard !systemWords.isEmpty else { return false }
        let contained = micWords.filter(systemWords.contains).count
        return Double(contained) / Double(micWords.count) >= containmentThreshold
    }

    /// A figure alone is copied when an overlapping system row says it.
    private static func repeatsRemoteFigure(
        _ mic: TranscriptSegment, in system: [TranscriptSegment]
    ) -> Bool {
        let wanted = figures(mic.text)
        guard mic.text.contains(where: \.isNumber),
            !mic.text.contains(where: \.isLetter) || wanted.count == 1
        else { return false }
        return system.contains {
            min(mic.endTime, $0.endTime) > max(mic.startTime, $0.startTime)
                && figures($0.text).contains(wanted)
        }
    }

    private static func figures(_ text: String) -> [[String]] {
        text.split(whereSeparator: \.isWhitespace).map { words(String($0)) }.filter { !$0.isEmpty }
    }

    /// Groups nearby system segments into contiguous word streams split at
    /// pauses (> 1 s) so chunk-boundary echoes match without fabricating
    /// synthetic bigrams across separate sentences.
    private static func contiguousStreams(from sorted: [TranscriptSegment]) -> [[String]] {
        var streams: [[String]] = []
        var current: [String] = []
        var lastEnd: TimeInterval?
        for segment in sorted {
            let tokens = words(segment.text)
            guard !tokens.isEmpty else { continue }
            if let end = lastEnd, segment.startTime - end > maxStreamJoinGapSeconds {
                if !current.isEmpty { streams.append(current) }
                current = tokens
            } else {
                current.append(contentsOf: tokens)
            }
            lastEnd = max(lastEnd ?? segment.endTime, segment.endTime)
        }
        if !current.isEmpty { streams.append(current) }
        return streams
    }

    /// Language-agnostic check for 3–4 word utterances: requires >= 75% of the
    /// mic words in order (exact LCS) inside a tight window (at most one extra
    /// remote word) plus a contiguous bigram, so scattered common words never
    /// delete short replies while echoes split across adjacent chunks still match.
    private static func matchesCompactOrderedSpan(
        _ micWords: [String],
        in stream: [String]
    ) -> Bool {
        let requiredMatches = (micWords.count * 3 + 3) / 4
        let maxWindow = micWords.count + 1
        guard stream.count >= requiredMatches else { return false }

        for start in stream.indices {
            let limit = min(stream.count, start + maxWindow)
            guard limit - start >= requiredMatches else { break }
            let window = stream[start..<limit]
            if lcsLength(micWords, window) >= requiredMatches,
               hasContiguousBigram(micWords, in: window) {
                return true
            }
        }
        return false
    }

    private static func lcsLength(
        _ needle: [String],
        _ window: ArraySlice<String>
    ) -> Int {
        var previous = Array(repeating: 0, count: window.count + 1)
        var current = previous
        for word in needle {
            for (offset, candidate) in window.enumerated() {
                if word == candidate {
                    current[offset + 1] = previous[offset] + 1
                } else {
                    current[offset + 1] = max(previous[offset + 1], current[offset])
                }
            }
            swap(&previous, &current)
            for index in current.indices { current[index] = 0 }
        }
        return previous[window.count]
    }

    private static func hasContiguousBigram(
        _ needle: [String],
        in window: ArraySlice<String>
    ) -> Bool {
        guard needle.count >= 2, window.count >= 2 else { return false }
        for index in 0..<(needle.count - 1) {
            let first = needle[index]
            let second = needle[index + 1]
            var scan = window.startIndex
            let last = window.index(before: window.endIndex)
            while scan < last {
                let next = window.index(after: scan)
                if window[scan] == first && window[next] == second {
                    return true
                }
                scan = next
            }
        }
        return false
    }

    private static func longestContiguousEdgeOverlap(
        _ left: [String],
        _ right: [String]
    ) -> Int {
        let maximum = min(left.count, right.count)
        guard maximum > 0 else { return 0 }

        // Only the two directional continuations are bleed evidence: one
        // row's trailing edge is the other's leading edge (rolling windows
        // truncating the same utterance). They also subsume full containment,
        // because an entire shorter row equals both its own prefix and
        // suffix. Same-edge partial matches must NOT count: cross-talk is
        // exactly when both channels carry distinct speech at once ("so i
        // think we can…" vs "so i think that's premature"), and matching a
        // shared opener would erase the user's real words from the record.
        for length in stride(from: maximum, through: 1, by: -1) {
            if left.suffix(length).elementsEqual(right.prefix(length))
                || right.suffix(length).elementsEqual(left.prefix(length)) {
                return length
            }
        }
        return 0
    }

    private static func hasDivergentSameEdgeOverlap(
        _ left: [String],
        _ right: [String]
    ) -> Bool {
        let maximum = min(left.count, right.count)
        guard maximum > 3 else { return false }

        // Exclude full containment by requiring real content on both sides of
        // the shared edge. Compute each common edge once so this safety check
        // remains linear even for unusually long ASR windows.
        var sharedPrefix = 0
        while sharedPrefix < maximum,
            left[sharedPrefix] == right[sharedPrefix] {
            sharedPrefix += 1
        }
        if sharedPrefix >= 3,
            sharedPrefix < left.count,
            sharedPrefix < right.count {
            return true
        }

        var sharedSuffix = 0
        while sharedSuffix < maximum,
            left[left.count - sharedSuffix - 1]
                == right[right.count - sharedSuffix - 1] {
            sharedSuffix += 1
        }
        return sharedSuffix >= 3
            && sharedSuffix < left.count
            && sharedSuffix < right.count
    }

    /// Lowercase, diacritic-folded words. An English contraction keeps only its
    /// stem ("we'll" -> "we", "can't" -> "can"), so it matches its bare word but
    /// never "well"; elisions and names ("c'est", "O'Brien") stay whole.
    private static func words(_ text: String) -> [String] {
        let folded = text.folding(
            options: [.caseInsensitive, .diacriticInsensitive],
            locale: Locale(identifier: "en_US_POSIX"))
        let scalars = Array(folded.unicodeScalars)
        var tokens: [String] = []
        var current = String.UnicodeScalarView()
        let apostrophes: Set<Unicode.Scalar> = ["'", "\u{2019}", "\u{2018}", "\u{02BC}"]
        let lexical = CharacterSet.letters.union(.decimalDigits)

        for (index, scalar) in scalars.enumerated() {
            if lexical.contains(scalar) {
                current.append(scalar)
            } else if apostrophes.contains(scalar),
                      !current.isEmpty,
                      index + 1 < scalars.count,
                      lexical.contains(scalars[index + 1]) {
                current.append("'")
            } else if !current.isEmpty {
                tokens.append(String(current))
                current.removeAll(keepingCapacity: true)
            }
        }
        if !current.isEmpty {
            tokens.append(String(current))
        }
        return tokens.map(contractionStem)
    }

    private static let irregularContractions = ["can't": "can", "won't": "will", "shan't": "shall"]
    private static let contractionSuffixes = ["n't", "'ll", "'re", "'ve", "'d", "'s", "'m"]

    private static func contractionStem(_ token: String) -> String {
        if let bare = irregularContractions[token] { return bare }
        guard let suffix = contractionSuffixes.first(where: { token.hasSuffix($0) && token.count > $0.count })
        else { return token }
        return String(token.dropLast(suffix.count))
    }
}
