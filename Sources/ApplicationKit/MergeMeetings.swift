import AudioPlaybackKit
import Foundation
import PortavozCore
import StorageKit

public struct MergeMeetingsRequest: Equatable, Sendable {
    public let firstMeetingID: MeetingID
    public let secondMeetingID: MeetingID
    public let enqueueSummaryRegeneration: Bool

    public init(
        firstMeetingID: MeetingID,
        secondMeetingID: MeetingID,
        enqueueSummaryRegeneration: Bool = true
    ) {
        self.firstMeetingID = firstMeetingID
        self.secondMeetingID = secondMeetingID
        self.enqueueSummaryRegeneration = enqueueSummaryRegeneration
    }
}

public enum MergeMeetingsError: Error, Equatable, LocalizedError, Sendable {
    case identicalMeetings
    case overlappingMeetings
    case meetingNotFound(MeetingID)
    case sharedAudioDirectory
    case audioInUse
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
        case .unavailable(let reason):
            "Meetings cannot be merged right now: \(reason)"
        }
    }
}

public protocol MeetingMergeAudioRootResolving: Sendable {
    func currentAudioRoot() -> URL
}

public struct RecordingsLocationMergeAudioRoot: MeetingMergeAudioRootResolving {
    private let location: RecordingsLocation

    public init(location: RecordingsLocation = .shared) {
        self.location = location
    }

    public func currentAudioRoot() -> URL {
        location.currentRoot()
    }
}

public protocol MeetingMergeStore: Sendable {
    func liveMeeting(_ id: MeetingID) async throws -> Meeting?
    func mergeMeeting(_ request: MeetingMergeCommitRequest) async throws -> MeetingMergeResult
    @discardableResult
    func enqueueProcessingJobs(
        for meetingID: MeetingID,
        requests: [ProcessingJobRequest],
        at timestamp: Date
    ) async throws -> [ProcessingJob]
}

extension MeetingStore: MeetingMergeStore {}

/// Crash-safe meeting merge orchestrator: orders chronologically, reserves
/// playback leases on both directories, acquires directory locks in strict
/// lexicographic order, acquires `.audioMerge` exclusive storage access,
/// concatenates dual-channel audio with exact `delta` silence padding into a
/// fresh sibling `"Audio/<uuid>"` directory, commits atomically with fresh
/// CloudKit-safe UUIDs, and queues summary regeneration.
public struct MergeMeetings: ApplicationUseCase {
    private let store: any MeetingMergeStore
    private let resolver: any MeetingAudioChannelResolving
    private let audioRoot: any MeetingMergeAudioRootResolving
    private let reconciler: MeetingAudioReconciler?
    private let playbackLeases: MeetingAudioPlaybackLeaseRegistry
    private let directoryLock: MeetingAudioDirectoryLock
    private let storageMutex: RecordingStorageOperationMutex
    private let audioDirectoryHoldDuration: TimeInterval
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
        audioDirectoryHoldDuration: TimeInterval = 7 * 24 * 3_600,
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
        self.audioDirectoryHoldDuration = audioDirectoryHoldDuration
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
                    sourceDir: sourceDir,
                    enqueueSummaryRegeneration: request.enqueueSummaryRegeneration)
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
        sourceDir: String?,
        enqueueSummaryRegeneration: Bool
    ) async throws -> MeetingMergeResult {
        try await reconcileAudioDirectories([targetDir, sourceDir].compactMap { $0 })

        let targetChannels = try targetDir.map { try resolver.resolve(relativeAudioDirectory: $0) }
        let sourceChannels = try sourceDir.map { try resolver.resolve(relativeAudioDirectory: $0) }
        let earlierAudioDuration = targetChannels.flatMap {
            AudioChannelConcatenator.maxChannelDuration(microphone: $0.microphone, system: $0.system)
        }
        let offsetSeconds = MeetingMergeTimeline.offsetSeconds(
            earlierAudioDuration: earlierAudioDuration,
            earlierMetadataDuration: target.endedAt.map { $0.timeIntervalSince(target.startedAt) })

        let timestamp = now()
        let audio = try await concatenateAudioIfPresent(
            targetID: target.id,
            targetChannels: targetChannels,
            sourceChannels: sourceChannels,
            offsetSeconds: offsetSeconds,
            at: timestamp)

        return try await commitMergedMeeting(
            target: target,
            source: source,
            offsetSeconds: offsetSeconds,
            audio: audio,
            enqueueSummaryRegeneration: enqueueSummaryRegeneration,
            at: timestamp)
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
        targetChannels: MeetingAudioChannels?,
        sourceChannels: MeetingAudioChannels?,
        offsetSeconds: TimeInterval,
        at timestamp: Date
    ) async throws -> MergedAudioArtifact {
        let hasAnyAudio = (targetChannels?.files.isEmpty == false) || (sourceChannels?.files.isEmpty == false)
        guard hasAnyAudio else {
            return MergedAudioArtifact(relativeDirectory: nil, absoluteDirectory: nil, assets: [], duration: nil)
        }

        let relative = "Audio/\(UUID().uuidString)"
        let destination = audioRoot.currentAudioRoot().appendingPathComponent(relative, isDirectory: true)
        do {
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
            throw error
        }
    }

    private func commitMergedMeeting(
        target: Meeting,
        source: Meeting,
        offsetSeconds: TimeInterval,
        audio: MergedAudioArtifact,
        enqueueSummaryRegeneration: Bool,
        at timestamp: Date
    ) async throws -> MeetingMergeResult {
        do {
            let result = try await store.mergeMeeting(MeetingMergeCommitRequest(
                sourceID: source.id,
                targetID: target.id,
                offsetSeconds: offsetSeconds,
                mergedAudioDuration: audio.duration,
                newAudioDirectory: audio.relativeDirectory,
                audioAssets: audio.assets,
                expectedTargetRevision: target.transcriptRevision,
                expectedSourceRevision: source.transcriptRevision,
                audioDirectoryHoldDuration: audioDirectoryHoldDuration,
                timestamp: timestamp))
            if enqueueSummaryRegeneration {
                let fingerprint = "merge-summary:\(target.id.rawValue.uuidString):r\(result.newTranscriptRevision)"
                _ = try? await store.enqueueProcessingJobs(
                    for: target.id,
                    requests: [ProcessingJobRequest(kind: .summary, inputFingerprint: fingerprint)],
                    at: timestamp)
            }
            return result
        } catch {
            if let destination = audio.absoluteDirectory {
                AudioChannelConcatenator.discardDirectory(destination)
            }
            throw Self.mapCommitError(error)
        }
    }

    private static func mapCommitError(_ error: any Error) -> any Error {
        guard let storageError = error as? StorageError else { return error }
        switch storageError {
        case .meetingMergeUnavailable(let reason):
            return MergeMeetingsError.unavailable(reason)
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
            healthStatus: .healthy,
            createdAt: timestamp,
            updatedAt: timestamp)
    }
}
