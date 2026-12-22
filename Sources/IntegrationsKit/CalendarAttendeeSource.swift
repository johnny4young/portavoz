import EventKit
import Foundation
import PortavozCore

/// Calendar attendees around a meeting's start time — candidate names
/// for `SpeakerNamer` (M6). Requires the user to grant calendar access
/// (TCC prompt on first use); denial just means an empty candidate list,
/// never an error surfaced to the naming flow.
public struct CalendarAttendeeSource: Sendable {
    public init() {}

    /// True when access is granted (requests it if undetermined).
    public static func requestAccess() async -> Bool {
        let store = EKEventStore()
        switch EKEventStore.authorizationStatus(for: .event) {
        case .fullAccess:
            return true
        case .notDetermined:
            return (try? await store.requestFullAccessToEvents()) ?? false
        default:
            return false
        }
    }

    /// True only when access is ALREADY granted — never prompts. The brief
    /// loads silently for users who granted calendar access (naming flow);
    /// nobody gets an unsolicited TCC dialog on app launch.
    public static var hasAccess: Bool {
        EKEventStore.authorizationStatus(for: .event) == .fullAccess
    }

    /// True while the user was never asked — the sidebar shows a one-time
    /// "connect your calendar" affordance instead of silently showing nothing.
    public static var accessUndetermined: Bool {
        EKEventStore.authorizationStatus(for: .event) == .notDetermined
    }

    /// EventKit's explicit invalidation signal. This is a wakeup only: every
    /// consumer must re-read exact current events rather than treating the
    /// notification as content or authority.
    public static func eventChanges() -> AsyncStream<Void> {
        AsyncStream { continuation in
            let task = Task { @MainActor in
                for await _ in NotificationCenter.default.notifications(
                    named: .EKEventStoreChanged) {
                    guard !Task.isCancelled else { return }
                    continuation.yield()
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// The rest of today's meetings plus tomorrow's (non-all-day, still
    /// ongoing or future), sorted by start — the sidebar's prep agenda.
    public func upcomingEvents() -> [UpcomingEvent] {
        guard Self.hasAccess else { return [] }
        let store = EKEventStore()
        let now = Date()
        let endOfTomorrow = Calendar.current.startOfDay(for: now)
            .addingTimeInterval(48 * 3600)
        let predicate = store.predicateForEvents(
            withStart: now.addingTimeInterval(-15 * 60),
            end: endOfTomorrow,
            calendars: nil)
        return store.events(matching: predicate)
            .filter { !$0.isAllDay && $0.endDate > now }
            .sorted { $0.startDate < $1.startDate }
            .compactMap(Self.upcoming(from:))
    }

    /// The next event, if any. Kept for callers that only need one.
    public func nextEvent() -> UpcomingEvent? {
        upcomingEvents().first
    }

    /// Resolves the exact occurrence a proposal preview or meeting link named.
    /// EventKit identifiers are local and can disappear after a full calendar
    /// sync; callers must treat nil as stale rather than guessing by title/time.
    public func event(matching identifier: String) -> UpcomingEvent? {
        event(matching: identifier, around: nil)
    }

    /// Resolves a linked calendar event by identifier. When `date` is provided,
    /// searches a `±12 h` window around `date` matching either `eventIdentifier`
    /// or `calendarItemIdentifier` first so recurring series resolve to the
    /// occurrence near the meeting instead of EventKit's first occurrence.
    public func event(matching identifier: String, around date: Date?) -> UpcomingEvent? {
        guard Self.hasAccess,
              UpcomingEvent.isValidIdentity(identifier)
        else { return nil }
        let store = EKEventStore()
        if let date, date.timeIntervalSinceReferenceDate.isFinite {
            let window: TimeInterval = 12 * 3600
            let start = date.addingTimeInterval(-window)
            let end = date.addingTimeInterval(window)
            if start.timeIntervalSinceReferenceDate.isFinite,
               end.timeIntervalSinceReferenceDate.isFinite {
                let predicate = store.predicateForEvents(
                    withStart: start,
                    end: end,
                    calendars: nil)
                let candidates: [MatchingOccurrenceCandidate] = store.events(
                    matching: predicate
                ).compactMap { ekEvent in
                    guard let upcoming = Self.upcoming(from: ekEvent) else { return nil }
                    return MatchingOccurrenceCandidate(
                        eventIdentifier: ekEvent.eventIdentifier,
                        calendarItemIdentifier: ekEvent.calendarItemIdentifier,
                        upcoming: upcoming)
                }
                if let matched = Self.selectMatchingOccurrence(
                    identifier: identifier, around: date, from: candidates) {
                    return matched
                }
            }
        }
        guard let fallback = store.event(withIdentifier: identifier) else { return nil }
        // Do not fall back to the first occurrence of a recurring series when the
        // occurrence near `date` was cancelled or moved outside the search window.
        if date != nil, fallback.hasRecurrenceRules {
            return nil
        }
        return Self.upcoming(from: fallback)
    }

    /// Non-all-day, non-declined events within `±windowHours` of `date`, ordered
    /// by proximity to `date` for the post-recording calendar link picker.
    public func events(around date: Date, windowHours: Double = 12) -> [UpcomingEvent] {
        guard Self.hasAccess,
              date.timeIntervalSinceReferenceDate.isFinite,
              windowHours.isFinite,
              windowHours > 0
        else { return [] }
        let span = windowHours * 3600
        let start = date.addingTimeInterval(-span)
        let end = date.addingTimeInterval(span)
        guard span.isFinite,
              start.timeIntervalSinceReferenceDate.isFinite,
              end.timeIntervalSinceReferenceDate.isFinite
        else { return [] }
        let store = EKEventStore()
        let predicate = store.predicateForEvents(
            withStart: start,
            end: end,
            calendars: nil)
        let eligible = store.events(matching: predicate)
            .filter { !$0.isAllDay && !Self.isDeclinedByUser($0) }
            .compactMap(Self.upcoming(from:))
        return Self.orderNearbyEvents(eligible, around: date)
    }

    public struct MatchingOccurrenceCandidate: Sendable {
        public let eventIdentifier: String?
        public let calendarItemIdentifier: String?
        public let upcoming: UpcomingEvent

        public init(
            eventIdentifier: String?,
            calendarItemIdentifier: String?,
            upcoming: UpcomingEvent
        ) {
            self.eventIdentifier = eventIdentifier
            self.calendarItemIdentifier = calendarItemIdentifier
            self.upcoming = upcoming
        }
    }

    /// Pure selector for recurring-safe occurrence resolution around `date`.
    public static func selectMatchingOccurrence(
        identifier: String,
        around date: Date,
        from candidates: [MatchingOccurrenceCandidate]
    ) -> UpcomingEvent? {
        let exact = candidates.filter { $0.eventIdentifier == identifier }
        let matching = exact.isEmpty
            ? candidates.filter { $0.calendarItemIdentifier == identifier }
            : exact
        guard !matching.isEmpty else { return nil }
        return matching.min { lhs, rhs in
            let leftDelta = abs(lhs.upcoming.startDate.timeIntervalSince(date))
            let rightDelta = abs(rhs.upcoming.startDate.timeIntervalSince(date))
            if leftDelta != rightDelta { return leftDelta < rightDelta }
            if lhs.upcoming.startDate != rhs.upcoming.startDate {
                return lhs.upcoming.startDate < rhs.upcoming.startDate
            }
            return lhs.upcoming.id < rhs.upcoming.id
        }?.upcoming
    }

    /// Pure deduplication and proximity ordering for nearby calendar picker events.
    public static func orderNearbyEvents(
        _ events: [UpcomingEvent],
        around date: Date
    ) -> [UpcomingEvent] {
        let sorted = events
            .filter { !$0.isDeclinedByUser }
            .sorted { lhs, rhs in
                let leftDelta = abs(lhs.startDate.timeIntervalSince(date))
                let rightDelta = abs(rhs.startDate.timeIntervalSince(date))
                if leftDelta != rightDelta { return leftDelta < rightDelta }
                if lhs.startDate != rhs.startDate { return lhs.startDate < rhs.startDate }
                return lhs.id < rhs.id
            }
        var seen = Set<String>()
        return sorted.filter { seen.insert($0.id).inserted }
    }

    private static func upcoming(from event: EKEvent?) -> UpcomingEvent? {
        guard let event,
              let identifier = event.eventIdentifier,
              UpcomingEvent.isValidIdentity(identifier)
        else { return nil }
        var names: [String] = []
        var seen = Set<String>()
        for participant in event.attendees ?? [] {
            guard
                !participant.isCurrentUser,
                participant.participantType == .person,
                let name = participant.name,
                !name.contains("@"),
                seen.insert(name.lowercased()).inserted
            else { continue }
            names.append(name)
        }
        return UpcomingEvent(
            id: identifier,
            title: event.title ?? "Meeting",
            startDate: event.startDate,
            attendees: names,
            endDate: event.endDate,
            platform: MeetingPlatform.detect(
                in: [event.url?.absoluteString, event.location, event.notes]),
            recurrence: event.recurrenceRules?.first.flatMap(recurrence),
            isDeclinedByUser: isDeclinedByUser(event))
    }

    static func isDeclinedByUser(_ event: EKEvent) -> Bool {
        event.attendees?.contains { $0.isCurrentUser && $0.participantStatus == .declined } ?? false
    }

    /// Only a plain every-period rule; "every 2 weeks" is not "weekly".
    private static func recurrence(_ rule: EKRecurrenceRule) -> EventRecurrence? {
        guard rule.interval == 1 else { return nil }
        return switch rule.frequency {
        case .daily: .daily
        case .weekly: .weekly
        case .monthly: .monthly
        case .yearly: .yearly
        @unknown default: nil
        }
    }

    /// Names of attendees (and organizers) of the one calendar slot
    /// `CalendarEventMatchPolicy` matches at `date` under `window`
    /// (back-to-back neighbours and all-day entries never contribute),
    /// deduplicated, current user excluded when marked.
    public func attendees(
        around date: Date,
        window: CalendarEventMatchPolicy.Window = CalendarEventMatchPolicy.attendeeLookup
    ) async -> [String] {
        var seen = Set<String>()
        return await attendeesByEvent(around: date, window: window)
            .flatMap(\.self)
            .filter { seen.insert($0.lowercased()).inserted }
    }
}
