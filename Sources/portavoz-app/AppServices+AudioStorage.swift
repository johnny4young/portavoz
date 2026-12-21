import ApplicationKit
import AudioPlaybackKit
import AVFoundation
import Foundation
import PortavozCore
import StorageKit

extension AppServices {
    func inspectRecordingStorageFootprint() async throws -> RecordingStorageFootprint {
        try await InspectRecordingStorageFootprint(
            candidates: store,
            scanner: AppRecordingStorageFootprintScanner()
        ).execute(())
    }

    func compressMeetingLibraryBatch(
        progress: @escaping @MainActor (AudioBatchCompressionProgress) -> Void
    ) async throws -> AudioBatchCompressionResult {
        try await CompressMeetingLibraryBatch(
            candidates: store,
            scanner: AppRecordingStorageFootprintScanner(),
            resolver: AppMeetingAudioChannelResolver(),
            compressor: AudioTranscoderMeetingCompressor(),
            compressionAdmission: store,
            assetStore: store,
            activity: AppRecordingStorageActivity(recording: recording),
            playbackLeases: audioPlaybackLeases,
            storageMutex: recordingStorageMutex,
            telemetry: workloadTelemetry
        ).execute(CompressMeetingLibraryBatchRequest(
            workloadClass: .userInitiated,
            progress: { update in
                await MainActor.run { progress(update) }
            }))
    }
}

/// Filesystem scanner for recording storage footprint across both active roots.
/// Never follows symlinks and prefers persisted `audioAsset` durations before
/// inspecting lightweight audio headers.
struct AppRecordingStorageFootprintScanner: RecordingStorageFootprintScanning {
    private let location: RecordingsLocation

    init(location: RecordingsLocation = .shared) {
        self.location = location
    }

    func unavailableCustomRootPath() async -> String? {
        location.unavailableConfiguredRoot()?.path
    }

    func scanAudioStorage(
        candidates: [AudioCompressionCandidate]
    ) async throws -> RecordingStorageRawScan {
        try Task.checkCancellation()
        let currentLocation = location
        let scan = Task.detached(priority: .utility) {
            try Task.checkCancellation()
            let unavailable = currentLocation.unavailableConfiguredRoot()?.path
            let totalBytes = Self.totalAudioBytes(in: currentLocation.activeRoots())

            var scanned: [ScannedCompressibleCandidate] = []
            for candidate in candidates {
                try Task.checkCancellation()
                let directory = currentLocation.resolve(candidate.relativeAudioDirectory)
                let channels = Self.losslessChannels(
                    in: directory,
                    knownAssets: candidate.channelAssets)
                if !channels.isEmpty {
                    scanned.append(ScannedCompressibleCandidate(
                        meetingID: candidate.meetingID,
                        relativeAudioDirectory: candidate.relativeAudioDirectory,
                        losslessChannels: channels))
                }
            }

            return RecordingStorageRawScan(
                totalAudioBytes: totalBytes,
                unavailableCustomRootPath: unavailable,
                compressibleCandidates: scanned)
        }
        // A detached scan does not inherit the caller's cancellation.
        return try await withTaskCancellationHandler {
            try await scan.value
        } onCancel: {
            scan.cancel()
        }
    }

    private static func totalAudioBytes(in roots: [URL]) -> Int64 {
        let manager = FileManager.default
        let keys: [URLResourceKey] = [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]
        var total: Int64 = 0
        for root in roots {
            let audioRoot = root.appendingPathComponent("Audio", isDirectory: true)
            guard let enumerator = manager.enumerator(
                at: audioRoot,
                includingPropertiesForKeys: keys,
                options: [])
            else { continue }
            for case let fileURL as URL in enumerator {
                guard let values = try? fileURL.resourceValues(forKeys: Set(keys)),
                      values.isSymbolicLink != true,
                      values.isRegularFile == true,
                      let size = values.fileSize
                else { continue }
                total += Int64(size)
            }
        }
        return total
    }

    private static func losslessChannels(
        in directory: URL,
        knownAssets: [AudioCompressionCandidateChannel]
    ) -> [ScannedLosslessChannel] {
        var result: [ScannedLosslessChannel] = []
        for channel in [AudioChannel.system, .microphone] {
            guard let url = MeetingAudioLayout.channelFile(named: channel.rawValue, in: directory),
                  MeetingAudioLayout.losslessChannelExtensions.contains(url.pathExtension.lowercased()),
                  let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
                  values.isSymbolicLink != true,
                  values.isRegularFile == true,
                  let size = values.fileSize, size > 0
            else { continue }

            let known = knownAssets.last { $0.channel == channel }
            var duration = known?.durationSeconds
            var sampleRate = known?.sampleRate
            var channelCount = known?.channelCount
            if duration == nil || sampleRate == nil || channelCount == nil,
               let file = try? AVAudioFile(forReading: url) {
                let format = file.fileFormat
                let rate = format.sampleRate
                if duration == nil, file.processingFormat.sampleRate > 0 {
                    duration = Double(file.length) / file.processingFormat.sampleRate
                }
                if sampleRate == nil, rate.isFinite, rate > 0 { sampleRate = rate }
                if channelCount == nil, format.channelCount > 0 {
                    channelCount = Int(format.channelCount)
                }
            }

            result.append(ScannedLosslessChannel(
                channel: channel,
                byteCount: Int64(size),
                durationSeconds: duration,
                sampleRate: sampleRate,
                channelCount: channelCount))
        }
        return result
    }
}

@MainActor
struct AppAudioStorageSettingsClient: AudioStorageSettingsClient {
    unowned let services: AppServices

    func loadLocation() async -> RecordingStorageLocation {
        await services.recordingStorageLocation()
    }

    func loadFootprint() async throws -> RecordingStorageFootprint {
        try await services.inspectRecordingStorageFootprint()
    }

    func moveStorage(
        to destination: URL?,
        progress: @escaping @MainActor (RecordingStorageProgress) -> Void
    ) async throws -> (location: RecordingStorageLocation, recordingCount: Int) {
        try await services.updateRecordingStorage(to: destination, progress: progress)
    }

    func compressBatch(
        progress: @escaping @MainActor (AudioBatchCompressionProgress) -> Void
    ) async throws -> AudioBatchCompressionResult {
        try await services.compressMeetingLibraryBatch(progress: progress)
    }

    func notifyStorageChanged() {
        Task { @MainActor [services] in
            await services.localDataLedger.load()
        }
    }
}
