import Foundation

/// Pure calendar-event window matcher shared by the active-call nudge and
/// attendee lookup, so back-to-back or adjacent meetings never leak titles or
/// participants into the wrong call.
public enum CalendarEventMatchPolicy {
    /// Grace windows around the instant being matched (a nudge or a recording start).
    public struct Window: Sendable, Equatable {
        /// How long before its start an upcoming event already matches (early join).
        public let leadGrace: TimeInterval
        /// How long after its end a finished event still matches (overrun).
        public let trailGrace: TimeInterval
        /// When the ongoing event ends and the next one starts within this
        /// window, the next one wins: the user is joining it early.
        public let handoffGrace: TimeInterval

        public init(leadGrace: TimeInterval, trailGrace: TimeInterval, handoffGrace: TimeInterval) {
            self.leadGrace = max(0, leadGrace)
            self.trailGrace = max(0, trailGrace)
            self.handoffGrace = max(0, handoffGrace)
        }
    }

    /// The "Record call?" nudge names a meeting joined a few minutes early,
    /// never one that already ended.
    public static let activeCallNudge = Window(
        leadGrace: 5 * 60, trailGrace: 0, handoffGrace: 5 * 60)

    /// Speaker-name candidates: waiting rooms open well before the start and
    /// calls overrun their slot, so a recording started 15 min early or 10 min
    /// late still gets its meeting's attendees. The handoff stays at the nudge's
    /// 5 min so a recording late in one meeting is not handed to the next.
    public static let attendeeLookup = Window(
        leadGrace: 15 * 60, trailGrace: 10 * 60, handoffGrace: 5 * 60)

    /// Duration assumed for an event the calendar gives no end.
    public static let defaultEventDuration: TimeInterval = 60 * 60
    /// Events spanning at least 23 hours are treated as all-day entries.
    public static let allDayDurationFloor: TimeInterval = 23 * 3_600

    public struct Candidate<Value> {
        /// Stable provider identity, used only to order identical slots deterministically.
        public let identifier: String
        public let startDate: Date
        public let endDate: Date
        public let isAllDay: Bool
        /// The user declined the invitation, so the meeting is not theirs to record.
        public let isDeclinedByUser: Bool
        public let value: Value

        /// A missing end counts as `defaultEventDuration`; an end at or before
        /// the start makes the event unmatchable.
        public init(
            identifier: String,
            startDate: Date,
            endDate: Date?,
            isAllDay: Bool = false,
            isDeclinedByUser: Bool = false,
            value: Value
        ) {
            self.identifier = identifier
            self.startDate = startDate
            self.endDate = endDate
                ?? startDate.addingTimeInterval(CalendarEventMatchPolicy.defaultEventDuration)
            self.isAllDay = isAllDay
            self.isDeclinedByUser = isDeclinedByUser
            self.value = value
        }
    }

    /// Values of the single calendar slot that best matches `now`, or empty:
    /// 1. The most recently started ongoing event, unless it ends and the next
    ///    event starts within `handoffGrace`, in which case the next one wins.
    /// 2. Otherwise the nearer of the soonest event starting within `leadGrace`
    ///    and the latest event that ended within `trailGrace` (upcoming on a tie).
    /// Every candidate sharing the winner's exact start and end is returned,
    /// ordered by identifier: the same meeting synced into two calendars.
    public static func matchingValues<Value>(
        in candidates: [Candidate<Value>],
        at now: Date,
        window: Window
    ) -> [Value] {
        let timed = timed(candidates)
        guard let winner = winner(in: timed, at: now, window: window) else { return [] }
        return timed
            .filter { sharesSlot($0, winner) }
            .sorted { $0.identifier < $1.identifier }
            .map(\.value)
    }

    /// Values in other slots the recording could belong to as well: every other
    /// ongoing event, and any that overlaps the winner and would match by itself.
    /// The meeting a handoff leaves behind is not one: the user is joining the next.
    public static func rivalValues<Value>(
        in candidates: [Candidate<Value>],
        at now: Date,
        window: Window
    ) -> [Value] {
        let timed = timed(candidates)
        guard let winner = winner(in: timed, at: now, window: window) else { return [] }
        let left = winner.startDate > now
            ? self.winner(in: timed.filter { $0.startDate <= now }, at: now, window: window) : nil
        return timed.filter { event in
            guard !sharesSlot(event, winner), !(left.map { sharesSlot(event, $0) } ?? false) else { return false }
            if event.startDate <= now && now < event.endDate { return true }
            return event.startDate < winner.endDate && winner.startDate < event.endDate
                && self.winner(in: [event], at: now, window: window) != nil
        }.map(\.value)
    }

    private static func timed<Value>(_ candidates: [Candidate<Value>]) -> [Candidate<Value>] {
        candidates.filter { event in
            !event.isAllDay
                && !event.isDeclinedByUser
                && event.endDate > event.startDate
                && event.endDate.timeIntervalSince(event.startDate) < allDayDurationFloor
        }
    }

    private static func sharesSlot<Value>(_ one: Candidate<Value>, _ other: Candidate<Value>) -> Bool {
        one.startDate == other.startDate && one.endDate == other.endDate
    }

    private static func winner<Value>(
        in timed: [Candidate<Value>],
        at now: Date,
        window: Window
    ) -> Candidate<Value>? {
        let upcoming = timed
            .filter { $0.startDate > now && $0.startDate.timeIntervalSince(now) <= window.leadGrace }
            .min { precedes($0, $1, byStart: { $0 < $1 }) }

        if let current = timed
            .filter({ $0.startDate <= now && now < $0.endDate })
            .min(by: { precedes($0, $1, byStart: { $0 > $1 }) }) {
            if let upcoming,
               current.endDate.timeIntervalSince(now) <= window.handoffGrace,
               upcoming.startDate.timeIntervalSince(now) <= window.handoffGrace {
                return upcoming
            }
            return current
        }
        let ended = window.trailGrace > 0
            ? timed
                .filter { $0.endDate <= now && now.timeIntervalSince($0.endDate) <= window.trailGrace }
                .min { lhs, rhs in
                    if lhs.endDate != rhs.endDate { return lhs.endDate > rhs.endDate }
                    return precedes(lhs, rhs, byStart: { $0 > $1 })
                }
            : nil
        guard let upcoming, let ended else { return upcoming ?? ended }
        return upcoming.startDate.timeIntervalSince(now) <= now.timeIntervalSince(ended.endDate) ? upcoming : ended
    }

    /// Start order supplied by the caller; identical starts prefer the later
    /// end, then the smaller identifier, so the result never depends on input order.
    private static func precedes<Value>(
        _ lhs: Candidate<Value>,
        _ rhs: Candidate<Value>,
        byStart startOrder: (Date, Date) -> Bool
    ) -> Bool {
        if lhs.startDate != rhs.startDate { return startOrder(lhs.startDate, rhs.startDate) }
        if lhs.endDate != rhs.endDate { return lhs.endDate > rhs.endDate }
        return lhs.identifier < rhs.identifier
    }
}

extension CalendarEventMatchPolicy.Candidate where Value == UpcomingEvent {
    /// Projects an already-normalized calendar occurrence; all-day entries are
    /// excluded at the source and by `allDayDurationFloor`.
    public init(_ event: UpcomingEvent) {
        self.init(
            identifier: event.id,
            startDate: event.startDate,
            endDate: event.endDate,
            isDeclinedByUser: event.isDeclinedByUser,
            value: event)
    }
}
