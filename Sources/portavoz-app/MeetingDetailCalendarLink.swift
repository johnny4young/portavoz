import ApplicationKit
import Foundation
import PortavozCore

/// The calendar event an open meeting is linked to on this Mac.
struct MeetingDetailCalendarLink: Equatable, Sendable {
    var eventID: String?
    /// nil when the event is gone or the calendar cannot be read.
    var title: String?
    var canLink = false
}

struct MeetingDetailCalendarLinkState: Equatable {
    private(set) var link = MeetingDetailCalendarLink()
    /// nil while they load.
    private(set) var nearbyEvents: [UpcomingEvent]?
    var isUpdating = false
    /// Counts the user's edits, so a read that began before one is dropped.
    private(set) var edits = 0

    mutating func receive(_ link: MeetingDetailCalendarLink, readAt edits: Int) {
        guard edits == self.edits else { return }
        self.link = link
    }

    mutating func beginNearbyEvents() { nearbyEvents = nil }

    /// nil events mean the calendar may not be read.
    mutating func receiveNearbyEvents(_ events: [UpcomingEvent]?) {
        nearbyEvents = events ?? []
        link.canLink = events != nil
        if link.title == nil { link.title = events?.first { $0.id == link.eventID }?.title }
    }

    mutating func linked(to event: UpcomingEvent?) {
        edits += 1
        link.eventID = event?.id
        link.title = event?.title
    }
}

extension MeetingDetailModel {
    /// Never asks for calendar access. A read that fails or is cancelled keeps
    /// the link already shown.
    func loadCalendarLink() async {
        guard let startedAt = state.readModel?.meeting.startedAt else { return }
        let edits = state.calendarLink.edits
        guard let link = try? await client.meetingDetailCalendarLink(meetingID, near: startedAt) else { return }
        mutateCalendarLink { $0.receive(link, readAt: edits) }
    }

    /// Asks for calendar access when it was never decided.
    func loadNearbyCalendarEvents() async {
        guard let startedAt = state.readModel?.meeting.startedAt else { return }
        mutateCalendarLink { $0.beginNearbyEvents() }
        let events = await client.meetingDetailCalendarEvents(
            near: startedAt, linkedID: state.calendarLink.link.eventID)
        mutateCalendarLink { $0.receiveNearbyEvents(events) }
    }

    /// Links the meeting to `event`, or unlinks it with nil, and offers the
    /// names the new link gives. A name already applied keeps its own Undo.
    /// Picking the event already linked changes nothing.
    func linkCalendarEvent(_ event: UpcomingEvent?) async -> Effect? {
        guard !state.calendarLink.isUpdating, event?.id != state.calendarLink.link.eventID else { return nil }
        mutateCalendarLink { $0.isUpdating = true }
        defer { mutateCalendarLink { $0.isUpdating = false } }
        do {
            try await client.linkMeetingDetailCalendarEvent(event?.id, to: meetingID)
        } catch {
            let message = event == nil
                ? L10n.format("Could not unlink the calendar event: %@", UseCaseErrorMessages.describe(error))
                : L10n.format("Could not link the calendar event: %@", UseCaseErrorMessages.describe(error))
            recordLastActionError(message)
            return .operationFailed(message)
        }
        mutateCalendarLink { $0.linked(to: event) }
        mutateSpeakerNames { $0.proposals.calendarLinkChanged() }
        recordLastActionError(nil)
        await replaceCalendarNameSuggestions()
        return nil
    }
}
