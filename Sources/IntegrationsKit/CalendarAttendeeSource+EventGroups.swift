import EventKit
import Foundation
import PortavozCore

extension CalendarAttendeeSource {
    /// Attendee names per distinct calendar event matched around `date`.
    /// Keeping events apart lets naming tell a genuine 1:1 from overlapping
    /// bookings; an event with no named attendee (a focus block) is left out.
    public func attendeesByEvent(
        around date: Date, window: TimeInterval = 30 * 60
    ) async -> [[String]] {
        guard await Self.requestAccess() else { return [] }
        let store = EKEventStore()
        let predicate = store.predicateForEvents(
            withStart: date.addingTimeInterval(-window),
            end: date.addingTimeInterval(window),
            calendars: nil)
        let candidates: [CalendarEventMatchPolicy.Candidate<EKEvent>] =
            store.events(matching: predicate).compactMap { event in
                guard let start = event.startDate, let end = event.endDate else { return nil }
                return CalendarEventMatchPolicy.Candidate(
                    startDate: start,
                    endDate: end,
                    isAllDay: event.isAllDay,
                    value: event)
            }
        let matchedEvents = CalendarEventMatchPolicy.matchingValues(
            in: candidates,
            at: date,
            leadGrace: min(window, CalendarEventMatchPolicy.defaultLeadGraceSeconds),
            trailGrace: min(window, CalendarEventMatchPolicy.defaultTrailGraceSeconds))
        return CalendarAttendeeGroups.distinct(matchedEvents.map { event in
            CalendarAttendeeGroups.Event(
                externalID: event.calendarItemExternalIdentifier,
                start: event.startDate,
                end: event.endDate,
                names: Self.attendeeNames(of: event))
        })
    }

    private static func attendeeNames(of event: EKEvent) -> [String] {
        var seen = Set<String>()
        return (event.attendees ?? []).compactMap { participant in
            guard !participant.isCurrentUser,
                  participant.participantType == .person,
                  let name = participant.name,
                  !name.contains("@"),  // raw addresses aren't names
                  seen.insert(name.lowercased()).inserted
            else { return nil }
            return name
        }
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
