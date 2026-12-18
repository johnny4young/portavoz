import Foundation

/// Surfaces that retain local recent search queries.
public enum SearchQueryScope: String, Codable, CaseIterable, Sendable {
    case library
    case commandPalette
}

/// One persisted local search query entry ordered most-recent-first within its scope.
public struct SearchQueryHistoryEntry: Equatable, Hashable, Identifiable, Sendable {
    public let id: UUID
    public let scope: SearchQueryScope
    public let query: String
    public let lastSearchedAt: Date

    public init(
        id: UUID,
        scope: SearchQueryScope,
        query: String,
        lastSearchedAt: Date
    ) {
        self.id = id
        self.scope = scope
        self.query = query
        self.lastSearchedAt = lastSearchedAt
    }
}

/// Observable query-history snapshot for one search surface.
public struct SearchQueryHistoryState: Equatable, Sendable {
    public let isPersistenceEnabled: Bool
    public let generation: Int
    public let entries: [SearchQueryHistoryEntry]

    public static let empty = SearchQueryHistoryState(
        isPersistenceEnabled: true,
        generation: 0,
        entries: [])

    public init(
        isPersistenceEnabled: Bool,
        generation: Int,
        entries: [SearchQueryHistoryEntry]
    ) {
        self.isPersistenceEnabled = isPersistenceEnabled
        self.generation = generation
        self.entries = entries
    }

    /// Entries a surface may suggest or recall; none while saving is off.
    public var recallableEntries: [SearchQueryHistoryEntry] {
        isPersistenceEnabled ? entries : []
    }
}

/// Device-local search-history policy and total entry count for Settings.
public struct SearchQueryHistorySettingsState: Equatable, Sendable {
    public let isPersistenceEnabled: Bool
    public let generation: Int
    public let totalCount: Int

    public static let initial = SearchQueryHistorySettingsState(
        isPersistenceEnabled: true,
        generation: 0,
        totalCount: 0)

    public init(
        isPersistenceEnabled: Bool,
        generation: Int,
        totalCount: Int
    ) {
        self.isPersistenceEnabled = isPersistenceEnabled
        self.generation = generation
        self.totalCount = totalCount
    }
}

/// Confirmed result of attempting to persist one search query.
public enum SearchQueryHistoryRecordOutcome: Equatable, Sendable {
    case recorded
    case disabled
    case ignored
    case staleGeneration
}

/// Normalization and deduplication keys for local search query history.
public enum SearchQueryNormalizer {
    public static let maximumQueryCharacters = 500
    public static let defaultMaximumStoredEntries = 50
    private static let locale = Locale(identifier: "en_US_POSIX")

    /// Collapses whitespace and bounds query length; blank or oversized input returns nil.
    public static func normalizeDisplay(_ raw: String) -> String? {
        let collapsed = raw.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard !collapsed.isEmpty, collapsed.count <= maximumQueryCharacters else {
            return nil
        }
        return collapsed
    }

    /// Case-, diacritic-, and width-folded key used for deduplication and matching.
    public static func canonicalKey(_ raw: String) -> String? {
        guard let display = normalizeDisplay(raw) else { return nil }
        return display
            .folding(
                options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive],
                locale: locale)
            .lowercased(with: locale)
    }
}

/// Filters recent queries while preserving most-recent-first order within match tiers.
public enum SearchQueryHistoryFilter {
    public static func suggestions(
        from entries: [SearchQueryHistoryEntry],
        matching rawQuery: String,
        limit: Int
    ) -> [SearchQueryHistoryEntry] {
        guard limit > 0, !entries.isEmpty else { return [] }
        guard let display = SearchQueryNormalizer.normalizeDisplay(rawQuery),
              let queryKey = SearchQueryNormalizer.canonicalKey(display)
        else {
            return Array(entries.prefix(limit))
        }

        let queryTokens = queryKey.split(separator: " ").map(String.init)
        var prefixMatches: [SearchQueryHistoryEntry] = []
        var substringMatches: [SearchQueryHistoryEntry] = []
        var tokenMatches: [SearchQueryHistoryEntry] = []

        for entry in entries {
            guard let entryDisplay = SearchQueryNormalizer.normalizeDisplay(entry.query),
                  let entryKey = SearchQueryNormalizer.canonicalKey(entryDisplay),
                  entryDisplay != display
            else { continue }

            if entryKey.hasPrefix(queryKey) {
                prefixMatches.append(entry)
            } else if entryKey.contains(queryKey) {
                substringMatches.append(entry)
            } else if queryTokens.count > 1,
                      queryTokens.allSatisfy({ entryKey.contains($0) }) {
                tokenMatches.append(entry)
            }
        }

        return Array((prefixMatches + substringMatches + tokenMatches).prefix(limit))
    }
}

/// Pure Up/Down keyboard recall state machine for search fields.
public struct SearchQueryRecallState: Equatable, Sendable {
    public enum Direction: Equatable, Sendable {
        case reverseChronological
        case listNavigation
    }

    public let direction: Direction
    public let savedDraft: String
    public let candidates: [SearchQueryHistoryEntry]
    public let selectedIndex: Int

    public init(
        direction: Direction,
        savedDraft: String,
        candidates: [SearchQueryHistoryEntry],
        selectedIndex: Int
    ) {
        self.direction = direction
        self.savedDraft = savedDraft
        self.candidates = candidates
        self.selectedIndex = selectedIndex
    }

    public var selectedEntry: SearchQueryHistoryEntry? {
        guard candidates.indices.contains(selectedIndex) else { return nil }
        return candidates[selectedIndex]
    }

    /// Rows a search surface lists: the active recall list, else filtered recent queries.
    public static func visibleSuggestions(
        recall: SearchQueryRecallState?,
        entries: [SearchQueryHistoryEntry],
        query: String,
        limit: Int
    ) -> [SearchQueryHistoryEntry] {
        guard let recall else {
            return SearchQueryHistoryFilter.suggestions(from: entries, matching: query, limit: limit)
        }
        if recall.direction == .listNavigation {
            return recall.candidates
        }
        return Array(recall.candidates.prefix(limit))
    }

    /// Drops candidates no longer saved and clamps the selection; nil when none remain.
    public func reconciled(with entries: [SearchQueryHistoryEntry]) -> SearchQueryRecallState? {
        let savedIDs = Set(entries.map(\.id))
        let remaining = candidates.filter { savedIDs.contains($0.id) }
        guard !remaining.isEmpty else { return nil }
        return SearchQueryRecallState(
            direction: direction,
            savedDraft: savedDraft,
            candidates: remaining,
            selectedIndex: min(selectedIndex, remaining.count - 1))
    }

    /// Steps backward on Up: recalls newest history when empty, or steps up the active list.
    public static func moveUp(
        current: SearchQueryRecallState?,
        currentQuery: String,
        entries: [SearchQueryHistoryEntry]
    ) -> (query: String, recall: SearchQueryRecallState?)? {
        if let current {
            guard !current.candidates.isEmpty else { return nil }
            switch current.direction {
            case .reverseChronological:
                let nextIndex = min(current.selectedIndex + 1, current.candidates.count - 1)
                let nextState = SearchQueryRecallState(
                    direction: current.direction,
                    savedDraft: current.savedDraft,
                    candidates: current.candidates,
                    selectedIndex: nextIndex)
                return (current.candidates[nextIndex].query, nextState)
            case .listNavigation:
                if current.selectedIndex == 0 {
                    return (current.savedDraft, nil)
                }
                let nextIndex = current.selectedIndex - 1
                let nextState = SearchQueryRecallState(
                    direction: current.direction,
                    savedDraft: current.savedDraft,
                    candidates: current.candidates,
                    selectedIndex: nextIndex)
                return (current.candidates[nextIndex].query, nextState)
            }
        }

        // Only hijack Up when the field is empty so normal caret movement stays intact while typing.
        guard SearchQueryNormalizer.normalizeDisplay(currentQuery) == nil, !entries.isEmpty else {
            return nil
        }
        let nextState = SearchQueryRecallState(
            direction: .reverseChronological,
            savedDraft: currentQuery,
            candidates: entries,
            selectedIndex: 0)
        return (entries[0].query, nextState)
    }

    /// Steps forward on Down: enters visible suggestions or returns toward the saved draft.
    public static func moveDown(
        current: SearchQueryRecallState?,
        currentQuery: String,
        entries: [SearchQueryHistoryEntry],
        suggestionLimit: Int
    ) -> (query: String, recall: SearchQueryRecallState?)? {
        if let current {
            guard !current.candidates.isEmpty else { return nil }
            switch current.direction {
            case .reverseChronological:
                if current.selectedIndex == 0 {
                    return (current.savedDraft, nil)
                }
                let nextIndex = current.selectedIndex - 1
                let nextState = SearchQueryRecallState(
                    direction: current.direction,
                    savedDraft: current.savedDraft,
                    candidates: current.candidates,
                    selectedIndex: nextIndex)
                return (current.candidates[nextIndex].query, nextState)
            case .listNavigation:
                let nextIndex = min(current.selectedIndex + 1, current.candidates.count - 1)
                let nextState = SearchQueryRecallState(
                    direction: current.direction,
                    savedDraft: current.savedDraft,
                    candidates: current.candidates,
                    selectedIndex: nextIndex)
                return (current.candidates[nextIndex].query, nextState)
            }
        }

        let suggestions = SearchQueryHistoryFilter.suggestions(
            from: entries,
            matching: currentQuery,
            limit: suggestionLimit)
        guard !suggestions.isEmpty else { return nil }
        let nextState = SearchQueryRecallState(
            direction: .listNavigation,
            savedDraft: currentQuery,
            candidates: suggestions,
            selectedIndex: 0)
        return (suggestions[0].query, nextState)
    }
}
