import AppKit
import ApplicationKit
import Foundation
import IntegrationsKit
import PortavozCore

extension AppServices {
    func startFloatingRecordPrompts() {
        guard !usesTemporaryMeetingStore else { return }
        meetingReminder.start(services: self)
        activeCallNudge.start(services: self)
    }

    /// Reopens the main library window when it was closed and brings the app
    /// to the front so external routes (notifications, Spotlight, bundles)
    /// are visible immediately.
    func openMainWindowOrActivate() {
        if let openMainWindow = palette.openMainWindow {
            openMainWindow()
        }
        NSApp.activate(ignoringOtherApps: true)
    }

    /// Routes a floating prompt's Record click, reopening the library window
    /// when it was closed.
    func presentRecording(for event: UpcomingEvent?, startInHUD: Bool = false) {
        pendingRecordingStartInHUD = startInHUD
        pendingRoute = .recording(event)
        openMainWindowOrActivate()
    }

    /// Best-effort no-prompt lookup for an ongoing calendar event matching an
    /// active call detected passively via Core Audio.
    func matchingActiveCalendarEvent(at now: Date = Date()) async -> UpcomingEvent? {
        let events = await upcomingEventSource.upcomingEvents()
        return ActiveCallCalendarMatcher.matchingEvent(in: events, at: now)
    }

    func nextMeetingReminder(
        alreadyReminded: Set<String>
    ) async -> MeetingReminderNotice? {
        let lead = UserDefaults.standard.object(
            forKey: "meetingReminderMinutes") as? Int ?? 5
        return try? await ResolveMeetingReminder(
            meetings: AppUpcomingMeetingListing()
        ).execute(MeetingReminderRequest(
            now: Date(),
            leadMinutes: lead,
            alreadyReminded: alreadyReminded))
    }
}

private struct AppUpcomingMeetingListing: UpcomingMeetingListing {
    func upcomingMeetings() async throws -> [UpcomingEvent] {
        await Task.detached(priority: .utility) {
            CalendarAttendeeSource().upcomingEvents()
        }.value
    }
}
