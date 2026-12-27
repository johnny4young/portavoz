import Foundation

/// A listening position worth keeping. `isHeard` marks an end reached by
/// listening (see `PlaybackCheckpointTracker.finishRun`); the player then
/// rests at the start.
public struct PlaybackCheckpoint: Equatable, Sendable {
    public let seconds: TimeInterval
    public let isHeard: Bool

    public init(seconds: TimeInterval, isHeard: Bool) {
        self.seconds = seconds
        self.isHeard = isHeard
    }
}

/// Decides when the playhead is worth saving: on pause, once a seek settles,
/// periodically while playing and on reaching the end. Nothing counts until
/// playback starts, so opening or navigating a meeting never records listening.
struct PlaybackCheckpointTracker {
    static let periodicInterval: TimeInterval = 10
    static let seekSettleInterval: TimeInterval = 1
    /// Unfocused listening that must run without a forward jump into the end.
    static let minimumHeardRun: TimeInterval = 60

    private(set) var hasPlayed = false
    private var wasPlaying = false
    private var lastCheckpointAt: TimeInterval = 0
    private var seekAt: TimeInterval?
    private var isFocused = false
    /// Where the current unfocused listening began; nil while a voice is focused.
    private var runStart: TimeInterval?

    var hasPendingSeekSettle: Bool { hasPlayed && seekAt != nil }

    mutating func didPlay(at now: TimeInterval, from position: TimeInterval) {
        if !hasPlayed { lastCheckpointAt = now }
        hasPlayed = true
        // Play from the end restarts at the top, which keeps the run like a jump back.
        if !isFocused { runStart = min(runStart ?? position, position) }
    }

    /// Jumping back keeps the run; jumping forward starts a new one.
    mutating func didSeek(at now: TimeInterval, from position: TimeInterval, to target: TimeInterval) {
        seekAt = now
        guard !isFocused else { return }
        if let start = runStart, target <= position {
            runStart = min(start, target)
        } else {
            runStart = target
        }
    }

    /// Resuming a saved position continues listening from an earlier sitting.
    mutating func didResume() {
        if !isFocused { runStart = 0 }
    }

    /// Audio reloaded under the same meeting keeps the replaced player's run.
    mutating func continueRun(from previous: PlaybackCheckpointTracker) {
        if !isFocused, !previous.isFocused { runStart = previous.runStart }
    }

    mutating func didChangeFocus(_ focused: Bool, at position: TimeInterval) {
        guard focused != isFocused else { return }
        isFocused = focused
        runStart = focused ? nil : position
    }

    /// Whether the end just reached counts as heard; the next run starts over.
    mutating func finishRun(duration: TimeInterval) -> Bool {
        defer { runStart = nil }
        guard !isFocused, let runStart else { return false }
        return duration - runStart >= min(Self.minimumHeardRun, duration / 2)
    }

    /// Whether the transport state observed at `now` should be saved.
    mutating func shouldCheckpoint(isPlaying: Bool, reachedEnd: Bool, at now: TimeInterval) -> Bool {
        defer { wasPlaying = isPlaying }
        guard hasPlayed else {
            seekAt = nil
            return false
        }
        let paused = wasPlaying && !isPlaying
        let settled = seekAt.map { now - $0 >= Self.seekSettleInterval } ?? false
        let due = isPlaying && now - lastCheckpointAt >= Self.periodicInterval
        guard reachedEnd || paused || settled || due else { return false }
        seekAt = nil
        lastCheckpointAt = now
        return true
    }
}
