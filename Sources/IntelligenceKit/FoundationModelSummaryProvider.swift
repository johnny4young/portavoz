import Foundation
import PortavozCore

public enum IntelligenceError: Error, LocalizedError, Equatable {
    /// Apple Intelligence is off, still downloading, or the device can't run it.
    case modelUnavailable(String)
    case providerFailed(String)
    /// A reasoning model spent the entire token budget on thinking and returned no visible answer.
    case reasoningBudgetExhausted

    public var errorDescription: String? {
        switch self {
        case .modelUnavailable(let reason):
            return "on-device model unavailable: \(reason)"
        case .providerFailed(let reason):
            return "summary provider failed: \(reason)"
        case .reasoningBudgetExhausted:
            return "summary provider failed: the model's reasoning never finished "
                + "(returned only its reasoning within the token limit, no answer)"
        }
    }
}

/// Unavailability reason strings shared across availability boundaries.
public enum FoundationModelsAvailabilityReasons {
    /// UI tests simulate a Mac without Apple Intelligence on any host.
    public static let simulatedUnavailabilityArgument = "-simulate-no-apple-intelligence"
    public static let deviceNotEligibleReason = "this device does not support Apple Intelligence"
    public static let appleIntelligenceDisabledReason =
        "Apple Intelligence is turned off (System Settings → Apple Intelligence & Siri)"
    public static let modelNotReadyReason =
        "the on-device model is still downloading; try again in a few minutes"
}

#if canImport(FoundationModels)
import FoundationModels

/// The default, on-device summary provider: Apple Foundation Models
/// (macOS 26+, Apple Intelligence). Nothing leaves the device (D8).
///
/// The on-device model has a 4096-token context *including* output, so
/// meetings are summarized incrementally: transcript chunks → dense notes
/// (map), notes → structured summary via guided generation (reduce);
/// note layers collapse recursively until they fit one window.
@available(macOS 26.0, iOS 26.0, *)
public struct FoundationModelSummaryProvider: SummaryProvider {
    /// Identity for `SummaryFingerprint` (the OS model has no queryable
    /// version; macOS updates that change it are rare enough to accept).
    public static let providerID = "foundation-models"

    /// UI tests simulate a Mac without Apple Intelligence on any host.
    public static let simulatedUnavailabilityArgument =
        FoundationModelsAvailabilityReasons.simulatedUnavailabilityArgument
    public static let deviceNotEligibleReason =
        FoundationModelsAvailabilityReasons.deviceNotEligibleReason
    public static let appleIntelligenceDisabledReason =
        FoundationModelsAvailabilityReasons.appleIntelligenceDisabledReason
    public static let modelNotReadyReason =
        FoundationModelsAvailabilityReasons.modelNotReadyReason

    private let sessionFactory: LanguageModelSessionFactory

    public init(sessionFactory: LanguageModelSessionFactory = .system) {
        self.sessionFactory = sessionFactory
    }

    /// nil when ready; otherwise a human-readable reason (Apple
    /// Intelligence off, model still downloading, unsupported device).
    public static func unavailabilityReason(
        arguments: [String] = ProcessInfo.processInfo.arguments
    ) -> String? {
        if arguments.contains(simulatedUnavailabilityArgument) {
            return appleIntelligenceDisabledReason
        }
        switch SystemLanguageModel.default.availability {
        case .available:
            return nil
        case .unavailable(let reason):
            switch reason {
            case .deviceNotEligible:
                return deviceNotEligibleReason
            case .appleIntelligenceNotEnabled:
                return appleIntelligenceDisabledReason
            case .modelNotReady:
                return modelNotReadyReason
            @unknown default:
                return "unknown reason"
            }
        }
    }

    /// Protocol witness (`SummaryProvider`): a defaulted parameter doesn't
    /// satisfy the requirement, so the plain overload forwards.
    public func summarize(_ request: SummaryRequest) async throws -> SummaryDraft {
        try await summarize(request, priority: .interactive)
    }

    public func summarize(
        _ request: SummaryRequest,
        priority: IntelligenceScheduler.Priority
    ) async throws -> SummaryDraft {
        let transcript = TranscriptFormatter.formatWithEvidence(
            segments: request.segments, speakers: request.speakers)
        var draft = try await summarizeMaterial(
            transcript.text,
            request: request,
            priority: priority,
            includeEvidence: true)
        draft.fingerprint = SummaryFingerprint.compute(
            request: request, providerID: sessionFactory.providerID)
        return draft
    }

    // Positional translation with section-by-section shape validation;
    // the body is legitimately long. Splitting remains technical debt.
    /// D25's pivot: translates an existing snapshot to another language for
    /// a fraction of a full re-summarization (the material is already
    /// distilled — ~2k chars instead of the whole transcript).
    ///
    /// The pivot's markdown is parsed back into its structure and the model
    /// translates through a MIRRORED schema (overview / sections / items):
    /// handed one opaque markdown string instead, the 3B truncated to the
    /// first paragraph (caught by the gated test). Sections and action
    /// items translate positionally — heading count must survive, owners
    /// carry over by index — and any shape mismatch throws so the caller
    /// falls back to a full re-summarization instead of storing a lossy
    /// translation. The result keeps the pivot's fingerprint: same
    /// material, new language.
    public func translate( // swiftlint:disable:this function_body_length
        _ pivot: SummaryDraft,
        to targetLanguage: String,
        glossary: [String] = [],
        priority: IntelligenceScheduler.Priority = .interactive
    ) async throws -> SummaryDraft {
        if let reason = sessionFactory.unavailabilityReason() {
            throw IntelligenceError.modelUnavailable(reason)
        }
        // The 4096-token window holds input + output; a pivot too big to
        // fit twice must go the full-summarize route instead.
        guard pivot.markdown.count <= 3200 else {
            throw IntelligenceError.providerFailed("pivot summary too large to translate in-window")
        }
        guard let structure = StructuredSummary.parse(markdown: pivot.markdown) else {
            throw IntelligenceError.providerFailed("pivot summary has no recognizable structure")
        }

        // One call per piece — overview, then each section. Handed the
        // whole summary at once (even schema-guided), the 3B invented
        // extra sections; piecewise, the structure survives by
        // CONSTRUCTION and each call is small. Still a fraction of a full
        // re-summarization.
        let instructions = PromptFactory.translationInstructions(
            targetLanguage: targetLanguage, glossary: glossary)

        let overviewPrompt = PromptFactory.translationPrompt(
            markdown: structure.overview, actionItems: "", targetLanguage: targetLanguage)
        let overviewSession = try sessionFactory.makeSession(
            purpose: .summaryGeneration,
            instructions: instructions)
        let overview = try await sessionFactory.run(priority) {
            try await overviewSession.respond(
                to: overviewPrompt,
                options: .greedy(maximumResponseTokens: 350)
            ).content
        }.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !overview.isEmpty else {
            throw IntelligenceError.providerFailed("translation came back empty")
        }

        var sections: [StructuredSummary.Section] = []
        for section in structure.sections {
            let sectionMarkdown = StructuredSummary(
                overview: "", sections: [section], actionItems: []
            ).markdown(recipe: .general)
            let prompt = PromptFactory.translationPrompt(
                markdown: sectionMarkdown, actionItems: "", targetLanguage: targetLanguage)
            let sectionSession = try sessionFactory.makeSession(
                purpose: .summaryGeneration,
                instructions: instructions)
            let translated = try await sessionFactory.run(priority) {
                let response = try await sectionSession
                    .respond(
                        to: prompt,
                        generating: TranslatedSection.self,
                        options: .greedy())
                return StructuredSummary.Section(
                    heading: response.content.heading, bullets: response.content.bullets)
            }
            guard translated.bullets.count == section.bullets.count else {
                throw IntelligenceError.providerFailed(
                    "translation lost bullets in \"\(section.heading)\" (\(translated.bullets.count)/\(section.bullets.count))"
                )
            }
            sections.append(translated)
        }

        // Call 2: the action items alone, positionally. Fresh ActionItem
        // IDs: snapshots never share rows (the PK would collide on save),
        // and a new version starts unchecked.
        var items: [ActionItem] = []
        var renderedItems: [StructuredSummary.Item] = []
        if !pivot.actionItems.isEmpty {
            let itemsBlock = pivot.actionItems.enumerated()
                .map { "\($0.offset + 1). \($0.element.text)" }
                .joined(separator: "\n")
            let itemsPrompt = PromptFactory.translationPrompt(
                markdown: "", actionItems: itemsBlock, targetLanguage: targetLanguage)
            let itemsSession = try sessionFactory.makeSession(
                purpose: .summaryGeneration,
                instructions: instructions)
            let texts = try await sessionFactory.run(priority) {
                try await itemsSession.respond(
                    to: itemsPrompt,
                    generating: TranslatedItems.self,
                    options: .greedy()
                ).content.items
            }
            guard texts.count == pivot.actionItems.count else {
                throw IntelligenceError.providerFailed(
                    "translation lost action items (\(texts.count)/\(pivot.actionItems.count))")
            }
            items = zip(pivot.actionItems, texts).map { original, text in
                ActionItem(
                    text: text,
                    ownerSpeakerID: original.ownerSpeakerID,
                    ownerHint: original.ownerHint,
                    deadlineText: original.deadlineText,
                    suggestedDueDate: original.suggestedDueDate)
            }
            // Owner labels for the rendered block come from the pivot's own
            // markdown ("— S1" suffixes), positionally when they line up.
            let owners = structure.actionItems.count == texts.count
                ? structure.actionItems.map(\.owner)
                : Array(repeating: "", count: texts.count)
            renderedItems = zip(texts, owners).map { StructuredSummary.Item(text: $0, owner: $1) }
        }

        let complete = StructuredSummary(
            overview: overview, sections: sections, actionItems: renderedItems)
        let preservingRecipe = Recipe(
            id: pivot.recipeID,
            displayName: "",
            sections: sections.map(\.heading),
            instructions: "")
        return SummaryDraft(
            meetingID: pivot.meetingID,
            recipeID: pivot.recipeID,
            language: targetLanguage,
            markdown: complete.markdown(recipe: preservingRecipe, language: targetLanguage),
            actionItems: items,
            fingerprint: pivot.fingerprint,
            claims: pivot.claims.map { claim in
                SummaryClaim(
                    kind: claim.kind,
                    sourceTranscriptRevision: claim.sourceTranscriptRevision,
                    evidenceSegmentIDs: claim.evidenceSegmentIDs,
                    unavailableEvidenceCount: claim.unavailableEvidenceCount)
            },
            decisionEvidence: StructuredSummary.translatedDecisionEvidence(
                from: pivot,
                into: sections),
            sectionEvidence: StructuredSummary.translatedSectionEvidence(
                from: pivot,
                into: sections),
            actionItemEvidence: StructuredSummary.translatedActionItemEvidence(
                from: pivot,
                into: items))
    }

    /// Reduce phase over already-condensed notes (the live rolling summary
    /// accumulates them window by window and re-renders from here).
    public func summarizeNotes(
        _ notes: String,
        request: SummaryRequest,
        priority: IntelligenceScheduler.Priority = .interactive
    ) async throws -> SummaryDraft {
        try await summarizeMaterial(
            notes,
            request: request,
            priority: priority,
            includeEvidence: false)
    }

    /// On-demand next-question suggestion. Same shape as
    /// `catchUp`: recent excerpt in, short text out, interactive priority
    /// because a human is waiting mid-conversation. Pending objectives ride
    /// along so a suggestion can bridge back to what the meeting set out
    /// to do.
    public func suggestNextQuestion(
        segments: [TranscriptSegment],
        speakers: [Speaker],
        pendingObjectives: [String],
        targetLanguage: String,
        glossary: [String] = [],
        priority: IntelligenceScheduler.Priority = .interactive
    ) async throws -> String {
        if let reason = sessionFactory.unavailabilityReason() {
            throw IntelligenceError.modelUnavailable(reason)
        }
        let transcript = TranscriptFormatter.format(segments: segments, speakers: speakers)
        let clipped = String(transcript.suffix(TranscriptFormatter.onDeviceChunkBudget))
        let objectivesBlock = pendingObjectives.isEmpty
            ? ""
            : "\n\nStill-open objectives:\n" + pendingObjectives
                .map { "- " + TranscriptFormatter.escapeEvidenceTags(in: $0) }
                .joined(separator: "\n")
        let prompt = "Excerpt of the conversation so far:\n\n\(clipped)"
            + objectivesBlock
        let session = try sessionFactory.makeSession(
            purpose: .summaryGeneration,
            instructions: PromptFactory.nextQuestionInstructions(
                targetLanguage: targetLanguage, glossary: glossary))
        return try await sessionFactory.run(priority) {
            try await session.respond(
                to: prompt,
                options: .greedy(maximumResponseTokens: 120)
            ).content
        }
    }

    /// One-shot "catch me up" recap over an already-clipped recent window
    /// (CatchUpPolicy). When the formatted clip exceeds the chunk budget the
    /// TAIL survives — in a catch-up, newest speech always wins.
    public func catchUp(
        segments: [TranscriptSegment],
        speakers: [Speaker],
        targetLanguage: String,
        glossary: [String] = [],
        priority: IntelligenceScheduler.Priority = .interactive
    ) async throws -> String {
        if let reason = sessionFactory.unavailabilityReason() {
            throw IntelligenceError.modelUnavailable(reason)
        }
        let transcript = TranscriptFormatter.format(segments: segments, speakers: speakers)
        let clipped = String(transcript.suffix(TranscriptFormatter.onDeviceChunkBudget))
        let session = try sessionFactory.makeSession(
            purpose: .summaryGeneration,
            instructions: PromptFactory.catchUpInstructions(
                targetLanguage: targetLanguage, glossary: glossary))
        return try await sessionFactory.run(priority) {
            try await session.respond(
                to: "Excerpt of the last few minutes:\n\n\(clipped)",
                options: .greedy(maximumResponseTokens: 200)
            ).content
        }
    }

    private func summarizeMaterial(
        _ material: String,
        request: SummaryRequest,
        priority: IntelligenceScheduler.Priority,
        includeEvidence: Bool
    ) async throws -> SummaryDraft {
        if let reason = sessionFactory.unavailabilityReason() {
            throw IntelligenceError.modelUnavailable(reason)
        }

        // D28: the user's notes ride the FINAL pass as intent; their size
        // comes out of the material budget so the guided pass fits 4,096 tokens.
        let effectiveNotes = PromptFactory.notesBlock(
            request.contextItems,
            perNoteLimit: TranscriptFormatter.onDevicePerNoteLimit,
            budget: TranscriptFormatter.onDeviceNotesBudget)
        let materialBudget = TranscriptFormatter.onDeviceReduceMaterialBudget(
            notesCharacterCount: effectiveNotes.count)
        let condensed = try await condense(
            material, targetLanguage: request.targetLanguage, glossary: request.glossary,
            glossaryEntries: request.glossaryEntries,
            detail: request.detail,
            priority: priority,
            reduceBudget: materialBudget)

        return try await generateStructuredSummary(
            condensed: condensed,
            notesBlock: effectiveNotes,
            request: request,
            priority: priority,
            includeEvidence: includeEvidence)
    }

    /// Map phase: collapses the transcript into notes small enough for the
    /// final structured pass (whose window also holds the response schema
    /// and the output), recursing over the notes themselves when a meeting
    /// is long enough that even its notes overflow.
    private func condense(
        _ text: String, targetLanguage: String, glossary: [String],
        glossaryEntries: [GlossaryEntry] = [],
        detail: SummaryDetail = .standard,
        priority: IntelligenceScheduler.Priority,
        reduceBudget: Int = TranscriptFormatter.onDeviceReduceBudget,
        depth: Int = 0
    ) async throws -> String {
        guard text.count > max(reduceBudget, 600) else { return text }
        guard depth < 4 else {
            throw IntelligenceError.providerFailed("transcript did not converge while condensing")
        }

        let chunks = TranscriptFormatter.chunk(
            text, budget: TranscriptFormatter.onDeviceChunkBudget)
        var notes: [String] = []
        for (index, chunk) in chunks.enumerated() {
            notes.append(contentsOf: try await condenseMapChunk(
                chunk,
                index: index,
                total: chunks.count,
                targetLanguage: targetLanguage,
                glossary: glossary,
                glossaryEntries: glossaryEntries,
                detail: detail,
                priority: priority))
        }
        let combined = notes.joined(separator: "\n")
        if chunks.count == 1, combined.count >= text.count {
            throw IntelligenceError.providerFailed("transcript did not converge while condensing")
        }
        return try await condense(
            combined,
            targetLanguage: targetLanguage, glossary: glossary,
            glossaryEntries: glossaryEntries, detail: detail,
            priority: priority, reduceBudget: reduceBudget, depth: depth + 1)
    }

    /// A fresh session owns every map request. The measured 4,000-character
    /// boundary is the normal path; if a future tokenizer or unusually dense
    /// Unicode input still exceeds the session window, retry only that chunk
    /// at successively smaller bounded sizes. Cancellation and every other
    /// generation error propagate unchanged.
    private func condenseMapChunk(
        _ chunk: String,
        index: Int,
        total: Int,
        targetLanguage: String,
        glossary: [String],
        glossaryEntries: [GlossaryEntry] = [],
        detail: SummaryDetail = .standard,
        priority: IntelligenceScheduler.Priority
    ) async throws -> [String] {
        do {
            // Fresh sessions do not accumulate earlier map prompts. Guided
            // extraction preserves decisions, owners, deadlines, blockers, and
            // [E#] tags across recursive map-reduce levels on long meetings.
            let instructions = PromptFactory.notesInstructions(
                targetLanguage: targetLanguage, glossary: glossary,
                glossaryEntries: glossaryEntries, detail: detail)
            let prompt = PromptFactory.notesPrompt(chunk: chunk, index: index, total: total)
            let note = try await condenseSingleChunk(
                instructions: instructions,
                prompt: prompt,
                detail: detail,
                priority: priority)
            return [note]
        } catch {
            guard LanguageModelFailureKind.classify(error) == .contextWindowExceeded else {
                throw error
            }
            guard let retryBudget = TranscriptFormatter.nextOnDeviceRetryBudget(
                for: chunk.count)
            else {
                throw error
            }
            let retryChunks = TranscriptFormatter.chunk(chunk, budget: retryBudget)
            guard retryChunks.count > 1 else { throw error }

            var notes: [String] = []
            for (retryIndex, retryChunk) in retryChunks.enumerated() {
                notes.append(contentsOf: try await condenseMapChunk(
                    retryChunk,
                    index: retryIndex,
                    total: retryChunks.count,
                    targetLanguage: targetLanguage,
                    glossary: glossary,
                    glossaryEntries: glossaryEntries,
                    detail: detail,
                    priority: priority))
            }
            return notes
        }
    }

    private func condenseSingleChunk(
        instructions: String,
        prompt: String,
        detail: SummaryDetail,
        priority: IntelligenceScheduler.Priority
    ) async throws -> String {
        do {
            let session = try sessionFactory.makeSession(
                purpose: .summaryGeneration,
                instructions: instructions)
            return try await sessionFactory.run(priority) {
                return try await session.respond(
                    to: prompt,
                    generating: CondensedChunkNotes.self,
                    options: .greedy(maximumResponseTokens: detail.noteTokens + 100)
                ).content.rendered
            }
        } catch {
            guard LanguageModelFailureKind.classify(error) == .decodingOrGuideFailure else {
                throw error
            }
            try Task.checkCancellation()
            let fallbackSession = try sessionFactory.makeSession(
                purpose: .summaryGeneration,
                instructions: instructions)
            return try await sessionFactory.run(priority) {
                return try await fallbackSession.respond(
                    to: prompt,
                    options: .greedy(maximumResponseTokens: detail.noteTokens)
                ).content
            }
        }
    }
}

@available(macOS 26.0, iOS 26.0, *)
private extension FoundationModelSummaryProvider {
    /// Runs the final guided-generation pass with bounded context-overflow
    /// retries on fresh sessions. Cancellation and other errors propagate as-is.
    func generateStructuredSummary(
        condensed initialMaterial: String,
        notesBlock initialNotes: String,
        request: SummaryRequest,
        priority: IntelligenceScheduler.Priority,
        includeEvidence: Bool
    ) async throws -> SummaryDraft {
        var currentMaterial = initialMaterial
        var currentNotes = initialNotes
        while true {
            let materialToSend = currentMaterial
            let notesToSend = currentNotes
            do {
                let session = try sessionFactory.makeSession(
                    purpose: .summaryGeneration,
                    instructions: PromptFactory.summaryInstructions(
                        recipe: request.recipe,
                        targetLanguage: request.targetLanguage,
                        glossary: request.glossary, glossaryEntries: request.glossaryEntries,
                        hasUserNotes: !notesToSend.isEmpty,
                        detail: request.detail))
                // Greedy decoding: summaries want faithfulness, not creativity —
                // sampled decoding made the 3B model invent action items. The draft
                // is built INSIDE the slot because Response<T> isn't Sendable.
                return try await sessionFactory.run(priority) {
                    let response = try await session.respond(
                        to: PromptFactory.summaryPrompt(
                            transcriptOrNotes: materialToSend,
                            targetLanguage: request.targetLanguage,
                            userNotes: notesToSend),
                        generating: GeneratedSummary.self,
                        options: .greedy())
                    return response.content.structured.draft(
                        for: request,
                        includeEvidence: includeEvidence)
                }
            } catch {
                guard LanguageModelFailureKind.classify(error) == .contextWindowExceeded else {
                    throw error
                }
                if let nextMaterialBudget = TranscriptFormatter.nextOnDeviceRetryBudget(
                    for: currentMaterial.count) {
                    let tightened = try await condense(
                        currentMaterial, targetLanguage: request.targetLanguage,
                        glossary: request.glossary, glossaryEntries: request.glossaryEntries,
                        detail: request.detail, priority: priority, reduceBudget: nextMaterialBudget)
                    if tightened.count < currentMaterial.count {
                        currentMaterial = tightened
                        continue
                    }
                }
                if let nextNotesBudget = TranscriptFormatter.nextOnDeviceRetryBudget(
                    for: currentNotes.count) {
                    let tightenedNotes = try await condense(
                        currentNotes, targetLanguage: request.targetLanguage,
                        glossary: request.glossary, glossaryEntries: request.glossaryEntries,
                        detail: request.detail, priority: priority, reduceBudget: nextNotesBudget)
                    if tightenedNotes.count < currentNotes.count {
                        currentNotes = tightenedNotes
                        continue
                    }
                }
                throw error
            }
        }
    }
}

// MARK: - Guided generation shapes

@available(macOS 26.0, iOS 26.0, *)
@Generable(description: "One translated summary section")
struct TranslatedSection {
    @Guide(description: "The section heading, translated")
    var heading: String
    @Guide(
        description:
            "The section's bullets translated, same order and count; when a bullet starts with \"▸ \", keep that prefix"
    )
    var bullets: [String]
}

@available(macOS 26.0, iOS 26.0, *)
@Generable(description: "A list of action items translated into another language")
struct TranslatedItems {
    @Guide(
        description:
            "One translated entry per input numbered line, same order and count, without the numbers"
    )
    var items: [String]
}

@available(macOS 26.0, iOS 26.0, *)
@Generable(description: "A structured, faithful meeting summary")
struct GeneratedSummary {
    @Guide(description: "One-paragraph overview of what the meeting was about and its outcome")
    var overview: String

    @Guide(
        description:
            "Up to 4 exact E-tags from the material that directly support the overview; empty when none apply"
    )
    var overviewEvidence: [String]

    // Schema guide descriptions (@Guide): one-line prompts;
    // partir el string no aporta y complica el prompt.
    // swiftlint:disable line_length
    @Guide(
        description:
            "Exactly one entry per instructed section heading, in the instructed order. Keep bullets and bulletEvidence empty when nothing applies; commitments still go in actionItems"
    )
    var sections: [GeneratedSection]

    @Guide(
        description:
            "ONLY commitments someone explicitly stated in the material, quoted with its owner's speaker label. Empty array when nobody committed to anything"
    )
    // swiftlint:enable line_length
    var actionItems: [GeneratedActionItem]
}

@available(macOS 26.0, iOS 26.0, *)
@Generable(description: "One summary section")
struct GeneratedSection {
    @Guide(description: "The section heading, exactly as instructed")
    var heading: String
    @Guide(description: "Terse factual bullet points; empty if nothing applies")
    var bullets: [String]
    @Guide(
        description:
            "One exact E-tag array per bullet, same order and count; "
            + "use up to 4 tags for every directly supported bullet and [] when none apply"
    )
    var bulletEvidence: [[String]]
}

@available(macOS 26.0, iOS 26.0, *)
@Generable(description: "A single action item")
struct GeneratedActionItem {
    @Guide(description: "What was committed to")
    var text: String
    @Guide(description: "Speaker label of the owner (e.g. Me, S1), or empty string if not stated")
    var owner: String
    @Guide(description: "Exact spoken deadline or date (e.g. Friday, Oct 15), or empty string if not stated")
    var deadline: String
    @Guide(
        description:
            "Up to 4 exact E-tags from the material that directly support this commitment; empty when none apply"
    )
    var evidence: [String]
}

@available(macOS 26.0, iOS 26.0, *)
extension GeneratedSummary {
    var structured: StructuredSummary {
        StructuredSummary(
            overview: overview,
            sections: sections.map {
                .init(
                    heading: $0.heading,
                    bullets: $0.bullets,
                    bulletEvidence: $0.bulletEvidence)
            },
            actionItems: actionItems.map {
                .init(
                    text: $0.text,
                    owner: $0.owner,
                    deadline: $0.deadline.isEmpty ? nil : $0.deadline,
                    evidence: $0.evidence)
            },
            overviewEvidence: overviewEvidence
        )
    }
}
#endif
