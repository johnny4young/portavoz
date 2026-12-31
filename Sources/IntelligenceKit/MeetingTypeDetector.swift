import Foundation
import PortavozCore

#if canImport(FoundationModels)
import FoundationModels
#endif

/// Classifies a meeting into a typed `Recipe` using a provider-neutral
/// deterministic title/attendee/transcript pre-classifier first, then optional
/// on-device Foundation Models when available.
public enum MeetingTypeDetector {
    /// Deterministic, provider-neutral meeting classifier. Uses explicit title
    /// signals first (high precision) and strong multi-cue transcript patterns
    /// second, returning `nil` whenever the meeting looks general or ambiguous.
    public static func classifyDeterministically(
        title: String?,
        attendeeCount: Int? = nil,
        segments: [TranscriptSegment] = [],
        speakerCount: Int = 0
    ) -> Recipe? {
        if let rawTitle = title?.trimmingCharacters(in: .whitespacesAndNewlines),
           !rawTitle.isEmpty,
           let byTitle = classifyByTitle(
            rawTitle,
            attendeeCount: attendeeCount,
            speakerCount: speakerCount) {
            return byTitle
        }
        let effectiveParticipants = attendeeCount ?? speakerCount
        return classifyByTranscript(segments, participantCount: effectiveParticipants)
    }

    /// Stratified excerpt across start, middle, and end of the meeting so long
    /// calls are not misclassified from opening small talk. Capped well under
    /// the 3B context window.
    public static func excerpt(segments: [TranscriptSegment], speakerCount: Int) -> String {
        let substantial = segments.filter { $0.text.count >= 15 }
        var lines = ["Speakers: \(speakerCount)"]

        func appendSlice(_ slice: ArraySlice<TranscriptSegment>, budget: Int) {
            var used = 0
            for segment in slice {
                let line = String(segment.text.prefix(240))
                if used + line.count > budget, used > 0 { break }
                lines.append(line)
                used += line.count
            }
        }

        if substantial.count <= 18 {
            appendSlice(substantial[...], budget: 1_800)
        } else {
            let headCount = 6
            let midCount = 5
            let tailCount = 6
            let midStart = max(headCount, (substantial.count - midCount) / 2)
            let midEnd = min(substantial.count - tailCount, midStart + midCount)
            appendSlice(substantial.prefix(headCount), budget: 600)
            if midStart < midEnd {
                appendSlice(substantial[midStart..<midEnd], budget: 600)
            }
            // Take from the end backward so the closing turn always survives the budget.
            var tailLines: [String] = []
            var tailUsed = 0
            for segment in substantial.suffix(tailCount).reversed() {
                let line = String(segment.text.prefix(240))
                if tailUsed + line.count > 600, !tailLines.isEmpty { break }
                tailLines.append(line)
                tailUsed += line.count
            }
            lines.append(contentsOf: tailLines.reversed())
        }
        return lines.joined(separator: "\n")
    }

    /// nil = general or unsure. Runs deterministic classification first so
    /// non-Apple-Intelligence setups still get reliable suggestions, then falls
    /// back to Foundation Models at background priority (D29).
    public static func detect(
        segments: [TranscriptSegment],
        speakerCount: Int,
        title: String? = nil,
        attendeeCount: Int? = nil
    ) async -> Recipe? {
        #if canImport(FoundationModels)
        guard #available(macOS 26.0, iOS 26.0, *) else {
            return classifyDeterministically(
                title: title,
                attendeeCount: attendeeCount,
                segments: segments,
                speakerCount: speakerCount)
        }
        return await detect(
            segments: segments,
            speakerCount: speakerCount,
            title: title,
            attendeeCount: attendeeCount,
            sessionFactory: .system)
        #else
        return classifyDeterministically(
            title: title,
            attendeeCount: attendeeCount,
            segments: segments,
            speakerCount: speakerCount)
        #endif
    }

    #if canImport(FoundationModels)
    /// Explicit-factory overload kept without a default argument so macOS 15
    /// callers resolve unambiguously to the base `detect` entry point.
    @available(macOS 26.0, iOS 26.0, *)
    public static func detect(
        segments: [TranscriptSegment],
        speakerCount: Int,
        title: String? = nil,
        attendeeCount: Int? = nil,
        sessionFactory: LanguageModelSessionFactory
    ) async -> Recipe? {
        if let deterministic = classifyDeterministically(
            title: title,
            attendeeCount: attendeeCount,
            segments: segments,
            speakerCount: speakerCount) {
            return deterministic
        }
        guard segments.count >= 4,
              sessionFactory.unavailabilityReason() == nil,
              let session = try? sessionFactory.makeSession(
                purpose: .meetingTypeDetection,
                instructions: PromptFactory.meetingTypeInstructions)
        else { return nil }
        let prompt = excerpt(segments: segments, speakerCount: speakerCount)
        let detected: DetectedMeetingType? = try? await sessionFactory
            .run(.background) {
                try await session.respond(
                    to: prompt,
                    generating: DetectedMeetingType.self,
                    options: .greedy()
                ).content
            }
        guard let detected else { return nil }
        let id = detected.type.lowercased().trimmingCharacters(in: .whitespaces)
        guard id != Recipe.general.id, let recipe = Recipe.byID(id) else { return nil }
        return recipe
    }
    #endif

    private static func classifyByTitle(
        _ rawTitle: String,
        attendeeCount: Int?,
        speakerCount: Int
    ) -> Recipe? {
        let normalized = fold(rawTitle)
        if containsAny(normalized, ["postmortem", "post-mortem", "incident review", "outage review"]) {
            return .postmortem
        }
        if containsAny(normalized, ["retrospective", "retrospectiva", "sprint retro", "team retro"]) {
            return .retro
        }
        if containsAny(normalized, ["standup", "stand-up", "daily sync", "daily scrum"]) {
            return .standup
        }
        let twoPersonCall = attendeeCount == 2
            || (attendeeCount == nil && (speakerCount == 0 || speakerCount <= 2))
        if containsAny(normalized, ["1:1", "1-1", "1 on 1", "one on one", "one-on-one"]),
           twoPersonCall {
            return .oneOnOne
        }
        if containsAny(
            normalized,
            [
                "job interview", "technical interview", "candidate interview",
                "hiring interview", "technical screen", "entrevista"
            ]
        ) || normalized == "interview" || normalized.hasPrefix("interview:") || normalized.hasPrefix("interview ") {
            return .interview
        }
        if containsAny(
            normalized,
            ["design review", "architecture review", "tech design", "technical design", "adr:", "adr "]
        ) {
            return .designReview
        }
        if containsAny(normalized, ["user research", "customer discovery", "discovery call"]) {
            return .discovery
        }
        if containsAny(
            normalized,
            ["sales call", "client call", "customer call", "product demo", "deal review", "llamada con cliente"]
        ) {
            return .clientCall
        }
        if containsAny(
            normalized,
            [
                "sprint planning", "roadmap planning", "quarter planning",
                "q1 planning", "q2 planning", "q3 planning", "q4 planning",
                "planificacion de sprint", "planificacion trimestral"
            ]
        ) {
            return .planning
        }
        if containsAny(
            normalized,
            ["weekly sync", "team sync", "sync semanal", "reunion semanal", "weekly update"]
        ) {
            return .weeklySync
        }
        return nil
    }

    private static func classifyByTranscript(
        _ segments: [TranscriptSegment],
        participantCount: Int
    ) -> Recipe? {
        guard segments.count >= 4 else { return nil }
        // Sample head, middle, and tail so opening small talk cannot skew long meetings.
        let sampled: [TranscriptSegment]
        if segments.count <= 45 {
            sampled = segments
        } else {
            let midStart = (segments.count - 15) / 2
            sampled = Array(segments.prefix(15))
                + Array(segments[midStart..<(midStart + 15)])
                + Array(segments.suffix(15))
        }
        let corpus = fold(sampled.map(\.text).joined(separator: " "))

        let standupScore = countConceptGroups(corpus, [
            ["yesterday i", "ayer termine"],
            ["today i", "hoy sigo", "hoy me toca"],
            ["no blockers", "sin bloqueos", "blocked on", "estoy bloqueado"]
        ])
        if standupScore >= 3 { return .standup }

        let postmortemScore = countConceptGroups(corpus, [
            ["outage", "caida del servicio"],
            ["root cause", "causa raiz"],
            ["incident timeline", "postmortem", "post-mortem"]
        ])
        if postmortemScore >= 3 { return .postmortem }

        let retroScore = countConceptGroups(corpus, [
            ["went well", "salio bien"],
            ["needs improvement", "por mejorar"],
            ["retrospective", "retrospectiva", "next sprint we should"]
        ])
        if retroScore >= 3 { return .retro }

        let designScore = countConceptGroups(corpus, [
            ["option a", "propuesta a"],
            ["option b", "propuesta b"],
            ["trade-off", "tradeoff"],
            ["architecture", "arquitectura"]
        ])
        if designScore >= 3 { return .designReview }

        let interviewScore = countConceptGroups(corpus, [
            ["tell me about your experience", "cuentame sobre tu experiencia"],
            ["walk me through a project", "cuentame de un proyecto"],
            ["why are you interested", "por que te interesa el rol"]
        ])
        if interviewScore >= 2 && (participantCount == 0 || participantCount <= 3) {
            return .interview
        }

        return nil
    }

    private static func countConceptGroups(_ haystack: String, _ groups: [[String]]) -> Int {
        groups.reduce(0) { count, synonyms in
            count + (containsAny(haystack, synonyms) ? 1 : 0)
        }
    }

    private static func fold(_ text: String) -> String {
        text.folding(
            options: [.diacriticInsensitive, .caseInsensitive],
            locale: Locale(identifier: "en_US_POSIX"))
    }

    private static func containsAny(_ haystack: String, _ needles: [String]) -> Bool {
        needles.contains { needle in
            matchesWordBoundary(haystack, needle)
        }
    }

    private static func matchesWordBoundary(_ haystack: String, _ needle: String) -> Bool {
        let escaped = NSRegularExpression.escapedPattern(for: needle)
        let pattern = "(?<![a-z0-9])\(escaped)(?![a-z0-9])"
        return haystack.range(of: pattern, options: .regularExpression) != nil
    }
}

#if canImport(FoundationModels)
@available(macOS 26.0, iOS 26.0, *)
@Generable(description: "Meeting type classification")
struct DetectedMeetingType {
    @Guide(description: "Exactly one of: standup, one-on-one, planning, interview, "
        + "discovery, postmortem, retro, design-review, client-call, weekly-sync, general")
    var type: String
}
#endif
