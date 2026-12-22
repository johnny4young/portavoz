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
        let raw = store.events(matching: predicate)
            .filter { !$0.isAllDay && $0.endDate > now && $0.calendar.type != .birthday }
            .sorted { $0.startDate < $1.startDate }
            .compactMap(Self.upcoming(from:))
        return Self.deduplicate(raw)
    }

    /// Collapses identical occurrences synced across multiple calendars while
    /// keeping deterministic precedence: meeting link > more attendees >
    /// non-declined > lexicographically smallest identifier.
    public static func deduplicate(_ events: [UpcomingEvent]) -> [UpcomingEvent] {
        struct OccurrenceKey: Hashable {
            let title: String
            let startDate: Date
            let endDate: Date?
        }
        var bestByKey: [OccurrenceKey: UpcomingEvent] = [:]
        var order: [OccurrenceKey] = []
        for event in events {
            let key = OccurrenceKey(
                title: event.title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
                startDate: event.startDate,
                endDate: event.endDate)
            if let existing = bestByKey[key] {
                if prefers(event, over: existing) {
                    bestByKey[key] = event
                }
            } else {
                bestByKey[key] = event
                order.append(key)
            }
        }
        return order.compactMap { bestByKey[$0] }
    }

    private static func prefers(_ candidate: UpcomingEvent, over existing: UpcomingEvent) -> Bool {
        let candidateHasLink = candidate.platform != nil
        let existingHasLink = existing.platform != nil
        if candidateHasLink != existingHasLink { return candidateHasLink }
        if candidate.attendees.count != existing.attendees.count {
            return candidate.attendees.count > existing.attendees.count
        }
        if candidate.isDeclinedByUser != existing.isDeclinedByUser {
            return !candidate.isDeclinedByUser
        }
        return candidate.id < existing.id
    }

    /// The next event, if any. Kept for callers that only need one.
    public func nextEvent() -> UpcomingEvent? {
        upcomingEvents().first
    }

    /// Resolves the exact occurrence a proposal preview named. EventKit
    /// identifiers are local and can disappear after a full calendar sync;
    /// callers must treat nil as stale rather than guessing by title/time.
    public func event(matching identifier: String) -> UpcomingEvent? {
        guard Self.hasAccess,
              UpcomingEvent.isValidIdentity(identifier)
        else { return nil }
        return Self.upcoming(from: EKEventStore().event(withIdentifier: identifier))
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
