import EventKit
import Foundation
import PortavozCore

extension CalendarAttendeeSource {
    /// Attendee names per calendar event matched around `date`, using the same
    /// match policy as `attendees(around:window:)`. Keeping events apart lets
    /// naming tell a genuine 1:1 from overlapping bookings; an event with no
    /// named attendee (a focus block) names nobody and is left out.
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
        return matchedEvents.map { event in
            var seen = Set<String>()
            return (event.attendees ?? []).compactMap { participant in
                guard !participant.isCurrentUser,
                      participant.participantType == .person,
                      let name = participant.name,
                      !name.contains("@"),
                      seen.insert(name.lowercased()).inserted
                else { return nil }
                return name
            }
        }.filter { !$0.isEmpty }
    }
}
