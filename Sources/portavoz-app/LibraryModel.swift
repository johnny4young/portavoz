import ApplicationKit
import Foundation
import Observation
import PortavozCore

/// Narrow composition contract for the Library feature. Persistence-specific
/// projections and observation mechanics stay behind the app adapter.
@MainActor
protocol LibraryModelClient: AnyObject {
    func observeLibrary() -> AsyncStream<LibraryUpdate>
    func observeLibrarySearch(
        _ query: String
    ) -> AsyncThrowingStream<[LibrarySearchHit], Error>

    func renameLibraryMeeting(_ meeting: Meeting) async throws
    func setLibraryActionItem(_ id: UUID, done: Bool) async throws
    func deleteLibraryMeeting(_ id: MeetingID) async throws
    func restoreLibraryMeeting(_ id: MeetingID) async throws
    func purgeLibraryMeeting(
        _ entry: LibraryTrashItem,
        allowTextOnlyWhenRootUnavailable: Bool
    ) async throws -> PurgeMeetingOutcome
    func trashDriveStatus() async -> TrashDriveStatus
    func enqueueLibraryAudio(_ urls: [URL]) async throws
    func importLibraryFile(
        _ url: URL,
        progress: @escaping @MainActor (String) -> Void
    ) async throws -> MeetingID

    func libraryAgenda() -> LibraryModel.Agenda?
    func requestLibraryCalendarAccess() async
    func buildLibraryBrief(for event: UpcomingEvent) async -> MeetingBrief?
    func libraryBriefLines(for event: UpcomingEvent) async throws -> MeetingBriefLines?
    func observeLibraryBriefSource(
        for event: UpcomingEvent
    ) -> AsyncThrowingStream<MeetingBriefLines.SourceState?, Error>
    func libraryTodayVoices(at now: Date, events: [UpcomingEvent], later: [UpcomingEvent]) async throws -> TodayVoices
    func libraryTodayWork(_ request: LoadTodayWork.Request) async throws -> TodayWork
    /// Skill offers waiting for review; zero when they cannot be read.
    func pendingLibraryAutomations() async -> Int
    /// Suggestions waiting in Radar's review queue; nil when they cannot be read.
    func librarySuggestionsToReview() async -> Int?

    func librarySpeakerRenameContext(
        meetingID: MeetingID,
        speakerID: SpeakerID
    ) async -> TodaySpeakerRenameContext
    /// Names a speaker Today showed as `expectedLabel`; refuses a stale row.
    func renameLibrarySpeaker(
        meetingID: MeetingID,
        speakerID: SpeakerID,
        expectedLabel: String,
        name: String
    ) async throws -> RenameMeetingSpeakerResult
    func observeLibrarySearchHistory() -> AsyncThrowingStream<SearchQueryHistoryState, Error>
    func recordLibrarySearchQuery(_ query: String, expectedGeneration: Int?) async
    func removeLibrarySearchQuery(_ id: UUID) async throws
    func clearLibrarySearchHistory() async throws
}

extension LibraryModelClient {
    func trashDriveStatus() async -> TrashDriveStatus { .clear }

    func librarySpeakerRenameContext(
        meetingID: MeetingID,
        speakerID: SpeakerID
    ) async -> TodaySpeakerRenameContext {
        .empty
    }

    func renameLibrarySpeaker(
        meetingID: MeetingID,
        speakerID: SpeakerID,
        expectedLabel: String,
        name: String
    ) async throws -> RenameMeetingSpeakerResult {
        throw RenameMeetingSpeakerError.meetingNotFound
    }

    func observeLibrarySearchHistory() -> AsyncThrowingStream<SearchQueryHistoryState, Error> {
        AsyncThrowingStream { continuation in
            continuation.yield(.empty)
            continuation.finish()
        }
    }

    func recordLibrarySearchQuery(_ query: String, expectedGeneration: Int?) async {}

    func removeLibrarySearchQuery(_ id: UUID) async throws {}

    func clearLibrarySearchHistory() async throws {}
}

/// Per-window presentation owner for the Library. Views render one value-state
/// snapshot and send enum actions; they never coordinate Store/use-case calls.
@MainActor
@Observable
final class LibraryModel {
    enum LoadPhase: Equatable {
        case idle
        case loading
        case loaded
        case empty
        case degraded(failures: Int)
        case failed
    }

    enum SearchPhase: Equatable {
        case idle
        case searching
        case loaded
        case empty
        case degraded
    }

    struct PendingTextOnlyPurge: Equatable {
        let entry: LibraryTrashItem
        let unavailableRootPath: String

        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.entry.meeting.id == rhs.entry.meeting.id
                && lhs.entry.deletedAt == rhs.entry.deletedAt
                && lhs.unavailableRootPath == rhs.unavailableRootPath
        }
    }

    struct RenameState {
        let meeting: Meeting
        var title: String
    }

    /// What each person said last time, for one event occurrence.
    struct BriefPreview: Equatable {
        let occurrence: MeetingBriefLines.Occurrence
        /// nil when the event has no previous occurrence.
        let lines: MeetingBriefLines?

        /// False for both empty states the card words.
        var hasLines: Bool { lines?.people.isEmpty == false }

        func isFor(_ event: UpcomingEvent) -> Bool {
            occurrence == MeetingBriefLines.Occurrence(event: event)
        }
    }

    struct Agenda {
        let offerCalendar: Bool
        let today: [UpcomingEvent]
        let tomorrow: [UpcomingEvent]
    }

    /// A value snapshot with a private model-owned write path. SwiftUI can
    /// observe and render it, but cannot mutate feature state directly.
    struct State {
        fileprivate(set) var loadPhase: LoadPhase = .idle
        fileprivate(set) var meetings: [Meeting] = []
        fileprivate(set) var meetingsRead = false
        fileprivate(set) var voiceStrips: [MeetingID: VoiceStripColumns] = [:]
        fileprivate(set) var voiceSources: [MeetingID: VoiceStripSource] = [:]
        fileprivate(set) var openItems: [LibraryOpenItem] = []
        fileprivate(set) var trashed: [LibraryTrashItem] = []
        fileprivate(set) var trashWaitingForDriveCount = 0
        fileprivate(set) var trashUnavailableRootPath: String?
        fileprivate(set) var pendingTextOnlyPurge: PendingTextOnlyPurge?

        fileprivate(set) var query = ""
        fileprivate(set) var hits: [LibrarySearchHit] = []
        fileprivate(set) var searchPhase: SearchPhase = .idle
        fileprivate(set) var searchHistory = SearchQueryHistoryState.empty
        fileprivate(set) var searchRecall: SearchQueryRecallState?

        fileprivate(set) var rename: RenameState?
        fileprivate(set) var importStatus: String?
        fileprivate(set) var importError: String?
        fileprivate(set) var lastActionError: String?

        fileprivate(set) var upcomingToday: [UpcomingEvent] = []
        fileprivate(set) var upcomingTomorrow: [UpcomingEvent] = []
        fileprivate(set) var offerCalendar = false
        fileprivate(set) var brief: MeetingBrief?
        fileprivate(set) var briefLoading: UpcomingEvent?
        fileprivate(set) var pendingAutomations = 0
        fileprivate(set) var briefPreview: BriefPreview?
        /// Who spoke today and the day axis; nil until the first read.
        fileprivate(set) var todayVoices: TodayVoices?
        /// Today renames saving or refused, by target id, so a reopened popover shows them.
        fileprivate(set) var speakerRenames: [String: TodaySpeakerRenameStatus] = [:]
        /// Bumped when today's meetings, their finished strips or today's
        /// agenda change; a recording's live strip is left out, so captions
        /// never trigger a read.
        fileprivate(set) var todayVoicesRevision = 0
        /// Bumped when a meeting or an open to-do changes, not by transcript
        /// writes alone, so a live recording does not reload the brief per caption.
        fileprivate(set) var libraryRevision = 0
        /// Saved listening positions of the pick-up candidates; nil until read.
        fileprivate(set) var playbackPositions: [MeetingID: MeetingPlaybackPosition]?
        /// Who said each shown to-do, by item.
        fileprivate(set) var openItemSources: [UUID: OpenItemSource] = [:]
        /// Kept here so neither a resize nor a visit to a to-do's meeting resets it.
        fileprivate(set) var todoOwnerFilter = TodoOwnerFilter.mine
        /// Generated suggestions waiting in Radar's review queue.
        fileprivate(set) var suggestionsToReview = 0

        /// Only once the meetings read succeeds, so launch does not flash it
        /// and an unreadable store is not worded as an empty one.
        var showsNoMeetings: Bool { meetingsRead && meetings.isEmpty }

        /// Meetings indexed by ID for Today provenance date formatting.
        var meetingDatesByID: [MeetingID: Date] {
            Dictionary(uniqueKeysWithValues: meetings.map { ($0.id, $0.startedAt) })
        }

        /// Pick up where you left off; rows carry no progress until positions load.
        var pickUpRows: [TodayPickUp.Row] {
            TodayPickUp.rows(meetings: meetings, positions: playbackPositions)
        }

        /// Tomorrow's hero, whose invitees the day read also resolves.
        var laterHero: [UpcomingEvent] {
            heroEvent.flatMap { $0.isToday ? nil : [$0.event] } ?? []
        }

        /// The first event of today, else the first of tomorrow.
        var heroEvent: (event: UpcomingEvent, isToday: Bool)? {
            if let first = upcomingToday.first { return (first, true) }
            return upcomingTomorrow.first.map { ($0, false) }
        }

        /// The brief of the hero's own occurrence, once it has loaded.
        var heroBriefPreview: BriefPreview? {
            guard let event = heroEvent?.event, let briefPreview, briefPreview.isFor(event) else { return nil }
            return briefPreview
        }

        /// One cast for all of Today: the day's voices, then the hero's
        /// invitees, the brief source, to-do sources and pick-up rows.
        func pageCast(pickUp: [TodayPickUp.Row]) -> TodayPageCast {
            let ids = [heroBriefPreview?.lines?.sourceMeetingID].compactMap(\.self)
                + openItems.prefix(TodayPickUp.maximumOpenItems).map(\.meetingID)
                + pickUp.map(\.meeting.id)
                + openItems.map(\.meetingID)
            return TodayPageCast(
                day: todayVoices, hero: heroEvent?.event,
                meetings: ids.compactMap { id in voiceSources[id].map { (id, $0) } })
        }
    }

    enum Action {
        case observeLibrary
        case observeSearchHistory
        case queryChanged(String)
        case observeSearch
        case submitSearch
        case selectSearchHistory(SearchQueryHistoryEntry)
        case removeSearchHistory(UUID)
        case clearSearchHistory
        case openSearchHit(LibrarySearchHit)
        case beginRename(Meeting)
        case renameTitleChanged(String)
        case cancelRename
        case confirmRename(Meeting, title: String)
        case setActionItem(UUID, done: Bool)
        case delete(MeetingID)
        case restore(MeetingID)
        case purge(LibraryTrashItem)
        case confirmTextOnlyPurge
        case cancelTextOnlyPurge
        case refreshTrashDriveStatus
        case importFile(URL)
        case importFiles([URL])
        case dismissImportError
        case dismissActionError
        case refreshAgenda
        case requestCalendarAccess
        case openBrief(UpcomingEvent)
        case dismissBrief
        case loadBriefPreview(UpcomingEvent)
        case loadTodayVoices
        case refreshAutomations
        case refreshSuggestions
        case loadTodayWork
        case showTodos(TodoOwnerFilter)
    }

    /// Whose open to-dos Today lists.
    enum TodoOwnerFilter {
        case mine
        case team
    }

    enum Effect: Equatable {
        case openMeeting(MeetingID)
        case deletedMeeting(MeetingID)
        case showImportQueue
    }

    private(set) var state = State()

    let client: any LibraryModelClient
    private let searchDelay: Duration
    private var observedSections: Set<LibrarySection> = []
    private var failedSections: Set<LibrarySection> = []
    private var inlineFailures: [LibrarySection: Int] = [:]
    private var briefPreviewRequest = 0
    private var briefSourceObservation: (event: UpcomingEvent, task: Task<Void, Never>)?
    private var todayVoicesRequest = 0
    private var todayWorkTask: Task<Void, Never>?
    private var trashDriveStatusTask: Task<Void, Never>?
    var trashDriveStatusRequest = 0
    private var suggestionsRequest = 0
    private var meetingSignatures: [MeetingSignature] = []
    private var openItemSignatures: [OpenItemSignature] = []
    private var todaySignature: TodaySignature?
    private var speakerRenameTasks: [String: (name: String?, task: Task<TodaySpeakerRenameOutcome, Never>)] = [:]

    init(
        client: any LibraryModelClient,
        searchDelay: Duration = .milliseconds(250)
    ) {
        self.client = client
        self.searchDelay = searchDelay
    }

    isolated deinit {
        briefSourceObservation?.task.cancel()
        trashDriveStatusTask?.cancel()
    }

    @discardableResult
    func send(_ action: Action) async -> Effect? {
        await handleLoadingAction(action)
        await handleSearchHistoryAction(action)
        await handleMutationAction(action)
        await handleAgendaAction(action)
        return await handleNavigationAction(action)
    }

    var searchHistoryClient: any LibraryModelClient { client }

    func applySearchInput(
        _ query: String,
        recall: SearchQueryRecallState?
    ) {
        state.searchRecall = recall
        state.query = query
        if query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            state.hits = []
            state.searchPhase = .idle
        }
    }

    func applyObservedSearchHistory(_ history: SearchQueryHistoryState) {
        state.searchHistory = history
        if let recall = state.searchRecall {
            state.searchRecall = recall.reconciled(with: history.recallableEntries)
        }
    }

    func recordSearchFailure(_ error: Error) {
        state.lastActionError = error.localizedDescription
    }

    func loadSpeakerRenameContext(
        for target: TodaySpeakerRenameTarget
    ) async -> TodaySpeakerRenameContext {
        await client.librarySpeakerRenameContext(
            meetingID: target.meetingID,
            speakerID: target.speakerID)
    }

    /// Owned by the model, not the popover: closing it never cancels the
    /// save, and a refusal stays visible in the Library and on reopen.
    func renameSpeaker(
        _ target: TodaySpeakerRenameTarget,
        to name: String
    ) async -> TodaySpeakerRenameOutcome {
        let key = PersonAliasNormalizer.normalize(name)
        if let running = speakerRenameTasks[target.id] {
            // A repeat click joins; a different name never silently replaces the save.
            guard running.name == key else { return .failed(TodaySpeakerRenameMessages.busy) }
            return await running.task.value
        }
        state.speakerRenames[target.id] = .saving
        let task = Task { await self.performSpeakerRename(target, name: name) }
        speakerRenameTasks[target.id] = (key, task)
        return await task.value
    }

    private func performSpeakerRename(
        _ target: TodaySpeakerRenameTarget,
        name: String
    ) async -> TodaySpeakerRenameOutcome {
        defer { speakerRenameTasks[target.id] = nil }
        state.lastActionError = nil
        do {
            let result = try await client.renameLibrarySpeaker(
                meetingID: target.meetingID,
                speakerID: target.speakerID,
                expectedLabel: target.label,
                name: name)
            state.speakerRenames[target.id] = nil
            if result.summary == .failed {
                state.lastActionError = TodaySpeakerRenameMessages.summaryNotUpdated
            }
            await loadTodayWork()
            return .saved
        } catch {
            let message = TodaySpeakerRenameMessages.describe(error)
            state.speakerRenames[target.id] = .failed(message)
            state.lastActionError = message
            // A stale row (named or deleted elsewhere) refreshes to the truth.
            await loadTodayWork()
            return .failed(message)
        }
    }
}

private extension LibraryModel {
    func handleLoadingAction(_ action: Action) async {
        switch action {
        case .observeLibrary:
            await observeLibrary()
        case .queryChanged(let query):
            if query != state.query {
                applySearchInput(query, recall: nil)
            }
        case .observeSearch:
            await observeSearch()
        default:
            break
        }
    }

    func handleMutationAction(_ action: Action) async {
        if await handleTrashAction(action) { return }
        switch action {
        case .beginRename(let meeting):
            state.rename = RenameState(meeting: meeting, title: meeting.title)
        case .renameTitleChanged(let title):
            state.rename?.title = title
        case .cancelRename:
            state.rename = nil
        case .confirmRename(let meeting, let title):
            await confirmRename(meeting, title: title)
        case .setActionItem(let id, let done):
            await setActionItem(id, done: done)
        case .dismissActionError:
            state.lastActionError = nil
        case .dismissImportError:
            state.importError = nil
        default:
            break
        }
    }

    func handleAgendaAction(_ action: Action) async {
        switch action {
        case .refreshAgenda:
            refreshAgenda()
        case .requestCalendarAccess:
            await client.requestLibraryCalendarAccess()
            refreshAgenda()
        case .openBrief(let event):
            await openBrief(event)
        case .dismissBrief:
            state.brief = nil
        case .loadBriefPreview(let event):
            await loadBriefPreview(event)
        case .loadTodayVoices:
            await loadTodayVoices()
        case .refreshAutomations:
            await refreshAutomations()
        case .refreshSuggestions:
            await refreshSuggestions()
        case .loadTodayWork:
            await loadTodayWork()
        case .showTodos(let owner):
            state.todoOwnerFilter = owner
        default:
            break
        }
    }

    func handleNavigationAction(_ action: Action) async -> Effect? {
        switch action {
        case .delete(let id):
            await delete(id)
            return .deletedMeeting(id)
        case .importFile(let url):
            return await importFiles([url])
        case .importFiles(let urls):
            return await importFiles(urls)
        default:
            return nil
        }
    }
}

private extension LibraryModel {
    func observeLibrary() async {
        state.loadPhase = .loading
        observedSections = []
        failedSections = []
        inlineFailures = [:]
        for await update in client.observeLibrary() {
            guard !Task.isCancelled else { return }
            publish(update)
        }
    }

    func publish(_ update: LibraryUpdate) {
        switch update {
        case .meetings(let rows, let failures):
            state.meetings = rows.map(\.meeting)
            state.meetingsRead = true
            state.voiceStrips = Dictionary(uniqueKeysWithValues: rows.map {
                ($0.meeting.id, $0.voiceStrip)
            })
            state.voiceSources = Dictionary(uniqueKeysWithValues: rows.compactMap { row in
                row.voiceSource.map { (row.meeting.id, $0) }
            })
            markObserved(.meetings, inlineFailureCount: failures)
            bumpRevision(meetings: rows.map { MeetingSignature($0.meeting) })
            refreshAgenda()
        case .openItems(let items):
            state.openItems = items
            markObserved(.openItems)
            bumpRevision(openItems: items.map { OpenItemSignature(id: $0.id, text: $0.item.text) })
        case .trash(let items):
            state.trashed = items
            markObserved(.trash)
            trashDriveStatusTask?.cancel()
            trashDriveStatusTask = Task { @MainActor [weak self] in
                await self?.refreshTrashDriveStatus()
            }
        case .failed(let section):
            failedSections.insert(section)
            inlineFailures[section] = 0
        }
        refreshLoadPhase()
    }

    func bumpRevision(meetings: [MeetingSignature]? = nil, openItems: [OpenItemSignature]? = nil) {
        var changed = false
        if let meetings, meetings != meetingSignatures {
            meetingSignatures = meetings
            changed = true
        }
        if let openItems, openItems != openItemSignatures {
            openItemSignatures = openItems
            changed = true
        }
        if changed { state.libraryRevision &+= 1 }
    }

    func markObserved(
        _ section: LibrarySection,
        inlineFailureCount: Int = 0
    ) {
        observedSections.insert(section)
        failedSections.remove(section)
        inlineFailures[section] = inlineFailureCount
    }

    func refreshLoadPhase() {
        let accountedSections = observedSections.union(failedSections)
        guard accountedSections.count == LibrarySection.allCases.count else {
            state.loadPhase = .loading
            return
        }
        guard failedSections.count < LibrarySection.allCases.count else {
            state.loadPhase = .failed
            return
        }
        let failures = failedSections.count + inlineFailures.values.reduce(0, +)
        if failures > 0 {
            state.loadPhase = .degraded(failures: failures)
            return
        }
        let hasContent = !state.meetings.isEmpty
            || !state.openItems.isEmpty
            || !state.trashed.isEmpty
        state.loadPhase = hasContent ? .loaded : .empty
    }

    func observeSearch() async {
        let sourceQuery = state.query
        let query = sourceQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else {
            state.hits = []
            state.searchPhase = .idle
            return
        }

        do {
            try await Task.sleep(for: searchDelay)
            try Task.checkCancellation()
            guard state.query == sourceQuery else { return }
            state.searchPhase = .searching
            for try await hits in client.observeLibrarySearch(query) {
                try Task.checkCancellation()
                guard state.query == sourceQuery else { return }
                state.hits = hits
                state.searchPhase = hits.isEmpty ? .empty : .loaded
            }
        } catch {
            guard !isCancellation(error), state.query == sourceQuery else { return }
            state.hits = []
            state.searchPhase = .degraded
        }
    }

    func confirmRename(_ original: Meeting, title: String) async {
        state.rename = nil
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return }
        var meeting = original
        meeting.title = title
        await recordAction { try await client.renameLibraryMeeting(meeting) }
    }

    func setActionItem(_ id: UUID, done: Bool) async {
        await recordAction { try await client.setLibraryActionItem(id, done: done) }
    }

    func delete(_ id: MeetingID) async {
        await recordAction { try await client.deleteLibraryMeeting(id) }
    }

    func restore(_ id: MeetingID) async {
        await recordAction { try await client.restoreLibraryMeeting(id) }
    }

    func importFiles(_ urls: [URL]) async -> Effect? {
        guard state.importStatus == nil, !urls.isEmpty else { return nil }
        state.importError = nil
        state.importStatus = L10n.text("Preparing…")
        defer { state.importStatus = nil }
        do {
            if urls.contains(where: { $0.pathExtension.lowercased() == "portavoz" }) {
                guard urls.count == 1, let url = urls.first else { throw AudioImportQueueError.mixedBundles }
                let id = try await client.importLibraryFile(url) { [weak self] status in
                    self?.state.importStatus = status
                }
                return .openMeeting(id)
            }
            try await client.enqueueLibraryAudio(urls)
            return .showImportQueue
        } catch {
            state.importError = error.localizedDescription
            return nil
        }
    }

    func refreshAgenda() {
        if let agenda = client.libraryAgenda() {
            state.offerCalendar = agenda.offerCalendar
            state.upcomingToday = agenda.today
            state.upcomingTomorrow = agenda.tomorrow
        }
        if let observed = briefSourceObservation, observed.event != state.heroEvent?.event {
            observed.task.cancel()
            briefSourceObservation = nil
        }
        refreshTodaySignature()
    }

    func refreshTodaySignature() {
        let startOfDay = Calendar.current.startOfDay(for: Date())
        let today = state.meetings.filter { $0.startedAt >= startOfDay || $0.lifecycleState == .recording }
        let signature = TodaySignature(
            meetings: today.map(MeetingSignature.init),
            strips: today.filter { $0.lifecycleState != .recording }.map { state.voiceStrips[$0.id] ?? .empty },
            events: state.upcomingToday + state.laterHero)
        guard signature != todaySignature else { return }
        todaySignature = signature
        state.todayVoicesRevision &+= 1
    }

    func refreshAutomations() async {
        let count = await client.pendingLibraryAutomations()
        guard !Task.isCancelled else { return }
        state.pendingAutomations = count
        await refreshSuggestions()
    }

    /// An unreadable count keeps the badge as it is; the newest request wins.
    func refreshSuggestions() async {
        suggestionsRequest &+= 1
        let request = suggestionsRequest
        let review = await client.librarySuggestionsToReview()
        guard !Task.isCancelled, request == suggestionsRequest, let review, review != state.suggestionsToReview
        else { return }
        state.suggestionsToReview = review
    }

    func openBrief(_ event: UpcomingEvent) async {
        guard state.briefLoading == nil else { return }
        state.briefLoading = event
        let brief = await client.buildLibraryBrief(for: event)
        guard state.briefLoading == event else { return }
        state.briefLoading = nil
        state.brief = brief
        // Preparing the brief can record the source Today's card reads.
        if state.heroEvent?.event == event { await loadBriefPreview(event) }
    }

    /// A failed load keeps what is shown; the newest request wins.
    func loadBriefPreview(_ event: UpcomingEvent) async {
        briefPreviewRequest &+= 1
        let request = briefPreviewRequest
        let lines: MeetingBriefLines?
        do {
            lines = try await client.libraryBriefLines(for: event)
        } catch {
            return
        }
        guard !Task.isCancelled, request == briefPreviewRequest else { return }
        let preview = BriefPreview(occurrence: MeetingBriefLines.Occurrence(event: event), lines: lines)
        // An unchanged write would still re-render everything reading the state.
        if state.briefPreview != preview { state.briefPreview = preview }
        if state.heroEvent?.event == event { followBriefSource(of: event) }
    }

    /// A commitment or question resolved elsewhere clears the hero's lines
    /// without touching the library, so its stored source is observed.
    func followBriefSource(of event: UpcomingEvent) {
        guard briefSourceObservation?.event != event else { return }
        briefSourceObservation?.task.cancel()
        let sources = client.observeLibraryBriefSource(for: event)
        briefSourceObservation = (event, Task { [weak self] in
            // An unreadable source keeps the card as it is, like a failed load.
            do {
                for try await source in sources {
                    guard let self, !Task.isCancelled else { return }
                    let shown = state.briefPreview?.isFor(event) == true ? state.briefPreview?.lines : nil
                    let stale = source.map {
                        $0.linesBuiltAt == nil || $0.sourceMeetingID != shown?.sourceMeetingID
                    } ?? (shown != nil)
                    if stale { await loadBriefPreview(event) }
                }
            } catch {}
            // A failed or finished stream lets the next load observe again.
            guard let self, !Task.isCancelled, briefSourceObservation?.event == event else { return }
            briefSourceObservation = nil
        })
    }

    /// Same rules as the brief preview: a failed read keeps what is shown.
    func loadTodayVoices() async {
        todayVoicesRequest &+= 1
        let request = todayVoicesRequest
        let voices: TodayVoices
        do {
            voices = try await client.libraryTodayVoices(
                at: Date(), events: state.upcomingToday, later: state.laterHero)
        } catch {
            return
        }
        guard !Task.isCancelled, request == todayVoicesRequest else { return }
        if state.todayVoices != voices { state.todayVoices = voices }
    }

    /// Waits for the meetings and open to-dos to arrive; a newer request
    /// cancels the older read, and a failed part keeps what is shown.
    func loadTodayWork() async {
        guard observedSections.union(failedSections).isSuperset(of: [.meetings, .openItems]) else { return }
        todayWorkTask?.cancel()
        let request = LoadTodayWork.Request(
            meetingIDs: TodayPickUp.candidates(state.meetings).map(\.id),
            itemIDs: state.openItems.map(\.id))
        let task = Task {
            guard let work = try? await client.libraryTodayWork(request), !Task.isCancelled else { return }
            if let positions = work.positions, positions != state.playbackPositions {
                state.playbackPositions = positions
            }
            if let sources = work.sources, sources != state.openItemSources { state.openItemSources = sources }
        }
        todayWorkTask = task
        await task.value
    }

    func recordAction(_ operation: () async throws -> Void) async {
        state.lastActionError = nil
        do {
            try await operation()
        } catch {
            state.lastActionError = error.localizedDescription
        }
    }

    func isCancellation(_ error: Error) -> Bool {
        Task.isCancelled || error is CancellationError
    }
}

extension LibraryModel {
    func setPendingTextOnlyPurge(_ pending: PendingTextOnlyPurge?) {
        state.pendingTextOnlyPurge = pending
    }

    func clearPendingTextOnlyPurge() {
        state.pendingTextOnlyPurge = nil
    }

    func restoreTrashMeeting(_ id: MeetingID) async {
        await restore(id)
    }

    func applyTrashDriveStatus(_ status: TrashDriveStatus) {
        if state.trashWaitingForDriveCount != status.waitingForDriveCount {
            state.trashWaitingForDriveCount = status.waitingForDriveCount
        }
        if state.trashUnavailableRootPath != status.unavailableRootPath {
            state.trashUnavailableRootPath = status.unavailableRootPath
        }
    }

    func recordTrashAction(_ operation: () async throws -> Void) async {
        await recordAction(operation)
    }
}
