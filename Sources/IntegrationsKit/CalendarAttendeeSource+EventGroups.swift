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
        return CalendarAttendeeGroups.matched(matchedEvents.map { event in
            CalendarAttendeeGroups.Event(
                externalID: event.calendarItemExternalIdentifier,
                start: event.startDate,
                end: event.endDate ?? event.startDate,
                attendees: (event.attendees ?? []).compactMap(Self.guest(_:)),
                organizer: event.organizer.flatMap(Self.guest(_:)))
        })
    }

    private static func guest(_ participant: EKParticipant) -> CalendarAttendeeGroups.Guest? {
        .init(
            address: address(of: participant), name: participant.name,
            type: participant.participantType, isCurrentUser: participant.isCurrentUser)
    }

    /// Declared non-null, so Swift would trap on a participant without one.
    static func address(of participant: NSObject) -> String? {
        (participant.value(forKey: "URL") as? URL)?.absoluteString
    }
}

/// Who else was invited to the calendar events matched around a meeting.
public struct CalendarMatchedAttendees: Sendable {
    /// Named attendees, one list per distinct event.
    public var events: [[String]] = []
    /// Other guests who may have joined without a person's name on the invite:
    /// address-only people, groups and unknown participants.
    public var unnamedGuestCount = 0
}

/// Collapses one meeting that shows up as several calendar events (the same
/// invite in two calendars) so it never looks like overlapping bookings.
public enum CalendarAttendeeGroups {
    public struct Guest: Sendable {
        let address: String
        /// Nil when the calendar doesn't name a person: an address isn't a name,
        /// and neither is a group's title.
        let name: String?
        /// Whatever the calendar shows, to match an organizer listed under another address.
        fileprivate let title: String?
        /// A group stands for more than one person.
        let people: Int
        let isCurrentUser: Bool

        /// Nil for whoever never speaks: rooms, resources, and the shared Google
        /// calendar that organizes the events created in it.
        public init?(address: String?, name: String?, type: EKParticipantType, isCurrentUser: Bool = false) {
            // Without an address nothing says two entries are one guest.
            let address = address?.lowercased() ?? UUID().uuidString
            guard type != .room, type != .resource, !address.hasSuffix("@group.calendar.google.com")
            else { return nil }
            self.address = address
            self.isCurrentUser = isCurrentUser
            people = type == .group ? 2 : 1
            title = name.flatMap { $0.isEmpty ? nil : $0.lowercased() }
            self.name = name.flatMap { type != .person || $0.isEmpty || $0.contains("@") ? nil : $0 }
        }
    }

    /// The other people invited to the matched events. Each calendar marks only its
    /// own address as the user, so one mark excludes that address from every copy.
    public static func matched(_ copies: [Event]) -> CalendarMatchedAttendees {
        let user = Set(copies.flatMap(\.guests).filter(\.isCurrentUser).map(\.address))
        let events = copies.map { copy in
            var others = copy
            others.guests.removeAll { user.contains($0.address) }
            return others
        }
        return CalendarMatchedAttendees(
            events: distinct(events), unnamedGuestCount: unnamedGuestCount(events.flatMap(\.guests)))
    }

    /// Counts a guest once across calendars, and not at all when any copy names them.
    private static func unnamedGuestCount(_ guests: [Guest]) -> Int {
        let named = Set(guests.filter { $0.name != nil }.map(\.address))
        let unnamed = guests.filter { !named.contains($0.address) }
        return Dictionary(unnamed.map { ($0.address, $0.people) }, uniquingKeysWith: max).values.reduce(0, +)
    }

    public struct Event: Sendable {
        let externalID: String?
        let start: Date
        let end: Date
        fileprivate var guests: [Guest]

        /// A calendar may leave the organizer out of the attendees.
        public init(externalID: String?, start: Date, end: Date, attendees: [Guest], organizer: Guest? = nil) {
            self.externalID = externalID
            self.start = start
            self.end = end
            let isListed = attendees.contains {
                $0.address == organizer?.address || ($0.title != nil && $0.title == organizer?.title)
            }
            guests = attendees + (isListed ? [] : [organizer].compactMap(\.self))
        }

        fileprivate var names: [String] {
            var seen = Set<String>()
            return guests.compactMap(\.name).filter { seen.insert($0.lowercased()).inserted }
        }

        private var people: Set<String> { Set(names.map { $0.lowercased() }) }

        fileprivate func isSameMeeting(as other: Event) -> Bool {
            if let externalID, !externalID.isEmpty, externalID == other.externalID { return true }
            return start == other.start && end == other.end && people == other.people
        }
    }

    /// Named attendees per distinct meeting, in calendar order.
    private static func distinct(_ events: [Event]) -> [[String]] {
        var kept: [Event] = []
        for event in events where !event.names.isEmpty {
            if let index = kept.firstIndex(where: event.isSameMeeting(as:)) {
                kept[index].guests += event.guests
            } else {
                kept.append(event)
            }
        }
        return kept.map(\.names)
    }
}
