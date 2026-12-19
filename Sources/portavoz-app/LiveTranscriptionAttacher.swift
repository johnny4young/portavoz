import ApplicationKit
import Foundation
import os
import PortavozCore
import TranscriptionKit

/// One pinned process runtime plus the composition-owned completion that ends
/// its residency lease. The bridge never knows which concrete model registry
/// backs the handle.
struct LiveTranscriptionRuntime: Sendable {
    let engine: any TranscriptionEngine
    /// The lane that was acquired; nil for fixture and benchmark engines.
    let lane: LiveSpeechSelection?
    private let completion: @MainActor @Sendable () -> Void

    init(
        engine: any TranscriptionEngine,
        lane: LiveSpeechSelection? = nil,
        completion: @escaping @MainActor @Sendable () -> Void
    ) {
        self.engine = engine
        self.lane = lane
        self.completion = completion
    }

    @MainActor
    func finish() {
        completion()
    }
}

/// Recording-scoped bridge that attaches live speech consumers immediately or
/// after the process-wide verified model load completes. Capture owns the
/// bounded producer separately, so this actor can never delay audio writes.
actor LiveTranscriptionAttacher {
    typealias Loader = @MainActor @Sendable () async throws -> LiveTranscriptionRuntime

    nonisolated let feeds: BoundedLiveAudioFeeds

    private let channels: [AudioChannel]
    private let hints: TranscriptionHints
    private let callbacks: StartRecordingLiveCallbacks
    private let telemetry: ResourceWorkloadTelemetry
    private var consumers: [Task<Void, Never>] = []
    private var attachmentTask: Task<Void, Never>?
    private var runtime: LiveTranscriptionRuntime?
    private var active = false
    private var requiresRecovery: Bool
    private let realAudioDropped = OSAllocatedUnfairLock<Bool>(initialState: false)

    init(
        channels: [AudioChannel],
        hints: TranscriptionHints,
        callbacks: StartRecordingLiveCallbacks,
        initialRuntime: LiveTranscriptionRuntime?,
        capacityPerChannel: Int? = nil,
        telemetry: ResourceWorkloadTelemetry = .disabled
    ) {
        self.channels = Array(Set(channels))
        self.hints = hints
        self.callbacks = callbacks
        self.telemetry = telemetry
        runtime = initialRuntime
        requiresRecovery = initialRuntime == nil
        let droppedFlag = realAudioDropped
        let onRealAudioDropped: @Sendable (AudioChannel) -> Void = { _ in
            droppedFlag.withLock { $0 = true }
        }
        if let capacityPerChannel {
            feeds = BoundedLiveAudioFeeds(
                channels: channels,
                capacityPerChannel: capacityPerChannel,
                onRealAudioDropped: onRealAudioDropped)
        } else {
            feeds = BoundedLiveAudioFeeds(
                channels: channels,
                onRealAudioDropped: onRealAudioDropped)
        }
    }

    func recordingDidStart(
        loader: @escaping Loader
    ) {
        active = true
        if let runtime {
            attach(runtime.engine)
            callbacks.liveTranscription(.available)
            return
        }

        callbacks.liveTranscription(.preparing)
        attachmentTask = Task { [weak self] in
            do {
                let runtime = try await loader()
                do {
                    try Task.checkCancellation()
                } catch {
                    await runtime.finish()
                    throw error
                }
                guard let self else {
                    await runtime.finish()
                    return
                }
                await self.attachLoaded(runtime)
            } catch is CancellationError {
                // Stop cancels this recording's waiter only. The shared model
                // task remains process-owned and can serve the next session;
                // a lease returned after cancellation is completed above.
            } catch {
                await self?.deferredAttachmentFailed()
            }
        }
    }

    func finish() async -> Bool {
        active = false
        attachmentTask?.cancel()
        attachmentTask = nil
        feeds.finish()
        let pending = consumers
        consumers = []
        for consumer in pending {
            await consumer.value
        }
        let runtime = runtime
        self.runtime = nil
        await runtime?.finish()
        return requiresRecovery || realAudioDropped.withLock { $0 }
    }

    private func attachLoaded(_ runtime: LiveTranscriptionRuntime) async {
        guard active else {
            await runtime.finish()
            return
        }
        attachmentTask = nil
        self.runtime = runtime
        attach(runtime.engine)
        callbacks.liveTranscription(.available)
    }

    private func deferredAttachmentFailed() {
        guard active else { return }
        attachmentTask = nil
        requiresRecovery = true
        callbacks.liveTranscription(.failed)
    }

    private func attach(_ transcriber: any TranscriptionEngine) {
        for channel in channels {
            guard let stream = feeds.stream(for: channel) else { continue }
            let remapper = OSAllocatedUnfairLock(initialState: LiveTimelineRemapper())
            // Pull-based so a slow engine leaves the backlog in the bounded feed,
            // where eviction and drop accounting apply.
            let observed = ObservedLiveFeed(stream, remapper: remapper)
            let segments = transcriber.transcribe(
                AsyncStream(unfolding: { await observed.next() }),
                hints: hints)
            let telemetry = telemetry
            consumers.append(Task { [weak self] in
                let span = telemetry.begin(ResourceWorkloadDescriptor(
                    workloadClass: .liveInteractive,
                    kind: .liveTranscription,
                    operation: .execute))
                do {
                    for try await segment in segments {
                        guard let self else {
                            telemetry.finish(span, outcome: .cancelled)
                            return
                        }
                        // The captured feed owns channel identity. Some OS
                        // recognizers label every result as microphone even
                        // when this consumer reads the system-audio feed.
                        let channelOwned = segment.channel == channel ? segment : TranscriptSegment(
                            id: segment.id, meetingID: segment.meetingID,
                            speakerID: segment.speakerID, channel: channel,
                            text: segment.text, rawText: segment.rawText, language: segment.language,
                            startTime: segment.startTime, endTime: segment.endTime,
                            confidence: segment.confidence, isFinal: segment.isFinal,
                            liveUpdateMode: segment.liveUpdateMode)
                        let admitted = remapper.withLock { $0.remap(channelOwned) }
                        await self.callbacks.caption(admitted)
                    }
                    telemetry.finish(span, outcome: .completed)
                } catch is CancellationError {
                    telemetry.finish(span, outcome: .cancelled)
                } catch {
                    telemetry.finish(span, outcome: .failed)
                    await self?.liveLaneFailed()
                }
            })
        }
    }

    /// Recording the failure and telling the user about it are separate
    /// concerns, and only the second one ends with the session.
    ///
    /// `finish()` clears `active` before draining the consumers, and the
    /// engine's final flush is exactly where a transcription failure is most
    /// likely. Gating `requiresRecovery` on `active` therefore dropped the one
    /// failure that matters most: Stop would see partial captions with no
    /// recovery flag, enqueue only diarization over them, and commit the
    /// meeting as complete with the tail of the conversation missing — while
    /// the finalized audio still contained it.
    private func liveLaneFailed() {
        requiresRecovery = true
        // The live caption UI is gone once the session ends; only this part
        // belongs to the active session.
        guard active else { return }
        callbacks.liveTranscription(.failed)
    }
}

/// Single-consumer pass-through that records file-time anchors as the engine pulls.
private final class ObservedLiveFeed: @unchecked Sendable {
    private var iterator: AsyncStream<AudioChunk>.Iterator
    private let remapper: OSAllocatedUnfairLock<LiveTimelineRemapper>

    init(_ stream: AsyncStream<AudioChunk>, remapper: OSAllocatedUnfairLock<LiveTimelineRemapper>) {
        iterator = stream.makeAsyncIterator()
        self.remapper = remapper
    }

    func next() async -> AudioChunk? {
        guard let chunk = await iterator.next() else { return nil }
        remapper.withLock { $0.observe(chunk) }
        return chunk
    }
}
