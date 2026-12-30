import AudioPlaybackKit
import Foundation
import Observation
import PortavozCore
import StorageKit

/// Resolved audio assets for one meeting. The application workflow knows the
/// channel roles while the outer adapter decides where those files live.
public struct MeetingAudioChannels: Equatable, Sendable {
    public let system: URL?
    public let microphone: URL?

    public init(system: URL?, microphone: URL?) {
        self.system = system
        self.microphone = microphone
    }

    public var files: [URL] { [system, microphone].compactMap { $0 } }
    public var rawFiles: [URL] {
        files.filter { MeetingAudioLayout.losslessChannelExtensions.contains($0.pathExtension.lowercased()) }
    }
    public var containsRawAudio: Bool { !rawFiles.isEmpty }
}

/// Outer filesystem adapter used by playback, compression, and clip export.
public protocol MeetingAudioChannelResolving: Sendable {
    func resolve(relativeAudioDirectory: String) throws -> MeetingAudioChannels
    func resolveDirectory(relativeAudioDirectory: String) throws -> URL?
}

public extension MeetingAudioChannelResolving {
    func resolveDirectory(relativeAudioDirectory: String) throws -> URL? {
        nil
    }
}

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

    /// Follows the player's own changes, 5 fps while playing. Polling would
    /// wake an idle meeting; polling only while playing would miss a late failure.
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
                self?.observePlayer()
                self?.synchronize()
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

/// Capability-neutral waveform sample rendered by the app.
public struct MeetingWaveformBucket: Equatable, Sendable {
    public let amplitude: Float
    public let microphoneDominant: Bool

    public init(amplitude: Float, microphoneDominant: Bool) {
        self.amplitude = amplitude
        self.microphoneDominant = microphoneDominant
    }
}

public struct PrepareMeetingPlaybackRequest: Sendable {
    public let relativeAudioDirectory: String
    public let segments: [TranscriptSegment]
    public let waveformBucketCount: Int

    public init(
        relativeAudioDirectory: String,
        segments: [TranscriptSegment],
        waveformBucketCount: Int = MeetingWaveformDeliveryPolicy.defaultBucketCount
    ) {
        self.relativeAudioDirectory = relativeAudioDirectory
        self.segments = segments
        self.waveformBucketCount = waveformBucketCount
    }
}

/// Fixed presentation budget for a waveform snapshot. It limits derived UI
/// state only; generation still reads the complete finalized channel files.
public enum MeetingWaveformDeliveryPolicy {
    public static let defaultBucketCount = 600
    public static let maximumBucketCount = 2_000

    public static func admittedBucketCount(for requestedCount: Int) -> Int {
        min(maximumBucketCount, max(1, requestedCount))
    }
}

public struct PreparedMeetingPlayback: Sendable {
    public let session: MeetingPlaybackSession
    public let waveform: [MeetingWaveformBucket]
    public let canCompressAudio: Bool

    public init(
        session: MeetingPlaybackSession,
        waveform: [MeetingWaveformBucket],
        canCompressAudio: Bool
    ) {
        self.session = session
        self.waveform = waveform
        self.canCompressAudio = canCompressAudio
    }
}

/// Resolves channels, builds the synchronized player, derives the waveform,
/// and configures dead-time skipping and voice focus as one workflow.
public struct PrepareMeetingPlayback: ApplicationUseCase {
    private let resolver: any MeetingAudioChannelResolving
    private let compressionAdmission: any MeetingAudioCompressionChecking
    private let telemetry: ResourceWorkloadTelemetry

    public init(
        resolver: any MeetingAudioChannelResolving,
        compressionAdmission: any MeetingAudioCompressionChecking,
        telemetry: ResourceWorkloadTelemetry = .disabled
    ) {
        self.resolver = resolver
        self.compressionAdmission = compressionAdmission
        self.telemetry = telemetry
    }

    public func execute(
        _ request: PrepareMeetingPlaybackRequest
    ) async throws -> PreparedMeetingPlayback? {
        try Task.checkCancellation()
        let relative = request.relativeAudioDirectory.trimmingCharacters(
            in: .whitespacesAndNewlines)
        guard !relative.isEmpty else { return nil }
        let channels = try resolver.resolve(relativeAudioDirectory: relative)
        guard !channels.files.isEmpty else { return nil }
        // Failure to read mutation authority never hides healthy playback.
        let canCompress: Bool
        do {
            canCompress = try await compressionAdmission.canCompressMeetingAudio(relativeAudioDirectory: relative)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            canCompress = false
        }
        try Task.checkCancellation()
        let localVoiceRanges = PlaybackRanges.merge(
            request.segments
                .filter { $0.channel == .microphone && $0.endTime > $0.startTime }
                .map { $0.startTime...$0.endTime },
            margin: 0.12)
        guard let player = await MeetingPlayer.make(
            systemFile: channels.system,
            microphoneFile: channels.microphone,
            microphoneAudibleRanges: localVoiceRanges)
        else {
            return nil
        }

        do {
            let bucketCount = MeetingWaveformDeliveryPolicy.admittedBucketCount(
                for: request.waveformBucketCount)
            let capabilityBuckets = try await telemetry.measure(
                ResourceWorkloadDescriptor(
                    workloadClass: .userInitiated,
                    kind: .waveform,
                    operation: .execute)
            ) {
                try await Waveform.generateCancellable(
                    micFile: channels.microphone,
                    systemFile: channels.system,
                    buckets: bucketCount)
            }
            try Task.checkCancellation()
            let session = await Self.session(
                player: player, buckets: capabilityBuckets, segments: request.segments)
            return PreparedMeetingPlayback(
                session: session,
                waveform: capabilityBuckets.map {
                    MeetingWaveformBucket(
                        amplitude: $0.amplitude,
                        microphoneDominant: $0.micDominant)
                },
                canCompressAudio: channels.containsRawAudio && canCompress)
        } catch {
            await player.invalidate()
            throw error
        }
    }
}

extension PrepareMeetingPlayback {
    /// Transcript gaps define dead time; waveform silence stands in without one.
    @MainActor
    static func session(
        player: MeetingPlayer,
        buckets: [Waveform.Bucket],
        segments: [TranscriptSegment]
    ) -> MeetingPlaybackSession {
        let timeline = PlaybackTimeline(
            duration: player.duration,
            speech: segments.filter { $0.endTime > $0.startTime }.map { $0.startTime...$0.endTime })
        player.setSilentRanges(
            segments.isEmpty
                ? Waveform.silentRanges(buckets, duration: player.duration)
                : timeline.gaps)
        return MeetingPlaybackSession(player: player, timeline: timeline)
    }
}

public struct CompressMeetingAudioRequest: Sendable {
    public let relativeAudioDirectory: String
    public let workloadClass: ResourceWorkloadClass
    public let ignoringLeaseToken: MeetingAudioLeaseToken?

    public init(
        relativeAudioDirectory: String,
        workloadClass: ResourceWorkloadClass = .userInitiated,
        ignoringLeaseToken: MeetingAudioLeaseToken? = nil
    ) {
        self.relativeAudioDirectory = relativeAudioDirectory
        self.workloadClass = workloadClass
        self.ignoringLeaseToken = ignoringLeaseToken
    }
}

public struct MeetingAudioCompressionResult: Equatable, Sendable {
    public let bytesFreed: Int64
    public let didMutateStorage: Bool

    public init(bytesFreed: Int64, didMutateStorage: Bool? = nil) {
        self.bytesFreed = bytesFreed
        self.didMutateStorage = didMutateStorage ?? (bytesFreed > 0)
    }
}

/// Audio codec capability used by the application transaction. The concrete
/// adapter owns codec selection and filesystem publication details.
public protocol MeetingAudioCompressing: Sendable {
    func totalBytes(of files: [URL]) -> Int64
    func compress(_ sources: [URL]) async throws -> [URL]
    func compress(
        _ sources: [URL],
        beforePublish: AudioTranscoder.BeforePublishHook?,
        onPublished: AudioTranscoder.PublishedChannelsHook?
    ) async throws -> [URL]
    func removeAbandonedStagingFiles(in directory: URL)
    func needsReconciliation(in directory: URL, losslessExtensions: Set<String>) -> Bool
    func reconcileSettledDirectory(
        _ directory: URL,
        losslessExtensions: Set<String>,
        recordedDigests: [String: String]
    ) throws -> AudioTranscoder.DirectoryReconciliation?
    func losslessChannelFiles(
        in directory: URL,
        losslessExtensions: Set<String>
    ) -> [URL]
    func removeFiles(_ urls: [URL])
}

public extension MeetingAudioCompressing {
    func compress(
        _ sources: [URL],
        beforePublish: AudioTranscoder.BeforePublishHook?,
        onPublished: AudioTranscoder.PublishedChannelsHook?
    ) async throws -> [URL] {
        if let beforePublish {
            try await beforePublish()
        }
        return try await compress(sources)
    }

    func removeAbandonedStagingFiles(in directory: URL) {}

    func needsReconciliation(in directory: URL, losslessExtensions: Set<String>) -> Bool {
        true
    }

    func reconcileSettledDirectory(
        _ directory: URL,
        losslessExtensions: Set<String>,
        recordedDigests: [String: String]
    ) throws -> AudioTranscoder.DirectoryReconciliation? {
        nil
    }

    func losslessChannelFiles(
        in directory: URL,
        losslessExtensions: Set<String>
    ) -> [URL] {
        []
    }

    func removeFiles(_ urls: [URL]) {}
}

/// Compresses all raw channels as one failure-safe batch and reports actual
/// disk savings.
public struct CompressMeetingAudio: ApplicationUseCase {
    private let resolver: any MeetingAudioChannelResolving
    private let compressor: any MeetingAudioCompressing
    private let compressionAdmission: any MeetingAudioCompressionChecking
    private let assetStore: (any MeetingCompressedAudioAssetStoring)?
    private let lock: MeetingAudioDirectoryLock
    private let waitForFolderLock: Bool
    private let playbackLeases: MeetingAudioPlaybackLeaseRegistry?
    private let storageMutex: RecordingStorageOperationMutex?
    private let storageOperation: RecordingStorageOperationKind
    private let telemetry: ResourceWorkloadTelemetry

    public init(
        resolver: any MeetingAudioChannelResolving,
        compressor: any MeetingAudioCompressing,
        compressionAdmission: any MeetingAudioCompressionChecking,
        assetStore: (any MeetingCompressedAudioAssetStoring)? = nil,
        lock: MeetingAudioDirectoryLock = .shared,
        waitForFolderLock: Bool = true,
        playbackLeases: MeetingAudioPlaybackLeaseRegistry? = nil,
        storageMutex: RecordingStorageOperationMutex? = nil,
        storageOperation: RecordingStorageOperationKind = .meetingCompression,
        telemetry: ResourceWorkloadTelemetry = .disabled
    ) {
        self.resolver = resolver
        self.compressor = compressor
        self.compressionAdmission = compressionAdmission
        self.assetStore = assetStore
        self.lock = lock
        self.waitForFolderLock = waitForFolderLock
        self.playbackLeases = playbackLeases
        self.storageMutex = storageMutex
        self.storageOperation = storageOperation
        self.telemetry = telemetry
    }

    public func execute(
        _ request: CompressMeetingAudioRequest
    ) async throws -> MeetingAudioCompressionResult {
        try Task.checkCancellation()
        if playbackLeases?.isLeased(
            request.relativeAudioDirectory,
            ignoring: request.ignoringLeaseToken) == true {
            throw MeetingAudioCompressionError.inUse
        }
        let body: @Sendable () async throws -> MeetingAudioCompressionResult = {
            if playbackLeases?.isLeased(
                request.relativeAudioDirectory,
                ignoring: request.ignoringLeaseToken) == true {
                throw MeetingAudioCompressionError.inUse
            }
            // Folder lock first: waiting behind Refine must not hold the storage mutex.
            guard let storageMutex else { return try await compressLocked(request) }
            return try await storageMutex.withExclusiveAccess(storageOperation) {
                try await compressLocked(request)
            }
        }
        if waitForFolderLock {
            return try await lock.withLock(request.relativeAudioDirectory, body)
        }
        guard let result = try await lock.withLockIfAvailable(
            request.relativeAudioDirectory, body
        ) else {
            throw MeetingAudioCompressionError.inUse
        }
        return result
    }

    private func compressLocked(
        _ request: CompressMeetingAudioRequest
    ) async throws -> MeetingAudioCompressionResult {
        let initialChannels = try resolver.resolve(
            relativeAudioDirectory: request.relativeAudioDirectory)
        let directory = try resolver.resolveDirectory(
            relativeAudioDirectory: request.relativeAudioDirectory)
            ?? initialChannels.files.first?.deletingLastPathComponent()

        let allowed = try await compressionAdmission.canCompressMeetingAudio(
            relativeAudioDirectory: request.relativeAudioDirectory)
        try Task.checkCancellation()
        guard allowed else {
            if let directory {
                compressor.removeAbandonedStagingFiles(in: directory)
            }
            throw MeetingAudioCompressionError.unavailable
        }

        var beforeURLs = initialChannels.files
        if let directory {
            beforeURLs.append(contentsOf: compressor.losslessChannelFiles(
                in: directory,
                losslessExtensions: MeetingAudioLayout.losslessChannelExtensions))
        }
        let before = compressor.totalBytes(of: Self.uniqueFiles(beforeURLs))

        if let directory {
            try await MeetingAudioReconciler(compressor: compressor, assetStore: assetStore)
                .reconcile(directory, relativeAudioDirectory: request.relativeAudioDirectory)
        }

        let channels = try resolver.resolve(
            relativeAudioDirectory: request.relativeAudioDirectory)
        let raw = channels.rawFiles
        guard !raw.isEmpty else {
            let after = compressor.totalBytes(of: Self.uniqueFiles(channels.files))
            let freed = max(0, before - after)
            return MeetingAudioCompressionResult(bytesFreed: freed, didMutateStorage: freed > 0)
        }

        let replacements = try await compressRawChannels(
            raw,
            request: request)
        // The transcode has crossed its irreversible publication boundary.
        // Cancellation must not turn a successful compression into a visible
        // failure or prevent the route from rebuilding with canonical files.
        let afterURLs = Self.uniqueFiles(
            channels.files.filter { !raw.contains($0) }
                + replacements
                + raw)
        let after = compressor.totalBytes(of: afterURLs)
        return MeetingAudioCompressionResult(bytesFreed: max(0, before - after), didMutateStorage: true)
    }

    private func compressRawChannels(
        _ raw: [URL],
        request: CompressMeetingAudioRequest
    ) async throws -> [URL] {
        let admission = compressionAdmission
        let relativeDirectory = request.relativeAudioDirectory
        let store = assetStore
        let leases = playbackLeases
        let ignoringToken = request.ignoringLeaseToken
        return try await telemetry.measure(
            ResourceWorkloadDescriptor(
                workloadClass: request.workloadClass,
                kind: .mediaExport,
                operation: .execute)
        ) {
            try await compressor.compress(
                raw,
                beforePublish: {
                    if leases?.isLeased(relativeDirectory, ignoring: ignoringToken) == true {
                        throw MeetingAudioCompressionError.inUse
                    }
                    let stillAllowed = try await admission.canCompressMeetingAudio(
                        relativeAudioDirectory: relativeDirectory)
                    guard stillAllowed else { throw MeetingAudioCompressionError.unavailable }
                },
                onPublished: { published in
                    guard let store else { return }
                    let metadata = MeetingAudioReconciler.compressedMetadata(
                        from: published,
                        relativeAudioDirectory: relativeDirectory)
                    try await store.recordCompressedAudioAssets(
                        metadata,
                        forRelativeAudioDirectory: relativeDirectory,
                        at: Date())
                })
        }
    }

    private static func uniqueFiles(_ urls: [URL]) -> [URL] {
        var seen: Set<URL> = []
        return urls.filter { seen.insert($0.standardizedFileURL).inserted }
    }
}

/// Repairs an interrupted compression when a meeting's audio is opened, so
/// leftover lossless originals beside published `.m4a` files never depend on
/// the Compress button. A folder with nothing to heal, or busy with another
/// audio operation, is skipped without hashing or database writes.
public struct ReconcileMeetingAudio: ApplicationUseCase {
    private let resolver: any MeetingAudioChannelResolving
    private let compressor: any MeetingAudioCompressing
    private let compressionAdmission: any MeetingAudioCompressionChecking
    private let assetStore: (any MeetingCompressedAudioAssetStoring)?
    private let lock: MeetingAudioDirectoryLock
    private let storageMutex: RecordingStorageOperationMutex?

    public init(
        resolver: any MeetingAudioChannelResolving,
        compressor: any MeetingAudioCompressing,
        compressionAdmission: any MeetingAudioCompressionChecking,
        assetStore: (any MeetingCompressedAudioAssetStoring)?,
        lock: MeetingAudioDirectoryLock = .shared,
        storageMutex: RecordingStorageOperationMutex? = nil
    ) {
        self.resolver = resolver
        self.compressor = compressor
        self.compressionAdmission = compressionAdmission
        self.assetStore = assetStore
        self.lock = lock
        self.storageMutex = storageMutex
    }

    public func execute(_ relativeAudioDirectory: String) async throws {
        let relative = relativeAudioDirectory.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !relative.isEmpty,
              let directory = try resolver.resolveDirectory(relativeAudioDirectory: relative),
              compressor.needsReconciliation(
                in: directory, losslessExtensions: MeetingAudioLayout.losslessChannelExtensions)
        else { return }
        // Like a busy folder lock, a held storage mutex defers repair to a later open.
        if let storageMutex {
            guard storageMutex.tryAcquire(.reconciliation) else { return }
        }
        defer { storageMutex?.release(.reconciliation) }
        _ = try await lock.withLockIfAvailable(relative) {
            guard try await compressionAdmission.canCompressMeetingAudio(
                relativeAudioDirectory: relative)
            else {
                compressor.removeAbandonedStagingFiles(in: directory)
                return
            }
            try await MeetingAudioReconciler(compressor: compressor, assetStore: assetStore)
                .reconcile(directory, relativeAudioDirectory: relative)
        }
    }
}

/// Settled-folder repair shared by compression and the open-time pass.
/// Callers hold the folder lock and have checked compression admission.
struct MeetingAudioReconciler {
    let compressor: any MeetingAudioCompressing
    let assetStore: (any MeetingCompressedAudioAssetStoring)?

    func reconcile(_ directory: URL, relativeAudioDirectory: String) async throws {
        let recordedDigests = try await assetStore?.compressedAudioDigests(
            forRelativeAudioDirectory: relativeAudioDirectory) ?? [:]
        guard let reconciliation = try compressor.reconcileSettledDirectory(
            directory,
            losslessExtensions: MeetingAudioLayout.losslessChannelExtensions,
            recordedDigests: recordedDigests)
        else { return }
        if let assetStore {
            let metadata = Self.compressedMetadata(
                from: reconciliation.validCompressedChannels,
                relativeAudioDirectory: relativeAudioDirectory)
            if !metadata.isEmpty {
                try await assetStore.recordCompressedAudioAssets(
                    metadata,
                    forRelativeAudioDirectory: relativeAudioDirectory,
                    at: Date())
            }
            // A file that exists but cannot be read right now keeps its row.
            let presentPaths = Set(reconciliation.existingCompressedFiles.map {
                "\(relativeAudioDirectory)/\($0.lastPathComponent)"
            })
            _ = try await assetStore.tombstoneMissingCompressedAudioAssets(
                presentRelativePaths: presentPaths,
                forRelativeAudioDirectory: relativeAudioDirectory,
                at: Date())
        }
        compressor.removeFiles(reconciliation.rollForwardSourcesToRemove)
    }

    static func compressedMetadata(
        from published: [AudioTranscoder.ChannelFileInfo],
        relativeAudioDirectory: String
    ) -> [CompressedAudioAssetMetadata] {
        published.compactMap { info in
            let stem = info.url.deletingPathExtension().lastPathComponent
            guard let channel = AudioChannel(rawValue: stem) else { return nil }
            return CompressedAudioAssetMetadata(
                channel: channel,
                relativePath: "\(relativeAudioDirectory)/\(info.url.lastPathComponent)",
                sampleRate: info.sampleRate,
                channelCount: info.channelCount,
                durationSeconds: info.durationSeconds,
                byteCount: info.byteCount,
                sha256: info.sha256)
        }
    }
}

public struct ExportMeetingAudioClipRequest: Sendable {
    public let relativeAudioDirectory: String
    public let range: ClosedRange<TimeInterval>
    public let destination: URL
    public let segments: [TranscriptSegment]
    public let clearPlayback: Bool

    public init(
        relativeAudioDirectory: String,
        range: ClosedRange<TimeInterval>,
        destination: URL,
        segments: [TranscriptSegment] = [],
        clearPlayback: Bool = true
    ) {
        self.relativeAudioDirectory = relativeAudioDirectory
        self.range = range
        self.destination = destination
        self.segments = segments
        self.clearPlayback = clearPlayback
    }
}

/// Re-resolves current channels before export so a preceding compression can
/// never leave clip export pointing at stale raw files.
public struct ExportMeetingAudioClip: ApplicationUseCase {
    private let resolver: any MeetingAudioChannelResolving
    private let telemetry: ResourceWorkloadTelemetry

    public init(
        resolver: any MeetingAudioChannelResolving,
        telemetry: ResourceWorkloadTelemetry = .disabled
    ) {
        self.resolver = resolver
        self.telemetry = telemetry
    }

    public func execute(_ request: ExportMeetingAudioClipRequest) async throws {
        try Task.checkCancellation()
        let channels = try resolver.resolve(
            relativeAudioDirectory: request.relativeAudioDirectory)
        let localVoiceRanges = PlaybackRanges.merge(
            request.segments
                .filter { $0.channel == .microphone && $0.endTime > $0.startTime }
                .map { $0.startTime...$0.endTime },
            margin: 0.12)
        try await telemetry.measure(
            ResourceWorkloadDescriptor(
                workloadClass: .userInitiated,
                kind: .mediaExport,
                operation: .execute)
        ) {
            try await AudioClipExporter.export(
                systemFile: channels.system,
                microphoneFile: channels.microphone,
                microphoneAudibleRanges: localVoiceRanges,
                clearPlayback: request.clearPlayback,
                range: request.range,
                to: request.destination)
        }
    }
}
