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
    ) async -> MatchedGuests {
        guard await Self.requestAccess() else { return MatchedGuests(events: [], areCertain: false) }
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
            Self.copy(of: event).map { copy in
                CalendarEventMatchPolicy.Candidate(
                    identifier: copy.event.id,
                    startDate: copy.event.startDate,
                    endDate: event.endDate,
                    isAllDay: event.isAllDay,
                    isDeclinedByUser: copy.event.isDeclinedByUser,
                    value: copy)
            }
        }
        return Self.matchedGuests(in: candidates, at: date, window: window)
    }

    /// Guests per distinct meeting in the slot that matches `date`. The other
    /// entries only decide whether those guests are certain.
    static func matchedGuests(
        in candidates: [CalendarEventMatchPolicy.Candidate<Copy>],
        at date: Date,
        window: CalendarEventMatchPolicy.Window
    ) -> MatchedGuests {
        let matched = CalendarEventMatchPolicy.matchingValues(in: candidates, at: date, window: window)
        let rivals = CalendarEventMatchPolicy.rivalValues(in: candidates, at: date, window: window)
        let events = CalendarAttendeeGroups.distinct(matched.map(identity(of:)))
        return MatchedGuests(
            events: events,
            areCertain: confirms(events.flatMap(\.self), matched + rivals, in: candidates.map(\.value)))
    }

    public struct MatchedGuests: Equatable, Sendable {
        /// Named attendees per distinct meeting.
        public let events: [[String]]
        /// False when someone else may have joined, so one name is no one-to-one.
        public let areCertain: Bool
    }
}

/// Collapses one meeting that shows up as several calendar events (the same
/// invite in two calendars) so it never looks like overlapping bookings.
public enum CalendarAttendeeGroups {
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

        func isSameMeeting(as other: Event) -> Bool {
            if let externalID, !externalID.isEmpty, externalID == other.externalID { return true }
            return start == other.start && end == other.end && people == other.people
        }
    }

    static func allNames(in events: [Event]) -> [String] {
        var seen = Set<String>()
        return events.flatMap(\.names).filter { seen.insert($0.lowercased()).inserted }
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
