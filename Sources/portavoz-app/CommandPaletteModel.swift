import ApplicationKit
import Foundation
import Observation
import PortavozCore

protocol CommandPaletteHistoryClient: AnyObject, Sendable {
    func observeCommandPaletteSearchHistory() -> AsyncThrowingStream<SearchQueryHistoryState, Error>
    func recordCommandPaletteSearchQuery(_ query: String, expectedGeneration: Int?) async
    func removeCommandPaletteSearchQuery(_ id: UUID) async
}

/// Process-scoped presentation owner for ⌘K. Every panel generation cancels
/// the preceding search/answer tasks so a closed palette cannot republish into
/// a later invocation.
@MainActor
@Observable
final class CommandPaletteModel {
    nonisolated static let visibleSuggestionsLimit = 4

    struct PaletteAnswer: Equatable {
        let question: String
        let text: String
        let citations: [AskCitation]
        let generationOutcome: AskGenerationOutcome
        let appliedDateRange: AskDateRange?

        init(
            question: String,
            text: String,
            citations: [AskCitation],
            generationOutcome: AskGenerationOutcome,
            appliedDateRange: AskDateRange? = nil
        ) {
            self.question = question
            self.text = text
            self.citations = citations
            self.generationOutcome = generationOutcome
            self.appliedDateRange = appliedDateRange
        }
    }

    struct State {
        fileprivate(set) var query = ""
        fileprivate(set) var hits: [AskSearchResult] = []
        fileprivate(set) var answer: PaletteAnswer?
        fileprivate(set) var isAnswering = false
        fileprivate(set) var dateFilterError: String?
        fileprivate(set) var searchHistory = SearchQueryHistoryState.empty
        fileprivate(set) var recall: SearchQueryRecallState?

        var recentSuggestions: [SearchQueryHistoryEntry] {
            SearchQueryRecallState.visibleSuggestions(
                recall: recall,
                entries: searchHistory.recallableEntries,
                query: query,
                limit: CommandPaletteModel.visibleSuggestionsLimit)
        }

        var highlightedHistoryID: UUID? {
            recall?.selectedEntry?.id
        }
    }

    private(set) var state = State()

    private let client: any AskModelClient
    private let historyClient: (any CommandPaletteHistoryClient)?
    private var searchTask: Task<Void, Never>?
    private var answerTask: Task<Void, Never>?
    private var historyTask: Task<Void, Never>?
    /// Tail of the ordered history-write chain, so a remove cannot be undone by an earlier record.
    private var historyWriteTail: Task<Void, Never>?
    private var hasLoadedHistory = false
    private var generation = 0

    /// The palette always asks the whole library, which is Pro.
    private weak var proAccess: (any ProAccessGate)?
    /// The paywall lives in the main window, which may be closed behind the floating palette.
    var onProRefused: (() -> Void)?

    init(
        client: any AskModelClient,
        proAccess: (any ProAccessGate)? = nil,
        historyClient: (any CommandPaletteHistoryClient)? = nil
    ) {
        self.client = client
        self.proAccess = proAccess
        self.historyClient = historyClient
    }

    func startObservingHistory() {
        guard historyTask == nil, let historyClient else { return }
        historyTask = Task { [weak self] in
            do {
                for try await snapshot in historyClient.observeCommandPaletteSearchHistory() {
                    guard let self, !Task.isCancelled else { return }
                    self.hasLoadedHistory = true
                    self.state.searchHistory = snapshot
                    if let recall = self.state.recall {
                        self.state.recall = recall.reconciled(with: snapshot.recallableEntries)
                    }
                }
            } catch {}
        }
    }

    func reset() {
        hasLoadedHistory = false
        generation += 1
        searchTask?.cancel()
        answerTask?.cancel()
        historyTask?.cancel()
        searchTask = nil
        answerTask = nil
        historyTask = nil
        state = State()
    }

    func updateQuery(_ text: String) {
        // A binding update that does not change the question must not cancel an
        // answer already running for it. SwiftUI can deliver a trailing text
        // update after `onSubmit` — coalesced typing, an IME commit, a re-render
        // with the same value — and treating that as a new query cancelled the
        // in-flight answer, leaving the palette showing hits, no answer, and
        // nothing to restart it.
        guard text != state.query else { return }
        applyQueryUpdate(text, recall: nil)
    }

    @discardableResult
    func recallPrevious() -> Bool {
        guard !state.isAnswering, state.answer == nil else { return false }
        guard let next = SearchQueryRecallState.moveUp(
            current: state.recall,
            currentQuery: state.query,
            entries: state.searchHistory.recallableEntries)
        else { return false }
        applyQueryUpdate(next.query, recall: next.recall)
        return true
    }

    @discardableResult
    func recallNext() -> Bool {
        guard !state.isAnswering, state.answer == nil else { return false }
        guard let next = SearchQueryRecallState.moveDown(
            current: state.recall,
            currentQuery: state.query,
            entries: state.searchHistory.recallableEntries,
            suggestionLimit: Self.visibleSuggestionsLimit)
        else { return false }
        applyQueryUpdate(next.query, recall: next.recall)
        return true
    }

    @discardableResult
    func cancelRecallOrClear() -> Bool {
        if let recall = state.recall {
            applyQueryUpdate(recall.savedDraft, recall: nil)
            return true
        }
        return false
    }

    func selectHistory(_ entry: SearchQueryHistoryEntry) {
        applyQueryUpdate(entry.query, recall: nil)
        recordCurrentQuery()
    }

    func removeHistory(_ id: UUID) {
        guard let historyClient else { return }
        enqueueHistoryWrite {
            await historyClient.removeCommandPaletteSearchQuery(id)
        }
    }

    private func enqueueHistoryWrite(_ write: @escaping @Sendable () async -> Void) {
        let previous = historyWriteTail
        historyWriteTail = Task {
            await previous?.value
            await write()
        }
    }

    func recordCurrentQuery() {
        guard let historyClient,
              let normalized = SearchQueryNormalizer.normalizeDisplay(state.query)
        else { return }
        guard !hasLoadedHistory || state.searchHistory.isPersistenceEnabled else { return }
        // Before the first snapshot there is no generation to compare; the store still checks the policy.
        let expectedGeneration = hasLoadedHistory ? state.searchHistory.generation : nil
        enqueueHistoryWrite {
            await historyClient.recordCommandPaletteSearchQuery(
                normalized,
                expectedGeneration: expectedGeneration)
        }
    }

    private func applyQueryUpdate(_ text: String, recall: SearchQueryRecallState?) {
        generation += 1
        let requestGeneration = generation
        searchTask?.cancel()
        answerTask?.cancel()
        answerTask = nil
        state.recall = recall
        state.query = text
        state.answer = nil
        state.isAnswering = false
        state.dateFilterError = nil
        let query = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else {
            state.hits = []
            return
        }
        searchTask = Task { [weak self] in
            await self?.search(query, generation: requestGeneration)
        }
    }

    func submit() {
        let question = state.query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !question.isEmpty, !state.isAnswering else { return }
        guard proAccess?.checkAccess(to: .crossMeetingAsk, meetingID: nil) ?? true else {
            onProRefused?()
            return
        }
        state.recall = nil
        recordCurrentQuery()
        generation += 1
        let requestGeneration = generation
        searchTask?.cancel()
        answerTask?.cancel()
        searchTask = nil
        state.isAnswering = true
        state.answer = nil
        state.dateFilterError = nil
        answerTask = Task { [weak self] in
            await self?.answer(question, generation: requestGeneration, dateScope: .auto)
        }
    }

    /// Re-runs the current answer across all dates without charging a Pro slot.
    func removeDateFilter() {
        guard let current = state.answer,
              current.appliedDateRange != nil,
              !state.isAnswering
        else { return }
        generation += 1
        let requestGeneration = generation
        searchTask?.cancel()
        answerTask?.cancel()
        searchTask = nil
        state.isAnswering = true
        state.dateFilterError = nil
        answerTask = Task { [weak self] in
            await self?.answer(current.question, generation: requestGeneration, dateScope: .allTime)
        }
    }

    func markdownAnswer() -> String? {
        guard let answer = state.answer else { return nil }
        return AskMarkdown.format(
            question: answer.question,
            answer: answer.text,
            citations: answer.citations)
    }

    private func search(_ query: String, generation requestGeneration: Int) async {
        let hits = (try? await client.searchAskMeetings(
            query,
            source: .library,
            limit: 6)) ?? []
        guard !Task.isCancelled, generation == requestGeneration else { return }
        state.hits = hits
        searchTask = nil
    }

    private func answer(
        _ question: String,
        generation requestGeneration: Int,
        dateScope: AskDateScope
    ) async {
        // `isAnswering` gates `submit`, so leaking it true would be a palette
        // that refuses every further Enter. Today no early return below can
        // leak it — every site that cancels this task also bumps `generation`,
        // so the guards it fails are the superseded ones. This clears it for
        // the current generation only, as defence in depth against a future
        // cancel that forgets to bump: a superseded request must never clear
        // the flag of the newer one that replaced it.
        //
        // Verified as unreachable, not assumed: removing this defer leaves
        // every palette test green.
        defer {
            if generation == requestGeneration { state.isAnswering = false }
        }
        let answer: PaletteAnswer
        do {
            let result = try await client.answerAskMeetings(
                question,
                source: .library,
                limit: 6,
                dateScope: dateScope,
                onEvidence: { _ in },
                onAnswer: { _ in })
            guard !Task.isCancelled, generation == requestGeneration else { return }
            answer = PaletteAnswer(
                question: question,
                text: AskAnswerPresentation.text(for: result),
                citations: result.citations,
                generationOutcome: result.generationOutcome,
                appliedDateRange: result.appliedDateRange)
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled, generation == requestGeneration else { return }
            guard dateScope == .auto else {
                state.dateFilterError = L10n.format("Search failed: %@", error.localizedDescription)
                answerTask = nil
                return
            }
            answer = PaletteAnswer(
                question: question,
                text: L10n.format("Search failed: %@", error.localizedDescription),
                citations: [],
                generationOutcome: .failed)
        }
        guard generation == requestGeneration else { return }
        state.answer = answer
        answerTask = nil
    }
}
