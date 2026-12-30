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
            .compactMap(Self.copy(of:))
        return Self.deduplicate(raw)
    }

    /// One calendar's entry for an occurrence, with its cross-calendar invite ID.
    public typealias Copy = (event: UpcomingEvent, externalID: String?)

    /// Drops what the user declined, then keeps one copy of an occurrence synced
    /// to several calendars: meeting link, then more attendees, then smallest id.
    /// Declined copies go first, or one with a link would hide the accepted copy.
    public static func deduplicate(_ copies: [Copy]) -> [UpcomingEvent] {
        occurrences(of: copies).map(\.best)
    }

    private static func occurrences(of copies: [Copy]) -> [Occurrence] {
        var occurrences: [Occurrence] = []
        for copy in copies where !copy.event.isDeclinedByUser {
            let identity = Self.identity(of: copy)
            if let index = occurrences.firstIndex(where: { $0.includes(copy.event, as: identity) }) {
                occurrences[index].copies.append(identity)
                occurrences[index].ids.insert(copy.event.id)
                if prefers(copy.event, over: occurrences[index].best) { occurrences[index].best = copy.event }
            } else {
                occurrences.append(Occurrence(best: copy.event, copies: [identity], ids: [copy.event.id]))
            }
        }
        return occurrences
    }

    private struct Occurrence {
        var best: UpcomingEvent
        var copies: [CalendarAttendeeGroups.Event]
        var ids: Set<String>

        /// A synced copy can lack names (a feed that omits guests, or guests known
        /// only by address), so an empty list never sets two copies apart.
        func includes(_ event: UpcomingEvent, as identity: CalendarAttendeeGroups.Event) -> Bool {
            guard CalendarAttendeeSource.sharesSlot(event, best) else { return false }
            return identity.names.isEmpty
                || copies.allSatisfy(\.names.isEmpty)
                || copies.contains { $0.isSameMeeting(as: identity) }
        }
    }

    private static func identity(of copy: Copy) -> CalendarAttendeeGroups.Event {
        CalendarAttendeeGroups.Event(
            externalID: copy.externalID,
            start: copy.event.startDate,
            end: copy.event.endDate ?? copy.event.startDate,
            names: copy.event.attendees)
    }

    private static func sharesSlot(_ one: UpcomingEvent, _ other: UpcomingEvent) -> Bool {
        func title(_ event: UpcomingEvent) -> String {
            event.title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        }
        return title(one) == title(other) && one.startDate == other.startDate && one.endDate == other.endDate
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

    /// The occurrence of a linked event nearest `date`. A series shares one
    /// identifier, for which EventKit returns the first occurrence, so a series
    /// with none near `date` resolves to nil rather than to another day's guests.
    public func event(matching identifier: String, near date: Date) -> UpcomingEvent? {
        guard Self.hasAccess, UpcomingEvent.isValidIdentity(identifier) else { return nil }
        let store = EKEventStore()
        if let nearby = Self.linkedEvent(identifier, in: Self.copies(in: store, near: date), near: date) {
            return nearby
        }
        guard let event = store.event(withIdentifier: identifier), !event.hasRecurrenceRules,
              let moved = Self.upcoming(from: event)
        else { return nil }
        let copies = Self.copies(in: store, near: moved.startDate)
        return Self.linkedEvent(identifier, in: copies, near: moved.startDate) ?? moved
    }

    /// Timed events within 12 hours of `date` that the user has not declined,
    /// one per meeting, nearest first. `linkedID` picks the copy already linked.
    public func events(near date: Date, linkedID: String? = nil) -> [UpcomingEvent] {
        guard Self.hasAccess else { return [] }
        return Self.pickerEvents(Self.copies(in: EKEventStore(), near: date), near: date, linkedID: linkedID)
    }

    private static func copies(in store: EKEventStore, near date: Date) -> [Copy] {
        let reach: TimeInterval = 12 * 3_600
        let predicate = store.predicateForEvents(
            withStart: date.addingTimeInterval(-reach), end: date.addingTimeInterval(reach), calendars: nil)
        return store.events(matching: predicate).filter { !$0.isAllDay }.compactMap(copy(of:))
    }

    private static func copy(of event: EKEvent) -> Copy? {
        upcoming(from: event).map { ($0, event.calendarItemExternalIdentifier) }
    }

    /// One row per meeting and per identifier, nearest `date` first. The linked
    /// copy stands for its meeting, so the picker can mark it.
    public static func pickerEvents(
        _ copies: [Copy], near date: Date, linkedID: String? = nil
    ) -> [UpcomingEvent] {
        var seen = Set<String>()
        return occurrences(of: copies)
            .map { occurrence in
                guard let linkedID, occurrence.ids.contains(linkedID) else { return occurrence.best }
                return copies.first {
                    $0.event.id == linkedID && $0.event.startDate == occurrence.best.startDate
                }?.event ?? occurrence.best
            }
            .sorted { isNearer($0, than: $1, to: date) }
            .filter { seen.insert($0.id).inserted }
    }

    /// The linked copy nearest `date` with the guests of its synced copies: a
    /// calendar can omit them. A same-title copy without a shared invite lends
    /// its guests only when no other meeting could claim the slot and it was not declined.
    public static func linkedEvent(_ identifier: String, in copies: [Copy], near date: Date) -> UpcomingEvent? {
        guard let linked = copies.filter({ $0.event.id == identifier })
            .min(by: { isNearer($0.event, than: $1.event, to: date) })
        else { return nil }
        let own = identity(of: linked)
        let sameInvite = copies.map(identity(of:)).filter { $0.start == own.start && $0.isSameMeeting(as: own) }
        var guests = CalendarAttendeeGroups.distinct([own] + sameInvite)
        if guests.isEmpty {
            guests = CalendarAttendeeGroups.distinct(
                copies.filter { !$0.event.isDeclinedByUser && sharesSlot($0.event, linked.event) }.map(identity(of:)))
        }
        guard guests.count == 1 else { return linked.event }
        let event = linked.event
        return UpcomingEvent(
            id: event.id, title: event.title, startDate: event.startDate, attendees: guests[0],
            endDate: event.endDate, platform: event.platform, recurrence: event.recurrence,
            isDeclinedByUser: event.isDeclinedByUser)
    }

    private static func isNearer(_ one: UpcomingEvent, than other: UpcomingEvent, to date: Date) -> Bool {
        (abs(one.startDate.timeIntervalSince(date)), one.startDate, one.id)
            < (abs(other.startDate.timeIntervalSince(date)), other.startDate, other.id)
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
}
