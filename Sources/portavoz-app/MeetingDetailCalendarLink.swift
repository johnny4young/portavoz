import ApplicationKit
import Foundation
import PortavozCore

/// Resolved device-local calendar link metadata for one open meeting.
struct MeetingDetailCalendarLinkInfo: Equatable, Sendable {
    let eventID: String?
    let title: String?
    let canLink: Bool

    static let unavailable = Self(eventID: nil, title: nil, canLink: false)
}

/// Result of an explicit user-initiated nearby calendar event lookup.
enum MeetingDetailNearbyCalendarResult: Equatable, Sendable {
    case loaded([UpcomingEvent])
    case accessDenied
}

/// UI state for linking, changing, or unlinking a meeting's calendar event.
struct MeetingDetailCalendarLinkState: Equatable {
    var linkedEventID: String?
    var linkedEventTitle: String?
    var canLink = false
    var nearbyEvents: [UpcomingEvent] = []
    var isLoadingNearby = false
    var isUpdating = false
    /// Monotonic token so a slower initial load cannot overwrite a newer user edit.
    private(set) var mutationGeneration = 0
    /// Monotonic token so overlapping nearby lookups cannot clear loading early or overwrite newer results.
    private(set) var nearbyLoadGeneration = 0

    var isLinked: Bool { linkedEventID != nil }

    mutating func receiveInitial(_ info: MeetingDetailCalendarLinkInfo, generation: Int) {
        guard generation == mutationGeneration else { return }
        linkedEventID = info.eventID
        linkedEventTitle = info.title
        canLink = info.canLink
    }

    mutating func beginNearbyLoad() -> Int {
        nearbyLoadGeneration += 1
        isLoadingNearby = true
        return nearbyLoadGeneration
    }

    mutating func finishNearbyLoad(
        _ result: MeetingDetailNearbyCalendarResult,
        generation: Int
    ) {
        guard generation == nearbyLoadGeneration else { return }
        isLoadingNearby = false
        switch result {
        case .accessDenied:
            canLink = false
            nearbyEvents = []
        case .loaded(let events):
            canLink = true
            nearbyEvents = events
            if let linkedEventID,
               linkedEventTitle == nil,
               let match = events.first(where: { $0.id == linkedEventID }) {
                linkedEventTitle = match.title
            }
        }
    }

    mutating func cancelNearbyLoad(generation: Int) {
        guard generation == nearbyLoadGeneration else { return }
        isLoadingNearby = false
    }

    mutating func didUpdate(to event: UpcomingEvent?) {
        mutationGeneration += 1
        linkedEventID = event?.id
        linkedEventTitle = event?.title
    }
}

extension MeetingDetailModel {
    /// Silently loads the current calendar link and occurrence title without prompting for TCC.
    func loadCalendarLink() async {
        guard !Task.isCancelled, let startedAt = state.readModel?.meeting.startedAt else { return }
        let generation = state.calendarLink.mutationGeneration
        let info = await client.meetingDetailCalendarLink(meetingID, around: startedAt)
        guard !Task.isCancelled else { return }
        mutateCalendarLink { $0.receiveInitial(info, generation: generation) }
    }

    /// Loads nearby calendar events around the meeting's start time on explicit user interaction.
    func loadNearbyCalendarEvents() async {
        guard let startedAt = state.readModel?.meeting.startedAt else { return }
        let generation = mutateCalendarLink { $0.beginNearbyLoad() }
        let result = await client.meetingDetailNearbyCalendarEvents(around: startedAt)
        guard !Task.isCancelled else {
            mutateCalendarLink { $0.cancelNearbyLoad(generation: generation) }
            return
        }
        mutateCalendarLink { $0.finishNearbyLoad(result, generation: generation) }
    }

    /// Persists a new calendar event link (or `nil` to unlink) and refreshes
    /// deterministic 1:1 speaker suggestions against the updated event.
    func updateCalendarLink(to event: UpcomingEvent?) async -> Effect? {
        guard mutateCalendarLink({ link in
            guard !link.isUpdating else { return false }
            link.isUpdating = true
            return true
        }) else { return nil }
        do {
            try await client.updateMeetingDetailCalendarLink(
                meetingID: meetingID,
                eventID: event?.id)
            mutateCalendarLink { link in
                link.didUpdate(to: event)
                link.isUpdating = false
            }
            recordLastActionError(nil)
            await refreshDeterministicNameSuggestionsAfterCalendarChange()
            return nil
        } catch {
            mutateCalendarLink { $0.isUpdating = false }
            let detail = UseCaseErrorMessages.describe(error)
            let message = event == nil
                ? L10n.format("Could not unlink the calendar event: %@", detail)
                : L10n.format("Could not link the calendar event: %@", detail)
            recordLastActionError(message)
            return .operationFailed(message)
        }
    }
}
