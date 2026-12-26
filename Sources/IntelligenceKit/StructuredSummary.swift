import Foundation
import PortavozCore

/// Provider-neutral shape of a generated summary. Foundation Models maps
/// its guided-generation output here; BYOK providers decode JSON into it.
/// Everything downstream (markdown, action-item owners) is shared.
public struct StructuredSummary: Codable, Sendable, Equatable {
    public struct Section: Codable, Sendable, Equatable {
        public var heading: String
        public var bullets: [String]
        /// One exact E-tag list per bullet. Optional keeps responses created
        /// before typed decision evidence decodable.
        public var bulletEvidence: [[String]]?

        public init(
            heading: String,
            bullets: [String],
            bulletEvidence: [[String]]? = nil
        ) {
            self.heading = heading
            self.bullets = bullets
            self.bulletEvidence = bulletEvidence
        }
    }

    public struct Item: Codable, Sendable, Equatable {
        public var text: String
        /// Speaker label as spoken in the transcript ("Me", "S1", a name);
        /// empty when ownership wasn't stated.
        public var owner: String
        /// Exact spoken deadline phrase (e.g. "Friday", "Oct 15"), or nil/empty when unstated.
        public var deadline: String?
        /// Exact request-local E-tags supporting this commitment.
        public var evidence: [String]?

        public init(
            text: String,
            owner: String = "",
            deadline: String? = nil,
            evidence: [String]? = nil
        ) {
            self.text = text
            self.owner = owner
            self.deadline = deadline
            self.evidence = evidence
        }
    }

    public var overview: String
    public var sections: [Section]
    public var actionItems: [Item]
    /// Compact transcript tags (E1, E2, …) supporting only the overview.
    /// Optional keeps older provider responses and local fixtures decodable.
    public var overviewEvidence: [String]?

    public init(
        overview: String,
        sections: [Section],
        actionItems: [Item],
        overviewEvidence: [String]? = nil
    ) {
        self.overview = overview
        self.sections = sections
        self.actionItems = actionItems
        self.overviewEvidence = overviewEvidence
    }

    private enum CodingKeys: String, CodingKey {
        case overview, sections, actionItems, overviewEvidence
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        overview = try container.decode(String.self, forKey: .overview)
        sections = try container.decode([Section].self, forKey: .sections)
        // Small local models sometimes fold commitments into a section and drop this key.
        actionItems = Self.decodeActionItems(from: container, forKey: .actionItems)
        overviewEvidence = Self.decodeFlatStringList(from: container, forKey: .overviewEvidence)
    }
}

extension StructuredSummary {
    /// Renders the canonical markdown snapshot for a `SummaryDraft`. The
    /// output language localizes the one heading WE write (the canonical
    /// action-items block) — every other heading arrives already translated
    /// by the model. `parse` reads back exactly the two headings written
    /// here; `isActionItemsHeading` below is the deliberately broader set
    /// used only to drop a model-narrated duplicate section while
    /// rendering.
    public func markdown(recipe: Recipe, language: String? = nil) -> String {
        var parts: [String] = []
        let trimmedOverview = overview.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedOverview.isEmpty {
            parts.append(trimmedOverview)
        }
        for section in sections where !section.bullets.isEmpty {
            // Models sometimes narrate the action items as a section despite
            // the schema note; the canonical block below already owns them,
            // so an action-items-shaped section would only duplicate — unless
            // the recipe explicitly defines that section (e.g. "Next Steps").
            if !actionItems.isEmpty, Self.shouldDropDuplicateActionSection(section, recipe: recipe) { continue }
            var block = "## \(section.heading)"
            for bullet in section.bullets {
                block += "\n- \(bullet)"
            }
            parts.append(block)
        }
        if !actionItems.isEmpty {
            var block = "## \(SummaryActionItemsHeading.text(for: language))"
            for item in actionItems {
                let owner = item.owner.isEmpty ? "" : " — \(item.owner)"
                block += "\n- [ ] \(item.text)\(owner)"
            }
            parts.append(block)
        }
        return parts.joined(separator: "\n\n")
    }

    /// Drops model-narrated duplicate action-item sections unless the active
    /// recipe explicitly declares that section (e.g. "Next Steps" or its localized form).
    private static func shouldDropDuplicateActionSection(_ section: Section, recipe: Recipe) -> Bool {
        let heading = section.heading.trimmingCharacters(in: .whitespacesAndNewlines)
        let isExplicitRecipeSection = recipe.sections.contains { recipeSection in
            recipeSection.caseInsensitiveCompare(heading) == .orderedSame
                || (recipeSection.caseInsensitiveCompare("Next Steps") == .orderedSame
                    && heading.folding(
                        options: [.diacriticInsensitive, .caseInsensitive],
                        locale: Locale(identifier: "en_US_POSIX")) == "proximos pasos")
        }
        return !isExplicitRecipeSection && isActionItemsHeading(heading)
    }

    /// Headings that mean "action items" in the languages the app ships:
    /// those sections duplicate the canonical block and are skipped. Public
    /// because the recap composer drops the same sections for the same
    /// reason — it re-renders commitments from the library's real done state.
    public static func isActionItemsHeading(_ heading: String) -> Bool {
        let normalized = heading.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        return [
            "action items", "action item", "pendientes", "next steps",
            "to-dos", "todos", "tareas", "tareas pendientes"
        ].contains(normalized)
    }

    /// Inverse of `markdown(recipe:language:)` for snapshots WE rendered
    /// (every stored summary goes through that renderer, so the format is
    /// ours). The canonical block — "## Action Items" or its Spanish
    /// "## Pendientes" — parses into `actionItems`, text and owner label
    /// split on the renderer's " — ", never into a section.
    /// Returns nil only when the text has none of the renderer's shape.
    public static func parse(markdown: String) -> StructuredSummary? {
        var overviewLines: [String] = []
        var sections: [Section] = []
        var items: [Item] = []
        var current: Section?
        var inActionItems = false

        for rawLine in markdown.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("## ") {
                if let current { sections.append(current) }
                let heading = String(line.dropFirst(3))
                // Only the two headings OUR renderer emits for the canonical
                // block — the broader isActionItemsHeading set would swallow
                // a real "Next Steps" section on re-parse.
                inActionItems = SummaryActionItemsHeading.isCanonical(heading)
                current = inActionItems ? nil : Section(heading: heading, bullets: [])
            } else if inActionItems, line.hasPrefix("- ") {
                var text = String(line.dropFirst(2))
                for box in ["[ ] ", "[x] "] where text.hasPrefix(box) {
                    text = String(text.dropFirst(box.count))
                }
                if let range = text.range(of: " — ", options: .backwards) {
                    items.append(
                        Item(
                            text: String(text[..<range.lowerBound]),
                            owner: String(text[range.upperBound...])))
                } else {
                    items.append(Item(text: text))
                }
            } else if line.hasPrefix("- "), current != nil {
                current?.bullets.append(String(line.dropFirst(2)))
            } else if current == nil, !inActionItems, !line.isEmpty {
                overviewLines.append(line)
            }
        }
        if let current { sections.append(current) }

        let overview = overviewLines.joined(separator: " ")
        guard !overview.isEmpty || !sections.isEmpty else { return nil }
        return StructuredSummary(overview: overview, sections: sections, actionItems: items)
    }

    /// Builds the final draft, resolving action-item owners against the
    /// meeting's speakers by label or display name (case-insensitive).
    public func draft(
        for request: SummaryRequest,
        includeEvidence: Bool = true
    ) -> SummaryDraft {
        let transcriptCorpus = request.segments.map(\.text).joined(separator: " ")
        var admitted = sanitizedForRendering().replacingPromptLeaks(
            ownerName: SummaryPromptLeakFilter.ownerName(in: request.speakers),
            transcript: transcriptCorpus)
        let groundedActions = admitted.groundedActions(for: request, transcriptCorpus: transcriptCorpus)
        admitted.actionItems = groundedActions.map(\.item)
        admitted.overview = SummaryOverviewAdmission.overview(
            admitted.overview,
            withoutSentencesRepeatedIn: admitted.renderedSectionBullets(for: request.recipe))
        let items = groundedActions.map { grounded in
            let deadlineText = grounded.deadlineText
            let suggestedDueDate = RelativeDeadlineParser.parse(
                deadlineText,
                relativeTo: request.meetingDate)
            return ActionItem(
                text: grounded.item.text,
                ownerSpeakerID: grounded.ownerSpeakerID,
                ownerHint: grounded.ownerHint,
                deadlineText: deadlineText,
                suggestedDueDate: suggestedDueDate)
        }
        let evidence = TranscriptFormatter.formatWithEvidence(
            segments: request.segments,
            speakers: request.speakers)
        let segmentsByID = Dictionary(
            request.segments.map { ($0.id, $0) },
            uniquingKeysWith: { first, _ in first })
        return SummaryDraft(
            meetingID: request.meetingID,
            recipeID: request.recipe.id,
            language: request.targetLanguage,
            markdown: admitted.markdown(
                recipe: request.recipe, language: request.targetLanguage),
            actionItems: items,
            claims: admitted.typedOverviewClaims(
                for: request,
                segmentIDsByTag: evidence.segmentIDsByTag,
                segmentsByID: segmentsByID,
                includeEvidence: includeEvidence),
            decisionEvidence: admitted.typedDecisionEvidence(
                for: request,
                segmentIDsByTag: evidence.segmentIDsByTag,
                segmentsByID: segmentsByID,
                includeEvidence: includeEvidence),
            sectionEvidence: admitted.typedSectionEvidence(
                for: request,
                segmentIDsByTag: evidence.segmentIDsByTag,
                segmentsByID: segmentsByID,
                includeEvidence: includeEvidence),
            actionItemEvidence: admitted.typedActionItemEvidence(
                items: items,
                segmentIDsByTag: evidence.segmentIDsByTag,
                segmentsByID: segmentsByID,
                targetLanguage: request.targetLanguage,
                includeEvidence: includeEvidence)
        )
    }

    private func renderedSectionBullets(for recipe: Recipe) -> [String] {
        sections
            .filter { actionItems.isEmpty || !Self.shouldDropDuplicateActionSection($0, recipe: recipe) }
            .flatMap(\.bullets)
    }

    private func typedOverviewClaims(
        for request: SummaryRequest,
        segmentIDsByTag: [String: UUID],
        segmentsByID: [UUID: TranscriptSegment],
        includeEvidence: Bool
    ) -> [SummaryClaim] {
        guard includeEvidence,
              !overview.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { return [] }
        let resolvedIDs = TranscriptFormatter.resolveEvidenceTags(
            overviewEvidence ?? [],
            segmentIDsByTag: segmentIDsByTag)
        let evidenceIDs = SummaryEvidenceAdmission.validatedSegmentIDs(
            for: overview,
            candidateIDs: resolvedIDs,
            segmentsByID: segmentsByID,
            targetLanguage: request.targetLanguage)
        return evidenceIDs.isEmpty
            ? []
            : [SummaryClaim(kind: .overview, evidenceSegmentIDs: evidenceIDs)]
    }

    private struct GroundedAction {
        let item: Item
        let ownerSpeakerID: SpeakerID?
        let ownerHint: String?
        let deadlineText: String?
    }

    /// Collapses embedded newlines inside bullets, strips leaked inline
    /// `[E#]` / `[T#]` tags from prose (rescuing exact `E#` tags when the
    /// structured evidence field was absent), drops bare tag-only bullets,
    /// and keeps `bulletEvidence` aligned 1-to-1 with `bullets`.
    private func sanitizedForRendering() -> StructuredSummary {
        var copy = self
        let (cleanOverview, overviewInlineTags) = Self.strippingInlineEvidenceTags(from: overview)
        copy.overview = cleanOverview
        if copy.overviewEvidence?.isEmpty != false, !overviewInlineTags.isEmpty {
            copy.overviewEvidence = overviewInlineTags
        }
        copy.sections = sections.map { section in
            let pairedEvidence = section.bulletEvidence
            let hasAlignedEvidence = pairedEvidence?.count == section.bullets.count
            var cleanBullets: [String] = []
            var cleanEvidence: [[String]] = []
            var rescuedAnyEvidence = false
            for (index, rawBullet) in section.bullets.enumerated() {
                let singleLine = rawBullet
                    .components(separatedBy: .newlines)
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }
                    .joined(separator: " ")
                guard !singleLine.isEmpty else { continue }
                // Models occasionally emit bare evidence tags ("E11", "[E11, E12]")
                // as their own bullet; fold them onto the preceding bullet instead of rendering them.
                if let bareTags = Self.bareEvidenceTags(in: singleLine) {
                    if !cleanEvidence.isEmpty {
                        for tag in bareTags where !cleanEvidence[cleanEvidence.count - 1].contains(tag) {
                            cleanEvidence[cleanEvidence.count - 1].append(tag)
                        }
                        rescuedAnyEvidence = true
                    }
                    continue
                }
                let (strippedBullet, inlineTags) = Self.strippingInlineEvidenceTags(from: singleLine)
                guard !strippedBullet.isEmpty else { continue }
                cleanBullets.append(strippedBullet)
                let structuredTags = hasAlignedEvidence ? (pairedEvidence?[index] ?? []) : []
                if !structuredTags.isEmpty {
                    cleanEvidence.append(structuredTags)
                } else if !inlineTags.isEmpty {
                    cleanEvidence.append(inlineTags)
                    rescuedAnyEvidence = true
                } else {
                    cleanEvidence.append([])
                }
            }
            let keepEvidence = hasAlignedEvidence || rescuedAnyEvidence
            return Section(
                heading: section.heading.trimmingCharacters(in: .whitespacesAndNewlines),
                bullets: cleanBullets,
                bulletEvidence: keepEvidence ? cleanEvidence : nil)
        }
        copy.actionItems = actionItems.map { item in
            var updated = item
            let (strippedText, inlineTags) = Self.strippingInlineEvidenceTags(from: item.text)
            updated.text = strippedText
            if updated.evidence?.isEmpty != false, !inlineTags.isEmpty {
                updated.evidence = inlineTags
            }
            return updated
        }
        return copy
    }

    private static let inlineEvidencePattern =
        #"\s*\[(?:\s*[ET]\d+(?:\s*[-–]\s*[ET]?\d+)?\s*(?:,\s*)?)+\]"#
    private static let exactEvidenceTagPattern = #"\bE\d+\b"#
    private static let bareEvidenceTagsPattern = #"^\[?\s*E\d+(?:\s*,\s*E\d+)*\s*\]?$"#

    private static func bareEvidenceTags(in text: String) -> [String]? {
        guard text.range(of: bareEvidenceTagsPattern, options: .regularExpression) != nil else {
            return nil
        }
        var tags: [String] = []
        var remainder = text[...]
        while let range = remainder.range(of: exactEvidenceTagPattern, options: .regularExpression) {
            let tag = String(remainder[range])
            if !tags.contains(tag) { tags.append(tag) }
            remainder = remainder[range.upperBound...]
        }
        return tags
    }

    private static let inlineEvidenceRegex = try? NSRegularExpression(pattern: inlineEvidencePattern)
    private static let exactEvidenceTagRegex = try? NSRegularExpression(pattern: exactEvidenceTagPattern)

    private static func strippingInlineEvidenceTags(from text: String) -> (String, [String]) {
        guard let bracketRegex = Self.inlineEvidenceRegex else {
            return (text, [])
        }
        let fullRange = NSRange(text.startIndex..., in: text)
        let matches = bracketRegex.matches(in: text, range: fullRange)
        guard !matches.isEmpty else { return (text, []) }
        var rescued: [String] = []
        if let tagRegex = Self.exactEvidenceTagRegex {
            for match in matches {
                guard let swiftRange = Range(match.range, in: text) else { continue }
                let segment = String(text[swiftRange])
                // Only rescue exact single tags (skip ranges like E92-E93).
                if segment.contains("-") || segment.contains("–") { continue }
                let tagMatches = tagRegex.matches(
                    in: segment,
                    range: NSRange(segment.startIndex..., in: segment))
                for tagMatch in tagMatches {
                    guard let r = Range(tagMatch.range, in: segment) else { continue }
                    let tag = String(segment[r])
                    if !rescued.contains(tag) { rescued.append(tag) }
                }
            }
        }
        // The pattern consumes only the whitespace before each tag, so text
        // elsewhere (" .NET", "a  b") keeps its spacing.
        let stripped = bracketRegex
            .stringByReplacingMatches(in: text, range: fullRange, withTemplate: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return (stripped, rescued)
    }

    /// Admitted, owner-grounded action items. A lone word survives only once
    /// grounding leaves it an owner or a real deadline.
    private func groundedActions(
        for request: SummaryRequest,
        transcriptCorpus: String
    ) -> [GroundedAction] {
        SummaryActionAdmission.admittedItems(actionItems, sections: sections, recipe: request.recipe)
            .compactMap {
                Self.groundedAction($0, speakers: request.speakers, transcriptCorpus: transcriptCorpus)
            }
            .filter { grounded in
                !SummaryActionAdmission.isSingleWord(grounded.item.text)
                    || grounded.ownerSpeakerID != nil
                    || grounded.ownerHint != nil
                    || grounded.deadlineText != nil
            }
    }

    /// Generated owner strings are untrusted. Exact labels take precedence;
    /// a display name is admitted only when it uniquely identifies one cast
    /// member. Unmatched plausible owner names stay in `ownerHint` only when
    /// actually spoken in the transcript so identity is never fabricated.
    private static func groundedAction(
        _ item: Item,
        speakers: [Speaker],
        transcriptCorpus: String
    ) -> GroundedAction? {
        let rawOwner = item.owner.trimmingCharacters(in: .whitespacesAndNewlines)
        let speaker = matchedSpeaker(for: rawOwner, speakers: speakers)
        let trimmedDisplayName = speaker?.displayName?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        var admitted = item
        admitted.text = strippingOwnerPrefix(from: item.text, owner: rawOwner)
        if let speaker {
            // Only a grounded owner renders after the task, so only then is a
            // repeated subject redundant; try longest names first so a full name
            // wins over a shorter prefix alias.
            let names = [rawOwner, speaker.label, trimmedDisplayName ?? ""]
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
                .sorted { $0.count > $1.count }
            for name in names {
                let stripped = strippingOwnerSubject(from: admitted.text, owner: name)
                if stripped != admitted.text {
                    admitted.text = stripped
                    break
                }
            }
        }
        admitted.owner = speaker.map { speaker in
            if let displayName = trimmedDisplayName, !displayName.isEmpty {
                return displayName
            }
            return speaker.label
        } ?? ""
        let trimmedText = admitted.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedText.isEmpty else { return nil }
        admitted.text = trimmedText
        let ownerHint: String?
        if speaker == nil,
           !rawOwner.isEmpty,
           rawOwner.count <= 40,
           !SummaryActionAdmission.isPlaceholder(rawOwner),
           isMentionedInTranscript(rawOwner, corpus: transcriptCorpus) {
            ownerHint = rawOwner
        } else {
            ownerHint = nil
        }
        let cleanedDeadline = item.deadline?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let deadlineText = cleanedDeadline.flatMap { deadline in
            deadline.isEmpty || deadline.count > 60 || SummaryActionAdmission.isPlaceholder(deadline)
                ? nil
                : deadline
        }
        return GroundedAction(
            item: admitted,
            ownerSpeakerID: speaker?.id,
            ownerHint: ownerHint,
            deadlineText: deadlineText)
    }

    private static func isMentionedInTranscript(_ name: String, corpus: String) -> Bool {
        let escaped = NSRegularExpression.escapedPattern(for: name)
        let pattern = "(?<![\\p{L}\\p{N}_])\(escaped)(?![\\p{L}\\p{N}_])"
        return corpus.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
    }

    private static func matchedSpeaker(
        for owner: String,
        speakers: [Speaker]
    ) -> Speaker? {
        guard !owner.isEmpty else { return nil }
        let labelMatches = speakers.filter {
            $0.label.caseInsensitiveCompare(owner) == .orderedSame
        }
        if labelMatches.count == 1 {
            return labelMatches[0]
        }
        guard labelMatches.isEmpty else { return nil }
        let nameMatches = speakers.filter {
            $0.displayName?.caseInsensitiveCompare(owner) == .orderedSame
        }
        return nameMatches.count == 1 ? nameMatches[0] : nil
    }

    private static func strippingOwnerPrefix(from text: String, owner: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !owner.isEmpty else { return trimmed }
        for separator in [":", " —", " -"] {
            let prefix = owner + separator
            guard let match = trimmed.range(
                of: prefix,
                options: [.anchored, .caseInsensitive])
            else { continue }
            return trimmed[match.upperBound...]
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return trimmed
    }

    /// "S4 will draft the plan" → "Will draft the plan". A following
    /// conjunction ("S4 and Ana …") means a shared subject; a following
    /// determiner ("Mark the notes …") means an imperative verb. Keep both.
    private static func strippingOwnerSubject(from text: String, owner: String) -> String {
        let prefix = owner + " "
        guard let match = text.range(of: prefix, options: [.anchored, .caseInsensitive]) else {
            return text
        }
        let remainder = text[match.upperBound...].trimmingCharacters(in: .whitespaces)
        let nextWord = remainder.prefix { !$0.isWhitespace && !",/;".contains($0) }.lowercased()
        guard let first = remainder.first, first.isLowercase,
              !ownerSubjectConjunctions.contains(nextWord),
              !ownerSubjectDeterminers.contains(nextWord)
        else { return text }
        return first.uppercased() + remainder.dropFirst()
    }

    private static let ownerSubjectConjunctions: Set<String> = [
        "y", "e", "o", "u", "con", "and", "or", "with"
    ]

    private static let ownerSubjectDeterminers: Set<String> = [
        "the", "a", "an", "this", "that", "these", "those",
        "el", "la", "los", "las", "un", "una", "unos", "unas"
    ]

    private func typedActionItemEvidence(
        items: [ActionItem],
        segmentIDsByTag: [String: UUID],
        segmentsByID: [UUID: TranscriptSegment],
        targetLanguage: String,
        includeEvidence: Bool
    ) -> [SummaryActionItemEvidence] {
        guard includeEvidence, items.count == actionItems.count else { return [] }
        return zip(items, actionItems).compactMap { item, structured -> SummaryActionItemEvidence? in
            let ids = TranscriptFormatter.resolveEvidenceTags(
                structured.evidence ?? [],
                segmentIDsByTag: segmentIDsByTag)
            let validatedIDs = SummaryEvidenceAdmission.validatedSegmentIDs(
                for: structured.text,
                candidateIDs: ids,
                segmentsByID: segmentsByID,
                targetLanguage: targetLanguage)
            guard !validatedIDs.isEmpty else { return nil }
            return SummaryActionItemEvidence(
                actionItemID: item.id,
                evidenceSegmentIDs: validatedIDs)
        }
    }

    private func typedDecisionEvidence(
        for request: SummaryRequest,
        segmentIDsByTag: [String: UUID],
        segmentsByID: [UUID: TranscriptSegment],
        includeEvidence: Bool
    ) -> [SummaryDecisionEvidence] {
        guard includeEvidence,
              sections.count == request.recipe.sections.count,
              !request.recipe.decisionSectionIndexes.isEmpty
        else { return [] }

        var result: [SummaryDecisionEvidence] = []
        var renderedSectionOrdinal = 0
        for (sectionIndex, section) in sections.enumerated() where !section.bullets.isEmpty {
            if !actionItems.isEmpty, Self.shouldDropDuplicateActionSection(section, recipe: request.recipe) { continue }
            defer { renderedSectionOrdinal += 1 }
            guard request.recipe.decisionSectionIndexes.contains(sectionIndex),
                  let bulletEvidence = section.bulletEvidence,
                  bulletEvidence.count == section.bullets.count
            else { continue }
            for (bulletOrdinal, tags) in bulletEvidence.enumerated() {
                let ids = TranscriptFormatter.resolveEvidenceTags(
                    tags,
                    segmentIDsByTag: segmentIDsByTag)
                let validatedIDs = SummaryEvidenceAdmission.validatedSegmentIDs(
                    for: section.bullets[bulletOrdinal],
                    candidateIDs: ids,
                    segmentsByID: segmentsByID,
                    targetLanguage: request.targetLanguage)
                guard !validatedIDs.isEmpty else { continue }
                result.append(SummaryDecisionEvidence(
                    sectionOrdinal: renderedSectionOrdinal,
                    bulletOrdinal: bulletOrdinal,
                    evidenceSegmentIDs: validatedIDs))
            }
        }
        return result
    }

    private func typedSectionEvidence(
        for request: SummaryRequest,
        segmentIDsByTag: [String: UUID],
        segmentsByID: [UUID: TranscriptSegment],
        includeEvidence: Bool
    ) -> [SummarySectionEvidence] {
        guard includeEvidence else { return [] }
        let decisionIndexes = Set(request.recipe.decisionSectionIndexes)
        let matchesRecipeOrder = sections.count == request.recipe.sections.count
        var result: [SummarySectionEvidence] = []
        var renderedSectionOrdinal = 0
        for (sectionIndex, section) in sections.enumerated() where !section.bullets.isEmpty {
            if !actionItems.isEmpty, Self.shouldDropDuplicateActionSection(section, recipe: request.recipe) { continue }
            defer { renderedSectionOrdinal += 1 }
            // Decision sections already carry typed decisionEvidence; avoid duplicating rows.
            if matchesRecipeOrder, decisionIndexes.contains(sectionIndex) { continue }
            guard let bulletEvidence = section.bulletEvidence,
                  bulletEvidence.count == section.bullets.count
            else { continue }
            for (bulletOrdinal, tags) in bulletEvidence.enumerated() {
                let ids = TranscriptFormatter.resolveEvidenceTags(
                    tags,
                    segmentIDsByTag: segmentIDsByTag)
                let validatedIDs = SummaryEvidenceAdmission.validatedSegmentIDs(
                    for: section.bullets[bulletOrdinal],
                    candidateIDs: ids,
                    segmentsByID: segmentsByID,
                    targetLanguage: request.targetLanguage)
                guard !validatedIDs.isEmpty else { continue }
                result.append(SummarySectionEvidence(
                    sectionOrdinal: renderedSectionOrdinal,
                    bulletOrdinal: bulletOrdinal,
                    evidenceSegmentIDs: validatedIDs))
            }
        }
        return result
    }

    static func translatedSectionEvidence(
        from pivot: SummaryDraft,
        into sections: [Section]
    ) -> [SummarySectionEvidence] {
        let rendered = sections.filter { !$0.bullets.isEmpty }
        return pivot.sectionEvidence.compactMap { entry in
            guard rendered.indices.contains(entry.sectionOrdinal),
                  rendered[entry.sectionOrdinal].bullets.indices.contains(entry.bulletOrdinal)
            else { return nil }
            return SummarySectionEvidence(
                sectionOrdinal: entry.sectionOrdinal,
                bulletOrdinal: entry.bulletOrdinal,
                sourceTranscriptRevision: entry.sourceTranscriptRevision,
                evidenceSegmentIDs: entry.evidenceSegmentIDs,
                unavailableEvidenceCount: entry.unavailableEvidenceCount)
        }
    }

    /// Translation preserves typed evidence only when the rendered section
    /// and bullet coordinate still exists after positional validation.
    static func translatedDecisionEvidence(
        from pivot: SummaryDraft,
        into sections: [Section]
    ) -> [SummaryDecisionEvidence] {
        let rendered = sections.filter { !$0.bullets.isEmpty }
        return pivot.decisionEvidence.compactMap { decision in
            guard rendered.indices.contains(decision.sectionOrdinal),
                  rendered[decision.sectionOrdinal].bullets.indices.contains(
                    decision.bulletOrdinal)
            else { return nil }
            return SummaryDecisionEvidence(
                sectionOrdinal: decision.sectionOrdinal,
                bulletOrdinal: decision.bulletOrdinal,
                sourceTranscriptRevision: decision.sourceTranscriptRevision,
                evidenceSegmentIDs: decision.evidenceSegmentIDs,
                unavailableEvidenceCount: decision.unavailableEvidenceCount)
        }
    }

    /// Action items receive fresh IDs on translation; evidence follows the
    /// corresponding item position rather than a rendered Markdown section.
    static func translatedActionItemEvidence(
        from pivot: SummaryDraft,
        into items: [ActionItem]
    ) -> [SummaryActionItemEvidence] {
        guard pivot.actionItems.count == items.count else { return [] }
        let evidenceByItem = pivot.actionItemEvidence.reduce(
            into: [UUID: SummaryActionItemEvidence]()
        ) { result, evidence in
            if result[evidence.actionItemID] == nil {
                result[evidence.actionItemID] = evidence
            }
        }
        return zip(pivot.actionItems, items).compactMap { oldItem, newItem in
            guard let evidence = evidenceByItem[oldItem.id] else { return nil }
            return SummaryActionItemEvidence(
                actionItemID: newItem.id,
                sourceTranscriptRevision: evidence.sourceTranscriptRevision,
                evidenceSegmentIDs: evidence.evidenceSegmentIDs,
                unavailableEvidenceCount: evidence.unavailableEvidenceCount)
        }
    }
}
