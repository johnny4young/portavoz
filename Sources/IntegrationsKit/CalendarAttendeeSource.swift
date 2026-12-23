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
            .compactMap { event in
                Self.upcoming(from: event).map { (event: $0, externalID: event.calendarItemExternalIdentifier) }
            }
        return Self.deduplicate(raw)
    }

    /// Drops what the user declined, then keeps one copy of an occurrence synced
    /// to several calendars: meeting link, then more attendees, then smallest id.
    /// Declined copies go first, or one with a link would hide the accepted copy.
    public static func deduplicate(
        _ copies: [(event: UpcomingEvent, externalID: String?)]
    ) -> [UpcomingEvent] {
        var occurrences: [Occurrence] = []
        for copy in copies where !copy.event.isDeclinedByUser {
            let identity = CalendarAttendeeGroups.Event(
                externalID: copy.externalID,
                start: copy.event.startDate,
                end: copy.event.endDate ?? copy.event.startDate,
                names: copy.event.attendees)
            if let index = occurrences.firstIndex(where: { $0.includes(copy.event, as: identity) }) {
                occurrences[index].copies.append(identity)
                if prefers(copy.event, over: occurrences[index].best) { occurrences[index].best = copy.event }
            } else {
                occurrences.append(Occurrence(best: copy.event, copies: [identity]))
            }
        }
        return occurrences.map(\.best)
    }

    private struct Occurrence {
        var best: UpcomingEvent
        var copies: [CalendarAttendeeGroups.Event]

        /// A synced copy can lack names (a feed that omits guests, or guests known
        /// only by address), so an empty list never sets two copies apart.
        func includes(_ event: UpcomingEvent, as identity: CalendarAttendeeGroups.Event) -> Bool {
            guard Self.title(event) == Self.title(best),
                  event.startDate == best.startDate, event.endDate == best.endDate
            else { return false }
            return identity.names.isEmpty
                || copies.allSatisfy(\.names.isEmpty)
                || copies.contains { $0.isSameMeeting(as: identity) }
        }

        private static func title(_ event: UpcomingEvent) -> String {
            event.title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        }
    }

    private static func prefers(_ candidate: UpcomingEvent, over existing: UpcomingEvent) -> Bool {
        let candidateHasLink = candidate.platform != nil
        let existingHasLink = existing.platform != nil
        if candidateHasLink != existingHasLink { return candidateHasLink }
        if candidate.attendees.count != existing.attendees.count {
            return candidate.attendees.count > existing.attendees.count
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
