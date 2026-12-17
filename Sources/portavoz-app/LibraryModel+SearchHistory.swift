import Foundation
import PortavozCore

extension LibraryModel {
    nonisolated static let visibleSearchSuggestionsLimit = 5

    @discardableResult
    func recallPreviousSearch() -> Bool {
        guard let next = SearchQueryRecallState.moveUp(
            current: state.searchRecall,
            currentQuery: state.query,
            entries: state.searchHistory.entries)
        else { return false }
        applySearchInput(next.query, recall: next.recall)
        return true
    }

    @discardableResult
    func recallNextSearch() -> Bool {
        guard let next = SearchQueryRecallState.moveDown(
            current: state.searchRecall,
            currentQuery: state.query,
            entries: state.searchHistory.entries,
            suggestionLimit: Self.visibleSearchSuggestionsLimit)
        else { return false }
        applySearchInput(next.query, recall: next.recall)
        return true
    }

    @discardableResult
    func cancelSearchRecallOrClear() -> Bool {
        if let recall = state.searchRecall {
            applySearchInput(recall.savedDraft, recall: nil)
            return true
        }
        guard !state.query.isEmpty else { return false }
        applySearchInput("", recall: nil)
        return true
    }

    func clearSearchInput() {
        applySearchInput("", recall: nil)
    }

    func handleSearchHistoryAction(_ action: Action) async {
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

    func reconciledSearchRecall(
        _ recall: SearchQueryRecallState,
        entries: [SearchQueryHistoryEntry]
    ) -> SearchQueryRecallState? {
        let validIDs = Set(entries.map(\.id))
        let remaining = recall.candidates.filter { validIDs.contains($0.id) }
        guard !remaining.isEmpty else { return nil }
        let clampedIndex = min(recall.selectedIndex, remaining.count - 1)
        return SearchQueryRecallState(
            direction: recall.direction,
            savedDraft: recall.savedDraft,
            candidates: remaining,
            selectedIndex: clampedIndex)
    }
}

extension LibraryModel.State {
    var recentSearchSuggestions: [SearchQueryHistoryEntry] {
        if let searchRecall {
            if searchRecall.direction == .listNavigation {
                return searchRecall.candidates
            }
            return Array(searchRecall.candidates.prefix(LibraryModel.visibleSearchSuggestionsLimit))
        }
        return SearchQueryHistoryFilter.suggestions(
            from: searchHistory.entries,
            matching: query,
            limit: LibraryModel.visibleSearchSuggestionsLimit)
    }

    var highlightedSearchHistoryID: UUID? {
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
