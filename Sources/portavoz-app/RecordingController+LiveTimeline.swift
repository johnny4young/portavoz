import AppKit
import ApplicationKit
import Foundation
import PortavozCore

/// Coalesced mirror bookkeeping for the opt-in local MCP live window.
@MainActor
struct RecordingLiveWindowSyncState {
    var isEnabled = false
    var task: Task<Void, Never>?
    var clearTask: Task<Void, Never>?
    var isDirty = false
}

extension RecordingController {
    /// Formats the active recording's chronological confirmed turns and anchored
    /// notes/markers into clean Slack/Markdown-ready lines with real wall-clock
    /// timestamps (`HH:mm`). Pure read — never interrupts capture or alters
    /// live transcription cadence.
    func formattedLiveTimeline(
        markersOnly: Bool = false,
        timeZone: TimeZone = .current
    ) -> LiveTimelineSnapshot {
        LiveTimelineFormatter.format(
            meetingTitle: title,
            meetingStartedAt: startedAt,
            turns: liveTimelineTurns(),
            contextItems: contextItems,
            options: LiveTimelineOptions(
                markersOnly: markersOnly,
                timeZone: timeZone,
                includeTitleHeader: true))
    }

    /// Copies the live chronological timeline to the pasteboard. Returns `true`
    /// only when there is non-empty timeline content and the pasteboard write
    /// succeeded.
    @discardableResult
    func copyLiveTimelineToPasteboard(
        pasteboard: NSPasteboard = .general
    ) -> Bool {
        let snapshot = formattedLiveTimeline()
        guard !snapshot.text.isEmpty else { return false }
        return PasteboardCopy.copy(snapshot.text, to: pasteboard)
    }

    /// Projects confirmed live captions into `LiveTimelineTurn` values using
    /// live speaker hints when present and channel labels otherwise.
    func liveTimelineTurns() -> [LiveTimelineTurn] {
        captions.map { segment in
            let speaker = liveSpeakerLabels[segment.id]
                ?? (segment.channel == .microphone ? "Me" : "Them")
            return LiveTimelineTurn(
                id: segment.id,
                startTime: segment.startTime,
                speakerLabel: speaker,
                text: segment.text)
        }
    }

    func liveTimelineChannels() -> [UUID: AudioChannel] {
        Dictionary(
            captions.map { ($0.id, $0.channel) },
            uniquingKeysWith: { _, latest in latest })
    }

    /// Updates whether the active recording mirrors bounded confirmed captions
    /// to SQLite for opt-in local MCP reads.
    func setMCPLiveWindowEnabled(_ enabled: Bool) {
        let changed = liveWindowSync.isEnabled != enabled
        liveWindowSync.isEnabled = enabled
        if enabled {
            if phase == .recording {
                scheduleLiveWindowSyncIfNeeded(immediate: true)
            }
        } else {
            cancelLiveWindowSync(clearingStore: changed)
        }
    }

    /// Coalesces live caption mirror writes off the main actor on a calm
    /// cadence while recording and opted in. Never runs when opt-in is off.
    func scheduleLiveWindowSyncIfNeeded(immediate: Bool = false) {
        guard phase == .recording, liveWindowSync.isEnabled else { return }
        if !immediate, liveWindowSync.task != nil {
            liveWindowSync.isDirty = true
            return
        }
        liveWindowSync.task?.cancel()
        liveWindowSync.isDirty = false
        let delay: Duration = immediate ? .zero : .milliseconds(1_500)
        liveWindowSync.task = Task { @MainActor [weak self] in
            if delay > .zero {
                try? await Task.sleep(for: delay)
            }
            guard !Task.isCancelled, let self else { return }
            await self.flushLiveWindowSnapshot()
        }
    }

    func cancelLiveWindowSync(clearingStore: Bool) {
        let inFlight = liveWindowSync.task
        inFlight?.cancel()
        liveWindowSync.task = nil
        liveWindowSync.isDirty = false
        guard clearingStore, let manager = services?.mcpLiveWindow else { return }
        let targetID = meetingID
        let previousClear = liveWindowSync.clearTask
        // Serialize behind any in-flight sync so a cancelled write cannot
        // repopulate live captions after Stop or opt-out.
        liveWindowSync.clearTask = Task {
            await previousClear?.value
            await inFlight?.value
            try? await manager.clearCaptions(for: targetID)
        }
    }

    private func flushLiveWindowSnapshot() async {
        let pendingClear = liveWindowSync.clearTask
        if let pendingClear {
            liveWindowSync.clearTask = nil
            await pendingClear.value
        }
        guard !Task.isCancelled, phase == .recording, liveWindowSync.isEnabled,
              let manager = services?.mcpLiveWindow
        else {
            liveWindowSync.task = nil
            liveWindowSync.isDirty = false
            return
        }
        let targetID = meetingID
        let turns = liveTimelineTurns()
        let channels = liveTimelineChannels()
        try? await manager.syncCaptions(turns, channels: channels, for: targetID)
        guard !Task.isCancelled else { return }
        liveWindowSync.task = nil
        if liveWindowSync.isDirty, phase == .recording, liveWindowSync.isEnabled {
            liveWindowSync.isDirty = false
            scheduleLiveWindowSyncIfNeeded(immediate: false)
        }
    }
}
