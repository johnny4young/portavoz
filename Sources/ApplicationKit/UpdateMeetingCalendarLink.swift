import Foundation
import PortavozCore
import StorageKit

/// Narrow persistence boundary for reading and updating a meeting's local-only
/// calendar event link.
public protocol MeetingCalendarLinkStoring: Sendable {
    func calendarEventID(for meetingID: MeetingID) async throws -> String?
    @discardableResult
    func setCalendarEventID(_ eventID: String?, for meetingID: MeetingID) async throws -> Bool
}

extension MeetingStore: MeetingCalendarLinkStoring {}

public struct UpdateMeetingCalendarLinkRequest: Equatable, Sendable {
    public let meetingID: MeetingID
    /// Pass `nil` to unlink the meeting from its calendar event.
    public let eventID: String?

    public init(meetingID: MeetingID, eventID: String?) {
        self.meetingID = meetingID
        self.eventID = eventID
    }
}

public enum UpdateMeetingCalendarLinkError: Error, Equatable, LocalizedError, Sendable {
    case meetingNotFound
    case invalidEventID

    public var errorDescription: String? {
        switch self {
        case .meetingNotFound:
            "The meeting no longer exists."
        case .invalidEventID:
            "The selected calendar event identifier is invalid."
        }
    }
}

/// Persists a meeting's device-local calendar event identifier (link, change,
/// or unlink). Accepted transcripts remain immutable (D229); the database write
/// fires brief-cache invalidation (`v75`), while callers refresh calendar-backed
/// speaker candidates and name suggestions.
public struct UpdateMeetingCalendarLink: ApplicationUseCase {
    private let store: any MeetingCalendarLinkStoring

    public init(store: any MeetingCalendarLinkStoring) {
        self.store = store
    }

    public func execute(_ request: UpdateMeetingCalendarLinkRequest) async throws -> String? {
        do {
            let updated = try await store.setCalendarEventID(request.eventID, for: request.meetingID)
            guard updated else { throw UpdateMeetingCalendarLinkError.meetingNotFound }
            return request.eventID
        } catch StorageError.invalidCalendarEventID {
            throw UpdateMeetingCalendarLinkError.invalidEventID
        }
    }
}
