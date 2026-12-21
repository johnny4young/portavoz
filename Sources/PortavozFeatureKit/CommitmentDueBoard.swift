import ApplicationKit
import Foundation
import PortavozCore

/// Radar's "Commitments by due date": open confirmed commitments by due date
/// and suggestions put off with Review later on the day they come back.
public struct CommitmentDueBoard: Equatable, Sendable {
    public enum Column: Hashable, Sendable {
        case overdue
        case today
        /// A day after today and before next week, as its start of day.
        case day(Date)
        case nextWeek
        case later
    }

    /// What a chip opens.
    public enum Target: Equatable, Sendable {
        case commitment(CommitmentID)
        case meeting(MeetingID, at: TimeInterval?)
    }

    public struct Chip: Identifiable, Equatable, Sendable {
        public let id: UUID
        public let owner: String?
        public let task: String
        public let tint: VoiceCast.Tint
        public let target: Target

        public init(id: UUID, owner: String?, task: String, tint: VoiceCast.Tint, target: Target) {
            self.id = id
            self.owner = owner
            self.task = task
            self.tint = tint
            self.target = target
        }

        public var isConfirmed: Bool {
            if case .commitment = target { return true }
            return false
        }
    }

    public struct Lane: Identifiable, Equatable, Sendable {
        public let column: Column
        public let chips: [Chip]
        /// Exact, even when a bounded read left some work out.
        public let count: Int
        public var id: Column { column }

        public init(column: Column, chips: [Chip], count: Int) {
            self.column = column
            self.chips = chips
            self.count = count
        }
    }

    /// The board's bounded reads: overdue and from-today work are read apart
    /// so a long overdue backlog cannot crowd out today.
    public struct Work: Sendable {
        public var overdue = CommitmentRadarPage(items: [], totalCount: 0)
        public var fromToday = CommitmentRadarPage(items: [], totalCount: 0)
        public var putOff: [CommitmentReviewQueueItem] = []

        public init(
            overdue: CommitmentRadarPage = CommitmentRadarPage(items: [], totalCount: 0),
            fromToday: CommitmentRadarPage = CommitmentRadarPage(items: [], totalCount: 0),
            putOff: [CommitmentReviewQueueItem] = []
        ) {
            self.overdue = overdue
            self.fromToday = fromToday
            self.putOff = putOff
        }
    }

    public static let empty = CommitmentDueBoard(lanes: [])

    public let lanes: [Lane]

    public var isEmpty: Bool { lanes.allSatisfy(\.chips.isEmpty) }

    public init(lanes: [Lane]) {
        self.lanes = lanes
    }

    public init(_ work: Work, now: Date, calendar: Calendar) {
        self.init(
            confirmed: work.overdue.items + work.fromToday.items,
            upcoming: work.putOff,
            overdueTotal: work.overdue.totalCount,
            now: now,
            calendar: calendar)
    }

    /// Overdue, Today and Next week always show; a day or Later only with work in it.
    public init(
        confirmed: [CommitmentRadarItem],
        upcoming: [CommitmentReviewQueueItem],
        overdueTotal: Int = 0,
        now: Date,
        calendar: Calendar
    ) {
        let entries = confirmed.compactMap(Entry.init(confirmed:))
            + upcoming.compactMap(Entry.init(suggestion:))
        let cast = Self.cast(entries)
        let today = calendar.startOfDay(for: now)
        guard let tomorrow = calendar.date(byAdding: .day, value: 1, to: today),
              let week = calendar.dateInterval(of: .weekOfYear, for: now),
              let nextWeekEnd = calendar.date(byAdding: .weekOfYear, value: 1, to: week.end)
        else {
            self.init(lanes: [])
            return
        }
        func column(_ date: Date) -> Column {
            if date < today { return .overdue }
            if date < tomorrow { return .today }
            if date < week.end { return .day(calendar.startOfDay(for: date)) }
            return date < nextWeekEnd ? .nextWeek : .later
        }
        // Earliest first; on the same instant, confirmed work before a suggestion (sort is stable).
        let sorted = entries.sorted { ($0.date, $0.isSuggestion) < ($1.date, $1.isSuggestion) }
        let byColumn = Dictionary(grouping: sorted) { column($0.date) }
        let days = byColumn.keys.compactMap { column -> Date? in
            if case .day(let day) = column { return day }
            return nil
        }.sorted()
        let columns: [Column] = [.overdue, .today] + days.map(Column.day) + [.nextWeek]
            + (byColumn[.later] == nil ? [] : [.later])
        self.init(lanes: columns.map { column in
            let chips = (byColumn[column] ?? []).map { $0.chip(cast) }
            return Lane(
                column: column,
                chips: chips,
                count: column == .overdue ? max(chips.count, overdueTotal) : chips.count)
        })
    }

    /// Owners with the most work on the board take the five hues; the rest are
    /// grey. The cast ranks by talk, so a chip count stands in for seconds.
    private static func cast(_ entries: [Entry]) -> VoiceCast {
        var order: [String] = []
        var members: [String: VoiceCast.Member] = [:]
        for entry in entries {
            guard let owner = entry.owner else { continue }
            let count = members[owner.key]?.talkSeconds ?? 0
            if count == 0 { order.append(owner.key) }
            members[owner.key] = VoiceCast.Member(
                key: owner.key, isMe: owner.isMe, name: owner.name, talkSeconds: count + 1)
        }
        return VoiceCast(members: order.compactMap { members[$0] }, ordering: .talkShare)
    }
}

private struct Entry {
    struct Owner {
        let key: String
        let isMe: Bool
        let name: String
    }

    let id: UUID
    let date: Date
    let owner: Owner?
    let task: String
    let target: CommitmentDueBoard.Target

    var isSuggestion: Int {
        if case .meeting = target { return 1 }
        return 0
    }

    init?(confirmed item: CommitmentRadarItem) {
        guard item.commitment.status == .confirmed, let dueAt = item.commitment.dueAt else { return nil }
        id = item.id.rawValue
        date = dueAt
        task = item.commitment.title
        target = .commitment(item.id)
        switch item.commitment.assignee {
        case .me:
            owner = Owner(key: TodayVoices.Identity.me.key, isMe: true, name: L10n.text("You"))
        case .person(let personID):
            owner = VoiceCast.name(item.assigneeDisplayName).map {
                Owner(key: TodayVoices.Identity.person(personID).key, isMe: false, name: $0)
            }
        case .unassigned:
            owner = nil
        }
    }

    init?(suggestion item: CommitmentReviewQueueItem) {
        guard case .deferredDue(let revisitAt) = item.reason else { return nil }
        id = item.id
        date = revisitAt
        task = item.actionItem.text
        target = .meeting(item.meetingID, at: item.currentEvidence.first?.startTime)
        owner = item.suggestedOwner.flatMap { suggested in
            VoiceCast.name(suggested.displayName).map {
                Owner(key: TodayVoices.Identity.person(suggested.personID).key, isMe: false, name: $0)
            }
        }
    }

    func chip(_ cast: VoiceCast) -> CommitmentDueBoard.Chip {
        CommitmentDueBoard.Chip(
            id: id,
            owner: owner?.name,
            task: task,
            tint: owner.map { $0.isMe ? .you : cast.tint(for: $0.key) } ?? .grey,
            target: target)
    }
}
