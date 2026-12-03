import Foundation
import PortavozCore
import StorageKit

/// Carries a speaker rename into the stored summary without a model. The
/// old name is replaced only as a whole word, so "Ana" never touches "Anabel".
public enum SummarySpeakerRename {
    /// The summary with fresh row identities, or nil when the name does not appear.
    /// With `sparingNameNeighbors`, an occurrence written next to another
    /// capitalized word is left alone: undoing "María" keeps "Ana María".
    public static func renamed(
        _ draft: SummaryDraft,
        from oldName: String,
        to newName: String,
        sparingNameNeighbors: Bool = false
    ) -> SummaryDraft? {
        let old = oldName.trimmingCharacters(in: .whitespacesAndNewlines)
        let new = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !old.isEmpty, !new.isEmpty, old != new,
              let pattern = try? NSRegularExpression(
                pattern: "(?<![\\p{L}\\p{N}_])"
                    + NSRegularExpression.escapedPattern(for: old)
                    + "(?![\\p{L}\\p{N}_])")
        else { return nil }
        func replace(_ text: String) -> String {
            var result = ""
            var copied = text.startIndex
            for match in pattern.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
                guard let range = Range(match.range, in: text),
                      !(sparingNameNeighbors && touchesCapitalizedWord(range, in: text))
                else { continue }
                result += text[copied..<range.lowerBound] + new
                copied = range.upperBound
            }
            return result + text[copied...]
        }

        let markdown = replace(draft.markdown)
        let items = draft.actionItems.map { item in
            (old: item.id, new: ActionItem(
                text: replace(item.text),
                ownerSpeakerID: item.ownerSpeakerID,
                ownerHint: item.ownerHint.map(replace),
                deadlineText: item.deadlineText,
                suggestedDueDate: item.suggestedDueDate,
                isDone: item.isDone))
        }
        guard markdown != draft.markdown
            || zip(draft.actionItems, items).contains(where: {
                $0.text != $1.new.text || $0.ownerHint != $1.new.ownerHint
            })
        else { return nil }

        // Snapshots are immutable rows, so the next version mints its own IDs.
        let itemIDs = Dictionary(uniqueKeysWithValues: items.map { ($0.old, $0.new.id) })
        return rebuildDraft(
            from: draft,
            markdown: markdown,
            actionItems: items.map(\.new),
            itemIDs: itemIDs)
    }

    /// True when the nearest word on either side, across spaces or tabs only,
    /// starts with an uppercase letter.
    static func touchesCapitalizedWord(_ range: Range<String.Index>, in text: String) -> Bool {
        let gap: Set<Character> = [" ", "\t", "\u{00A0}"]
        var after = range.upperBound
        while after < text.endIndex, gap.contains(text[after]) { after = text.index(after: after) }
        if after > range.upperBound, after < text.endIndex, text[after].isUppercase { return true }

        var before = range.lowerBound
        while before > text.startIndex, gap.contains(text[text.index(before: before)]) {
            before = text.index(before: before)
        }
        guard before < range.lowerBound else { return false }
        var wordStart = before
        while wordStart > text.startIndex, text[text.index(before: wordStart)].isLetter {
            wordStart = text.index(before: wordStart)
        }
        return wordStart < before && text[wordStart].isUppercase
    }

    /// True when the name is part of a longer name someone in the meeting may
    /// carry, so the summary text cannot tell the two apart.
    public static func isPartOfAnotherName(_ name: String, among names: [String]) -> Bool {
        let tokens = nameTokens(name)
        guard !tokens.isEmpty else { return false }
        return names.contains { other in
            let otherTokens = nameTokens(other)
            guard otherTokens.count > tokens.count else { return false }
            return (0...(otherTokens.count - tokens.count)).contains {
                Array(otherTokens[$0..<($0 + tokens.count)]) == tokens
            }
        }
    }

    private static func nameTokens(_ name: String) -> [String] {
        name.split(whereSeparator: { !$0.isLetter && !$0.isNumber })
            .compactMap { PersonAliasNormalizer.normalize(String($0)) }
    }

    private static func rebuildDraft(
        from draft: SummaryDraft,
        markdown: String,
        actionItems: [ActionItem],
        itemIDs: [UUID: UUID]
    ) -> SummaryDraft {
        SummaryDraft(
            meetingID: draft.meetingID,
            recipeID: draft.recipeID,
            language: draft.language,
            markdown: markdown,
            actionItems: actionItems,
            claims: draft.claims.map {
                SummaryClaim(
                    kind: $0.kind,
                    sourceTranscriptRevision: $0.sourceTranscriptRevision,
                    evidenceSegmentIDs: $0.evidenceSegmentIDs,
                    unavailableEvidenceCount: $0.unavailableEvidenceCount,
                    feedback: $0.feedback)
            },
            decisionEvidence: draft.decisionEvidence.map {
                SummaryDecisionEvidence(
                    sectionOrdinal: $0.sectionOrdinal,
                    bulletOrdinal: $0.bulletOrdinal,
                    sourceTranscriptRevision: $0.sourceTranscriptRevision,
                    evidenceSegmentIDs: $0.evidenceSegmentIDs,
                    unavailableEvidenceCount: $0.unavailableEvidenceCount)
            },
            sectionEvidence: draft.sectionEvidence.map {
                SummarySectionEvidence(
                    sectionOrdinal: $0.sectionOrdinal,
                    bulletOrdinal: $0.bulletOrdinal,
                    sourceTranscriptRevision: $0.sourceTranscriptRevision,
                    evidenceSegmentIDs: $0.evidenceSegmentIDs,
                    unavailableEvidenceCount: $0.unavailableEvidenceCount)
            },
            actionItemEvidence: draft.actionItemEvidence.compactMap { evidence in
                itemIDs[evidence.actionItemID].map {
                    SummaryActionItemEvidence(
                        actionItemID: $0,
                        sourceTranscriptRevision: evidence.sourceTranscriptRevision,
                        evidenceSegmentIDs: evidence.evidenceSegmentIDs,
                        unavailableEvidenceCount: evidence.unavailableEvidenceCount)
                }
            })
    }
}

public protocol SummaryRewriteStore: Sendable {
    func rewriteCurrentSummary(
        meetingID: MeetingID,
        _ rewrite: @escaping @Sendable (SummaryDraft) -> SummaryDraft?
    ) async throws -> Int?
}

extension MeetingStore: SummaryRewriteStore {}

/// Saves the renamed summary as a new version; nil when it never named the speaker.
public struct ApplySpeakerRenameToSummary: Sendable {
    private let store: any SummaryRewriteStore

    public init(store: any SummaryRewriteStore) {
        self.store = store
    }

    @discardableResult
    public func execute(
        meetingID: MeetingID,
        from oldName: String,
        to newName: String,
        sparingNameNeighbors: Bool = false
    ) async throws -> Int? {
        try await store.rewriteCurrentSummary(meetingID: meetingID) {
            SummarySpeakerRename.renamed(
                $0, from: oldName, to: newName, sparingNameNeighbors: sparingNameNeighbors)
        }
    }
}
