import AudioPlaybackKit
import Foundation
import PortavozCore
import StorageKit

/// Read port for settled meetings eligible for audio compression inspection.
public protocol AudioCompressionCandidateListing: Sendable {
    func audioCompressionCandidates() async throws -> [AudioCompressionCandidate]
}

extension MeetingStore: AudioCompressionCandidateListing {}

/// One lossless channel file discovered on disk during a footprint scan.
public struct ScannedLosslessChannel: Equatable, Sendable {
    public let channel: AudioChannel
    public let byteCount: Int64
    public let durationSeconds: TimeInterval?
    public let sampleRate: Double?
    public let channelCount: Int?

    public init(
        channel: AudioChannel,
        byteCount: Int64,
        durationSeconds: TimeInterval?,
        sampleRate: Double?,
        channelCount: Int?
    ) {
        self.channel = channel
        self.byteCount = byteCount
        self.durationSeconds = durationSeconds
        self.sampleRate = sampleRate
        self.channelCount = channelCount
    }
}

/// One settled candidate meeting that currently holds lossless files on disk.
public struct ScannedCompressibleCandidate: Equatable, Sendable {
    public let meetingID: MeetingID
    public let relativeAudioDirectory: String
    public let losslessChannels: [ScannedLosslessChannel]

    public init(
        meetingID: MeetingID,
        relativeAudioDirectory: String,
        losslessChannels: [ScannedLosslessChannel]
    ) {
        self.meetingID = meetingID
        self.relativeAudioDirectory = relativeAudioDirectory
        self.losslessChannels = losslessChannels
    }

    public var rawBytes: Int64 {
        losslessChannels.reduce(0) { $0 + max(0, $1.byteCount) }
    }
}

/// Raw filesystem observation produced by the outer storage scanner.
public struct RecordingStorageRawScan: Equatable, Sendable {
    public let totalAudioBytes: Int64
    public let unavailableCustomRootPath: String?
    public let compressibleCandidates: [ScannedCompressibleCandidate]

    public init(
        totalAudioBytes: Int64,
        unavailableCustomRootPath: String? = nil,
        compressibleCandidates: [ScannedCompressibleCandidate] = []
    ) {
        self.totalAudioBytes = totalAudioBytes
        self.unavailableCustomRootPath = unavailableCustomRootPath
        self.compressibleCandidates = compressibleCandidates
    }
}

/// Outer filesystem adapter that walks both recording roots while keeping
/// direct filesystem access out of `ApplicationKit`.
public protocol RecordingStorageFootprintScanning: Sendable {
    func scanAudioStorage(
        candidates: [AudioCompressionCandidate]
    ) async throws -> RecordingStorageRawScan

    func unavailableCustomRootPath() async -> String?
}

/// Summary of meeting audio on disk, estimated AAC compression savings, and
/// audited leftover audio directories past the safety grace window.
public struct RecordingStorageFootprint: Equatable, Sendable {
    public let totalAudioBytes: Int64
    public let compressibleMeetingCount: Int
    public let compressibleRawBytes: Int64
    public let estimatedReclaimableBytes: Int64
    public let unavailableCustomRootPath: String?
    public let compressibleDirectories: [String]
    public let orphanDirectories: Set<String>
    public let orphanBytes: Int64
    public let recentUncompressedMeetingCount: Int
    public let recentUncompressedRawBytes: Int64
    public let recentEstimatedReclaimableBytes: Int64
    public let recentUncompressedDirectories: [String]

    public var orphanDirectoryCount: Int { orphanDirectories.count }

    public var isCustomRootUnavailable: Bool {
        unavailableCustomRootPath != nil
    }

    public init(
        totalAudioBytes: Int64,
        compressibleMeetingCount: Int,
        compressibleRawBytes: Int64,
        estimatedReclaimableBytes: Int64,
        unavailableCustomRootPath: String? = nil,
        compressibleDirectories: [String] = [],
        orphanDirectories: Set<String> = [],
        orphanBytes: Int64 = 0,
        recentUncompressedMeetingCount: Int = 0,
        recentUncompressedRawBytes: Int64 = 0,
        recentEstimatedReclaimableBytes: Int64 = 0,
        recentUncompressedDirectories: [String] = []
    ) {
        self.totalAudioBytes = totalAudioBytes
        self.compressibleMeetingCount = compressibleMeetingCount
        self.compressibleRawBytes = compressibleRawBytes
        self.estimatedReclaimableBytes = estimatedReclaimableBytes
        self.unavailableCustomRootPath = unavailableCustomRootPath
        self.compressibleDirectories = compressibleDirectories
        self.orphanDirectories = orphanDirectories
        self.orphanBytes = orphanBytes
        self.recentUncompressedMeetingCount = recentUncompressedMeetingCount
        self.recentUncompressedRawBytes = recentUncompressedRawBytes
        self.recentEstimatedReclaimableBytes = recentEstimatedReclaimableBytes
        self.recentUncompressedDirectories = recentUncompressedDirectories
    }
}

/// Computes total audio bytes on disk and duration-based AAC savings using
/// `AudioTranscoder.admittedBitrate` as the single source of truth.
public struct InspectRecordingStorageFootprint: ApplicationUseCase {
    public static let minimumSafetyAgeSeconds: TimeInterval =
        AudioAutoCompressionSetting.after7Days.minimumAgeSeconds ?? 7 * 86_400

    private let candidates: any AudioCompressionCandidateListing
    private let scanner: any RecordingStorageFootprintScanning
    private let referencedDirectories: (any AudioReferencedDirectoryListing)?
    private let orphanFiles: (any OrphanAudioFiles)?
    private let now: @Sendable () -> Date
    private let compressionNow: @Sendable () -> Date

    public init(
        candidates: any AudioCompressionCandidateListing,
        scanner: any RecordingStorageFootprintScanning,
        referencedDirectories: (any AudioReferencedDirectoryListing)? = nil,
        orphanFiles: (any OrphanAudioFiles)? = nil,
        now: @escaping @Sendable () -> Date = Date.init,
        compressionNow: @escaping @Sendable () -> Date = Date.init
    ) {
        self.candidates = candidates
        self.scanner = scanner
        self.referencedDirectories = referencedDirectories
        self.orphanFiles = orphanFiles
        self.now = now
        self.compressionNow = compressionNow
    }

    public func execute(_ request: Void = ()) async throws -> RecordingStorageFootprint {
        try Task.checkCancellation()
        let settled = try await candidates.audioCompressionCandidates()
        try Task.checkCancellation()
        let raw = try await scanner.scanAudioStorage(candidates: settled)

        let anchorByMeetingID = Dictionary(
            settled.map { ($0.meetingID, $0.settledAnchorDate) },
            uniquingKeysWith: { max($0, $1) })
        let cutoff = compressionNow().addingTimeInterval(-Self.minimumSafetyAgeSeconds)

        var compressibleDirectories: [String] = []
        var totalRawBytes: Int64 = 0
        var totalEstimatedCompressedBytes: Int64 = 0
        var recentDirectories: [String] = []
        var recentRawBytes: Int64 = 0
        var recentEstimatedCompressedBytes: Int64 = 0

        for candidate in raw.compressibleCandidates where !candidate.losslessChannels.isEmpty {
            let candidateRaw = candidate.rawBytes
            guard candidateRaw > 0 else { continue }
            let candidateCompressed = candidate.losslessChannels.reduce(Int64(0)) {
                $0 + Self.estimatedCompressedBytes(for: $1)
            }
            if let anchor = anchorByMeetingID[candidate.meetingID], anchor <= cutoff {
                compressibleDirectories.append(candidate.relativeAudioDirectory)
                totalRawBytes += candidateRaw
                totalEstimatedCompressedBytes += candidateCompressed
            } else {
                // Missing anchors fail closed into the recent safety bucket.
                recentDirectories.append(candidate.relativeAudioDirectory)
                recentRawBytes += candidateRaw
                recentEstimatedCompressedBytes += candidateCompressed
            }
        }

        var orphanAudit = OrphanAudioAudit()
        if raw.unavailableCustomRootPath == nil,
           let referencedDirectories,
           let orphanFiles {
            try Task.checkCancellation()
            let referenced = try await referencedDirectories.referencedAudioDirectories()
            try Task.checkCancellation()
            orphanAudit = try await orphanFiles.auditOrphanAudioDirectories(
                referencedDirectories: referenced,
                now: now(),
                graceInterval: RecordingsLocation.defaultOrphanGraceInterval)
        }

        return RecordingStorageFootprint(
            totalAudioBytes: max(0, raw.totalAudioBytes),
            compressibleMeetingCount: compressibleDirectories.count,
            compressibleRawBytes: totalRawBytes,
            estimatedReclaimableBytes: max(0, totalRawBytes - totalEstimatedCompressedBytes),
            unavailableCustomRootPath: raw.unavailableCustomRootPath,
            compressibleDirectories: compressibleDirectories,
            orphanDirectories: Set(orphanAudit.orphans.map(\.relativePath)),
            orphanBytes: orphanAudit.totalOrphanBytes,
            recentUncompressedMeetingCount: recentDirectories.count,
            recentUncompressedRawBytes: recentRawBytes,
            recentEstimatedReclaimableBytes: max(0, recentRawBytes - recentEstimatedCompressedBytes),
            recentUncompressedDirectories: recentDirectories)
    }

    public static func estimatedCompressedBytes(for channel: ScannedLosslessChannel) -> Int64 {
        let rawBytes = max(0, channel.byteCount)
        guard rawBytes > 0 else { return 0 }
        guard let duration = channel.durationSeconds, duration.isFinite, duration > 0 else {
            return min(rawBytes, Int64((Double(rawBytes) * 0.12).rounded()))
        }
        let sampleRate = channel.sampleRate ?? AudioTranscoder.maximumAACSampleRate
        let channels = min(max(channel.channelCount ?? 1, 1), 2)
        let bitrate = AudioTranscoder.admittedBitrate(sampleRate: sampleRate, channelCount: channels)
            ?? (channels == 1 ? AudioTranscoder.monoTargetBitrate : AudioTranscoder.stereoTargetBitrate)
        let estimated = Int64((duration * Double(bitrate) / 8.0).rounded())
        return min(rawBytes, max(0, estimated))
    }
}

public struct AudioBatchCompressionProgress: Equatable, Sendable {
    public let completed: Int
    public let total: Int
    public let compressedCount: Int
    public let bytesFreed: Int64

    public init(completed: Int, total: Int, compressedCount: Int, bytesFreed: Int64) {
        self.completed = completed
        self.total = total
        self.compressedCount = compressedCount
        self.bytesFreed = bytesFreed
    }
}

public struct AudioBatchCompressionResult: Equatable, Sendable {
    public let compressedCount: Int
    public let skippedCount: Int
    public let failedCount: Int
    public let totalCandidates: Int
    public let bytesFreed: Int64
    public let wasCancelled: Bool
    public let stoppedForRecording: Bool

    public init(
        compressedCount: Int,
        skippedCount: Int,
        failedCount: Int,
        totalCandidates: Int,
        bytesFreed: Int64,
        wasCancelled: Bool,
        stoppedForRecording: Bool
    ) {
        self.compressedCount = compressedCount
        self.skippedCount = skippedCount
        self.failedCount = failedCount
        self.totalCandidates = totalCandidates
        self.bytesFreed = bytesFreed
        self.wasCancelled = wasCancelled
        self.stoppedForRecording = stoppedForRecording
    }
}

public enum CompressMeetingLibraryBatchError: Error, Equatable, LocalizedError, Sendable {
    case customRootUnavailable(String)
    case recordingInProgress

    public var errorDescription: String? {
        switch self {
        case .customRootUnavailable(let path):
            "Reconnect your custom recordings folder (\(path)) before compressing recordings."
        case .recordingInProgress:
            "Finish the current recording before compressing recordings."
        }
    }
}

public struct CompressMeetingLibraryBatchRequest: Sendable {
    public let directories: [String]?
    public let includeRecent: Bool
    public let now: Date
    public let workloadClass: ResourceWorkloadClass
    public let progress: (@Sendable (AudioBatchCompressionProgress) async -> Void)?

    public init(
        directories: [String]? = nil,
        includeRecent: Bool = false,
        now: Date = Date(),
        workloadClass: ResourceWorkloadClass = .userInitiated,
        progress: (@Sendable (AudioBatchCompressionProgress) async -> Void)? = nil
    ) {
        self.directories = directories
        self.includeRecent = includeRecent
        self.now = now
        self.workloadClass = workloadClass
        self.progress = progress
    }
}

/// Compresses settled lossless meetings sequentially with cancellation,
/// capture-busy checks, shared storage mutex exclusion, and playback lease skips.
public struct CompressMeetingLibraryBatch: ApplicationUseCase {
    private let candidates: any AudioCompressionCandidateListing
    private let scanner: any RecordingStorageFootprintScanning
    private let resolver: any MeetingAudioChannelResolving
    private let compressor: any MeetingAudioCompressing
    private let compressionAdmission: any MeetingAudioBatchCompressionChecking & MeetingAudioAutoCompressionChecking
    private let assetStore: (any MeetingCompressedAudioAssetStoring)?
    private let activity: (any RecordingStorageActivity)?
    private let directoryLock: MeetingAudioDirectoryLock
    private let playbackLeases: MeetingAudioPlaybackLeaseRegistry
    private let storageMutex: RecordingStorageOperationMutex
    private let telemetry: ResourceWorkloadTelemetry

    public init(
        candidates: any AudioCompressionCandidateListing,
        scanner: any RecordingStorageFootprintScanning,
        resolver: any MeetingAudioChannelResolving,
        compressor: any MeetingAudioCompressing,
        compressionAdmission: any MeetingAudioBatchCompressionChecking & MeetingAudioAutoCompressionChecking,
        assetStore: (any MeetingCompressedAudioAssetStoring)? = nil,
        activity: (any RecordingStorageActivity)? = nil,
        directoryLock: MeetingAudioDirectoryLock = .shared,
        playbackLeases: MeetingAudioPlaybackLeaseRegistry,
        storageMutex: RecordingStorageOperationMutex,
        telemetry: ResourceWorkloadTelemetry = .disabled
    ) {
        self.candidates = candidates
        self.scanner = scanner
        self.resolver = resolver
        self.compressor = compressor
        self.compressionAdmission = compressionAdmission
        self.assetStore = assetStore
        self.activity = activity
        self.directoryLock = directoryLock
        self.playbackLeases = playbackLeases
        self.storageMutex = storageMutex
        self.telemetry = telemetry
    }

    public func execute(
        _ request: CompressMeetingLibraryBatchRequest = .init()
    ) async throws -> AudioBatchCompressionResult {
        if let unavailable = await scanner.unavailableCustomRootPath() {
            throw CompressMeetingLibraryBatchError.customRootUnavailable(unavailable)
        }
        if await activity?.recordingStorageIsBusy() == true {
            throw CompressMeetingLibraryBatchError.recordingInProgress
        }
        return try await storageMutex.withExclusiveAccess(.batchCompression) {
            let targets = try await resolvedDirectories(for: request)
            await request.progress?(AudioBatchCompressionProgress(
                completed: 0, total: targets.count, compressedCount: 0, bytesFreed: 0))
            return await processTargets(targets, request: request)
        }
    }

    private func resolvedDirectories(
        for request: CompressMeetingLibraryBatchRequest
    ) async throws -> [String] {
        if let explicit = request.directories { return explicit }
        let footprint = try await InspectRecordingStorageFootprint(
            candidates: candidates,
            scanner: scanner,
            compressionNow: { request.now }).execute(())
        if let unavailable = footprint.unavailableCustomRootPath {
            throw CompressMeetingLibraryBatchError.customRootUnavailable(unavailable)
        }
        return request.includeRecent
            ? footprint.compressibleDirectories + footprint.recentUncompressedDirectories
            : footprint.compressibleDirectories
    }

    private func processTargets(
        _ targets: [String],
        request: CompressMeetingLibraryBatchRequest
    ) async -> AudioBatchCompressionResult {
        let admission: any MeetingAudioCompressionChecking = request.includeRecent
            ? BatchCompressionAdmission(base: compressionAdmission)
            : AgedBatchCompressionAdmission(
                base: compressionAdmission,
                cutoff: request.now.addingTimeInterval(
                    -InspectRecordingStorageFootprint.minimumSafetyAgeSeconds))
        let single = CompressMeetingAudio(
            resolver: resolver,
            compressor: compressor,
            compressionAdmission: admission,
            assetStore: assetStore,
            lock: directoryLock,
            waitForFolderLock: false,
            playbackLeases: playbackLeases,
            // The batch already holds the storage mutex for every meeting.
            storageMutex: nil,
            telemetry: telemetry)

        var state = BatchLoopState(total: targets.count)
        for directory in targets {
            if Task.isCancelled {
                state.wasCancelled = true
                break
            }
            if await activity?.recordingStorageIsBusy() == true {
                state.stoppedForRecording = true
                break
            }
            await compressOne(
                directory,
                using: single,
                workloadClass: request.workloadClass,
                state: &state)
            if state.wasCancelled { break }
            await request.progress?(state.progress)
        }
        return state.result
    }

    private func compressOne(
        _ directory: String,
        using single: CompressMeetingAudio,
        workloadClass: ResourceWorkloadClass,
        state: inout BatchLoopState
    ) async {
        if playbackLeases.isLeased(directory) {
            state.skippedCount += 1
            state.completed += 1
            return
        }
        do {
            let outcome = try await single.execute(CompressMeetingAudioRequest(
                relativeAudioDirectory: directory,
                workloadClass: workloadClass))
            if outcome.didMutateStorage {
                state.compressedCount += 1
                state.bytesFreed += outcome.bytesFreed
            } else {
                state.skippedCount += 1
            }
        } catch is CancellationError {
            state.wasCancelled = true
            return
        } catch MeetingAudioCompressionError.inUse, MeetingAudioCompressionError.unavailable {
            state.skippedCount += 1
        } catch {
            state.failedCount += 1
        }
        state.completed += 1
    }
}

/// Re-checks each meeting with the batch rule, so one that needs attention
/// after listing is skipped instead of compressed.
struct BatchCompressionAdmission: MeetingAudioCompressionChecking {
    let base: any MeetingAudioBatchCompressionChecking

    func canCompressMeetingAudio(relativeAudioDirectory: String) async throws -> Bool {
        try await base.canBatchCompressMeetingAudio(relativeAudioDirectory: relativeAudioDirectory)
    }
}

/// Enforces the same `ready`-only and settled-age check as automatic compression.
struct AgedBatchCompressionAdmission: MeetingAudioCompressionChecking {
    let base: any MeetingAudioAutoCompressionChecking
    let cutoff: Date

    func canCompressMeetingAudio(relativeAudioDirectory: String) async throws -> Bool {
        try await base.canAutoCompressMeetingAudio(
            relativeAudioDirectory: relativeAudioDirectory,
            olderThan: cutoff)
    }
}

private struct BatchLoopState {
    let total: Int
    var completed = 0
    var compressedCount = 0
    var skippedCount = 0
    var failedCount = 0
    var bytesFreed: Int64 = 0
    var wasCancelled = false
    var stoppedForRecording = false

    var progress: AudioBatchCompressionProgress {
        AudioBatchCompressionProgress(
            completed: completed,
            total: total,
            compressedCount: compressedCount,
            bytesFreed: bytesFreed)
    }

    var result: AudioBatchCompressionResult {
        AudioBatchCompressionResult(
            compressedCount: compressedCount,
            skippedCount: skippedCount,
            failedCount: failedCount,
            totalCandidates: total,
            bytesFreed: bytesFreed,
            wasCancelled: wasCancelled,
            stoppedForRecording: stoppedForRecording)
    }
}
