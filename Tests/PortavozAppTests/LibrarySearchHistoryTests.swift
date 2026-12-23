import AppKit
import ApplicationKit
import Foundation
import PortavozCore
import SwiftUI
import XCTest

@testable import portavoz_app

@MainActor
final class LibrarySearchHistoryTests: XCTestCase {
    func testLibraryModelSubmitsOpensSelectsAndRecallsSearchHistory() async throws {
        let client = SearchHistoryLibraryClientStub()
        let model = LibraryModel(client: client, searchDelay: .zero)
        let observeTask = Task { _ = await model.send(.observeSearchHistory) }
        defer { observeTask.cancel() }

        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let older = SearchQueryHistoryEntry(
            id: UUID(), scope: .library, query: "roadmap",
            lastSearchedAt: now.addingTimeInterval(-30))
        let newest = SearchQueryHistoryEntry(
            id: UUID(), scope: .library, query: "budget review",
            lastSearchedAt: now.addingTimeInterval(-10))
        client.emitHistory(SearchQueryHistoryState(
            isPersistenceEnabled: true,
            generation: 2,
            entries: [newest, older]))

        try await waitUntil { model.state.searchHistory.entries == [newest, older] }
        XCTAssertEqual(model.state.recentSearchSuggestions, [newest, older])

        // Recall Up steps newest -> older; Down returns to empty draft.
        XCTAssertTrue(model.recallPreviousSearch())
        XCTAssertEqual(model.state.query, "budget review")
        XCTAssertEqual(model.state.highlightedSearchHistoryID, newest.id)

        XCTAssertTrue(model.recallPreviousSearch())
        XCTAssertEqual(model.state.query, "roadmap")
        XCTAssertEqual(model.state.highlightedSearchHistoryID, older.id)

        XCTAssertTrue(model.recallNextSearch())
        XCTAssertEqual(model.state.query, "budget review")
        XCTAssertTrue(model.recallNextSearch())
        XCTAssertEqual(model.state.query, "")
        XCTAssertNil(model.state.highlightedSearchHistoryID)

        // Submit collapses whitespace and passes the current policy generation.
        _ = await model.send(.queryChanged("  weekly   sync  "))
        _ = await model.send(.submitSearch)
        XCTAssertEqual(model.state.query, "weekly sync")
        XCTAssertEqual(client.recordedQueries.count, 1)
        XCTAssertEqual(client.recordedQueries.first?.query, "weekly sync")
        XCTAssertEqual(client.recordedQueries.first?.generation, 2)

        // Opening a hit records the active query too.
        let hit = LibrarySearchHit(
            meetingID: MeetingID(),
            meetingTitle: "Sync",
            segmentID: UUID(),
            snippet: "weekly sync notes",
            startTime: 4)
        _ = await model.send(.openSearchHit(hit))
        XCTAssertEqual(client.recordedQueries.map(\.query), ["weekly sync", "weekly sync"])

        // Cancel restores draft while in recall, then clears non-empty input.
        model.clearSearchInput()
        XCTAssertTrue(model.recallPreviousSearch())
        XCTAssertTrue(model.cancelSearchRecallOrClear())
        XCTAssertEqual(model.state.query, "")
        _ = await model.send(.queryChanged("temporary"))
        XCTAssertTrue(model.cancelSearchRecallOrClear())
        XCTAssertEqual(model.state.query, "")
        XCTAssertFalse(model.cancelSearchRecallOrClear())

        // Selecting, removing, and clearing delegate to client and reconcile recall state.
        _ = await model.send(.selectSearchHistory(older))
        XCTAssertEqual(model.state.query, "roadmap")
        XCTAssertEqual(client.recordedQueries.last?.query, "roadmap")

        _ = await model.send(.removeSearchHistory(newest.id))
        XCTAssertEqual(client.removedIDs, [newest.id])

        _ = await model.send(.clearSearchHistory)
        XCTAssertEqual(client.clearCount, 1)
    }

    func testLibraryModelSkipsRecordingWhenHistoryPersistenceIsDisabled() async throws {
        let client = SearchHistoryLibraryClientStub()
        let model = LibraryModel(client: client, searchDelay: .zero)
        let observeTask = Task { _ = await model.send(.observeSearchHistory) }
        defer { observeTask.cancel() }

        client.emitHistory(SearchQueryHistoryState(
            isPersistenceEnabled: false,
            generation: 5,
            entries: []))
        try await waitUntil { model.state.searchHistory.generation == 5 }

        _ = await model.send(.queryChanged("private query"))
        _ = await model.send(.submitSearch)
        XCTAssertTrue(client.recordedQueries.isEmpty)
    }

    func testDisabledHistoryHidesSuggestionsAndRecallOnBothSurfaces() async throws {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let entries = ["roadmap", "budget"].enumerated().map { offset, query in
            SearchQueryHistoryEntry(
                id: UUID(), scope: .library, query: query,
                lastSearchedAt: now.addingTimeInterval(-Double(offset)))
        }
        let disabled = SearchQueryHistoryState(isPersistenceEnabled: false, generation: 1, entries: entries)

        let client = SearchHistoryLibraryClientStub()
        let model = LibraryModel(client: client, searchDelay: .zero)
        let observeTask = Task { _ = await model.send(.observeSearchHistory) }
        defer { observeTask.cancel() }
        client.emitHistory(disabled)
        try await waitUntil { model.state.searchHistory.generation == 1 }
        XCTAssertTrue(model.state.recentSearchSuggestions.isEmpty)
        XCTAssertFalse(model.recallPreviousSearch())
        XCTAssertFalse(model.recallNextSearch())

        let historyClient = StubPaletteHistoryClient()
        let palette = CommandPaletteModel(client: StubPaletteAskClient(), historyClient: historyClient)
        palette.startObservingHistory()
        historyClient.emit(disabled)
        try await waitUntil { palette.state.searchHistory.generation == 1 }
        XCTAssertTrue(palette.state.recentSuggestions.isEmpty)
        XCTAssertFalse(palette.recallPrevious())
        XCTAssertFalse(palette.recallNext())
    }

    func testSettingsModelAppliesConfirmedWritesAndFailsClosed() async throws {
        let settingsStream = AsyncThrowingStream<SearchQueryHistorySettingsState, Error>.makeStream()
        let failToggle = FlagBox(false)
        let currentState = StateBox(SearchQueryHistorySettingsState(
            isPersistenceEnabled: true,
            generation: 1,
            totalCount: 3))

        let model = SearchHistorySettingsModel(client: SearchHistorySettingsModel.Client(
            observeSettings: { settingsStream.stream },
            setPersistenceEnabled: { enabled in
                if failToggle.value { throw StubError.failed }
                let next = SearchQueryHistorySettingsState(
                    isPersistenceEnabled: enabled,
                    generation: currentState.value.generation + 1,
                    totalCount: currentState.value.totalCount)
                currentState.value = next
                return next
            },
            clearAll: {
                let next = SearchQueryHistorySettingsState(
                    isPersistenceEnabled: currentState.value.isPersistenceEnabled,
                    generation: currentState.value.generation + 1,
                    totalCount: 0)
                currentState.value = next
                return next
            }))

        let observeTask = Task { await model.observe() }
        defer {
            settingsStream.continuation.finish()
            observeTask.cancel()
        }

        settingsStream.continuation.yield(currentState.value)
        try await waitUntil { model.totalCount == 3 && model.isPersistenceEnabled }

        // Stale lower-generation emission cannot overwrite newer state.
        failToggle.value = true
        await model.setPersistenceEnabled(false)
        XCTAssertTrue(model.isPersistenceEnabled)
        XCTAssertNotNil(model.errorMessage)

        failToggle.value = false
        await model.setPersistenceEnabled(false)
        XCTAssertFalse(model.isPersistenceEnabled)
        XCTAssertNil(model.errorMessage)

        // Older snapshot from generation 1 must be ignored after generation 2 confirmed write.
        settingsStream.continuation.yield(SearchQueryHistorySettingsState(
            isPersistenceEnabled: true,
            generation: 1,
            totalCount: 99))
        try await Task.sleep(for: .milliseconds(20))
        XCTAssertFalse(model.isPersistenceEnabled)
        XCTAssertEqual(model.totalCount, 3)

        await model.clearAll()
        XCTAssertEqual(model.totalCount, 0)
        XCTAssertNil(model.errorMessage)
    }

    func testRecentSearchesSectionChangesTheSidebarListIdentity() async {
        let hidden = LibraryView.sectionKeys(
            query: "", showsRecentSearches: false, showsNoMeetings: false, groupKeys: ["this-week"])
        let shown = LibraryView.sectionKeys(
            query: "", showsRecentSearches: true, showsNoMeetings: false, groupKeys: ["this-week"])
        XCTAssertNotEqual(hidden, shown)
        XCTAssertNotEqual(
            LibraryView.sectionKeys(query: "q", showsRecentSearches: false, showsNoMeetings: false, groupKeys: []),
            LibraryView.sectionKeys(query: "q", showsRecentSearches: true, showsNoMeetings: false, groupKeys: []))
    }

    func testUnansweredFocusRequestIsReleasedAndNeverRetriedByLaterUpdates() async throws {
        let focus = FlagBox(false)
        let fieldView = SearchQueryTextField(
            placeholder: "",
            text: .constant(""),
            isFocused: Binding(get: { focus.value }, set: { focus.value = $0 }),
            identifier: "test-search-field")
        let coordinator = SearchQueryTextField.Coordinator(fieldView)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 200, height: 40),
            styleMask: [.titled], backing: .buffered, defer: false)
        let field = FocusAwareSearchNSTextField(string: "")
        field.isHidden = true
        window.contentView?.addSubview(field)

        focus.value = true
        coordinator.applyFocusBindingChangeIfNeeded(to: field)
        try await waitUntil(timeout: 3) { !focus.value }

        field.isHidden = false
        coordinator.applyFocusBindingChangeIfNeeded(to: field)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertFalse(window.firstResponder === field.currentEditor() || window.firstResponder === field)
    }

    func testCommandPaletteRemoveWaitsForAnEarlierRecord() async throws {
        let historyClient = GatedPaletteHistoryClient()
        let model = CommandPaletteModel(client: StubPaletteAskClient(), historyClient: historyClient)
        model.startObservingHistory()
        let entry = SearchQueryHistoryEntry(
            id: UUID(), scope: .commandPalette, query: "hiring plan",
            lastSearchedAt: Date(timeIntervalSince1970: 1_700_000_000))
        historyClient.emit(SearchQueryHistoryState(isPersistenceEnabled: true, generation: 1, entries: [entry]))
        try await waitUntil { model.state.searchHistory.entries == [entry] }

        model.selectHistory(entry)
        try await waitUntil { historyClient.recordStarted }
        model.removeHistory(entry.id)
        try await Task.sleep(for: .milliseconds(50))
        historyClient.releaseRecord()
        try await waitUntil { historyClient.log.count == 2 }
        XCTAssertEqual(historyClient.log, ["record", "remove"])
    }

    func testCommandPaletteModelRecallsFiltersAndRecordsQueries() async throws {
        let askClient = StubPaletteAskClient()
        let historyClient = StubPaletteHistoryClient()
        let model = CommandPaletteModel(client: askClient, historyClient: historyClient)

        model.startObservingHistory()
        let entry = SearchQueryHistoryEntry(
            id: UUID(),
            scope: .commandPalette,
            query: "quarterly roadmap",
            lastSearchedAt: Date(timeIntervalSince1970: 1_700_000_000))
        historyClient.emit(SearchQueryHistoryState(
            isPersistenceEnabled: true,
            generation: 4,
            entries: [entry]))
        try await waitUntil { model.state.recentSuggestions == [entry] }

        XCTAssertTrue(model.recallPrevious())
        XCTAssertEqual(model.state.query, "quarterly roadmap")
        XCTAssertEqual(model.state.highlightedHistoryID, entry.id)

        XCTAssertTrue(model.cancelRecallOrClear())
        XCTAssertEqual(model.state.query, "")

        model.updateQuery("  quarterly   roadmap ")
        model.submit()
        try await waitUntil { historyClient.recorded.count == 1 }
        XCTAssertEqual(historyClient.recorded.first?.query, "quarterly roadmap")
        XCTAssertEqual(historyClient.recorded.first?.generation, 4)

        model.removeHistory(entry.id)
        try await waitUntil { historyClient.removedIDs == [entry.id] }

        model.reset()
        XCTAssertTrue(model.state.query.isEmpty)
        XCTAssertTrue(model.state.searchHistory.entries.isEmpty)
    }

    func testCommandPalettePreSnapshotSubmitUsesFreshGenerationSurvivesResetAndRespectsDisabledPolicy() async throws {
        let askClient = StubPaletteAskClient()
        let historyClient = StubPaletteHistoryClient()
        let model = CommandPaletteModel(client: askClient, historyClient: historyClient)

        // Submit before the first snapshot arrives (e.g. after Settings cleared history -> generation 5).
        model.startObservingHistory()
        model.updateQuery("fast submit")
        model.recordCurrentQuery()
        XCTAssertTrue(historyClient.recorded.isEmpty)

        historyClient.emit(SearchQueryHistoryState(
            isPersistenceEnabled: true,
            generation: 5,
            entries: []))
        try await waitUntil { historyClient.recorded.count == 1 }
        XCTAssertEqual(historyClient.recorded.first?.query, "fast submit")
        XCTAssertEqual(historyClient.recorded.first?.generation, 5)

        // Immediate reset() after pre-snapshot submit still flushes against fresh snapshot.
        model.reset()
        let replayClient = ReplayingPaletteHistoryClient(
            snapshot: SearchQueryHistoryState(isPersistenceEnabled: true, generation: 9, entries: []))
        let model2 = CommandPaletteModel(client: askClient, historyClient: replayClient)
        model2.updateQuery("click hit immediately")
        model2.recordCurrentQuery()
        model2.reset()
        try await waitUntil { replayClient.recorded.count == 1 }
        XCTAssertEqual(replayClient.recorded.first?.query, "click hit immediately")
        XCTAssertEqual(replayClient.recorded.first?.generation, 9)

        // Disabled persistence drops pre-snapshot submits instead of writing them.
        let disabledClient = ReplayingPaletteHistoryClient(
            snapshot: SearchQueryHistoryState(isPersistenceEnabled: false, generation: 2, entries: []))
        let model3 = CommandPaletteModel(client: askClient, historyClient: disabledClient)
        model3.updateQuery("private query")
        model3.recordCurrentQuery()
        model3.reset()
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertTrue(disabledClient.recorded.isEmpty)
    }
}

private final class ReplayingPaletteHistoryClient: CommandPaletteHistoryClient, @unchecked Sendable {
    let snapshot: SearchQueryHistoryState
    private(set) var recorded: [(query: String, generation: Int?)] = []

    init(snapshot: SearchQueryHistoryState) {
        self.snapshot = snapshot
    }

    func observeCommandPaletteSearchHistory() -> AsyncThrowingStream<SearchQueryHistoryState, Error> {
        let value = snapshot
        return AsyncThrowingStream { continuation in
            continuation.yield(value)
            continuation.finish()
        }
    }

    func recordCommandPaletteSearchQuery(_ query: String, expectedGeneration: Int?) async {
        recorded.append((query, expectedGeneration))
    }

    func removeCommandPaletteSearchQuery(_ id: UUID) async {}
}

private enum StubError: Error {
    case failed
}

private final class FlagBox: @unchecked Sendable {
    var value: Bool
    init(_ value: Bool) { self.value = value }
}

private final class StateBox: @unchecked Sendable {
    var value: SearchQueryHistorySettingsState
    init(_ value: SearchQueryHistorySettingsState) { self.value = value }
}

@MainActor
private final class SearchHistoryLibraryClientStub: LibraryModelClient {
    private let historyStream = AsyncThrowingStream<SearchQueryHistoryState, Error>.makeStream()
    private(set) var recordedQueries: [(query: String, generation: Int?)] = []
    private(set) var removedIDs: [UUID] = []
    private(set) var clearCount = 0

    func emitHistory(_ state: SearchQueryHistoryState) {
        historyStream.continuation.yield(state)
    }

    func observeLibrary() -> AsyncStream<LibraryUpdate> {
        AsyncStream { continuation in
            continuation.yield(.meetings([], failures: 0))
            continuation.finish()
        }
    }

    func observeLibrarySearch(_ query: String) -> AsyncThrowingStream<[LibrarySearchHit], Error> {
        AsyncThrowingStream { continuation in
            continuation.yield([])
            continuation.finish()
        }
    }

    func renameLibraryMeeting(_ meeting: Meeting) async throws {}
    func setLibraryActionItem(_ id: UUID, done: Bool) async throws {}
    func deleteLibraryMeeting(_ id: MeetingID) async throws {}
    func restoreLibraryMeeting(_ id: MeetingID) async throws {}
    func purgeLibraryMeeting(_ entry: LibraryTrashItem) async throws {}
    func enqueueLibraryAudio(_ urls: [URL]) async throws {}
    func importLibraryFile(
        _ url: URL,
        progress: @escaping @MainActor (String) -> Void
    ) async throws -> MeetingID { MeetingID() }
    func libraryAgenda() -> LibraryModel.Agenda? { nil }
    func requestLibraryCalendarAccess() async {}
    func buildLibraryBrief(for event: UpcomingEvent) async -> MeetingBrief? { nil }
    func libraryBriefLines(for event: UpcomingEvent) async throws -> MeetingBriefLines? { nil }
    func observeLibraryBriefSource(
        for event: UpcomingEvent
    ) -> AsyncThrowingStream<MeetingBriefLines.SourceState?, Error> {
        AsyncThrowingStream { $0.finish() }
    }
    func libraryTodayVoices(at now: Date, events: [UpcomingEvent], later: [UpcomingEvent]) async throws -> TodayVoices {
        TodayVoices(
            day: DateInterval(start: now, duration: 60),
            now: now,
            meetings: [],
            events: [],
            people: [:])
    }
    func libraryTodayWork(_ request: LoadTodayWork.Request) async throws -> TodayWork {
        TodayWork(positions: [:], sources: [:])
    }
    func pendingLibraryAutomations() async -> Int { 0 }
    func librarySuggestionsToReview() async -> Int? { nil }

    func observeLibrarySearchHistory() -> AsyncThrowingStream<SearchQueryHistoryState, Error> {
        historyStream.stream
    }

    func recordLibrarySearchQuery(_ query: String, expectedGeneration: Int?) async {
        recordedQueries.append((query, expectedGeneration))
    }

    func removeLibrarySearchQuery(_ id: UUID) async throws {
        removedIDs.append(id)
    }

    func clearLibrarySearchHistory() async throws {
        clearCount += 1
    }
}

@MainActor
private final class StubPaletteAskClient: AskModelClient {
    func searchAskMeetings(
        _ query: String,
        source: AskSourceScope,
        limit: Int
    ) async throws -> [AskSearchResult] { [] }

    func answerAskMeetings(
        _ question: String,
        source: AskSourceScope,
        limit: Int
    ) async throws -> AskMeetingAnswer {
        AskMeetingAnswer(
            question: question,
            generatedText: "ok",
            citations: [],
            generationOutcome: .generated)
    }
}

private final class StubPaletteHistoryClient: CommandPaletteHistoryClient, @unchecked Sendable {
    private let stream = AsyncThrowingStream<SearchQueryHistoryState, Error>.makeStream()
    private(set) var recorded: [(query: String, generation: Int?)] = []
    private(set) var removedIDs: [UUID] = []

    func emit(_ state: SearchQueryHistoryState) {
        stream.continuation.yield(state)
    }

    func observeCommandPaletteSearchHistory() -> AsyncThrowingStream<SearchQueryHistoryState, Error> {
        stream.stream
    }

    func recordCommandPaletteSearchQuery(_ query: String, expectedGeneration: Int?) async {
        recorded.append((query, expectedGeneration))
    }

    func removeCommandPaletteSearchQuery(_ id: UUID) async {
        removedIDs.append(id)
    }
}

@MainActor
private func waitUntil(
    timeout: TimeInterval = 2,
    condition: @escaping () -> Bool
) async throws {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
        if condition() { return }
        try await Task.sleep(for: .milliseconds(10))
    }
    XCTFail("Condition was not satisfied within \(timeout)s")
}

private final class GatedPaletteHistoryClient: CommandPaletteHistoryClient, @unchecked Sendable {
    private let stream = AsyncThrowingStream<SearchQueryHistoryState, Error>.makeStream()
    private var gate: CheckedContinuation<Void, Never>?
    private(set) var recordStarted = false
    private(set) var log: [String] = []

    func emit(_ state: SearchQueryHistoryState) {
        stream.continuation.yield(state)
    }

    func releaseRecord() {
        gate?.resume()
        gate = nil
    }

    func observeCommandPaletteSearchHistory() -> AsyncThrowingStream<SearchQueryHistoryState, Error> {
        stream.stream
    }

    func recordCommandPaletteSearchQuery(_ query: String, expectedGeneration: Int?) async {
        recordStarted = true
        await withCheckedContinuation { gate = $0 }
        log.append("record")
    }

    func removeCommandPaletteSearchQuery(_ id: UUID) async {
        log.append("remove")
    }
}
