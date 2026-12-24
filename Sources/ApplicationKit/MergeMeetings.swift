import AudioPlaybackKit
import Foundation
import PortavozCore
import StorageKit

public struct MergeMeetingsRequest: Equatable, Sendable {
    public let firstMeetingID: MeetingID
    public let secondMeetingID: MeetingID

    public init(firstMeetingID: MeetingID, secondMeetingID: MeetingID) {
        self.firstMeetingID = firstMeetingID
        self.secondMeetingID = secondMeetingID
    }
}

public enum MergeMeetingsError: Error, Equatable, LocalizedError, Sendable {
    case identicalMeetings
    case overlappingMeetings
    case meetingNotFound(MeetingID)
    case sharedAudioDirectory
    case audioInUse
    /// A meeting has audio, but this Mac cannot read it right now.
    case audioUnavailable
    /// A meeting is, or may be, on another Mac too.
    case mayBeSynced
    /// This Mac never had a meeting's audio, which does not sync.
    case audioMayBeElsewhere
    /// An interrupted recording still has to be recovered.
    case captureUnfinished
    /// Audio of one meeting still has no transcript or voices.
    case transcriptUnfinished
    /// One meeting has lines but no audio, and the other has audio.
    case transcriptWithoutAudio
    case notEnoughSpace
    /// Reading or writing audio failed; both meetings keep their own files.
    case audioNotCombined
    case unavailable(String)

    public var errorDescription: String? {
        switch self {
        case .identicalMeetings:
            "Cannot merge a meeting with itself."
        case .overlappingMeetings:
            "Cannot merge two meetings that overlap in time."
        case .meetingNotFound:
            "One of the selected meetings no longer exists."
        case .sharedAudioDirectory:
            "Both meetings reference the same audio directory."
        case .audioInUse:
            "Meeting audio is currently in use. Stop playback or export and try again."
        case .audioUnavailable:
            "The audio of one of these meetings cannot be found. Reconnect the recordings folder and try again."
        case .mayBeSynced:
            "Meetings that sync or have synced with iCloud cannot be merged: changes on another Mac could be lost."
        case .audioMayBeElsewhere:
            "The audio of one of these meetings may be on another Mac. Merge them there."
        case .captureUnfinished:
            "One of these recordings is not fully saved yet. Recover it before merging."
        case .transcriptUnfinished:
            "One of these meetings still lacks its transcript or voices. Let it finish or retry it before merging."
        case .transcriptWithoutAudio:
            "The audio of one of these meetings was removed. Improving the merged meeting would erase that text."
        case .notEnoughSpace:
            "There is not enough free space to write the merged audio."
        case .audioNotCombined:
            "The audio could not be combined. Both meetings are unchanged."
        case .unavailable(let reason):
            "Meetings cannot be merged right now: \(reason)"
        }
    }
}

public protocol MeetingMergeAudioRootResolving: Sendable {
    /// Nil while the configured recordings folder is missing: its audio would
    /// look absent, and new files would land in the default folder.
    func availableAudioRoot() -> URL?
}

public struct RecordingsLocationMergeAudioRoot: MeetingMergeAudioRootResolving {
    private let location: RecordingsLocation

    public init(location: RecordingsLocation = .shared) {
        self.location = location
    }

    public func availableAudioRoot() -> URL? {
        location.unavailableConfiguredRoot() == nil ? location.currentRoot() : nil
    }
}

public protocol MeetingMergeStore: Sendable {
    func liveMeeting(_ id: MeetingID) async throws -> Meeting?
    func admitMeetingMerge(
        targetID: MeetingID, sourceID: MeetingID, syncExposure: MeetingSyncExposure
    ) async throws -> TimeInterval?
    func mergeMeeting(_ request: MeetingMergeCommitRequest) async throws -> MeetingMergeResult
}

extension MeetingStore: MeetingMergeStore {}

/// Crash-safe meeting merge orchestrator: orders chronologically, reserves
/// playback leases on both directories, acquires directory locks in strict
/// lexicographic order, acquires `.audioMerge` exclusive storage access,
/// concatenates dual-channel audio with exact `delta` silence padding into a
/// fresh sibling `"Audio/<uuid>"` directory, and commits atomically with fresh
/// CloudKit-safe UUIDs. The caller requeues the summary of the merged meeting.
public struct MergeMeetings: ApplicationUseCase {
    private let store: any MeetingMergeStore
    private let resolver: any MeetingAudioChannelResolving
    private let audioRoot: any MeetingMergeAudioRootResolving
    private let reconciler: MeetingAudioReconciler?
    private let playbackLeases: MeetingAudioPlaybackLeaseRegistry
    private let directoryLock: MeetingAudioDirectoryLock
    private let storageMutex: RecordingStorageOperationMutex
    private let syncExposure: @Sendable () async -> MeetingSyncExposure
    private let audioDirectoryHoldDuration: TimeInterval
    private let continuityNote: @Sendable (TimeInterval) -> String
    private let availableBytes: @Sendable (URL) -> UInt64?
    private let now: @Sendable () -> Date

    public init(
        store: any MeetingMergeStore,
        resolver: any MeetingAudioChannelResolving,
        audioRoot: any MeetingMergeAudioRootResolving = RecordingsLocationMergeAudioRoot(),
        compressor: (any MeetingAudioCompressing)? = nil,
        assetStore: (any MeetingCompressedAudioAssetStoring)? = nil,
        playbackLeases: MeetingAudioPlaybackLeaseRegistry,
        directoryLock: MeetingAudioDirectoryLock = .shared,
        storageMutex: RecordingStorageOperationMutex,
        syncExposure: @escaping @Sendable () async -> MeetingSyncExposure,
        audioDirectoryHoldDuration: TimeInterval = 7 * 24 * 3_600,
        continuityNote: @escaping @Sendable (TimeInterval) -> String = {
            "Session resumed after a gap of \(MeetingMergeTimeline.gapDescription($0))"
        },
        availableBytes: @escaping @Sendable (URL) -> UInt64? = {
            RecordingDiskSpacePolicy.availableBytesAtStart(for: $0)
        },
        now: @escaping @Sendable () -> Date = Date.init
    ) {
        self.store = store
        self.resolver = resolver
        self.audioRoot = audioRoot
        self.reconciler = compressor.map {
            MeetingAudioReconciler(compressor: $0, assetStore: assetStore)
        }
        self.playbackLeases = playbackLeases
        self.directoryLock = directoryLock
        self.storageMutex = storageMutex
        self.syncExposure = syncExposure
        self.audioDirectoryHoldDuration = audioDirectoryHoldDuration
        self.continuityNote = continuityNote
        self.availableBytes = availableBytes
        self.now = now
    }

    public func execute(_ request: MergeMeetingsRequest) async throws -> MeetingMergeResult {
        guard request.firstMeetingID != request.secondMeetingID else {
            throw MergeMeetingsError.identicalMeetings
        }
        guard let first = try await store.liveMeeting(request.firstMeetingID) else {
            throw MergeMeetingsError.meetingNotFound(request.firstMeetingID)
        }
        guard let second = try await store.liveMeeting(request.secondMeetingID) else {
            throw MergeMeetingsError.meetingNotFound(request.secondMeetingID)
        }
        guard let pair = MeetingMergeTimeline.canonicalPair(first, second) else {
            throw MergeMeetingsError.overlappingMeetings
        }

        let targetDir = Self.normalizedDirectory(pair.target.audioDirectory)
        let sourceDir = Self.normalizedDirectory(pair.source.audioDirectory)
        if let targetDir, let sourceDir, targetDir == sourceDir {
            throw MergeMeetingsError.sharedAudioDirectory
        }

        let directories = [targetDir, sourceDir].compactMap { $0 }.sorted()
        var reserved: [String] = []
        for dir in directories {
            guard playbackLeases.reserveForRemoval(dir) else {
                for already in reserved { playbackLeases.endRemoval(already) }
                throw MergeMeetingsError.audioInUse
            }
            reserved.append(dir)
        }
        defer {
            for dir in reserved { playbackLeases.endRemoval(dir) }
        }

        return try await acquireLocksInOrder(directories) {
            try await storageMutex.withExclusiveAccess(.audioMerge) {
                try await performLockedMerge(
                    target: pair.target,
                    source: pair.source,
                    targetDir: targetDir,
                    sourceDir: sourceDir)
            }
        }
    }

    private struct MergedAudioArtifact {
        let relativeDirectory: String?
        let absoluteDirectory: URL?
        let assets: [AudioAsset]
        let duration: TimeInterval?
    }

    private func performLockedMerge(
        target: Meeting,
        source: Meeting,
        targetDir: String?,
        sourceDir: String?
    ) async throws -> MeetingMergeResult {
        let transcriptEnd: TimeInterval?
        do {
            transcriptEnd = try await store.admitMeetingMerge(
                targetID: target.id, sourceID: source.id, syncExposure: await syncExposure())
        } catch {
            throw Self.mapStorageError(error)
        }
        let directories = [targetDir, sourceDir].compactMap { $0 }
        let root = audioRoot.availableAudioRoot()
        guard directories.isEmpty || root != nil else { throw MergeMeetingsError.audioUnavailable }
        try await reconcileAudioDirectories(directories)

        let targetChannels = try targetDir.map(requireChannels)
        let sourceChannels = try sourceDir.map(requireChannels)
        let earlierAudioDuration = targetChannels.flatMap {
            AudioChannelConcatenator.maxChannelDuration(microphone: $0.microphone, system: $0.system)
        }
        let offsetSeconds = MeetingMergeTimeline.offsetSeconds(
            earlierAudioDuration: earlierAudioDuration,
            earlierMetadataDuration: target.endedAt.map { $0.timeIntervalSince(target.startedAt) },
            earlierTranscriptEnd: transcriptEnd)

        let timestamp = now()
        let audio = try await concatenateAudioIfPresent(
            targetID: target.id,
            root: root,
            targetChannels: targetChannels,
            sourceChannels: sourceChannels,
            offsetSeconds: offsetSeconds,
            at: timestamp)

        return try await commitMergedMeeting(
            target: target,
            source: source,
            offsetSeconds: offsetSeconds,
            audio: audio,
            at: timestamp)
    }

    /// A folder with no readable channel is lost or offline audio, never a text-only meeting.
    private func requireChannels(_ directory: String) throws -> MeetingAudioChannels {
        let channels = try resolver.resolve(relativeAudioDirectory: directory)
        guard !channels.files.isEmpty else { throw MergeMeetingsError.audioUnavailable }
        return channels
    }

    private func reconcileAudioDirectories(_ directories: [String]) async throws {
        guard let reconciler else { return }
        for dir in directories {
            if let url = try resolver.resolveDirectory(relativeAudioDirectory: dir) {
                try await reconciler.reconcile(url, relativeAudioDirectory: dir)
            }
        }
    }

    private func concatenateAudioIfPresent(
        targetID: MeetingID,
        root: URL?,
        targetChannels: MeetingAudioChannels?,
        sourceChannels: MeetingAudioChannels?,
        offsetSeconds: TimeInterval,
        at timestamp: Date
    ) async throws -> MergedAudioArtifact {
        guard let root, targetChannels != nil || sourceChannels != nil else {
            return MergedAudioArtifact(relativeDirectory: nil, absoluteDirectory: nil, assets: [], duration: nil)
        }

        let relative = "Audio/\(UUID().uuidString)"
        let destination = root.appendingPathComponent(relative, isDirectory: true)
        do {
            let needed = try AudioChannelConcatenator.estimatedByteCount(
                earlier: targetChannels?.microphone, later: sourceChannels?.microphone, padEarlierTo: offsetSeconds)
                + AudioChannelConcatenator.estimatedByteCount(
                    earlier: targetChannels?.system, later: sourceChannels?.system, padEarlierTo: offsetSeconds)
            // The margin a recording asks for is left free: one may be running.
            if let available = availableBytes(root) {
                let (left, isShort) = available.subtractingReportingOverflow(UInt64(max(0, needed)))
                guard !isShort, !RecordingDiskSpacePolicy.isLowAtStart(availableBytes: left) else {
                    throw MergeMeetingsError.notEnoughSpace
                }
            }
            let micOutput = try await AudioChannelConcatenator.concatenateChannel(
                earlier: targetChannels?.microphone,
                later: sourceChannels?.microphone,
                padEarlierTo: offsetSeconds,
                outputDirectory: destination,
                channelName: "microphone")
            let sysOutput = try await AudioChannelConcatenator.concatenateChannel(
                earlier: targetChannels?.system,
                later: sourceChannels?.system,
                padEarlierTo: offsetSeconds,
                outputDirectory: destination,
                channelName: "system")
            var assets: [AudioAsset] = []
            if let micOutput {
                assets.append(Self.audioAsset(
                    meetingID: targetID, channel: .microphone, relativeDir: relative,
                    output: micOutput, at: timestamp))
            }
            if let sysOutput {
                assets.append(Self.audioAsset(
                    meetingID: targetID, channel: .system, relativeDir: relative,
                    output: sysOutput, at: timestamp))
            }
            let duration = [micOutput?.durationSeconds, sysOutput?.durationSeconds].compactMap { $0 }.max()
            return MergedAudioArtifact(
                relativeDirectory: relative, absoluteDirectory: destination, assets: assets, duration: duration)
        } catch {
            AudioChannelConcatenator.discardDirectory(destination)
            if error is CancellationError || error is MergeMeetingsError { throw error }
            throw DiskSpaceErrorClassifier.isOutOfSpace(error)
                ? MergeMeetingsError.notEnoughSpace
                : MergeMeetingsError.audioNotCombined
        }
    }

    private func commitMergedMeeting(
        target: Meeting,
        source: Meeting,
        offsetSeconds: TimeInterval,
        audio: MergedAudioArtifact,
        at timestamp: Date
    ) async throws -> MeetingMergeResult {
        do {
            let gap = max(0, source.startedAt.timeIntervalSince(target.sessionEnd))
            return try await store.mergeMeeting(MeetingMergeCommitRequest(
                sourceID: source.id,
                targetID: target.id,
                offsetSeconds: offsetSeconds,
                mergedAudioDuration: audio.duration,
                newAudioDirectory: audio.relativeDirectory,
                audioAssets: audio.assets,
                expectedTargetRevision: target.transcriptRevision,
                expectedSourceRevision: source.transcriptRevision,
                audioDirectoryHoldDuration: audioDirectoryHoldDuration,
                continuityNote: continuityNote(gap),
                // Read again: sync may have been turned on while the audio was joined.
                syncExposure: await syncExposure(),
                timestamp: timestamp))
        } catch {
            if let destination = audio.absoluteDirectory {
                AudioChannelConcatenator.discardDirectory(destination)
            }
            throw Self.mapStorageError(error)
        }
    }

    /// Storage reasons are English diagnostics; the app words these cases itself.
    public static func mapStorageError(_ error: any Error) -> any Error {
        guard let storageError = error as? StorageError else { return error }
        switch storageError {
        case .meetingMergeUnavailable(let reason):
            return MergeMeetingsError.unavailable(reason)
        case .meetingMergeSynced:
            return MergeMeetingsError.mayBeSynced
        case .meetingMergeAudioElsewhere:
            return MergeMeetingsError.audioMayBeElsewhere
        case .meetingMergeCaptureUnfinished:
            return MergeMeetingsError.captureUnfinished
        case .meetingMergeTranscriptUnfinished:
            return MergeMeetingsError.transcriptUnfinished
        case .meetingMergeTranscriptWithoutAudio:
            return MergeMeetingsError.transcriptWithoutAudio
        case .meetingMergeOverlap:
            return MergeMeetingsError.overlappingMeetings
        case .staleMergeRevision:
            return MergeMeetingsError.unavailable("meeting changed while merging")
        case .meetingNotFound(let missing):
            return MergeMeetingsError.meetingNotFound(missing)
        default:
            return error
        }
    }

    private func acquireLocksInOrder<T: Sendable>(
        _ sortedDirectories: [String],
        _ body: @Sendable () async throws -> T
    ) async throws -> T {
        switch sortedDirectories.count {
        case 0:
            return try await body()
        case 1:
            return try await directoryLock.withLock(sortedDirectories[0], body)
        default:
            return try await directoryLock.withLock(sortedDirectories[0]) {
                try await directoryLock.withLock(sortedDirectories[1], body)
            }
        }
    }

    private static func normalizedDirectory(_ directory: String?) -> String? {
        guard let trimmed = directory?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty
        else { return nil }
        return trimmed
    }

    private static func audioAsset(
        meetingID: MeetingID,
        channel: AudioChannel,
        relativeDir: String,
        output: ConcatenatedChannelOutput,
        at timestamp: Date
    ) -> AudioAsset {
        AudioAsset(
            meetingID: meetingID,
            channel: channel,
            role: .capture,
            relativePath: "\(relativeDir)/\(output.filename)",
            container: "caf",
            codec: "lpcm",
            sampleRate: output.sampleRate,
            channelCount: output.channelCount,
            durationSeconds: output.durationSeconds,
            byteCount: output.byteCount,
            sha256: output.sha256,
            healthStatus: output.isSilent ? .silent : .healthy,
            createdAt: timestamp,
            updatedAt: timestamp)
    }
}
