import Foundation
import PortavozCore
import StorageKit

/// Narrow read port for the opt-in local MCP live recording window.
public protocol LiveMeetingWindowReading: Sendable {
    func activeMeetingLiveWindow() async throws -> ActiveMeetingLiveWindowRead
}

/// Narrow write/policy port owned by the macOS app for the opt-in local MCP
/// live recording window.
public protocol LiveMeetingWindowControlling: Sendable {
    func isMCPLiveWindowEnabled() async throws -> Bool
    func setMCPLiveWindowEnabled(_ enabled: Bool) async throws
    func syncLiveRecordingCaptions(
        _ turns: [LiveTimelineTurn],
        channels: [UUID: AudioChannel],
        for meetingID: MeetingID
    ) async throws
    func clearLiveRecordingCaptions(for meetingID: MeetingID?) async throws
}

extension MeetingStore: LiveMeetingWindowReading, LiveMeetingWindowControlling {
    public func setMCPLiveWindowEnabled(_ enabled: Bool) async throws {
        try await setMCPLiveWindowEnabled(enabled, at: Date())
    }

    public func syncLiveRecordingCaptions(
        _ turns: [LiveTimelineTurn],
        channels: [UUID: AudioChannel],
        for meetingID: MeetingID
    ) async throws {
        try await syncLiveRecordingCaptions(turns, channels: channels, for: meetingID, at: Date())
    }
}

/// Bounded active-recording snapshot returned when opt-in is enabled and a
/// recording is in progress.
public struct ActiveMeetingSnapshotPayload: Sendable, Equatable {
    public let meetingID: MeetingID
    public let windowMinutes: Int
    public let markersOnly: Bool
    public let timeline: LiveTimelineSnapshot

    public init(
        meetingID: MeetingID,
        windowMinutes: Int,
        markersOnly: Bool,
        timeline: LiveTimelineSnapshot
    ) {
        self.meetingID = meetingID
        self.windowMinutes = windowMinutes
        self.markersOnly = markersOnly
        self.timeline = timeline
    }
}

/// Closed application outcome for `get_active_meeting_snapshot`.
public enum ActiveMeetingSnapshotResult: Sendable, Equatable {
    case disabled
    case inactive
    case active(ActiveMeetingSnapshotPayload)
}

/// Shared application workflow for reading a bounded, read-only live window of
/// the currently active recording over local MCP.
public struct ReadActiveMeetingSnapshot: Sendable {
    private let reader: any LiveMeetingWindowReading
    private let now: @Sendable () -> Date
    private let timeZone: TimeZone
    private let maxEntries: Int
    private let maxCharacters: Int

    public init(
        reader: any LiveMeetingWindowReading,
        now: @escaping @Sendable () -> Date = { Date() },
        timeZone: TimeZone = .current,
        maxEntries: Int = LiveTimelineOptions.defaultMaxEntries,
        maxCharacters: Int = LiveTimelineOptions.defaultMaxCharacters
    ) {
        self.reader = reader
        self.now = now
        self.timeZone = timeZone
        self.maxEntries = maxEntries
        self.maxCharacters = maxCharacters
    }

    public static func local(
        store: MeetingStore,
        now: @escaping @Sendable () -> Date = { Date() },
        timeZone: TimeZone = .current
    ) -> Self {
        Self(reader: store, now: now, timeZone: timeZone)
    }

    /// Always fails closed to `.disabled` when no store reader is wired.
    public static func disabled() -> Self {
        Self(reader: DisabledLiveMeetingWindowReader())
    }

    public func execute(
        lastMinutes: Int? = nil,
        markersOnly: Bool = false
    ) async throws -> ActiveMeetingSnapshotResult {
        switch try await reader.activeMeetingLiveWindow() {
        case .disabled:
            return .disabled
        case .inactive:
            return .inactive
        case .active(let window):
            let clampedMinutes = LiveTimelineOptions.clampWindowMinutes(lastMinutes)
            let elapsed = max(0, now().timeIntervalSince(window.startedAt))
            let timeline = LiveTimelineFormatter.format(
                meetingTitle: nil,
                meetingStartedAt: window.startedAt,
                turns: window.turns,
                contextItems: window.contextItems,
                options: LiveTimelineOptions(
                    markersOnly: markersOnly,
                    lastMinutes: clampedMinutes,
                    referenceElapsed: elapsed,
                    maxEntries: maxEntries,
                    maxCharacters: maxCharacters,
                    timeZone: timeZone,
                    includeTitleHeader: false))
            return .active(ActiveMeetingSnapshotPayload(
                meetingID: window.meetingID,
                windowMinutes: clampedMinutes,
                markersOnly: markersOnly,
                timeline: timeline))
        }
    }
}

/// Application owner for toggling the device-local MCP live window opt-in and
/// keeping the ephemeral live caption mirror aligned with capture state.
public struct ManageMCPLiveWindow: Sendable {
    private let controller: any LiveMeetingWindowControlling

    public init(controller: any LiveMeetingWindowControlling) {
        self.controller = controller
    }

    public static func local(store: MeetingStore) -> Self {
        Self(controller: store)
    }

    public func isEnabled() async throws -> Bool {
        try await controller.isMCPLiveWindowEnabled()
    }

    public func setEnabled(_ enabled: Bool) async throws {
        try await controller.setMCPLiveWindowEnabled(enabled)
    }

    public func syncCaptions(
        _ turns: [LiveTimelineTurn],
        channels: [UUID: AudioChannel],
        for meetingID: MeetingID
    ) async throws {
        try await controller.syncLiveRecordingCaptions(turns, channels: channels, for: meetingID)
    }

    public func clearCaptions(for meetingID: MeetingID? = nil) async throws {
        try await controller.clearLiveRecordingCaptions(for: meetingID)
    }
}

private struct DisabledLiveMeetingWindowReader: LiveMeetingWindowReading {
    func activeMeetingLiveWindow() async throws -> ActiveMeetingLiveWindowRead {
        .disabled
    }
}
