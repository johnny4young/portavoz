import ApplicationKit
import Foundation
import Observation
import PortavozCore

/// Narrow composition contract for the global confirmed-commitment surface.
/// SwiftUI never constructs the read use case or reaches StorageKit directly.
@MainActor
public protocol CommitmentRadarModelClient: AnyObject {
    func loadCommitmentRadar(
        _ request: LoadCommitmentRadarRequest
    ) async throws -> CommitmentRadarPage

    func mutateCommitmentRadar(
        _ request: ManageCommitmentRadarRequest
    ) async throws

    func requestCommitmentRadarSearchReindex()

    func loadCommitmentReviewQueue(
        _ request: LoadCommitmentReviewQueueRequest
    ) async throws -> CommitmentReviewQueuePage

    func loadCommitmentDueBoardWork() async throws -> CommitmentDueBoard.Work

    func reviewMeetingCommitment(
        _ request: ReviewMeetingCommitmentRequest
    ) async throws

    func confirmReviewedCommitment(
        _ request: ConfirmMeetingCommitmentRequest
    ) async throws

    func loadCommitmentReviewVoices(
        _ items: [CommitmentReviewQueueItem]
    ) async throws -> CommitmentReviewVoices

    func recordCommitmentFieldPresentation(
        _ request: RecordCommitmentFieldPresentationRequest
    ) async throws

    func loadCommitmentFieldQuality() async throws -> CommitmentFieldQualityScorecard

    func loadCommitmentExportedIssues(
        _ commitmentIDs: [CommitmentID]
    ) async throws -> [CommitmentID: [ExportedIssueLink]]

    func refreshCommitmentExportedIssues(
        _ commitmentIDs: [CommitmentID]
    ) async throws -> RefreshExportedIssueStatusesResult
}

@MainActor
@Observable
public final class CommitmentRadarModel {
    public enum Mode: String, CaseIterable, Identifiable {
        case confirmed
        case review
        case quality

        public var id: String { rawValue }
    }

    public enum LoadPhase: Equatable {
        case idle
        case loading
        case loaded
        case empty
        case failed
    }

    public enum OwnerSelection: String, CaseIterable, Identifiable {
        case all
        case mine
        case others
        case unassigned

        public var id: String { rawValue }

        public var filter: CommitmentRadarOwnerFilter {
            switch self {
            case .all: .all
            case .mine: .mine
            case .others: .others
            case .unassigned: .unassigned
            }
        }
    }

    public enum DueSelection: String, CaseIterable, Identifiable {
        case all
        case dueSoon
        case overdue
        case noDate

        public var id: String { rawValue }

        public var filter: CommitmentRadarDueFilter {
            switch self {
            case .all: .all
            case .dueSoon: .dueSoon
            case .overdue: .overdue
            case .noDate: .noDate
            }
        }
    }

    public enum ActivitySelection: String, CaseIterable, Identifiable {
        case all
        case new
        case unchanged
        case completed
        case reopened

        public var id: String { rawValue }

        public var filter: CommitmentRadarActivityFilter {
            switch self {
            case .all: .all
            case .new: .activity(.new)
            case .unchanged: .activity(.unchanged)
            case .completed: .activity(.completed)
            case .reopened: .activity(.reopened)
            }
        }
    }

    public enum Grouping: String, CaseIterable, Identifiable {
        case owner
        case meeting

        public var id: String { rawValue }
    }

    public struct State {
        public fileprivate(set) var mode: Mode = .confirmed
        public fileprivate(set) var phase: LoadPhase = .idle
        public fileprivate(set) var owner: OwnerSelection = .all
        public fileprivate(set) var due: DueSelection = .all
        public fileprivate(set) var activity: ActivitySelection = .all
        public fileprivate(set) var grouping: Grouping = .owner
        public fileprivate(set) var routeFocus: CommitmentRadarRouteFocus?
        public fileprivate(set) var page: CommitmentRadarPage?
        public fileprivate(set) var mutatingCommitmentID: CommitmentID?
        public fileprivate(set) var mutationFailed = false
        public fileprivate(set) var reviewPhase: LoadPhase = .idle
        public fileprivate(set) var reviewPage: CommitmentReviewQueuePage?
        /// Who said each suggestion, for the rows that have been read.
        public fileprivate(set) var reviewVoices: CommitmentReviewVoices = .empty
        /// Built when the page or its voices change, never per render.
        public fileprivate(set) var reviewRows: [CommitmentReviewPresentation.Row] = []
        /// Confirmed work and put-off suggestions by day, above the review list.
        public fileprivate(set) var dueBoard: CommitmentDueBoard = .empty
        public fileprivate(set) var reviewingActionItemID: UUID?
        /// Every decision waits while another one is being written.
        public var isReviewBusy: Bool { reviewingActionItemID != nil }
        public fileprivate(set) var reviewMutationFailed = false
        public fileprivate(set) var recordedPresentationIDs: Set<UUID> = []
        public fileprivate(set) var qualityPhase: LoadPhase = .idle
        public fileprivate(set) var qualityScorecard: CommitmentFieldQualityScorecard?
        /// Cached local links for confirmed commitments; never triggers network on load.
        public fileprivate(set) var exportedIssues: [CommitmentID: [ExportedIssueLink]] = [:]
        public fileprivate(set) var isCheckingIssueStatus = false
        public fileprivate(set) var issueStatusResult: RefreshExportedIssueStatusesResult?
        public fileprivate(set) var issueStatusRefreshFailed = false

        public var hasExportedIssues: Bool { !exportedIssues.isEmpty }
    }

    public enum Action {
        case load
        case routeFocusChanged(CommitmentRadarRouteFocus?)
        case clearRouteFocus
        case modeChanged(Mode)
        case ownerChanged(OwnerSelection)
        case dueChanged(DueSelection)
        case activityChanged(ActivitySelection)
        case groupingChanged(Grouping)
        case complete(CommitmentID)
        case reopen(CommitmentID)
        case reschedule(CommitmentID, Date?)
        case dismissMutationFailure
        case checkIssueStatuses
        case dismissIssueStatusFeedback
        case dismissReview(meetingID: MeetingID, actionItemID: UUID)
        case deferReview(meetingID: MeetingID, actionItemID: UUID, revisitAt: Date)
        case dismissReviewMutationFailure
        case reviewCandidatePresented(meetingID: MeetingID, actionItemID: UUID)
        /// The calendar day turned, so the board's columns moved.
        case dayChanged
    }

    public private(set) var state = State()

    private let client: any CommitmentRadarModelClient
    private var radarRequestID = UUID()
    private var reviewRequestID = UUID()
    private var qualityRequestID = UUID()
    private var dueBoardRequestID = UUID()
    private var presentationTasks: [UUID: Task<Bool, Never>] = [:]
    private let now: () -> Date
    private let calendar: Calendar

    public init(
        client: any CommitmentRadarModelClient,
        now: @escaping () -> Date = Date.init,
        calendar: Calendar = .autoupdatingCurrent
    ) {
        self.client = client
        self.now = now
        self.calendar = calendar
    }

    public func send(_ action: Action) async {
        if await handleRouteAction(action) { return }
        if await handleConfirmedAction(action) { return }
        await handleReviewAction(action)
    }

    /// Confirms a suggestion through the same boundary Meeting Detail uses;
    /// false keeps the editor open.
    public func confirmReview(
        _ item: CommitmentReviewQueueItem,
        title: String,
        assignee: CommitmentAssignee,
        dueAt: Date?
    ) async -> Bool {
        await mutateReview(
            item.id,
            meetingID: item.meetingID
        ) { [client] in
            try await client.confirmReviewedCommitment(ConfirmMeetingCommitmentRequest(
                meetingID: item.meetingID,
                actionItemID: item.id,
                title: title,
                assignee: assignee,
                dueAt: dueAt))
        }
    }
}

private extension CommitmentRadarModel {
    func handleRouteAction(_ action: Action) async -> Bool {
        switch action {
        case .load:
            await loadCurrentMode()
            return true
        case .routeFocusChanged(let focus):
            guard state.routeFocus != focus || state.phase == .idle else {
                return true
            }
            state.routeFocus = focus
            state.mode = .confirmed
            await loadRadar()
            return true
        case .clearRouteFocus:
            guard state.routeFocus != nil else { return true }
            state.routeFocus = nil
            await loadRadar()
            return true
        case .modeChanged(let mode):
            guard state.mode != mode else { return true }
            radarRequestID = UUID()
            reviewRequestID = UUID()
            qualityRequestID = UUID()
            dueBoardRequestID = UUID()
            state.routeFocus = nil
            state.mode = mode
            await loadCurrentMode()
            return true
        default:
            return false
        }
    }

    func handleConfirmedAction(_ action: Action) async -> Bool {
        switch action {
        case .ownerChanged(let owner):
            state.routeFocus = nil
            state.owner = owner
            await loadRadar()
        case .dueChanged(let due):
            state.routeFocus = nil
            state.due = due
            await loadRadar()
        case .activityChanged(let activity):
            state.routeFocus = nil
            state.activity = activity
            await loadRadar()
        case .groupingChanged(let grouping):
            state.grouping = grouping
        case .complete(let commitmentID):
            await mutate(commitmentID, mutation: .complete)
        case .reopen(let commitmentID):
            await mutate(commitmentID, mutation: .reopen)
        case .reschedule(let commitmentID, let dueAt):
            await mutate(commitmentID, mutation: .reschedule(dueAt))
        case .dismissMutationFailure:
            state.mutationFailed = false
        case .checkIssueStatuses:
            await refreshIssueStatuses()
        case .dismissIssueStatusFeedback:
            state.issueStatusResult = nil
            state.issueStatusRefreshFailed = false
        default:
            return false
        }
        return true
    }

    func handleReviewAction(_ action: Action) async {
        switch action {
        case .dismissReview(let meetingID, let actionItemID):
            await review(actionItemID, meetingID: meetingID, request: .dismiss(
                meetingID: meetingID,
                actionItemID: actionItemID))
        case .deferReview(let meetingID, let actionItemID, let revisitAt):
            await review(actionItemID, meetingID: meetingID, request: .deferUntil(
                meetingID: meetingID,
                actionItemID: actionItemID,
                revisitAt: revisitAt))
        case .dismissReviewMutationFailure:
            state.reviewMutationFailed = false
        case .dayChanged:
            guard state.mode == .review else { return }
            await loadDueBoard()
        case .reviewCandidatePresented(let meetingID, let actionItemID):
            await recordPresentation(
                meetingID: meetingID,
                actionItemID: actionItemID)
        default:
            assertionFailure("Unhandled Commitment Radar action")
        }
    }
}

private extension CommitmentRadarModel {
    func loadCurrentMode() async {
        switch state.mode {
        case .confirmed:
            await loadRadar()
        case .review:
            await loadReviewQueue()
        case .quality:
            await loadFieldQuality()
        }
    }

    func loadRadar(showProgress: Bool = true) async {
        let currentRequestID = UUID()
        radarRequestID = currentRequestID
        if showProgress { state.phase = .loading }
        do {
            let page = try await client.loadCommitmentRadar(LoadCommitmentRadarRequest(
                owner: focusedOwnerFilter,
                commitmentID: focusedCommitmentID,
                due: focusedDueFilter,
                activity: focusedActivityFilter))
            guard radarRequestID == currentRequestID,
                  state.mode == .confirmed,
                  !Task.isCancelled
            else { return }
            state.page = page
            state.phase = page.items.isEmpty ? .empty : .loaded
            await loadExportedIssues(for: page, requestID: currentRequestID)
        } catch is CancellationError {
            // A newer route/filter task owns presentation now.
        } catch {
            guard radarRequestID == currentRequestID,
                  state.mode == .confirmed,
                  !Task.isCancelled
            else { return }
            state.page = nil
            state.exportedIssues = [:]
            state.phase = .failed
        }
    }

    func loadExportedIssues(
        for page: CommitmentRadarPage,
        requestID: UUID
    ) async {
        guard !page.items.isEmpty else {
            state.exportedIssues = [:]
            return
        }
        let ids = page.items.map(\.id)
        let loaded = (try? await client.loadCommitmentExportedIssues(ids)) ?? [:]
        guard radarRequestID == requestID,
              state.mode == .confirmed,
              !Task.isCancelled
        else { return }
        state.exportedIssues = loaded
    }

    func refreshIssueStatuses() async {
        guard !state.isCheckingIssueStatus,
              let page = state.page,
              !page.items.isEmpty,
              state.hasExportedIssues
        else { return }
        let currentRequestID = radarRequestID
        state.isCheckingIssueStatus = true
        state.issueStatusResult = nil
        state.issueStatusRefreshFailed = false
        defer { state.isCheckingIssueStatus = false }
        do {
            let result = try await client.refreshCommitmentExportedIssues(
                page.items.map(\.id))
            guard !Task.isCancelled,
                  state.mode == .confirmed,
                  radarRequestID == currentRequestID
            else { return }
            state.exportedIssues = result.updatedLinks
            state.issueStatusResult = result
        } catch is CancellationError {
            // Route teardown owns cancellation.
        } catch {
            guard !Task.isCancelled,
                  state.mode == .confirmed,
                  radarRequestID == currentRequestID
            else { return }
            state.issueStatusRefreshFailed = true
        }
    }

    var focusedOwnerFilter: CommitmentRadarOwnerFilter {
        switch state.routeFocus {
        case .person(let personID):
            return .person(personID)
        case .commitment:
            return .all
        case nil:
            return state.owner.filter
        }
    }

    var focusedCommitmentID: CommitmentID? {
        guard case .commitment(let commitmentID) = state.routeFocus else {
            return nil
        }
        return commitmentID
    }

    var focusedDueFilter: CommitmentRadarDueFilter {
        state.routeFocus == nil ? state.due.filter : .all
    }

    var focusedActivityFilter: CommitmentRadarActivityFilter {
        state.routeFocus == nil ? state.activity.filter : .all
    }

    func mutate(
        _ commitmentID: CommitmentID,
        mutation: CommitmentRadarMutation
    ) async {
        guard state.mutatingCommitmentID == nil else { return }
        state.mutatingCommitmentID = commitmentID
        state.mutationFailed = false
        defer { state.mutatingCommitmentID = nil }
        do {
            try await client.mutateCommitmentRadar(ManageCommitmentRadarRequest(
                commitmentID: commitmentID,
                mutation: mutation))
            client.requestCommitmentRadarSearchReindex()
            await loadRadar(showProgress: false)
        } catch is CancellationError {
            // Route teardown owns cancellation; no failure banner is useful.
        } catch {
            state.mutationFailed = true
        }
    }

    func loadReviewQueue(showProgress: Bool = true) async {
        let unread = await loadReviewPage(showProgress: showProgress)
        await loadDueBoardAndVoices(unread)
    }

    /// Neither the board nor a transcript read waits on the other.
    func loadDueBoardAndVoices(
        _ unread: (items: [CommitmentReviewQueueItem], requestID: UUID)?
    ) async {
        async let board: Void = loadDueBoard()
        if let unread {
            await loadReviewVoices(unread.items, requestID: unread.requestID)
        }
        await board
    }

    /// A failed read keeps the last board; the review list never waits on it.
    func loadDueBoard() async {
        let requestID = UUID()
        dueBoardRequestID = requestID
        guard let work = try? await client.loadCommitmentDueBoardWork(),
              dueBoardRequestID == requestID,
              state.mode == .review,
              !Task.isCancelled
        else { return }
        let board = CommitmentDueBoard(work, now: now(), calendar: calendar)
        if board != state.dueBoard { state.dueBoard = board }
    }

    /// The rows still missing who said them; nil when none are or a newer load won.
    func loadReviewPage(
        showProgress: Bool
    ) async -> (items: [CommitmentReviewQueueItem], requestID: UUID)? {
        let currentRequestID = UUID()
        reviewRequestID = currentRequestID
        if showProgress { state.reviewPhase = .loading }
        do {
            let page = try await client.loadCommitmentReviewQueue(
                LoadCommitmentReviewQueueRequest())
            guard reviewRequestID == currentRequestID,
                  state.mode == .review,
                  !Task.isCancelled
            else {
                return nil
            }
            state.recordedPresentationIDs.formIntersection(page.items.map(\.id))
            state.reviewPage = page
            // A fresh load re-reads names and strips; a mutation only removes a row.
            state.reviewVoices = showProgress
                ? .empty
                : state.reviewVoices.merging(.empty, keeping: page.items)
            refreshReviewRows()
            state.reviewPhase = page.items.isEmpty ? .empty : .loaded
            let unread = page.items.filter { state.reviewVoices.items[$0.id] == nil }
            return unread.isEmpty ? nil : (unread, currentRequestID)
        } catch is CancellationError {
            // A newer route or mode task owns presentation now.
            return nil
        } catch {
            guard reviewRequestID == currentRequestID,
                  state.mode == .review,
                  !Task.isCancelled
            else {
                return nil
            }
            state.reviewPage = nil
            refreshReviewRows()
            state.reviewPhase = .failed
            return nil
        }
    }

    /// Voices land after the page, so a slow transcript read never holds the list.
    func loadReviewVoices(
        _ items: [CommitmentReviewQueueItem],
        requestID: UUID
    ) async {
        // A failed read keeps the last voices; rows they no longer cover draw none.
        guard let voices = try? await client.loadCommitmentReviewVoices(items),
              reviewRequestID == requestID,
              state.mode == .review,
              !Task.isCancelled
        else { return }
        state.reviewVoices = state.reviewVoices.merging(voices, keeping: state.reviewPage?.items ?? [])
        refreshReviewRows()
    }

    func refreshReviewRows() {
        state.reviewRows = CommitmentReviewPresentation.rows(
            state.reviewPage?.items ?? [], voices: state.reviewVoices)
    }

    func review(
        _ actionItemID: UUID,
        meetingID: MeetingID,
        request: ReviewMeetingCommitmentRequest
    ) async {
        await mutateReview(actionItemID, meetingID: meetingID) { [client] in
            try await client.reviewMeetingCommitment(request)
        }
    }

    @discardableResult
    func mutateReview(
        _ actionItemID: UUID,
        meetingID: MeetingID,
        write: @MainActor () async throws -> Void
    ) async -> Bool {
        guard !state.isReviewBusy else { return false }
        state.reviewingActionItemID = actionItemID
        state.reviewMutationFailed = false
        defer { state.reviewingActionItemID = nil }
        do {
            await recordPresentation(
                meetingID: meetingID,
                actionItemID: actionItemID)
            try await write()
            let unread = await loadReviewPage(showProgress: false)
            // The next decision never waits on a transcript read.
            state.reviewingActionItemID = nil
            // Every decision re-reads the board: a deferral may have come due since it loaded.
            await loadDueBoardAndVoices(unread)
            return true
        } catch is CancellationError {
            // Route teardown owns cancellation; no failure banner is useful.
            return false
        } catch {
            state.reviewMutationFailed = true
            return false
        }
    }

    func recordPresentation(
        meetingID: MeetingID,
        actionItemID: UUID
    ) async {
        guard reviewContains(actionItemID),
              !state.recordedPresentationIDs.contains(actionItemID)
        else { return }
        if let task = presentationTasks[actionItemID] {
            if await task.value, reviewContains(actionItemID) {
                state.recordedPresentationIDs.insert(actionItemID)
            }
            return
        }

        let task = Task { [client] in
            do {
                try await client.recordCommitmentFieldPresentation(
                    RecordCommitmentFieldPresentationRequest(
                        meetingID: meetingID,
                        actionItemID: actionItemID))
                return true
            } catch {
                return false
            }
        }
        presentationTasks[actionItemID] = task
        let succeeded = await task.value
        presentationTasks[actionItemID] = nil
        if succeeded, reviewContains(actionItemID) {
            state.recordedPresentationIDs.insert(actionItemID)
        }
    }

    func reviewContains(_ actionItemID: UUID) -> Bool {
        state.reviewPage?.items.contains(where: { $0.id == actionItemID }) == true
    }

    func loadFieldQuality(showProgress: Bool = true) async {
        let currentRequestID = UUID()
        qualityRequestID = currentRequestID
        if showProgress { state.qualityPhase = .loading }
        do {
            let scorecard = try await client.loadCommitmentFieldQuality()
            guard qualityRequestID == currentRequestID,
                  state.mode == .quality,
                  !Task.isCancelled
            else {
                return
            }
            state.qualityScorecard = scorecard
            state.qualityPhase = scorecard.overall.observationCount == 0
                ? .empty
                : .loaded
        } catch is CancellationError {
            // A newer route owns presentation now.
        } catch {
            guard qualityRequestID == currentRequestID,
                  state.mode == .quality,
                  !Task.isCancelled
            else {
                return
            }
            state.qualityScorecard = nil
            state.qualityPhase = .failed
        }
    }
}
