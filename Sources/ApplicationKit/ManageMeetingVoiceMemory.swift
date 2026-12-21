import DiarizationKit
import Foundation
import PortavozCore

public struct MeetingVoiceSuggestion: Equatable, Sendable {
    public let speakerLabel: String
    public let name: String
    public let distance: Float
    public let runnerUpDistance: Float?
    /// Remote-channel speech the speaker contributed to this meeting.
    public let speechSeconds: Double

    public init(
        speakerLabel: String, name: String, distance: Float,
        runnerUpDistance: Float? = nil, speechSeconds: Double = 0
    ) {
        self.speakerLabel = speakerLabel
        self.name = name
        self.distance = distance
        self.runnerUpDistance = runnerUpDistance
        self.speechSeconds = speechSeconds
    }

    /// Clears the stricter bar for naming the speaker without a tap.
    public var isAutoAssignable: Bool {
        VoiceMatcher.isAutoAssignable(
            distance: distance, runnerUpDistance: runnerUpDistance, speechSeconds: speechSeconds)
    }
}

/// One voice that sounds like another in the same meeting.
public struct MeetingVoiceMergeSuggestion: Equatable, Sendable {
    public let speakerLabel: String
    public let intoLabel: String
    public let distance: Float
    public let runnerUpDistance: Float?

    public init(speakerLabel: String, intoLabel: String, distance: Float, runnerUpDistance: Float? = nil) {
        self.speakerLabel = speakerLabel
        self.intoLabel = intoLabel
        self.distance = distance
        self.runnerUpDistance = runnerUpDistance
    }
}

public protocol RememberedVoiceMemory: Sendable {
    func rememberedVoices() async throws -> [RememberedVoice]
    func rememberVoice(_ voice: RememberedVoice) async throws
}

public protocol MeetingVoiceprintExtracting: Sendable {
    func extractVoiceprints(
        from detail: MeetingLibraryDetail,
        speakerLabels: [String]
    ) async throws -> [String: Voiceprint]
}

/// The user's confirmation that a participant knows their voice is saved. A
/// voice cannot be remembered without one.
public struct VoiceConsent: Equatable, Sendable {
    public let confirmedAt: Date
    public let note: String?
    /// Nil keeps the voice until the user forgets it.
    public let expiresAt: Date?

    public init(confirmedAt: Date, note: String? = nil, expiresAt: Date?) {
        self.confirmedAt = confirmedAt
        self.note = note
        self.expiresAt = expiresAt
    }
}

public enum ManageMeetingVoiceMemoryAction: Sendable {
    case suggestions(meetingID: MeetingID)
    case mergeSuggestions(meetingID: MeetingID)
    case canRemember(name: String)
    case remember(meetingID: MeetingID, speakerID: SpeakerID, consent: VoiceConsent)
}

public struct ManageMeetingVoiceMemoryRequest: Sendable {
    public let action: ManageMeetingVoiceMemoryAction

    public init(action: ManageMeetingVoiceMemoryAction) {
        self.action = action
    }
}

public enum ManageMeetingVoiceMemoryResult: Equatable, Sendable {
    case suggestions([MeetingVoiceSuggestion])
    case mergeSuggestions([MeetingVoiceMergeSuggestion])
    case canRemember(Bool)
    case remembered
    case insufficientAudio
}

public enum ManageMeetingVoiceMemoryError: Error, Equatable, LocalizedError, Sendable {
    case meetingNotFound
    case namedSpeakerNotFound

    public var errorDescription: String? {
        switch self {
        case .meetingNotFound:
            "The meeting no longer exists."
        case .namedSpeakerNotFound:
            "Choose a named participant before remembering their voice."
        }
    }
}

/// Owns cross-meeting voice suggestion and explicit memory policy. The
/// concrete encrypted gallery, recording paths, and diarization model remain
/// outer adapters; this use case never mutates a speaker itself.
public struct ManageMeetingVoiceMemory: ApplicationUseCase {
    private let library: QueryMeetingLibrary
    private let memory: any RememberedVoiceMemory
    private let extractor: any MeetingVoiceprintExtracting

    public init(
        library: QueryMeetingLibrary,
        memory: any RememberedVoiceMemory,
        extractor: any MeetingVoiceprintExtracting
    ) {
        self.library = library
        self.memory = memory
        self.extractor = extractor
    }

    public func execute(
        _ request: ManageMeetingVoiceMemoryRequest
    ) async throws -> ManageMeetingVoiceMemoryResult {
        switch request.action {
        case .suggestions(let meetingID):
            return try await suggestions(for: meetingID)
        case .mergeSuggestions(let meetingID):
            return try await mergeSuggestions(for: meetingID)
        case .canRemember(let name):
            let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty else { return .canRemember(false) }
            guard let voices = try? await memory.rememberedVoices() else {
                return .canRemember(true)
            }
            return .canRemember(!voices.contains {
                $0.name.compare(name, options: .caseInsensitive) == .orderedSame
            })
        case .remember(let meetingID, let speakerID, let consent):
            return try await remember(meetingID: meetingID, speakerID: speakerID, consent: consent)
        }
    }
}

private extension ManageMeetingVoiceMemory {
    func suggestions(
        for meetingID: MeetingID
    ) async throws -> ManageMeetingVoiceMemoryResult {
        guard let detail = try await library.detail(meetingID) else {
            throw ManageMeetingVoiceMemoryError.meetingNotFound
        }
        let merged = Set(MeetingVoiceMerges.merged(
            segments: detail.segments, corrections: detail.corrections,
            meetingID: meetingID, revision: detail.meeting.transcriptRevision,
            speakers: detail.speakers).map(\.voiceID))
        let targets = detail.speakers.filter {
            !$0.isMe && $0.displayName == nil && !merged.contains($0.id)
        }
        guard !targets.isEmpty,
              let voices = try? await memory.rememberedVoices(),
              !voices.isEmpty,
              let prints = try? await extractor.extractVoiceprints(
                from: detail,
                speakerLabels: targets.map(\.label)),
              !prints.isEmpty
        else { return .suggestions([]) }

        let matches = VoiceMatcher.matches(
            speakers: prints.map { ($0.key, $0.value.embedding) },
            gallery: voices)
        let speech = Self.remoteSpeechSeconds(in: detail)
        return .suggestions(matches.map {
            MeetingVoiceSuggestion(
                speakerLabel: $0.voiceLabel,
                name: $0.name,
                distance: $0.distance,
                runnerUpDistance: $0.runnerUpDistance,
                speechSeconds: speech[$0.voiceLabel] ?? 0)
        })
    }

    /// Never offers to fold two voices the person already named differently,
    /// or a voice already folded into another.
    func mergeSuggestions(
        for meetingID: MeetingID
    ) async throws -> ManageMeetingVoiceMemoryResult {
        guard let detail = try await library.detail(meetingID) else {
            throw ManageMeetingVoiceMemoryError.meetingNotFound
        }
        let merged = Set(MeetingVoiceMerges.merged(
            segments: detail.segments, corrections: detail.corrections,
            meetingID: meetingID, revision: detail.meeting.transcriptRevision,
            speakers: detail.speakers).map(\.voiceID))
        let voices = detail.speakers.filter { !$0.isMe && !merged.contains($0.id) }
        var seenLabels: Set<String> = []
        let uniqueLabels = voices.map(\.label).filter { seenLabels.insert($0).inserted }
        guard uniqueLabels.count >= 2 else { return .mergeSuggestions([]) }
        let prints: [String: Voiceprint]
        do {
            prints = try await extractor.extractVoiceprints(
                from: detail, speakerLabels: uniqueLabels)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            return .mergeSuggestions([])
        }
        guard prints.count >= 2 else { return .mergeSuggestions([]) }

        let names = Dictionary(
            voices.map { ($0.label, Self.normalizedName($0.displayName)) },
            uniquingKeysWith: { first, _ in first })
        // A name the person gave outranks talk time: the unnamed voice folds into it.
        let speech = Self.remoteSpeechSeconds(in: detail)
        let priority = Dictionary(
            voices.map { voice in
                let nameBoost: Double = names[voice.label].flatMap({ $0 }) == nil ? 0 : 1_000_000
                return (voice.label, (speech[voice.label] ?? 0) + nameBoost)
            },
            uniquingKeysWith: { first, _ in first })
        let suggestions = VoiceMergeAdvisor.suggestions(
            voiceprints: prints.mapValues(\.embedding),
            speechSeconds: priority,
            canMerge: { voiceLabel, intoLabel in
                let voiceName = names[voiceLabel].flatMap { $0 }
                let intoName = names[intoLabel].flatMap { $0 }
                if voiceName != nil && intoName == nil { return false }
                if let voiceName, let intoName {
                    return voiceName.caseInsensitiveCompare(intoName) == .orderedSame
                }
                return true
            })
        return .mergeSuggestions(suggestions.map {
            MeetingVoiceMergeSuggestion(
                speakerLabel: $0.voiceLabel, intoLabel: $0.intoLabel,
                distance: $0.distance, runnerUpDistance: $0.runnerUpDistance)
        })
    }

    private static func normalizedName(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty
        else { return nil }
        return trimmed
    }

    func remember(
        meetingID: MeetingID,
        speakerID: SpeakerID,
        consent: VoiceConsent
    ) async throws -> ManageMeetingVoiceMemoryResult {
        guard let detail = try await library.detail(meetingID) else {
            throw ManageMeetingVoiceMemoryError.meetingNotFound
        }
        guard let speaker = detail.speakers.first(where: {
            $0.id == speakerID && !$0.isMe
        }), let name = speaker.displayName, !name.isEmpty else {
            throw ManageMeetingVoiceMemoryError.namedSpeakerNotFound
        }
        guard let prints = try? await extractor.extractVoiceprints(
            from: detail,
            speakerLabels: [speaker.label]),
            let voiceprint = prints[speaker.label]
        else { return .insufficientAudio }

        try await memory.rememberVoice(RememberedVoice(
            name: name,
            embedding: voiceprint.embedding,
            consentedAt: consent.confirmedAt,
            consentNote: consent.note,
            expiresAt: consent.expiresAt))
        return .remembered
    }
}

extension ManageMeetingVoiceMemory {
    /// Same rows the voiceprint is extracted from: remote channel only.
    static func remoteSpeechSeconds(in detail: MeetingLibraryDetail) -> [String: Double] {
        let labels = Dictionary(uniqueKeysWithValues: detail.speakers.map { ($0.id, $0.label) })
        var seconds: [String: Double] = [:]
        for segment in detail.segments where segment.channel == .system && segment.endTime > segment.startTime {
            guard let id = segment.speakerID, let label = labels[id] else { continue }
            seconds[label, default: 0] += segment.endTime - segment.startTime
        }
        return seconds
    }
}
