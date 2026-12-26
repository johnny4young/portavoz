import Foundation
import PortavozCore
import StorageKit

/// Carries a speaker rename into the stored summary without a model. The
/// old name is replaced only as a whole word, so "Ana" never touches "Anabel".
public enum SummarySpeakerRename {
    /// The summary with fresh row identities, or nil when the name does not appear.
    /// An occurrence inside one of `longerNames` is left alone: undoing "Mary"
    /// keeps "Anna Mary" but still replaces "Thanks Mary".
    public static func renamed(
        _ draft: SummaryDraft,
        from oldName: String,
        to newName: String,
        sparing longerNames: [String] = []
    ) -> SummaryDraft? {
        let old = oldName.trimmingCharacters(in: .whitespacesAndNewlines)
        let new = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !old.isEmpty, !new.isEmpty, old != new,
              let pattern = try? NSRegularExpression(
                pattern: "(?<![\\p{L}\\p{N}_])"
                    + NSRegularExpression.escapedPattern(for: old)
                    + "(?![\\p{L}\\p{M}\\p{N}_])")
        else { return nil }
        let spared = longerNames
            .filter { isPartOfAnotherName(old, among: [$0]) }
            .map(nameTokens)
            .filter { $0.count > 1 }
        func replace(_ text: String) -> String {
            let protected = protectedRanges(in: text, of: nameTokens(old), sparing: spared)
            var result = ""
            var copied = text.startIndex
            for match in pattern.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
                guard let range = Range(match.range, in: text),
                      !protected.contains(where: { NSIntersectionRange($0, match.range) == match.range })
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

    private static let wordRegex = try? NSRegularExpression(pattern: "[\\p{L}\\p{M}\\p{N}_]+")

    /// Finds occurrences of known multi-word names in prose regardless of case
    /// or diacritics, whole or shortened ("Ana Lee" for "Ana Lee Smith").
    private static func protectedRanges(
        in text: String,
        of name: [String],
        sparing spared: [[String]]
    ) -> [NSRange] {
        guard !spared.isEmpty,
              let wordPattern = Self.wordRegex
        else { return [] }
        let matches = wordPattern.matches(in: text, range: NSRange(text.startIndex..., in: text))
        let tokens: [(nsRange: NSRange, range: Range<String.Index>, key: String?)] = matches.compactMap { match in
            guard let range = Range(match.range, in: text) else { return nil }
            let slice = text[range]
            let key = slice.contains("_") ? nil : PersonAliasNormalizer.normalize(String(slice))
            return (match.range, range, key)
        }
        guard tokens.count > 1 else { return [] }
        let joined = (0..<(tokens.count - 1)).map { index in
            let between = text[tokens[index].range.upperBound..<tokens[index + 1].range.lowerBound]
            return joinsName(between, afterInitial: text[tokens[index].range].count == 1)
        }
        var ranges: [NSRange] = []
        for target in spared where target.count <= tokens.count {
            for start in 0...(tokens.count - target.count) {
                let keysMatch = (0..<target.count).allSatisfy { tokens[start + $0].key == target[$0] }
                let linksMatch = (0..<(target.count - 1)).allSatisfy { joined[start + $0] }
                if keysMatch, linksMatch {
                    ranges.append(NSUnionRange(
                        tokens[start].nsRange,
                        tokens[start + target.count - 1].nsRange))
                }
            }
        }
        // A neighbor from the same longer name is enough, if capitalized: a
        // lowercase particle ("de", "van") is also an ordinary word.
        let otherKeys = Set(spared.joined()).subtracting(name)
        func isOtherPart(_ index: Int) -> Bool {
            guard let key = tokens[index].key, otherKeys.contains(key) else { return false }
            return text[tokens[index].range].first?.isUppercase == true
        }
        for start in tokens.indices.dropLast(name.count - 1)
        where name.indices.allSatisfy({ tokens[start + $0].key == name[$0] }) {
            let end = start + name.count - 1
            if (start > 0 && joined[start - 1] && isOtherPart(start - 1))
                || (end < joined.count && joined[end] && isOtherPart(end + 1)) {
                ranges.append(NSUnionRange(tokens[start].nsRange, tokens[end].nsRange))
            }
        }
        return ranges
    }

    /// Whether the text between two words keeps them in one name: a hyphen, an
    /// apostrophe, spaces around emphasis, or a soft wrap, never a new list item.
    private static func joinsName(_ between: Substring, afterInitial: Bool) -> Bool {
        let gap = afterInitial && between.first == "." ? between.dropFirst() : between
        return gap.wholeMatch(of: /[-'\u{2010}\u{2011}\u{2019}\u{02BC}]|\*{0,3}[\h]+\*{0,3}|\h*\R\h*/) != nil
    }

    /// Every name the summary may also carry: the meeting's speakers, the
    /// people invited around its start and the device owner. `renamed` spares
    /// only the ones that contain the old name, so renaming "Ana" keeps
    /// "Ana Lucia" whole.
    public static func knownNames(
        in detail: MeetingLibraryDetail,
        candidates: (any MeetingNameCandidateProviding)?,
        ownerName: String?
    ) async -> [String] {
        var names = detail.speakers.compactMap(\.displayName)
        if let candidates { names += await candidates.candidates(around: detail.meeting.startedAt).names }
        if let ownerName { names.append(ownerName) }
        return names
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
        sparing longerNames: [String] = []
    ) async throws -> Int? {
        try await store.rewriteCurrentSummary(meetingID: meetingID) {
            SummarySpeakerRename.renamed($0, from: oldName, to: newName, sparing: longerNames)
        }
    }
}
