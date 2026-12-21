import AudioPlaybackKit
import Foundation
import PortavozCore
import StorageKit

/// Read authority shared by presentation eligibility and the destructive workflow.
public protocol MeetingAudioCompressionChecking: Sendable {
    func canCompressMeetingAudio(relativeAudioDirectory: String) async throws -> Bool
}

extension MeetingStore: MeetingAudioCompressionChecking {}

/// Admission for batch compression, which never admits `needsAttention` meetings.
public protocol MeetingAudioBatchCompressionChecking: Sendable {
    func canBatchCompressMeetingAudio(relativeAudioDirectory: String) async throws -> Bool
}

extension MeetingStore: MeetingAudioBatchCompressionChecking {}

/// Persistence boundary for derived `.compressed` `audioAsset` rows and DB/FS
/// reconciliation without altering `.capture` lineage or sync state.
public protocol MeetingCompressedAudioAssetStoring: Sendable {
    func recordCompressedAudioAssets(
        _ assets: [CompressedAudioAssetMetadata],
        forRelativeAudioDirectory relativeAudioDirectory: String,
        at timestamp: Date
    ) async throws

    func compressedAudioDigests(
        forRelativeAudioDirectory relativeAudioDirectory: String
    ) async throws -> [String: String]

    @discardableResult
    func tombstoneMissingCompressedAudioAssets(
        presentRelativePaths: Set<String>,
        forRelativeAudioDirectory relativeAudioDirectory: String,
        at timestamp: Date
    ) async throws -> Int
}

extension MeetingStore: MeetingCompressedAudioAssetStoring {}

/// Refreshes mutation eligibility without recreating the playback session.
public struct CheckMeetingAudioCompression: ApplicationUseCase {
    private let resolver: any MeetingAudioChannelResolving
    private let admission: any MeetingAudioCompressionChecking

    public init(resolver: any MeetingAudioChannelResolving, admission: any MeetingAudioCompressionChecking) {
        self.resolver = resolver
        self.admission = admission
    }

    public func execute(_ relativeAudioDirectory: String) async throws -> Bool {
        guard try await admission.canCompressMeetingAudio(relativeAudioDirectory: relativeAudioDirectory) else {
            return false
        }
        return try resolver.resolve(relativeAudioDirectory: relativeAudioDirectory).containsRawAudio
    }
}

public enum MeetingAudioCompressionError: Error, Equatable, LocalizedError, Sendable {
    case unavailable
    case inUse

    public var errorDescription: String? {
        switch self {
        case .unavailable:
            "Complete the audio import before compressing it."
        case .inUse:
            "This meeting's audio is currently open in another player."
        }
    }
}

/// Production compressor backed by `AudioTranscoder`.
public struct AudioTranscoderMeetingCompressor: MeetingAudioCompressing {
    public init() {}

    public func totalBytes(of files: [URL]) -> Int64 {
        AudioTranscoder.totalBytes(of: files)
    }

    public func compress(_ sources: [URL]) async throws -> [URL] {
        try await AudioTranscoder.toAAC(sources: sources, deleteSources: true)
    }

    public func compress(
        _ sources: [URL],
        beforePublish: AudioTranscoder.BeforePublishHook?,
        onPublished: AudioTranscoder.PublishedChannelsHook?
    ) async throws -> [URL] {
        try await AudioTranscoder.toAAC(
            sources: sources,
            deleteSources: true,
            beforePublish: beforePublish,
            onPublished: onPublished)
    }

    public func removeAbandonedStagingFiles(in directory: URL) {
        AudioTranscoder.removeAbandonedStagingFiles(in: directory)
    }

    public func needsReconciliation(in directory: URL, losslessExtensions: Set<String>) -> Bool {
        AudioTranscoder.needsReconciliation(in: directory, losslessExtensions: losslessExtensions)
    }

    public func reconcileSettledDirectory(
        _ directory: URL,
        losslessExtensions: Set<String>,
        recordedDigests: [String: String]
    ) throws -> AudioTranscoder.DirectoryReconciliation? {
        try AudioTranscoder.reconcileSettledDirectory(
            directory,
            losslessExtensions: losslessExtensions,
            recordedDigests: recordedDigests)
    }

    public func losslessChannelFiles(
        in directory: URL,
        losslessExtensions: Set<String>
    ) -> [URL] {
        AudioTranscoder.losslessChannelFiles(
            in: directory,
            losslessExtensions: losslessExtensions)
    }

    public func removeFiles(_ urls: [URL]) {
        AudioTranscoder.removeFiles(urls)
    }
}
