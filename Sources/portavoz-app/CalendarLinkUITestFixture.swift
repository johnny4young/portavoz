import Foundation
import PortavozCore

/// Disposable launches with `-seed-calendar-link`: two deterministic nearby
/// calendar events with distinct attendees so UI tests verify link/change/unlink
/// and speaker candidate priority without touching EventKit or TCC.
enum CalendarLinkUITestFixture {
    static let argument = "-seed-calendar-link"

    static var isEnabled: Bool {
        ProcessInfo.processInfo.arguments.contains("-use-temp-store")
            && ProcessInfo.processInfo.arguments.contains(argument)
    }

    static func events(near date: Date) -> [UpcomingEvent] {
        [
            UpcomingEvent(
                id: "fixture-cal-sync",
                title: "Design sync with Elena",
                startDate: date,
                attendees: ["Elena Vargas"],
                endDate: date.addingTimeInterval(30 * 60)),
            UpcomingEvent(
                id: "fixture-cal-review",
                title: "Architecture review",
                startDate: date.addingTimeInterval(45 * 60),
                attendees: ["Carlos Mendez", "Sofia Ruiz"],
                endDate: date.addingTimeInterval(90 * 60))
        ]
    }
}
