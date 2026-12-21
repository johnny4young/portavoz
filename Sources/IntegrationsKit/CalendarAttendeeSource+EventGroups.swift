import EventKit
import Foundation
import PortavozCore

extension CalendarAttendeeSource {
    /// Attendee names per distinct calendar event matched around `date`.
    /// Keeping events apart lets naming tell a genuine 1:1 from overlapping
    /// bookings; an event with no named attendee (a focus block) is left out.
    public func attendeesByEvent(
        around date: Date,
        window: CalendarEventMatchPolicy.Window = CalendarEventMatchPolicy.attendeeLookup
    ) async -> CalendarMatchedAttendees {
        guard await Self.requestAccess() else { return CalendarMatchedAttendees() }
        let store = EKEventStore()
        // Reach back a full default duration so an event without an end that
        // started earlier still reaches the policy as ongoing; a minute past
        // the lead keeps an event starting exactly at its edge.
        let predicate = store.predicateForEvents(
            withStart: date.addingTimeInterval(
                -max(window.trailGrace, CalendarEventMatchPolicy.defaultEventDuration)),
            end: date.addingTimeInterval(window.leadGrace + 60),
            calendars: nil)
        let candidates = store.events(matching: predicate).compactMap { event in
            event.startDate.map { start in
                CalendarEventMatchPolicy.Candidate(
                    identifier: event.eventIdentifier ?? event.calendarItemIdentifier,
                    startDate: start,
                    endDate: event.endDate,
                    isAllDay: event.isAllDay,
                    isDeclinedByUser: Self.isDeclinedByUser(event),
                    value: event)
            }
        }
        let matchedEvents = CalendarEventMatchPolicy.matchingValues(
            in: candidates, at: date, window: window)
        let guests = matchedEvents.map(Self.guests(of:))
        return CalendarMatchedAttendees(
            events: CalendarAttendeeGroups.distinct(zip(matchedEvents, guests).map { event, guests in
                CalendarAttendeeGroups.Event(
                    externalID: event.calendarItemExternalIdentifier,
                    start: event.startDate,
                    end: event.endDate ?? event.startDate,
                    names: CalendarAttendeeGroups.names(of: guests))
            }),
            unnamedGuestCount: CalendarAttendeeGroups.unnamedGuestCount(guests.flatMap(\.self)))
    }

    private static func guests(of event: EKEvent) -> [CalendarAttendeeGroups.Guest] {
        (event.attendees ?? [])
            .filter { !$0.isCurrentUser && $0.participantType == .person }
            .map { .init(address: $0.url.absoluteString, name: $0.name) }
    }
}

/// Who else was invited to the calendar events matched around a meeting.
public struct CalendarMatchedAttendees: Sendable {
    /// Named attendees, one list per distinct event.
    public var events: [[String]] = []
    /// Invited people whose entry has no name, only an address.
    public var unnamedGuestCount = 0
}

/// Collapses one meeting that shows up as several calendar events (the same
/// invite in two calendars) so it never looks like overlapping bookings.
public enum CalendarAttendeeGroups {
    public struct Guest: Sendable {
        let address: String
        /// Nil when the calendar only knows an address: those aren't names.
        let name: String?

        public init(address: String, name: String?) {
            self.address = address.lowercased()
            self.name = name.flatMap { $0.isEmpty || $0.contains("@") ? nil : $0 }
        }
    }

    static func names(of guests: [Guest]) -> [String] {
        var seen = Set<String>()
        return guests.compactMap(\.name).filter { seen.insert($0.lowercased()).inserted }
    }

    /// Counts a guest once across calendars, and not at all when any copy names them.
    public static func unnamedGuestCount(_ guests: [Guest]) -> Int {
        let named = Set(guests.filter { $0.name != nil }.map(\.address))
        return Set(guests.map(\.address)).subtracting(named).count
    }

    public struct Event: Sendable {
        public let externalID: String?
        public let start: Date
        public let end: Date
        public let names: [String]

        public init(externalID: String?, start: Date, end: Date, names: [String]) {
            self.externalID = externalID
            self.start = start
            self.end = end
            self.names = names
        }

        fileprivate var people: Set<String> { Set(names.map { $0.lowercased() }) }

        fileprivate func isSameMeeting(as other: Event) -> Bool {
            if let externalID, !externalID.isEmpty, externalID == other.externalID { return true }
            return start == other.start && end == other.end && people == other.people
        }
    }

    /// Named attendees per distinct meeting, in calendar order.
    public static func distinct(_ events: [Event]) -> [[String]] {
        var kept: [Event] = []
        for event in events where !event.names.isEmpty {
            if let index = kept.firstIndex(where: event.isSameMeeting(as:)) {
                let known = kept[index].people
                let merged = kept[index].names + event.names.filter { !known.contains($0.lowercased()) }
                kept[index] = Event(
                    externalID: kept[index].externalID, start: kept[index].start, end: kept[index].end, names: merged)
            } else {
                kept.append(event)
            }
        }
        return kept.map(\.names)
    }
}
