import AVFoundation
import ApplicationKit
import Foundation
import GRDB
import PortavozCore
import Synchronization
import Testing

@testable import AudioPlaybackKit
@testable import StorageKit

struct AudioStorageBatchTests {
    // MARK: - StorageKit candidates & RecordingsLocation

    @Test
    func audioCompressionCandidatesReturnsOnlySettledOwnersWithCaptureDurations() async throws {
        let store = try MeetingStore.inMemory()
        let start = Date(timeIntervalSince1970: 1_700_000_000)

        let ready = Meeting(
            title: "Ready", startedAt: start, audioDirectory: "Audio/ready", lifecycleState: .ready)
        let recording = Meeting(
            title: "Recording", startedAt: start.addingTimeInterval(10),
            audioDirectory: "Audio/recording", lifecycleState: .recording)
        let activeJob = Meeting(
            title: "Active job", startedAt: start.addingTimeInterval(20),
            audioDirectory: "Audio/active-job", lifecycleState: .ready)
        let trashed = Meeting(
            title: "Trashed", startedAt: start.addingTimeInterval(30),
            audioDirectory: "Audio/trashed", lifecycleState: .ready)
        let captureFailure = Meeting(
            title: "Interrupted capture", startedAt: start.addingTimeInterval(40),
            audioDirectory: "Audio/interrupted", lifecycleState: .needsAttention,
            lastProcessingError: "capture.publication.failed")

        for meeting in [ready, recording, activeJob, trashed, captureFailure] {
            try await store.save(meeting)
        }
        try await store.database.write { db in
            try AudioAssetRecord(AudioAsset(
                meetingID: ready.id, channel: .system, role: .capture,
                relativePath: "Audio/ready/system.caf",
                container: "caf", codec: "pcm-s16le",
                sampleRate: 48_000, channelCount: 1,
                durationSeconds: 1_800, byteCount: 172_800_000,
                healthStatus: .healthy)).insert(db)
        }
        _ = try await store.enqueueProcessingJobs(
            for: activeJob.id,
            requests: [.init(kind: .diarization, inputFingerprint: "busy")])
        try await store.delete(trashed.id)

        let candidates = try await store.audioCompressionCandidates()
        #expect(candidates.map(\.meetingID) == [ready.id])
        let channel = try #require(candidates.first?.channelAssets.first)
        #expect(channel.channel == .system)
        #expect(channel.durationSeconds == 1_800)
        #expect(channel.sampleRate == 48_000)
        #expect(channel.channelCount == 1)
    }

    @Test
    func recordingsLocationReportsUnavailableCustomRootAndDeduplicatesActiveRoots() throws {
        let base = try makeTempDir("roots")
        defer { try? FileManager.default.removeItem(at: base) }
        let defaultRoot = base.appendingPathComponent("default", isDirectory: true)
        let mountedCustom = base.appendingPathComponent("mounted", isDirectory: true)
        let missingCustom = base.appendingPathComponent("unmounted-drive", isDirectory: true)
        try FileManager.default.createDirectory(at: defaultRoot, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: mountedCustom, withIntermediateDirectories: true)

        let marker = base.appendingPathComponent("recordings-root.txt")
        let location = RecordingsLocation(defaultRoot: defaultRoot, markerURL: marker)

        #expect(location.configuredCustomRoot() == nil)
        #expect(location.unavailableConfiguredRoot() == nil)
        #expect(location.activeRoots().map(\.standardizedFileURL) == [defaultRoot.standardizedFileURL])

        try location.setRoot(mountedCustom)
        #expect(location.configuredCustomRoot()?.standardizedFileURL == mountedCustom.standardizedFileURL)
        #expect(location.unavailableConfiguredRoot() == nil)
        #expect(location.activeRoots().map(\.standardizedFileURL) == [
            mountedCustom.standardizedFileURL,
            defaultRoot.standardizedFileURL
        ])

        try location.setRoot(missingCustom)
        #expect(location.unavailableConfiguredRoot()?.standardizedFileURL == missingCustom.standardizedFileURL)
        #expect(location.currentRoot().standardizedFileURL == defaultRoot.standardizedFileURL)
        #expect(location.activeRoots().map(\.standardizedFileURL) == [defaultRoot.standardizedFileURL])
    }

    // MARK: - Footprint savings estimation

    @Test
    func inspectFootprintEstimatesSavingsFromDurationAndAdmittedBitrates() async throws {
        let oneHourRaw48k: Int64 = 345_600_000
        let oneHourRaw16k: Int64 = 115_200_000
        let meetingID = MeetingID()
        let rawScan = RecordingStorageRawScan(
            totalAudioBytes: oneHourRaw48k + oneHourRaw16k + 5_000_000,
            unavailableCustomRootPath: nil,
            compressibleCandidates: [
                ScannedCompressibleCandidate(
                    meetingID: meetingID,
                    relativeAudioDirectory: "Audio/one",
                    losslessChannels: [
                        ScannedLosslessChannel(
                            channel: .system, byteCount: oneHourRaw48k,
                            durationSeconds: 3_600, sampleRate: 48_000, channelCount: 1),
                        ScannedLosslessChannel(
                            channel: .microphone, byteCount: oneHourRaw16k,
                            durationSeconds: 3_600, sampleRate: 16_000, channelCount: 1)
                    ])
            ])

        let footprint = try await InspectRecordingStorageFootprint(
            candidates: StaticCandidateList(candidates: []),
            scanner: StaticFootprintScanner(scan: rawScan)
        ).execute(())

        let bitrate48k = try #require(AudioTranscoder.admittedBitrate(sampleRate: 48_000, channelCount: 1))
        let bitrate16k = try #require(AudioTranscoder.admittedBitrate(sampleRate: 16_000, channelCount: 1))
        let expectedCompressed = Int64((3_600 * Double(bitrate48k) / 8.0).rounded())
            + Int64((3_600 * Double(bitrate16k) / 8.0).rounded())
        let expectedReclaimable = (oneHourRaw48k + oneHourRaw16k) - expectedCompressed

        #expect(footprint.totalAudioBytes == rawScan.totalAudioBytes)
        #expect(footprint.compressibleMeetingCount == 1)
        #expect(footprint.compressibleRawBytes == oneHourRaw48k + oneHourRaw16k)
        #expect(footprint.estimatedReclaimableBytes == expectedReclaimable)
        #expect(footprint.compressibleDirectories == ["Audio/one"])
    }

    // MARK: - Batch compression, leases, mutex, cancellation

    @Test
    func batchSkipsLeasedMeetingsCompressesOthersAndPersistsDerivedAssets() async throws {
        let fixture = try await MultiMeetingFixture(count: 3, seconds: 4)
        defer { fixture.remove() }

        let leases = MeetingAudioPlaybackLeaseRegistry()
        let leasedDir = fixture.directories[1]
        let leaseToken = leases.acquire(relativeAudioDirectory: leasedDir)
        defer { leases.release(leaseToken) }

        let progressRecorder = ProgressRecorder()
        let result = try await fixture.batch(leases: leases).execute(
            CompressMeetingLibraryBatchRequest(progress: { update in
                progressRecorder.record(update)
            }))

        #expect(result.totalCandidates == 3)
        #expect(result.compressedCount == 2)
        #expect(result.skippedCount == 1)
        #expect(result.failedCount == 0)
        #expect(result.bytesFreed > 0)
        #expect(result.wasCancelled == false)
        #expect(result.stoppedForRecording == false)

        // Leased meeting still has its CAF; the other two are compressed to M4A with `.compressed` rows.
        #expect(MeetingAudioLayout.channelFile(
            named: "system", in: fixture.url(for: leasedDir))?.pathExtension == "caf")
        for index in [0, 2] {
            let dir = fixture.directories[index]
            #expect(MeetingAudioLayout.channelFile(
                named: "system", in: fixture.url(for: dir))?.pathExtension == "m4a")
            let compressed = try await fixture.store.audioAssets(for: fixture.meetings[index].id)
                .filter { $0.role == .compressed }
            #expect(compressed.count == 1)
        }
        #expect(progressRecorder.updates.last?.completed == 3)
    }

    @Test
    func manualCompressionIgnoresItsOwnLeaseTokenWhileRejectingOtherCallers() async throws {
        let fixture = try await MultiMeetingFixture(count: 1, seconds: 3)
        defer { fixture.remove() }
        let directory = fixture.directories[0]
        let leases = MeetingAudioPlaybackLeaseRegistry()
        let ownToken = leases.acquire(relativeAudioDirectory: directory)
        defer { leases.release(ownToken) }

        let single = CompressMeetingAudio(
            resolver: BatchRootResolver(root: fixture.root),
            compressor: AudioTranscoderMeetingCompressor(),
            compressionAdmission: fixture.store,
            assetStore: fixture.store,
            lock: MeetingAudioDirectoryLock(),
            playbackLeases: leases)

        // A caller without the owner token is rejected cleanly.
        await #expect(throws: MeetingAudioCompressionError.inUse) {
            _ = try await single.execute(CompressMeetingAudioRequest(
                relativeAudioDirectory: directory))
        }

        // The detail owner passing its own token compresses successfully.
        let result = try await single.execute(CompressMeetingAudioRequest(
            relativeAudioDirectory: directory,
            ignoringLeaseToken: ownToken))
        #expect(result.bytesFreed > 0)
        #expect(MeetingAudioLayout.channelFile(
            named: "system", in: fixture.url(for: directory))?.pathExtension == "m4a")
    }

    @Test
    func batchAndFolderMigrationRespectSharedStorageMutex() async throws {
        let fixture = try await MultiMeetingFixture(count: 1, seconds: 2)
        defer { fixture.remove() }
        let mutex = RecordingStorageOperationMutex()

        // While folder migration holds the mutex, batch refuses with `.storageBusy`.
        #expect(mutex.tryAcquire(.folderMigration))
        await #expect(throws: CompressMeetingLibraryBatchError.storageBusy) {
            _ = try await fixture.batch(mutex: mutex).execute()
        }
        mutex.release(.folderMigration)

        // While batch holds the mutex, ManageRecordingStorage refuses with `.storageBusy`.
        #expect(mutex.tryAcquire(.batchCompression))
        let storageUseCase = ManageRecordingStorage(
            storage: UnusedStorageManager(root: fixture.root),
            storageMutex: mutex)
        await #expect(throws: ManageRecordingStorageError.storageBusy) {
            _ = try await storageUseCase.execute(ManageRecordingStorageRequest(action: .move(to: nil)))
        }
        mutex.release(.batchCompression)
    }

    @Test
    func batchRefusesWhenCustomRootIsUnavailable() async throws {
        let fixture = try await MultiMeetingFixture(count: 1, seconds: 2)
        defer { fixture.remove() }
        let missing = "/Volumes/OfflineDrive/Portavoz"

        await #expect(throws: CompressMeetingLibraryBatchError.customRootUnavailable(missing)) {
            _ = try await fixture.batch(unavailableRoot: missing).execute()
        }
    }

    @Test
    func batchCancellationBetweenMeetingsStopsCleanlyWithPartialProgress() async throws {
        let fixture = try await MultiMeetingFixture(count: 3, seconds: 3)
        defer { fixture.remove() }

        let taskBox = Mutex<Task<AudioBatchCompressionResult, any Error>?>(nil)
        let task = Task {
            try await fixture.batch().execute(CompressMeetingLibraryBatchRequest(
                progress: { update in
                    if update.completed == 1 {
                        taskBox.withLock { $0?.cancel() }
                    }
                }))
        }
        taskBox.withLock { $0 = task }

        let result = try await task.value
        #expect(result.wasCancelled)
        #expect(result.compressedCount == 1)
        #expect(result.totalCandidates == 3)
        #expect(MeetingAudioLayout.channelFile(
            named: "system", in: fixture.url(for: fixture.directories[0]))?.pathExtension == "m4a")
        #expect(MeetingAudioLayout.channelFile(
            named: "system", in: fixture.url(for: fixture.directories[2]))?.pathExtension == "caf")
    }
}

// MARK: - Helpers

private func makeTempDir(_ prefix: String) throws -> URL {
    let dir = FileManager.default.temporaryDirectory
        .appendingPathComponent("pv-batch-\(prefix)-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
}

private struct StaticCandidateList: AudioCompressionCandidateListing {
    let candidates: [AudioCompressionCandidate]
    func audioCompressionCandidates() async throws -> [AudioCompressionCandidate] { candidates }
}

private struct StaticFootprintScanner: RecordingStorageFootprintScanning {
    let scan: RecordingStorageRawScan
    func scanAudioStorage(candidates: [AudioCompressionCandidate]) async throws -> RecordingStorageRawScan { scan }
    func unavailableCustomRootPath() async -> String? { scan.unavailableCustomRootPath }
}

private struct UnusedStorageManager: RecordingStorageManaging {
    let root: URL
    func recordingStorageLocation() async -> RecordingStorageLocation {
        RecordingStorageLocation(currentRoot: root, defaultRoot: root, isCustom: false)
    }
    func migrateRecordingStorage(to destination: URL?, progress: @escaping RecordingStorageProgressHandler) async throws -> Int {
        0
    }
}

private final class ProgressRecorder: Sendable {
    private let items = Mutex<[AudioBatchCompressionProgress]>([])
    var updates: [AudioBatchCompressionProgress] { items.withLock { $0 } }
    func record(_ update: AudioBatchCompressionProgress) {
        items.withLock { $0.append(update) }
    }
}

private struct BatchRootResolver: MeetingAudioChannelResolving {
    let root: URL
    func resolve(relativeAudioDirectory: String) throws -> MeetingAudioChannels {
        let dir = root.appendingPathComponent(relativeAudioDirectory, isDirectory: true)
        return MeetingAudioChannels(
            system: MeetingAudioLayout.channelFile(named: "system", in: dir),
            microphone: MeetingAudioLayout.channelFile(named: "microphone", in: dir))
    }
    func resolveDirectory(relativeAudioDirectory: String) throws -> URL? {
        root.appendingPathComponent(relativeAudioDirectory, isDirectory: true)
    }
}

private struct LocalDirectoryFootprintScanner: RecordingStorageFootprintScanning {
    let root: URL
    let unavailableRoot: String?

    func unavailableCustomRootPath() async -> String? { unavailableRoot }

    func scanAudioStorage(
        candidates: [AudioCompressionCandidate]
    ) async throws -> RecordingStorageRawScan {
        var scanned: [ScannedCompressibleCandidate] = []
        var total: Int64 = 0
        for candidate in candidates {
            let dir = root.appendingPathComponent(candidate.relativeAudioDirectory, isDirectory: true)
            if let file = MeetingAudioLayout.channelFile(named: "system", in: dir),
               MeetingAudioLayout.losslessChannelExtensions.contains(file.pathExtension.lowercased()) {
                let bytes = AudioTranscoder.totalBytes(of: [file])
                total += bytes
                let known = candidate.channelAssets.first { $0.channel == .system }
                scanned.append(ScannedCompressibleCandidate(
                    meetingID: candidate.meetingID,
                    relativeAudioDirectory: candidate.relativeAudioDirectory,
                    losslessChannels: [
                        ScannedLosslessChannel(
                            channel: .system, byteCount: bytes,
                            durationSeconds: known?.durationSeconds,
                            sampleRate: known?.sampleRate,
                            channelCount: known?.channelCount)
                    ]))
            }
        }
        return RecordingStorageRawScan(
            totalAudioBytes: total,
            unavailableCustomRootPath: unavailableRoot,
            compressibleCandidates: scanned)
    }
}

private struct MultiMeetingFixture {
    let root: URL
    let store: MeetingStore
    let meetings: [Meeting]
    let directories: [String]

    init(count: Int, seconds: Double) async throws {
        let root = try makeTempDir("multi")
        let store = try MeetingStore.inMemory()
        var meetings: [Meeting] = []
        var directories: [String] = []
        let baseStart = Date(timeIntervalSince1970: 1_700_000_000)

        for idx in 0..<count {
            let id = MeetingID()
            let rel = "Audio/\(id.rawValue.uuidString)"
            let dir = root.appendingPathComponent(rel, isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let caf = dir.appendingPathComponent("system.caf")
            try Self.writeMonoCAF(to: caf, seconds: seconds)
            let info = try AudioTranscoder.inspectAudio(at: caf)

            let meeting = Meeting(
                id: id, title: "Meeting \(idx)",
                startedAt: baseStart.addingTimeInterval(Double(idx) * 60),
                endedAt: baseStart.addingTimeInterval(Double(idx) * 60 + seconds),
                audioDirectory: rel, lifecycleState: .ready, transcriptRevision: 1)
            try await store.save(meeting)
            try await store.database.write { db in
                try AudioAssetRecord(AudioAsset(
                    meetingID: id, channel: .system, role: .capture,
                    relativePath: "\(rel)/system.caf",
                    container: "caf", codec: "pcm-s16le",
                    sampleRate: info.sampleRate, channelCount: 1,
                    durationSeconds: info.durationSeconds, byteCount: info.byteCount,
                    sha256: info.sha256, healthStatus: .healthy)).insert(db)
            }
            meetings.append(meeting)
            directories.append(rel)
        }
        self.root = root
        self.store = store
        self.meetings = meetings
        self.directories = directories
    }

    func url(for relativeDirectory: String) -> URL {
        root.appendingPathComponent(relativeDirectory, isDirectory: true)
    }

    func batch(
        leases: MeetingAudioPlaybackLeaseRegistry = MeetingAudioPlaybackLeaseRegistry(),
        mutex: RecordingStorageOperationMutex = RecordingStorageOperationMutex(),
        unavailableRoot: String? = nil
    ) -> CompressMeetingLibraryBatch {
        CompressMeetingLibraryBatch(
            candidates: store,
            scanner: LocalDirectoryFootprintScanner(root: root, unavailableRoot: unavailableRoot),
            resolver: BatchRootResolver(root: root),
            compressor: AudioTranscoderMeetingCompressor(),
            compressionAdmission: store,
            assetStore: store,
            directoryLock: MeetingAudioDirectoryLock(),
            playbackLeases: leases,
            storageMutex: mutex)
    }

    func remove() {
        try? FileManager.default.removeItem(at: root)
    }

    private static func writeMonoCAF(to url: URL, seconds: Double) throws {
        let rate = 48_000.0
        let format = try #require(AVAudioFormat(
            commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 1, interleaved: false))
        let frames = AVAudioFrameCount(rate * seconds)
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames))
        buffer.frameLength = frames
        if let samples = buffer.floatChannelData?[0] {
            for idx in 0..<Int(frames) {
                samples[idx] = Float(sin(2 * Double.pi * 240 * Double(idx) / rate) * 0.15)
            }
        }
        let file = try AVAudioFile(forWriting: url, settings: [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: rate,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false
        ])
        try file.write(from: buffer)
    }
}
