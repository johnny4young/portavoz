import Foundation
import PortavozCore

/// An untrusted label → real-name proposal from the concrete generator.
/// The application boundary independently derives trusted transcript or
/// calendar evidence before presenting it, and nothing applies itself.
public struct NameSuggestion: Codable, Sendable, Equatable {
    public let label: String
    public let name: String
    public let evidence: String

    public init(label: String, name: String, evidence: String) {
        self.label = label
        self.name = name
        self.evidence = evidence
    }
}

/// Defense-in-depth filtering for the concrete generator. The application
/// workflow repeats admission independently and replaces model-authored prose
/// with typed evidence from the real transcript or calendar candidate set.
public enum NameSuggestionFilter {
    public static func validSuggestions(
        _ suggestions: [NameSuggestion],
        transcript: String,
        unnamedLabels: Set<String>,
        attendeeCandidates: [String] = []
    ) -> [NameSuggestion] {
        var admittedLabels: Set<String> = []
        return suggestions.compactMap { suggestion in
            let label = suggestion.label.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let name = PersonAliasNormalizer.displayName(suggestion.name),
                  unnamedLabels.contains(label),
                  !admittedLabels.contains(label),
                  PersonNameEvidenceMatcher.contains(name, in: transcript)
                    || attendeeCandidates.contains(where: {
                        PersonNameEvidenceMatcher.contains(name, in: $0)
                    })
            else {
                return nil
            }
            admittedLabels.insert(label)
            return NameSuggestion(
                label: label,
                name: name,
                evidence: suggestion.evidence.trimmingCharacters(in: .whitespacesAndNewlines))
        }
    }
}

/// Picks the transcript lines that can actually prove a name — each
/// speaker's first substantial utterances (self-introductions cluster
/// there) plus lines that mention an attendee candidate (being addressed)
/// — and formats them as one compact window. The blind 3000-char prefix it
/// replaces both overflowed the 4096-token context (instructions + schema
/// + attendees share it; observed: "Exceeded model context window size")
/// and missed names dropped later in the meeting.
public enum NamingExcerpt {
    public static func build(
        segments: [TranscriptSegment],
        speakers: [Speaker],
        attendeeCandidates: [String] = [],
        knownNameHints: [String] = [],
        perSpeaker: Int = 3,
        minLength: Int = 25,
        budget: Int = 2000
    ) -> String {
        var pickedIDs: Set<UUID> = []
        var chosen: [TranscriptSegment] = []
        var perSpeakerCount: [SpeakerID?: Int] = [:]
        for segment in segments {
            let text = segment.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard text.count >= minLength else { continue }
            guard perSpeakerCount[segment.speakerID, default: 0] < perSpeaker else { continue }
            perSpeakerCount[segment.speakerID, default: 0] += 1
            pickedIDs.insert(segment.id)
            chosen.append(segment)
        }

        var chosenChars = chosen.reduce(0) { $0 + $1.text.count + 16 }
        let attendeeTokens = attendeeCandidates.flatMap(PersonNameEvidenceMatcher.significantNameTokens(in:))
        if !attendeeTokens.isEmpty {
            for segment in segments where !pickedIDs.contains(segment.id) {
                if attendeeTokens.contains(where: {
                    PersonNameEvidenceMatcher.contains($0, in: segment.text)
                }) {
                    pickedIDs.insert(segment.id)
                    chosen.append(segment)
                    chosenChars += segment.text.count + 16
                }
            }
        }
        let hintTokens = knownNameHints.flatMap(PersonNameEvidenceMatcher.significantNameTokens(in:))
        if !hintTokens.isEmpty, chosenChars < budget {
            for segment in segments where !pickedIDs.contains(segment.id) {
                guard chosenChars < budget else { break }
                if hintTokens.contains(where: {
                    PersonNameEvidenceMatcher.contains($0, in: segment.text)
                }) {
                    pickedIDs.insert(segment.id)
                    chosen.append(segment)
                    chosenChars += segment.text.count + 16
                }
            }
        }

        chosen.sort { $0.startTime < $1.startTime }
        let formatted = TranscriptFormatter.format(segments: chosen, speakers: speakers)
        return String(formatted.prefix(budget))
    }
}

/// Engine-agnostic prompt builder and JSON parser for speaker-name proposals,
/// shared by embedded MLX and local Ollama providers.
public enum SpeakerNamePromptCodec {
    private struct Envelope: Decodable {
        let suggestions: [Entry]
    }

    /// Optional so one `{"name": null}` entry is skipped instead of failing
    /// the whole decode and dropping the valid suggestions beside it.
    private struct Entry: Decodable {
        let label: String?
        let name: String?
        let evidence: String?

        var suggestion: NameSuggestion? {
            guard let label, let name else { return nil }
            return NameSuggestion(label: label, name: name, evidence: evidence ?? "")
        }
    }

    public static func prompt(
        segments: [TranscriptSegment],
        speakers: [Speaker],
        attendeeCandidates: [String] = [],
        knownNameHints: [String] = [],
        budget: Int = 4_000
    ) -> (system: String, user: String) {
        let excerpt = NamingExcerpt.build(
            segments: segments,
            speakers: speakers,
            attendeeCandidates: attendeeCandidates,
            knownNameHints: knownNameHints,
            budget: budget)
        let schemaNote = """
            Respond with ONLY a JSON object shaped exactly like:
            {"suggestions": [{"label": "S1", "name": "Real Name", "evidence": "short quote or attendee"}]}
            Return {"suggestions": []} when no speaker label is clearly supported.
            No markdown fences, no commentary.
            """
        var user = "Transcript:\n\n\(excerpt)\n\n"
        if !attendeeCandidates.isEmpty {
            user +=
                "Calendar attendees (possible names, not identity proof): "
                + attendeeCandidates.prefix(12).joined(separator: ", ") + "\n\n"
        }
        if let formattedHints = Self.formattedKnownNameHints(knownNameHints) {
            user +=
                "Known people mentioned in transcript (spelling hints only — require clear transcript evidence): "
                + formattedHints + "\n\n"
        }
        user += "Suggest only labels supported by the transcript or calendar candidates."
        return (
            system: PromptFactory.namingInstructions() + "\n" + schemaNote,
            user: user
        )
    }

    public static func parseProposals(_ raw: String) throws -> [NameSuggestion] {
        guard let visible = ReasoningEnvelope.visibleText(raw) else {
            throw IntelligenceError.providerFailed(
                "the model's reasoning never finished while suggesting speaker names")
        }
        let stripped = visible
            .replacingOccurrences(of: "```json", with: "")
            .replacingOccurrences(of: "```", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !stripped.isEmpty else { return [] }

        var candidates = [stripped]
        if let first = stripped.firstIndex(of: "{"), let last = stripped.lastIndex(of: "}"),
           first < last {
            candidates.append(String(stripped[first...last]))
        }
        for candidate in candidates {
            let unescaped = candidate.replacingOccurrences(of: "\\'", with: "'")
            let repaired = OpenAICompatibleSummaryProvider.repairJSONStructure(unescaped)
            for text in [candidate, unescaped, repaired] {
                guard let data = text.data(using: .utf8) else { continue }
                if let envelope = try? JSONDecoder().decode(Envelope.self, from: data) {
                    return envelope.suggestions.compactMap(\.suggestion)
                }
                if let entries = try? JSONDecoder().decode([Entry].self, from: data) {
                    return entries.compactMap(\.suggestion)
                }
            }
        }
        throw IntelligenceError.providerFailed(
            "speaker name suggestions did not return valid JSON")
    }

    static func formattedKnownNameHints(
        _ hints: [String],
        maxCount: Int = 12,
        maxCharacters: Int = 240
    ) -> String? {
        guard maxCount > 0, maxCharacters > 0, !hints.isEmpty else { return nil }
        var kept: [String] = []
        var total = 0
        for raw in hints {
            guard kept.count < maxCount else { break }
            let sanitized = raw.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) }
            guard let clean = PersonAliasNormalizer.displayName(String(String.UnicodeScalarView(sanitized))) else {
                continue
            }
            let addition = kept.isEmpty ? clean.count : clean.count + 2
            guard total + addition <= maxCharacters else { break }
            kept.append(clean)
            total += addition
        }
        return kept.isEmpty ? nil : kept.joined(separator: ", ")
    }
}

/// Suggests speaker names using the active embedded MLX model via the shared
/// MLX runtime client, reusing `NameSuggestionFilter` for verification.
public struct MLXSpeakerNamer: Sendable {
    private let modelDirectory: URL
    private let priority: IntelligenceScheduler.Priority
    private let runtime: any MLXSummaryRuntimeClient

    public init(
        modelDirectory: URL,
        priority: IntelligenceScheduler.Priority = .interactive,
        runtime: any MLXSummaryRuntimeClient
    ) {
        self.modelDirectory = modelDirectory
        self.priority = priority
        self.runtime = runtime
    }

    public func suggestNames(
        segments: [TranscriptSegment],
        speakers: [Speaker],
        attendeeCandidates: [String] = [],
        knownNameHints: [String] = []
    ) async throws -> [NameSuggestion] {
        let unnamed = Set(
            speakers.filter { !$0.isMe && $0.displayName == nil }.map(\.label))
        guard !unnamed.isEmpty else { return [] }

        let prompt = SpeakerNamePromptCodec.prompt(
            segments: segments,
            speakers: speakers,
            attendeeCandidates: attendeeCandidates,
            knownNameHints: knownNameHints)
        let raw = try await IntelligenceScheduler.mlx.run(priority) {
            try await runtime.respond(
                system: prompt.system,
                user: prompt.user,
                directory: modelDirectory)
        }
        let parsed = try SpeakerNamePromptCodec.parseProposals(raw)
        let transcript = TranscriptFormatter.format(segments: segments, speakers: speakers)
        return NameSuggestionFilter.validSuggestions(
            parsed,
            transcript: transcript,
            unnamedLabels: unnamed,
            attendeeCandidates: attendeeCandidates)
    }
}

/// Suggests speaker names using an OpenAI-compatible local endpoint (Ollama).
public struct OpenAICompatibleSpeakerNamer: Sendable {
    private let client: OpenAICompatibleSummaryClient
    var requestTimeout: TimeInterval { client.requestTimeout }

    public init(
        endpoint: URL,
        model: String,
        apiKey: String,
        gateway: any DataEgressGateway,
        consentSource: DataEgressConsentSource = .summaryEngineSettings,
        requestTimeout: TimeInterval = OpenAICompatibleSummaryClient.defaultRequestTimeout
    ) {
        client = OpenAICompatibleSummaryClient(
            endpoint: endpoint,
            model: model,
            apiKey: apiKey,
            gateway: gateway,
            consentSource: consentSource,
            requestTimeout: requestTimeout)
    }

    public func suggestNames(
        segments: [TranscriptSegment],
        speakers: [Speaker],
        attendeeCandidates: [String] = [],
        knownNameHints: [String] = [],
        meetingID: MeetingID
    ) async throws -> [NameSuggestion] {
        let unnamed = Set(
            speakers.filter { !$0.isMe && $0.displayName == nil }.map(\.label))
        guard !unnamed.isEmpty else { return [] }

        let prompt = SpeakerNamePromptCodec.prompt(
            segments: segments,
            speakers: speakers,
            attendeeCandidates: attendeeCandidates,
            knownNameHints: knownNameHints)
        let raw = try await client.completeSummary(
            system: prompt.system,
            user: prompt.user,
            meetingID: meetingID)
        let parsed = try SpeakerNamePromptCodec.parseProposals(raw)
        let transcript = TranscriptFormatter.format(segments: segments, speakers: speakers)
        return NameSuggestionFilter.validSuggestions(
            parsed,
            transcript: transcript,
            unnamedLabels: unnamed,
            attendeeCandidates: attendeeCandidates)
    }
}

#if canImport(FoundationModels)
import FoundationModels

/// Proposes real names for diarization labels (S1, S2…) using only what
/// the transcript itself proves: self-introductions and being addressed
/// by name around their turns. On-device (M6, "1-tap speaker→name").
@available(macOS 26.0, iOS 26.0, *)
public struct SpeakerNamer: Sendable {
    private let priority: IntelligenceScheduler.Priority

    /// Post-capture naming passes `.background`, so a person waiting never queues behind it.
    public init(priority: IntelligenceScheduler.Priority = .interactive) {
        self.priority = priority
    }

    /// `attendeeCandidates` (M6/EventKit): names from calendar events around
    /// the meeting. They widen the candidate set but remain suggestions, not
    /// identity proof; the user still confirms every accepted result.
    public func suggestNames(
        segments: [TranscriptSegment],
        speakers: [Speaker],
        attendeeCandidates: [String] = [],
        knownNameHints: [String] = []
    ) async throws -> [NameSuggestion] {
        if let reason = FoundationModelSummaryProvider.unavailabilityReason() {
            throw IntelligenceError.modelUnavailable(reason)
        }
        let unnamed = Set(
            speakers.filter { !$0.isMe && $0.displayName == nil }.map(\.label))
        guard !unnamed.isEmpty else { return [] }

        let transcript = TranscriptFormatter.format(segments: segments, speakers: speakers)
        let excerpt = NamingExcerpt.build(
            segments: segments,
            speakers: speakers,
            attendeeCandidates: attendeeCandidates,
            knownNameHints: knownNameHints)

        // The 4096-token window also holds instructions, schema and output;
        // if a dense excerpt still overflows, halve it and try once more
        // before giving up.
        let suggestions: [NameSuggestion]
        do {
            suggestions = try await propose(
                excerpt: excerpt,
                attendees: attendeeCandidates,
                knownNameHints: knownNameHints)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            suggestions = try await propose(
                excerpt: String(excerpt.prefix(excerpt.count / 2)),
                attendees: attendeeCandidates,
                knownNameHints: [])
        }

        return NameSuggestionFilter.validSuggestions(
            suggestions,
            transcript: transcript,
            unnamedLabels: unnamed,
            attendeeCandidates: attendeeCandidates)
    }

    private func propose(
        excerpt: String,
        attendees: [String],
        knownNameHints: [String]
    ) async throws -> [NameSuggestion] {
        var prompt = "Transcript:\n\n\(excerpt)\n\n"
        if !attendees.isEmpty {
            prompt +=
                "Calendar attendees (possible names, not identity proof): "
                + attendees.prefix(12).joined(separator: ", ") + "\n\n"
        }
        if let formattedHints = SpeakerNamePromptCodec.formattedKnownNameHints(knownNameHints) {
            prompt +=
                "Known people mentioned in transcript (spelling hints only — require clear transcript evidence): "
                + formattedHints + "\n\n"
        }
        prompt += "Suggest only labels supported by the transcript or calendar candidates."
        let finalPrompt = prompt

        let session = LanguageModelSession(instructions: PromptFactory.namingInstructions())
        // Mapped INSIDE the slot: Response<T> isn't Sendable.
        return try await IntelligenceScheduler.shared.run(priority) {
            let response = try await session.respond(
                to: finalPrompt,
                generating: GeneratedNameSuggestions.self,
                options: .greedy())
            return response.content.suggestions.map {
                NameSuggestion(label: $0.label, name: $0.name, evidence: $0.evidence)
            }
        }
    }
}

@available(macOS 26.0, iOS 26.0, *)
@Generable(description: "Speaker label to possible real-name mappings for user review")
struct GeneratedNameSuggestions {
    @Guide(
        description:
            "One entry per label supported by transcript wording "
                + "or a supplied calendar candidate. "
                + "Empty array when unsupported"
    )
    var suggestions: [GeneratedNameSuggestion]
}

@available(macOS 26.0, iOS 26.0, *)
@Generable(description: "One proposed label→name mapping")
struct GeneratedNameSuggestion {
    @Guide(description: "The speaker label exactly as it appears, e.g. S1")
    var label: String
    @Guide(description: "The possible real name from the transcript or calendar candidates")
    var name: String
    @Guide(description: "The exact transcript quote or calendar candidate that supports it")
    var evidence: String
}
#endif
