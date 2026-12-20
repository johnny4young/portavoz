import Foundation

/// Ephemeral live-stream semantics. Absent means the existing append-only
/// delta contract; owned tokens specify joining without text-based deduplication.
/// Range revisions may update a preview but cannot become
/// canonical transcript evidence until finalized.
public enum LiveTranscriptUpdateMode: String, Codable, Sendable {
    case rangeRevision
    /// Replaceable producer-owned suffix. Empty text explicitly clears it;
    /// a leading space preserves its joining boundary without overlap guesses.
    case tokenPreview
    /// Tokens whose replay ownership was resolved by the producer. Textual
    /// suffix/prefix matching must not delete an admitted spoken repetition.
    case tokenDelta
    /// The first owned token continues the preceding word (SentencePiece).
    case tokenContinuation
}

/// One timed word or unspaced token inside a `TranscriptSegment`.
/// Transient decode metadata excluded from `Codable` and SQLite storage.
public struct TimedWord: Equatable, Sendable {
    public let text: String
    public let startTime: TimeInterval
    public let endTime: TimeInterval
    /// Derived from the upstream word-boundary marker ("▁" or leading space).
    public let hasLeadingSpace: Bool
    /// True when timestamps were synthesized rather than aligned from audio.
    public let isInterpolated: Bool

    public init(
        text: String,
        startTime: TimeInterval,
        endTime: TimeInterval,
        hasLeadingSpace: Bool = true,
        isInterpolated: Bool = false
    ) {
        self.text = text
        self.startTime = startTime
        self.endTime = endTime
        self.hasLeadingSpace = hasLeadingSpace
        self.isInterpolated = isInterpolated
    }

    /// Rebuilds text from a word slice while honoring each word's leading-space boundary.
    public static func joinedText(_ words: [TimedWord]) -> String {
        var result = ""
        for (offset, word) in words.enumerated() {
            if offset > 0 && word.hasLeadingSpace {
                result.append(" ")
            }
            result.append(word.text)
        }
        return result
    }
}

/// A segment of transcribed speech, attributed to a speaker and a channel.
/// The `speakerID` may be nil while diarization is still resolving; the
/// channel is always known at capture time.
public struct TranscriptSegment: Codable, Sendable, Identifiable {
    public let id: UUID
    public let meetingID: MeetingID
    public var speakerID: SpeakerID?
    public let channel: AudioChannel
    public var text: String
    /// Original pre-rewrite ASR text when vocabulary normalization mutated `text`.
    /// Local audit data: left out of Codable so sync and bundles never carry it.
    public var rawText: String?
    /// BCP-47 language tag of the spoken text (e.g. "en", "es").
    public var language: String?
    public let startTime: TimeInterval
    public let endTime: TimeInterval
    public var confidence: Double?
    /// Whether this segment is a live partial (may still change) or final.
    public var isFinal: Bool
    /// Present only while transporting a range-revising live engine result.
    /// Storage adapters intentionally persist transcript facts, not this
    /// transient preview instruction.
    public var liveUpdateMode: LiveTranscriptUpdateMode?
    /// Transient word-level timings emitted by batch engines that support them.
    /// Excluded from `Codable` so sync, bundles, and SQLite stay unchanged.
    public var words: [TimedWord]?

    private enum CodingKeys: String, CodingKey {
        case id, meetingID, speakerID, channel, text, language
        case startTime, endTime, confidence, isFinal
    }

    public init(
        id: UUID = UUID(),
        meetingID: MeetingID,
        speakerID: SpeakerID? = nil,
        channel: AudioChannel,
        text: String,
        rawText: String? = nil,
        language: String? = nil,
        startTime: TimeInterval,
        endTime: TimeInterval,
        confidence: Double? = nil,
        isFinal: Bool = false,
        liveUpdateMode: LiveTranscriptUpdateMode? = nil,
        words: [TimedWord]? = nil
    ) {
        self.id = id
        self.meetingID = meetingID
        self.speakerID = speakerID
        self.channel = channel
        self.text = text
        self.rawText = rawText
        self.language = language
        self.startTime = startTime
        self.endTime = endTime
        self.confidence = confidence
        self.isFinal = isFinal
        self.liveUpdateMode = liveUpdateMode
        self.words = words
    }
}

/// Alignment eligibility of a `TranscriptSegment`'s word timings.
public enum SegmentWordAlignment: Equatable, Sendable {
    /// Ordered by fixed precedence in `TranscriptSegment.wordAlignment`:
    /// `rewritten` -> `noWords` -> `interpolated` -> `nonFinite` -> `textMismatch`.
    public enum UnavailableReason: String, Equatable, Sendable {
        case rewritten
        case noWords
        case interpolated
        case nonFinite
        case textMismatch
    }

    case aligned([TimedWord])
    case unavailable(UnavailableReason)
}

public extension TranscriptSegment {
    /// Resolves whether this segment carries real, finite word timings aligned
    /// to its trimmed text.
    ///
    /// Precedence is fixed by contract:
    /// `rewritten` (`rawText != nil`) -> `noWords` -> `interpolated` -> `nonFinite` -> `textMismatch`.
    var wordAlignment: SegmentWordAlignment {
        if rawText != nil {
            return .unavailable(.rewritten)
        }
        guard let words, !words.isEmpty else {
            return .unavailable(.noWords)
        }
        if words.contains(where: \.isInterpolated) {
            return .unavailable(.interpolated)
        }
        if words.contains(where: { !$0.startTime.isFinite || !$0.endTime.isFinite }) {
            return .unavailable(.nonFinite)
        }
        let trimmedText = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedText.isEmpty,
              !words.contains(where: { $0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }),
              TimedWord.joinedText(words) == trimmedText
        else {
            return .unavailable(.textMismatch)
        }
        return .aligned(words)
    }

    var alignedWords: [TimedWord]? {
        if case .aligned(let words) = wordAlignment { return words }
        return nil
    }
}

/// One observed participant in a meeting. `isMe` is resolved from the
/// microphone channel (hardware truth) or from the user's enrolled voiceprint.
/// `personID` is a separately confirmed cross-meeting identity; diarization,
/// calendar candidates, and voice matches never populate it automatically.
public struct Speaker: Codable, Sendable, Identifiable {
    public var id: SpeakerID
    public let meetingID: MeetingID
    /// Diarization label before a name is known (e.g. "Speaker 2").
    public var label: String
    /// Meeting-local human name, accepted from a suggestion or entered by the user.
    public var displayName: String?
    public var isMe: Bool
    public var personID: PersonID?

    public init(
        id: SpeakerID = SpeakerID(),
        meetingID: MeetingID,
        label: String,
        displayName: String? = nil,
        isMe: Bool = false,
        personID: PersonID? = nil
    ) {
        self.id = id
        self.meetingID = meetingID
        self.label = label
        self.displayName = displayName
        self.isMe = isMe
        self.personID = personID
    }
}
