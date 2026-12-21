import Foundation
import PortavozCore

extension LibraryModel {
    nonisolated public static let visibleSearchSuggestionsLimit = 5

    @discardableResult
    public func recallPreviousSearch() -> Bool {
        guard let next = SearchQueryRecallState.moveUp(
            current: state.searchRecall,
            currentQuery: state.query,
            entries: state.searchHistory.recallableEntries)
        else { return false }
        applySearchInput(next.query, recall: next.recall)
        return true
    }

    @discardableResult
    public func recallNextSearch() -> Bool {
        guard let next = SearchQueryRecallState.moveDown(
            current: state.searchRecall,
            currentQuery: state.query,
            entries: state.searchHistory.recallableEntries,
            suggestionLimit: Self.visibleSearchSuggestionsLimit)
        else { return false }
        applySearchInput(next.query, recall: next.recall)
        return true
    }

    @discardableResult
    public func cancelSearchRecallOrClear() -> Bool {
        if let recall = state.searchRecall {
            applySearchInput(recall.savedDraft, recall: nil)
            return true
        }
        guard !state.query.isEmpty else { return false }
        applySearchInput("", recall: nil)
        return true
    }

    public func clearSearchInput() {
        applySearchInput("", recall: nil)
    }

    public func handleSearchHistoryAction(_ action: Action) async {
        switch action {
        case .observeSearchHistory:
            await observeSearchHistory()
        case .submitSearch:
            await submitSearch()
        case .selectSearchHistory(let entry):
            applySearchInput(entry.query, recall: nil)
            await recordSearchQuery(entry.query)
        case .removeSearchHistory(let id):
            await removeSearchHistory(id)
        case .clearSearchHistory:
            await clearSearchHistory()
        case .openSearchHit:
            applySearchInput(state.query, recall: nil)
            await recordSearchQuery(state.query)
        default:
            break
        }
    }
}

extension LibraryModel.State {
    public var recentSearchSuggestions: [SearchQueryHistoryEntry] {
        SearchQueryRecallState.visibleSuggestions(
            recall: searchRecall,
            entries: searchHistory.recallableEntries,
            query: query,
            limit: LibraryModel.visibleSearchSuggestionsLimit)
    }

    public var highlightedSearchHistoryID: UUID? {
        searchRecall?.selectedEntry?.id
    }
}

private extension LibraryModel {
    func observeSearchHistory() async {
        do {
            for try await history in searchHistoryClient.observeLibrarySearchHistory() {
                guard !Task.isCancelled else { return }
                applyObservedSearchHistory(history)
            }
        } catch is CancellationError {
            return
        } catch {
            return
        }
    }

    func submitSearch() async {
        let normalized = SearchQueryNormalizer.normalizeDisplay(state.query)
        if let normalized {
            applySearchInput(normalized, recall: nil)
            await recordSearchQuery(normalized)
        } else {
            applySearchInput("", recall: nil)
        }
    }

    func recordSearchQuery(_ rawQuery: String) async {
        guard state.searchHistory.isPersistenceEnabled,
              let normalized = SearchQueryNormalizer.normalizeDisplay(rawQuery)
        else { return }
        await searchHistoryClient.recordLibrarySearchQuery(
            normalized,
            expectedGeneration: state.searchHistory.generation)
    }

    func removeSearchHistory(_ id: UUID) async {
        do {
            try await searchHistoryClient.removeLibrarySearchQuery(id)
        } catch {
            recordSearchFailure(error)
        }
    }

    func clearSearchHistory() async {
        do {
            try await searchHistoryClient.clearLibrarySearchHistory()
        } catch {
            recordSearchFailure(error)
        }
    }
}
