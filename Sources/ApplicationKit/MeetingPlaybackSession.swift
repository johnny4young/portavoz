import AudioPlaybackKit
import Foundation
import Observation
import PortavozCore

/// Application-owned playback facade. Presentation observes transport state
/// and sends user intents without receiving AudioPlaybackKit objects.
@MainActor
@Observable
public final class MeetingPlaybackSession {
    private let player: MeetingPlayer
    private let uptime: () -> TimeInterval
    private var seekSettleTask: Task<Void, Never>?
    private var checkpoints = PlaybackCheckpointTracker()
    private var seenEndCount = 0
    private var lastCheckpoint: PlaybackCheckpoint?

    public private(set) var currentTime: TimeInterval
    public private(set) var duration: TimeInterval
    public private(set) var isPlaying: Bool
    public private(set) var hasPlaybackFailed: Bool
    public private(set) var clipRange: ClosedRange<TimeInterval>?

    public var skipSilence: Bool {
        didSet { player.skipSilence = skipSilence }
    }

    public var rate: Float {
        didSet { player.rate = rate }
    }

    /// Scrubber geometry with dead time drawn short.
    public let timeline: PlaybackTimeline
    /// The voice playback is limited to; nil plays everyone.
    public private(set) var voiceFocus: SpeakerID?

    public let canClearPlayback: Bool
    public var clearPlayback: Bool {
        didSet { player.clearPlayback = clearPlayback }
    }

    /// Receives each listening position worth keeping: on pause, a settled
    /// seek, every few seconds of playback, the end, and on close.
    public var onCheckpoint: (@MainActor (PlaybackCheckpoint) -> Void)?

    init(
        player: MeetingPlayer,
        timeline: PlaybackTimeline,
        uptime: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    ) {
        self.player = player
        self.timeline = timeline
        self.uptime = uptime
        currentTime = player.currentTime
        duration = player.duration
        isPlaying = player.isPlaying
        hasPlaybackFailed = player.hasPlaybackFailed
        clipRange = player.clipRange
        skipSilence = player.skipSilence
        rate = player.rate
        canClearPlayback = player.canClearPlayback
        clearPlayback = player.clearPlayback
        seenEndCount = player.playedToEndCount
        observePlayer()
    }

    public func play() {
        player.play()
        checkpoints.didPlay(at: uptime(), from: player.currentTime)
        synchronize()
    }

    public func pause() {
        player.pause()
        synchronize()
    }

    public func togglePlayPause() {
        let starts = !player.isPlaying
        player.togglePlayPause()
        if starts { checkpoints.didPlay(at: uptime(), from: player.currentTime) }
        synchronize()
    }

    public func seek(to seconds: TimeInterval) {
        let position = player.currentTime
        player.seek(to: seconds)
        checkpoints.didSeek(at: uptime(), from: position, to: player.currentTime)
        synchronize()
        if checkpoints.hasPlayed { synchronizeOnceSeekSettles() }
    }

    public func skip(by seconds: TimeInterval) {
        seek(to: player.currentTime + seconds)
    }

    /// Opens at a position saved by listening, which an end reached from
    /// there still counts as heard.
    public func resume(at seconds: TimeInterval) {
        checkpoints.didResume()
        player.seek(to: seconds)
        synchronize()
    }

    /// Opens where `previous`, the session over audio this one replaced,
    /// stood, keeping its listening run.
    public func resume(after previous: MeetingPlaybackSession) {
        checkpoints.continueRun(from: previous.checkpoints)
        player.seek(to: previous.currentTime)
        synchronize()
    }

    /// Plays only one speaker's turns, or everyone when `speaker` is nil.
    /// Callers pass turns from the current transcript: speaker identities are
    /// replaced while post-capture processing runs.
    public func focus(on speaker: SpeakerID?, turns: [ClosedRange<TimeInterval>] = []) {
        defer { checkpoints.didChangeFocus(voiceFocus != nil, at: player.currentTime) }
        let merged = PlaybackRanges.merge(turns.filter { !$0.isEmpty }, margin: 0.12)
        guard let speaker, !merged.isEmpty else {
            voiceFocus = nil
            player.playsFocusOnly = false
            return
        }
        voiceFocus = speaker
        player.setOutsideFocusRanges(
            PlaybackRanges.outsideFocus(turns: merged, deadTime: timeline.gaps, within: duration))
        player.playsFocusOnly = true
    }

    /// Plays only this speaker's turns, starting playback when paused; the
    /// same speaker again plays everyone.
    public func toggleFocus(on speaker: SpeakerID, turns: [ClosedRange<TimeInterval>]) {
        guard voiceFocus != speaker else { return focus(on: nil) }
        focus(on: speaker, turns: turns)
        if voiceFocus != nil, !isPlaying { play() }
    }

    public func markClipStart() {
        player.markClipStart()
        synchronize()
    }

    public func markClipEnd() {
        player.markClipEnd()
        synchronize()
    }

    public func clearClip() {
        player.clearClip()
        synchronize()
    }

    public func invalidate() {
        synchronize()  // an end reached since the last tick still counts as heard
        if checkpoints.hasPlayed {
            emit(PlaybackCheckpoint(seconds: player.currentTime, isHeard: false))
        }
        onCheckpoint = nil
        seekSettleTask?.cancel()
        seekSettleTask = nil
        player.invalidate()
        synchronize()
    }

    /// Observes an idle player, so nothing wakes until it changes, and samples
    /// a playing one on the wall clock: its own ticks count item time, which
    /// runs up to twice as fast.
    private func observePlayer() {
        withObservationTracking {
            _ = player.currentTime
            _ = player.duration
            _ = player.isPlaying
            _ = player.hasPlaybackFailed
            _ = player.clipRange
            _ = player.playedToEndCount
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                self?.synchronize()
                while self?.player.isPlaying == true {
                    try? await Task.sleep(for: .milliseconds(200))
                    self?.synchronize()
                }
                self?.observePlayer()
            }
        }
    }

    /// A paused player reports nothing more after a seek, so its checkpoint
    /// needs a wake of its own, on the clock `uptime` reads.
    private func synchronizeOnceSeekSettles() {
        seekSettleTask?.cancel()
        seekSettleTask = Task { [weak self] in
            try? await Task.sleep(
                for: .seconds(PlaybackCheckpointTracker.seekSettleInterval), clock: .suspending)
            guard !Task.isCancelled else { return }
            self?.synchronize()
        }
    }

    private func synchronize() {
        let nextTime = player.currentTime
        if currentTime != nextTime { currentTime = nextTime }
        let nextDuration = player.duration
        if duration != nextDuration { duration = nextDuration }
        let nextPlaying = player.isPlaying
        if isPlaying != nextPlaying { isPlaying = nextPlaying }
        let nextFailed = player.hasPlaybackFailed
        if hasPlaybackFailed != nextFailed { hasPlaybackFailed = nextFailed }
        let nextClipRange = player.clipRange
        if clipRange != nextClipRange { clipRange = nextClipRange }
        let reachedEnd = player.playedToEndCount != seenEndCount
        seenEndCount = player.playedToEndCount
        var isHeard = false
        if reachedEnd { isHeard = checkpoints.finishRun(duration: duration) }
        if checkpoints.shouldCheckpoint(isPlaying: isPlaying, reachedEnd: reachedEnd, at: uptime()) {
            emit(PlaybackCheckpoint(seconds: reachedEnd ? 0 : currentTime, isHeard: isHeard))
        }
    }

    private func emit(_ checkpoint: PlaybackCheckpoint) {
        guard checkpoint != lastCheckpoint else { return }
        lastCheckpoint = checkpoint
        onCheckpoint?(checkpoint)
    }
}
