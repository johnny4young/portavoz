import Foundation
import os
import PortavozCore

/// Per-channel, bounded handoff from real-time capture to optional live speech
/// consumers. The producer never suspends. When a model attaches after a cold
/// load it receives only the newest context, not an unbounded meeting backlog;
/// finalized audio remains the complete source of truth after Stop.
public final class BoundedLiveAudioFeeds: Sendable {
    public struct DropCounts: Equatable, Sendable {
        public var realAudio: Int
        public var padding: Int

        public init(realAudio: Int = 0, padding: Int = 0) {
            self.realAudio = realAudio
            self.padding = padding
        }
    }

    /// Sizes each channel for ~10.9 s of headroom (~2 MiB max PCM per channel):
    /// system process taps deliver 512-frame callbacks (~10.7 ms @ 48 kHz),
    /// while microphone taps deliver 4096-frame callbacks (~85.3 ms @ 48 kHz).
    public static func defaultCapacity(for channel: AudioChannel) -> Int {
        switch channel {
        case .system: 1_024
        case .microphone, .room: 128
        }
    }

    private let streams: [AudioChannel: AsyncStream<AudioChunk>]
    private let continuations: [AudioChannel: AsyncStream<AudioChunk>.Continuation]
    private let counts = OSAllocatedUnfairLock<[AudioChannel: DropCounts]>(initialState: [:])
    private let onRealAudioDropped: (@Sendable (AudioChannel) -> Void)?

    public init(
        channels: [AudioChannel],
        capacityForChannel: (AudioChannel) -> Int = BoundedLiveAudioFeeds.defaultCapacity(for:),
        onRealAudioDropped: (@Sendable (AudioChannel) -> Void)? = nil
    ) {
        var streams: [AudioChannel: AsyncStream<AudioChunk>] = [:]
        var continuations: [AudioChannel: AsyncStream<AudioChunk>.Continuation] = [:]
        for channel in Set(channels) {
            let capacity = capacityForChannel(channel)
            precondition(capacity > 0)
            let pair = AsyncStream.makeStream(
                of: AudioChunk.self,
                bufferingPolicy: .bufferingNewest(capacity))
            streams[channel] = pair.stream
            continuations[channel] = pair.continuation
        }
        self.streams = streams
        self.continuations = continuations
        self.onRealAudioDropped = onRealAudioDropped
    }

    public convenience init(
        channels: [AudioChannel],
        capacityPerChannel: Int,
        onRealAudioDropped: (@Sendable (AudioChannel) -> Void)? = nil
    ) {
        precondition(capacityPerChannel > 0)
        self.init(
            channels: channels,
            capacityForChannel: { _ in capacityPerChannel },
            onRealAudioDropped: onRealAudioDropped)
    }

    public func stream(for channel: AudioChannel) -> AsyncStream<AudioChunk>? {
        streams[channel]
    }

    public func yield(_ chunk: AudioChunk) {
        guard let continuation = continuations[chunk.channel] else { return }
        if case .dropped(let evicted) = continuation.yield(chunk) {
            if evicted.isPadding {
                counts.withLock { $0[chunk.channel, default: DropCounts()].padding += 1 }
            } else {
                counts.withLock { $0[chunk.channel, default: DropCounts()].realAudio += 1 }
                onRealAudioDropped?(chunk.channel)
            }
        }
    }

    public func dropCounts(for channel: AudioChannel) -> DropCounts {
        counts.withLock { $0[channel] ?? DropCounts() }
    }

    public var allDropCounts: [AudioChannel: DropCounts] {
        counts.withLock { $0 }
    }

    public func finish() {
        for continuation in continuations.values {
            continuation.finish()
        }
    }
}
