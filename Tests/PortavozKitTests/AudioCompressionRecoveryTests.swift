import AVFoundation
import ApplicationKit
import Foundation
import GRDB
import PlatformKit
import PortavozCore
import Synchronization
import Testing

@testable import AudioPlaybackKit
@testable import StorageKit
@testable import PortavozTestSupport

struct AudioCompressionRecoveryTests {
    // MARK: - Format matrix (8/16/44.1/48/96 kHz x mono/stereo/3ch)

    @Test(arguments: [8_000.0, 16_000.0, 44_100.0, 48_000.0, 96_000.0])
    func monoFormatMatrixTranscodesWithAdmittedProfileAndNoException(sampleRate: Double) async throws {
        let dir = try makeTempDirectory("matrix-mono-\(Int(sampleRate))")
        defer { try? FileManager.default.removeItem(at: dir) }
        let source = dir.appendingPathComponent("system.wav")
        try writePCM(to: source, sampleRate: sampleRate, channels: 1, seconds: 4)

        let profile = try AudioTranscoder.admittedAACProfile(
            sourceSampleRate: sampleRate, channelCount: 1)
        #expect(profile.sampleRate <= AudioTranscoder.maximumAACSampleRate)
        #expect(profile.channelCount == 1)
        #expect(profile.bitrate <= AudioTranscoder.monoTargetBitrate)
        if sampleRate == 96_000 { #expect(profile.sampleRate == 48_000) }
        if sampleRate <= 16_000 { #expect(profile.bitrate < AudioTranscoder.monoTargetBitrate) }

        let beforeBytes = AudioTranscoder.totalBytes(of: [source])
        let outputs = try await AudioTranscoder.toAAC(sources: [source], deleteSources: true)
        let m4a = try #require(outputs.first)
        #expect(m4a.pathExtension == "m4a")
        #expect(FileManager.default.fileExists(atPath: source.path) == false)

        let info = try AudioTranscoder.inspectAudio(at: m4a)
        #expect(info.channelCount == 1)
        #expect(abs(info.durationSeconds - 4.0) <= 0.5)
        #expect(info.byteCount < beforeBytes)
        #expect(info.sha256.count == 64)
        let mode = try FileManager.default.attributesOfItem(atPath: m4a.path)[.posixPermissions] as? NSNumber
        #expect(mode?.intValue == 0o600)
        if sampleRate == 48_000 {
            // 48 kHz mono 64 kbps speech AAC is well under ~100 kbps effective.
            let effectiveBitrate = Double(info.byteCount * 8) / info.durationSeconds
            #expect(effectiveBitrate < 100_000)
        }
    }

    @Test(arguments: [16_000.0, 44_100.0, 48_000.0, 96_000.0])
    func stereoFormatMatrixPreservesChannelsWithinTargetBitrate(sampleRate: Double) async throws {
        let dir = try makeTempDirectory("matrix-stereo-\(Int(sampleRate))")
        defer { try? FileManager.default.removeItem(at: dir) }
        let source = dir.appendingPathComponent("system.wav")
        try writePCM(to: source, sampleRate: sampleRate, channels: 2, seconds: 3)

        let profile = try AudioTranscoder.admittedAACProfile(
            sourceSampleRate: sampleRate, channelCount: 2)
        #expect(profile.sampleRate <= AudioTranscoder.maximumAACSampleRate)
        #expect(profile.channelCount == 2)
        #expect(profile.bitrate <= AudioTranscoder.stereoTargetBitrate)

        let outputs = try await AudioTranscoder.toAAC(sources: [source], deleteSources: true)
        let m4a = try #require(outputs.first)
        let info = try AudioTranscoder.inspectAudio(at: m4a)
        #expect(info.channelCount == 2)
        #expect(abs(info.durationSeconds - 3.0) <= 0.5)
    }

    @Test(arguments: [16_000.0, 48_000.0])
    func threeChannelAudioDownmixesToStereo(sampleRate: Double) async throws {
        let dir = try makeTempDirectory("matrix-3ch-\(Int(sampleRate))")
        defer { try? FileManager.default.removeItem(at: dir) }
        let source = dir.appendingPathComponent("system.wav")
        try writePCM(to: source, sampleRate: sampleRate, channels: 3, seconds: 2)

        let profile = try AudioTranscoder.admittedAACProfile(
            sourceSampleRate: sampleRate, channelCount: 3)
        #expect(profile.channelCount == 2)
        #expect(profile.bitrate <= AudioTranscoder.stereoTargetBitrate)

        let outputs = try await AudioTranscoder.toAAC(sources: [source], deleteSources: true)
        let info = try AudioTranscoder.inspectAudio(at: try #require(outputs.first))
        #expect(info.channelCount == 2)
        #expect(abs(info.durationSeconds - 2.0) <= 0.5)
        #expect(FileManager.default.fileExists(atPath: source.path) == false)
    }

    @Test(arguments: [0, 1, 2])
    func everyChannelOfAWiderSourceReachesTheStereoOutput(audibleChannel: Int) async throws {
        let dir = try makeTempDirectory("downmix-energy-\(audibleChannel)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let source = dir.appendingPathComponent("system.wav")
        try writePCM(
            to: source, sampleRate: 48_000, channels: 3, seconds: 2,
            audibleChannels: [audibleChannel])

        let outputs = try await AudioTranscoder.toAAC(sources: [source], deleteSources: true)
        #expect(try outputRMS(of: try #require(outputs.first)) > 0.02)
    }

    // MARK: - Unified settled admission (shared with trim)

    @Test(arguments: [
        MeetingLifecycleState.recording,
        .captured,
        .processing
    ])
    func unsettledLifecycleStatesDenyCompressionAndTrimEqually(state: MeetingLifecycleState) async throws {
        let store = try MeetingStore.inMemory()
        let meeting = Meeting(
            title: "Unsettled", startedAt: Date(), audioDirectory: "Audio/unsettled",
            lifecycleState: state)
        try await store.save(meeting)

        #expect(try await store.isMeetingAudioSettled(
            meetingID: meeting.id, relativeAudioDirectory: "Audio/unsettled") == false)
        #expect(try await store.canCompressMeetingAudio(relativeAudioDirectory: "Audio/unsettled") == false)
        #expect(try await store.canTrimMeetingAudio(
            meetingID: meeting.id, relativeAudioDirectory: "Audio/unsettled") == false)
    }

    @Test
    func needsAttentionWithoutActiveJobsAdmitsCompressionButNotTrim() async throws {
        let store = try MeetingStore.inMemory()
        let meeting = Meeting(
            title: "Failed summary", startedAt: Date(), audioDirectory: "Audio/attention",
            lifecycleState: .needsAttention)
        try await store.save(meeting)

        #expect(try await store.canCompressMeetingAudio(relativeAudioDirectory: "Audio/attention"))
        #expect(try await store.canTrimMeetingAudio(
            meetingID: meeting.id, relativeAudioDirectory: "Audio/attention") == false)
    }

    @Test(arguments: [true, false])
    func needsAttentionAfterAnInterruptedCaptureRefusesCompression(byErrorCode: Bool) async throws {
        let store = try MeetingStore.inMemory()
        let meeting = Meeting(
            title: "Interrupted", startedAt: Date(), audioDirectory: "Audio/interrupted",
            lifecycleState: .needsAttention,
            lastProcessingError: byErrorCode ? "capture.publication.failed" : nil)
        try await store.save(meeting)
        if !byErrorCode {
            try await store.database.write { db in
                try AudioAssetRecord(AudioAsset(
                    meetingID: meeting.id, channel: .system, role: .capture,
                    relativePath: "Audio/interrupted/system.caf", container: "caf",
                    healthStatus: .pending)).insert(db)
            }
        }

        #expect(try await store.canCompressMeetingAudio(relativeAudioDirectory: "Audio/interrupted") == false)
    }

    @Test(arguments: [false, true])
    func activeProcessingJobsDenyCompressionAndTrimEqually(running: Bool) async throws {
        let store = try MeetingStore.inMemory()
        let meeting = Meeting(
            title: "Busy", startedAt: Date(), audioDirectory: "Audio/busy", lifecycleState: .ready)
        try await store.save(meeting)
        #expect(try await store.canCompressMeetingAudio(relativeAudioDirectory: "Audio/busy"))

        _ = try await store.enqueueProcessingJobs(
            for: meeting.id, requests: [.init(kind: .diarization, inputFingerprint: "busy-job")])
        if running {
            _ = try await store.claimNextProcessingJob(
                kinds: [.diarization], owner: "test-owner", leaseDuration: 60)
        }

        #expect(try await store.isMeetingAudioSettled(
            meetingID: meeting.id, relativeAudioDirectory: "Audio/busy") == false)
        #expect(try await store.canCompressMeetingAudio(relativeAudioDirectory: "Audio/busy") == false)
        #expect(try await store.canTrimMeetingAudio(
            meetingID: meeting.id, relativeAudioDirectory: "Audio/busy") == false)
    }

    // MARK: - Crash reconciliation, DB/FS gaps, and staging classification

    @Test
    func interruptedPublicationBetweenChannelsReconcilesAndFinishesWithoutOutputAlreadyExists() async throws {
        let fixture = try await CompressionStoreFixture(seconds: 4)
        defer { fixture.remove() }

        // Simulate crash after microphone.m4a was published, leaving microphone.caf,
        // system.caf, and an aged abandoned staging file on disk.
        let micCAF = fixture.directory.appendingPathComponent("microphone.caf")
        let micM4A = fixture.directory.appendingPathComponent("microphone.m4a")
        _ = try await AudioTranscoder.toAAC(sources: [micCAF], deleteSources: false)
        #expect(FileManager.default.fileExists(atPath: micCAF.path))
        #expect(FileManager.default.fileExists(atPath: micM4A.path))

        let abandonedStaging = fixture.directory.appendingPathComponent(
            ".system.\(UUID().uuidString.lowercased()).partial.m4a")
        try Data("partial".utf8).write(to: abandonedStaging)
        try FileManager.default.setAttributes(
            [.modificationDate: Date().addingTimeInterval(-120)],
            ofItemAtPath: abandonedStaging.path)

        let captureStaging = fixture.directory.appendingPathComponent("system.partial.caf")
        #expect(AudioTranscoder.isCompressionStagingFilename(abandonedStaging.lastPathComponent))
        #expect(AudioTranscoder.isCompressionStagingFilename(captureStaging.lastPathComponent) == false)

        let result = try await fixture.useCase().execute(
            CompressMeetingAudioRequest(relativeAudioDirectory: fixture.relativeDirectory))

        #expect(result.bytesFreed > 0)
        #expect(FileManager.default.fileExists(atPath: micCAF.path) == false)
        #expect(FileManager.default.fileExists(atPath: fixture.systemCAF.path) == false)
        #expect(FileManager.default.fileExists(atPath: abandonedStaging.path) == false)
        #expect(FileManager.default.fileExists(atPath: micM4A.path))
        #expect(FileManager.default.fileExists(
            atPath: fixture.directory.appendingPathComponent("system.m4a").path))

        let assets = try await fixture.store.audioAssets(for: fixture.meeting.id)
        let compressed = assets.filter { $0.role == .compressed && $0.deletedAt == nil }
        #expect(Set(compressed.map(\.channel)) == [.system, .microphone])
        let captures = assets.filter { $0.role == .capture }
        #expect(captures.allSatisfy { $0.supersededAt == nil && $0.deletedAt == nil })
    }

    @Test
    func preExistingTruncatedM4ARollsBackAndReEncodesFromCAF() async throws {
        let fixture = try await CompressionStoreFixture(seconds: 4)
        defer { fixture.remove() }

        // Plant a truncated 0.2 s m4a next to the 4 s system.caf.
        let shortWAV = fixture.root.appendingPathComponent("short.wav")
        try writePCM(to: shortWAV, sampleRate: 16_000, channels: 1, seconds: 0.2)
        let shortOutputs = try await AudioTranscoder.toAAC(sources: [shortWAV], deleteSources: true)
        let corruptM4A = fixture.directory.appendingPathComponent("system.m4a")
        try FileManager.default.moveItem(at: try #require(shortOutputs.first), to: corruptM4A)

        let result = try await fixture.useCase().execute(
            CompressMeetingAudioRequest(relativeAudioDirectory: fixture.relativeDirectory))

        #expect(result.bytesFreed > 0)
        #expect(FileManager.default.fileExists(atPath: fixture.systemCAF.path) == false)
        let repaired = try AudioTranscoder.inspectAudio(at: corruptM4A)
        #expect(abs(repaired.durationSeconds - 4.0) <= 0.5)
    }

    @Test
    func reconciliationHealsBothMissingCompressedRowAndMissingCompressedFileGaps() async throws {
        let fixture = try await CompressionStoreFixture(seconds: 3)
        defer { fixture.remove() }

        // Gap 1: valid .m4a exists on disk with no .compressed row in DB.
        _ = try await AudioTranscoder.toAAC(
            sources: [fixture.systemCAF, fixture.microphoneCAF], deleteSources: true)
        _ = try await fixture.useCase().execute(
            CompressMeetingAudioRequest(relativeAudioDirectory: fixture.relativeDirectory))

        var compressed = try await fixture.store.audioAssets(for: fixture.meeting.id)
            .filter { $0.role == .compressed }
        #expect(Set(compressed.map(\.channel)) == [.system, .microphone])

        // Gap 2: system.m4a disappears while its .compressed row is still live.
        try FileManager.default.removeItem(
            at: fixture.directory.appendingPathComponent("system.m4a"))
        _ = try await fixture.useCase().execute(
            CompressMeetingAudioRequest(relativeAudioDirectory: fixture.relativeDirectory))

        compressed = try await fixture.store.audioAssets(for: fixture.meeting.id)
            .filter { $0.role == .compressed }
        #expect(compressed.map(\.channel) == [.microphone])
        let captures = try await fixture.store.audioAssets(for: fixture.meeting.id)
            .filter { $0.role == .capture }
        #expect(Set(captures.map(\.channel)) == [.system, .microphone])
    }

    @Test
    func unsettledReconciliationRemovesOnlyAbandonedStagingAndPreservesLosslessFiles() async throws {
        let fixture = try await CompressionStoreFixture(seconds: 3)
        defer { fixture.remove() }

        // Coexisting valid m4a + caf + abandoned .partial.m4a + capture .partial.caf
        _ = try await AudioTranscoder.toAAC(sources: [fixture.systemCAF], deleteSources: false)
        let abandonedStaging = fixture.directory.appendingPathComponent(
            ".microphone.\(UUID().uuidString.lowercased()).partial.m4a")
        try Data("stale".utf8).write(to: abandonedStaging)
        try FileManager.default.setAttributes(
            [.modificationDate: Date().addingTimeInterval(-120)],
            ofItemAtPath: abandonedStaging.path)
        let captureStaging = fixture.directory.appendingPathComponent("microphone.partial.caf")
        try Data("capture".utf8).write(to: captureStaging)

        // Move meeting out of settled state via a running job.
        _ = try await fixture.store.enqueueProcessingJobs(
            for: fixture.meeting.id, requests: [.init(kind: .diarization, inputFingerprint: "running")])
        _ = try await fixture.store.claimNextProcessingJob(
            kinds: [.diarization], owner: "worker", leaseDuration: 60)

        await #expect(throws: MeetingAudioCompressionError.unavailable) {
            _ = try await fixture.useCase().execute(
                CompressMeetingAudioRequest(relativeAudioDirectory: fixture.relativeDirectory))
        }

        // Only compression staging is removed; lossless CAF, m4a, and capture staging stay intact.
        #expect(FileManager.default.fileExists(atPath: abandonedStaging.path) == false)
        #expect(FileManager.default.fileExists(atPath: captureStaging.path))
        #expect(FileManager.default.fileExists(atPath: fixture.systemCAF.path))
        #expect(FileManager.default.fileExists(
            atPath: fixture.directory.appendingPathComponent("system.m4a").path))
    }

    @Test
    func openingAudioRollsForwardPublishedChannelsWithoutTheCompressButton() async throws {
        let fixture = try await CompressionStoreFixture(seconds: 3)
        defer { fixture.remove() }
        _ = try await AudioTranscoder.toAAC(
            sources: [fixture.systemCAF, fixture.microphoneCAF], deleteSources: false)
        #expect(try await CheckMeetingAudioCompression(
            resolver: RootChannelResolver(root: fixture.root), admission: fixture.store
        ).execute(fixture.relativeDirectory) == false)

        try await fixture.reconciler().execute(fixture.relativeDirectory)

        #expect(FileManager.default.fileExists(atPath: fixture.systemCAF.path) == false)
        #expect(FileManager.default.fileExists(atPath: fixture.microphoneCAF.path) == false)
        let compressed = try await fixture.store.audioAssets(for: fixture.meeting.id)
            .filter { $0.role == .compressed && $0.deletedAt == nil }
        #expect(Set(compressed.map(\.channel)) == [.system, .microphone])
    }

    @Test
    func openingAudioSkipsAFolderAnotherOperationHolds() async throws {
        let fixture = try await CompressionStoreFixture(seconds: 3)
        defer { fixture.remove() }
        _ = try await AudioTranscoder.toAAC(sources: [fixture.systemCAF], deleteSources: false)
        let lock = MeetingAudioDirectoryLock()

        try await lock.withLock(fixture.relativeDirectory) {
            try await fixture.reconciler(lock: lock).execute(fixture.relativeDirectory)
        }

        #expect(FileManager.default.fileExists(atPath: fixture.systemCAF.path))
    }

    @Test
    func reconciliationKeepsBothFilesWhenTheCompressedOneNoLongerMatchesItsRow() async throws {
        let fixture = try await CompressionStoreFixture(seconds: 4)
        defer { fixture.remove() }
        _ = try await fixture.useCase().execute(
            CompressMeetingAudioRequest(relativeAudioDirectory: fixture.relativeDirectory))
        let systemM4A = fixture.directory.appendingPathComponent("system.m4a")

        // A shorter readable m4a (truncated, or cut without its row) beside a full original.
        let shortWAV = fixture.root.appendingPathComponent("short.wav")
        try writePCM(to: shortWAV, sampleRate: 48_000, channels: 1, seconds: 2)
        let shorter = try #require(try await AudioTranscoder.toAAC(sources: [shortWAV]).first)
        try FileManager.default.removeItem(at: systemM4A)
        try FileManager.default.moveItem(at: shorter, to: systemM4A)
        try writePCM(to: fixture.systemCAF, sampleRate: 48_000, channels: 1, seconds: 4)

        try await fixture.reconciler().execute(fixture.relativeDirectory)

        let kept = try AudioTranscoder.inspectAudio(at: systemM4A)
        #expect(abs(kept.durationSeconds - 2.0) <= 0.5)
        #expect(FileManager.default.fileExists(atPath: fixture.systemCAF.path))
    }

    @Test
    func trimRecordsTheCutCompressedFileSoItsRowStillMatches() async throws {
        let fixture = try await CompressionStoreFixture(seconds: 4)
        defer { fixture.remove() }
        _ = try await fixture.useCase().execute(
            CompressMeetingAudioRequest(relativeAudioDirectory: fixture.relativeDirectory))
        let segments = try #require(try await fixture.store.detail(fixture.meeting.id)).segments

        _ = try await TrimMeetingAudioTail(
            resolver: RootChannelResolver(root: fixture.root),
            trimmer: ShorterCopyTrimmer(scratch: fixture.root),
            store: fixture.store,
            compressor: AudioTranscoderMeetingCompressor(),
            assetStore: fixture.store,
            lock: MeetingAudioDirectoryLock()
        ).execute(TrimMeetingAudioTailRequest(
            meetingID: fixture.meeting.id, relativeAudioDirectory: fixture.relativeDirectory,
            transcriptRevision: 1, segments: segments, duration: 400))

        let systemM4A = fixture.directory.appendingPathComponent("system.m4a")
        let onDisk = try AudioTranscoder.inspectAudio(at: systemM4A)
        let row = try #require(try await fixture.store.audioAssets(for: fixture.meeting.id)
            .first { $0.role == .compressed && $0.channel == .system && $0.deletedAt == nil })
        #expect(row.sha256 == onDisk.sha256)
        #expect(row.byteCount == onDisk.byteCount)
    }

    @Test
    func anExistingButUnreadableCompressedFileKeepsItsRow() async throws {
        let fixture = try await CompressionStoreFixture(seconds: 3)
        defer { fixture.remove() }
        _ = try await fixture.useCase().execute(
            CompressMeetingAudioRequest(relativeAudioDirectory: fixture.relativeDirectory))
        try Data("evicted".utf8).write(to: fixture.directory.appendingPathComponent("system.m4a"))

        _ = try await fixture.useCase().execute(
            CompressMeetingAudioRequest(relativeAudioDirectory: fixture.relativeDirectory))

        let live = try await fixture.store.audioAssets(for: fixture.meeting.id)
            .filter { $0.role == .compressed && $0.deletedAt == nil }
        #expect(Set(live.map(\.channel)) == [.system, .microphone])
    }

    @Test
    func openingSettledAudioWritesNothingWhenThereIsNothingToHeal() async throws {
        let fixture = try await CompressionStoreFixture(seconds: 3)
        defer { fixture.remove() }
        _ = try await fixture.useCase().execute(
            CompressMeetingAudioRequest(relativeAudioDirectory: fixture.relativeDirectory))
        let before = try await fixture.store.audioAssets(for: fixture.meeting.id).map(\.updatedAt)

        try await Task.sleep(for: .milliseconds(20))
        try await fixture.reconciler().execute(fixture.relativeDirectory)

        #expect(try await fixture.store.audioAssets(for: fixture.meeting.id).map(\.updatedAt) == before)
    }

    @Test
    func recordingUnchangedCompressedMetadataLeavesTheRowUntouched() async throws {
        let fixture = try await CompressionStoreFixture(seconds: 3)
        defer { fixture.remove() }
        _ = try await fixture.useCase().execute(
            CompressMeetingAudioRequest(relativeAudioDirectory: fixture.relativeDirectory))
        let row = try #require(try await fixture.store.audioAssets(for: fixture.meeting.id)
            .first { $0.role == .compressed && $0.channel == .system })

        try await fixture.store.recordCompressedAudioAssets(
            [CompressedAudioAssetMetadata(
                channel: .system, relativePath: row.relativePath,
                sampleRate: try #require(row.sampleRate), channelCount: try #require(row.channelCount),
                durationSeconds: try #require(row.durationSeconds), byteCount: try #require(row.byteCount),
                sha256: try #require(row.sha256))],
            forRelativeAudioDirectory: fixture.relativeDirectory,
            at: row.updatedAt.addingTimeInterval(60))

        let after = try #require(try await fixture.store.audioAssets(for: fixture.meeting.id)
            .first { $0.id == row.id })
        #expect(after.updatedAt == row.updatedAt)
    }

    @Test
    func anEmptyPublicationPlaceholderDoesNotHideTheLosslessChannel() throws {
        let dir = try makeTempDirectory("placeholder")
        defer { try? FileManager.default.removeItem(at: dir) }
        try Data().write(to: dir.appendingPathComponent("system.m4a"))
        try writePCM(to: dir.appendingPathComponent("system.caf"), sampleRate: 16_000, channels: 1, seconds: 1)

        #expect(MeetingAudioLayout.channelFile(named: "system", in: dir)?.lastPathComponent == "system.caf")
    }

    @Test
    func compressionWaitsForTheFolderLockHolder() async throws {
        let fixture = try await CompressionStoreFixture(seconds: 2)
        defer { fixture.remove() }
        let lock = MeetingAudioDirectoryLock()
        let events = EventLog()
        let compressor = EventRecordingCompressor(events: events)

        let compression: Task<MeetingAudioCompressionResult, any Error> = try await lock.withLock(
            fixture.relativeDirectory
        ) {
            let task = Task {
                try await fixture.useCase(compressor: compressor, lock: lock).execute(
                    CompressMeetingAudioRequest(relativeAudioDirectory: fixture.relativeDirectory))
            }
            try await Task.sleep(for: .milliseconds(200))
            events.append("holder-released")
            return task
        }
        _ = try await compression.value

        #expect(events.all.first == "holder-released")
        #expect(events.all.contains("compress"))
    }

    @Test
    func trimWaitsForTheFolderLockHolder() async throws {
        let lock = MeetingAudioDirectoryLock()
        let events = EventLog()
        let directory = "Audio/locked-trim"
        let trim = TrimMeetingAudioTail(
            resolver: LockProbeResolver(events: events),
            trimmer: AudioFileTailTrimmer(),
            store: try MeetingStore.inMemory(),
            lock: lock)
        let request = TrimMeetingAudioTailRequest(
            meetingID: MeetingID(), relativeAudioDirectory: directory, transcriptRevision: 1,
            segments: [
                TranscriptSegment(
                    meetingID: MeetingID(), channel: .system,
                    text: "Short", startTime: 0, endTime: 1, isFinal: true)
            ], duration: 600)

        let trimming: Task<TimeInterval, any Error> = try await lock.withLock(directory) {
            let task = Task { try await trim.execute(request) }
            try await Task.sleep(for: .milliseconds(200))
            events.append("holder-released")
            return task
        }
        _ = try? await trimming.value

        #expect(events.all == ["holder-released", "resolve"])
    }

    @Test
    func cancelledReconciliationKeepsValidCompressedAudio() async throws {
        let fixture = try await CompressionStoreFixture(seconds: 3)
        defer { fixture.remove() }
        _ = try await AudioTranscoder.toAAC(sources: [fixture.systemCAF], deleteSources: false)
        let systemM4A = fixture.directory.appendingPathComponent("system.m4a")

        let directory = fixture.directory
        let reconcile = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try AudioTranscoder.reconcileSettledDirectory(
                directory, losslessExtensions: MeetingAudioLayout.losslessChannelExtensions)
        }

        await #expect(throws: CancellationError.self) { _ = try await reconcile.value }
        #expect(FileManager.default.fileExists(atPath: systemM4A.path))
        #expect(FileManager.default.fileExists(atPath: fixture.systemCAF.path))
    }

    @Test
    func cancellationAfterPublicationStillRecordsMetadataAndRemovesSources() async throws {
        let dir = try makeTempDirectory("cancel-after-publish")
        defer { try? FileManager.default.removeItem(at: dir) }
        let source = dir.appendingPathComponent("system.wav")
        try writePCM(to: source, sampleRate: 16_000, channels: 1, seconds: 2)
        let recorded = Mutex(false)

        let compression = Task {
            try await AudioTranscoder.toAAC(
                sources: [source],
                beforePublish: { withUnsafeCurrentTask { $0?.cancel() } },
                onPublished: { _ in
                    try Task.checkCancellation()
                    recorded.withLock { $0 = true }
                })
        }

        let outputs = try await compression.value
        #expect(recorded.withLock { $0 })
        #expect(outputs.map(\.lastPathComponent) == ["system.m4a"])
        #expect(FileManager.default.fileExists(atPath: source.path) == false)
    }

    @Test
    func publicationFallsBackWhenTheVolumeLacksExclusiveRename() throws {
        let dir = try makeTempDirectory("rename-fallback")
        defer { try? FileManager.default.removeItem(at: dir) }
        let staged = dir.appendingPathComponent(".system.staged.partial.m4a")
        let destination = dir.appendingPathComponent("system.m4a")
        let unsupported: (UnsafePointer<CChar>, UnsafePointer<CChar>) -> Int32 = { _, _ in
            errno = ENOTSUP
            return -1
        }

        try Data("staged".utf8).write(to: staged)
        try AudioTranscoder.exclusiveRename(from: staged, to: destination, renameExclusive: unsupported)
        #expect(try Data(contentsOf: destination) == Data("staged".utf8))
        #expect(FileManager.default.fileExists(atPath: staged.path) == false)

        try Data("second".utf8).write(to: staged)
        #expect(throws: AudioTranscoder.TranscodeError.outputAlreadyExists("system.m4a")) {
            try AudioTranscoder.exclusiveRename(
                from: staged, to: destination, renameExclusive: unsupported)
        }
        #expect(try Data(contentsOf: destination) == Data("staged".utf8))
    }

    // MARK: - Concurrency (RENAME_EXCL) & Anti-TOCTOU

    @Test
    func concurrentCompressionsPublishExactlyOnceAndLoserFailsClosedWithoutDataLoss() async throws {
        let dir = try makeTempDirectory("concurrent-rename")
        defer { try? FileManager.default.removeItem(at: dir) }
        let source = dir.appendingPathComponent("system.wav")
        try writePCM(to: source, sampleRate: 16_000, channels: 1, seconds: 2)

        let barrier = TwoPartyBarrier()
        let outcome = await withTaskGroup(of: Result<[URL], any Error>.self) { group in
            for _ in 0..<2 {
                group.addTask {
                    do {
                        let urls = try await AudioTranscoder.toAAC(
                            sources: [source],
                            deleteSources: false,
                            beforePublish: { await barrier.arriveAndWait() },
                            encoder: { src, staged in
                                try FileManager.default.copyItem(at: src, to: staged)
                            })
                        return .success(urls)
                    } catch {
                        return .failure(error)
                    }
                }
            }
            var results: [Result<[URL], any Error>] = []
            for await item in group { results.append(item) }
            return results
        }

        let successes = outcome.filter { if case .success = $0 { return true }; return false }
        let failures = outcome.compactMap { result -> AudioTranscoder.TranscodeError? in
            if case .failure(let error) = result { return error as? AudioTranscoder.TranscodeError }
            return nil
        }
        #expect(successes.count == 1)
        #expect(failures == [.outputAlreadyExists("system.m4a")])
        #expect(FileManager.default.fileExists(atPath: dir.appendingPathComponent("system.m4a").path))
        #expect(FileManager.default.fileExists(atPath: source.path))
        let entries = try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
        #expect(entries.contains { AudioTranscoder.isCompressionStagingFilename($0.lastPathComponent) } == false)
    }

    @Test
    func workQueuedDuringEncodeFailsAntiTOCTOUAndLeavesCAFIntact() async throws {
        let fixture = try await CompressionStoreFixture(seconds: 2)
        defer { fixture.remove() }
        let originalSystem = try Data(contentsOf: fixture.systemCAF)

        let raceCompressor = RaceInjectingCompressor {
            _ = try await fixture.store.enqueueProcessingJobs(
                for: fixture.meeting.id,
                requests: [.init(kind: .diarization, inputFingerprint: "queued-mid-encode")])
        }

        await #expect(throws: MeetingAudioCompressionError.unavailable) {
            _ = try await fixture.useCase(compressor: raceCompressor).execute(
                CompressMeetingAudioRequest(relativeAudioDirectory: fixture.relativeDirectory))
        }

        #expect(try Data(contentsOf: fixture.systemCAF) == originalSystem)
        #expect(FileManager.default.fileExists(
            atPath: fixture.directory.appendingPathComponent("system.m4a").path) == false)
        let entries = try FileManager.default.contentsOfDirectory(
            at: fixture.directory, includingPropertiesForKeys: nil)
        #expect(entries.contains { AudioTranscoder.isCompressionStagingFilename($0.lastPathComponent) } == false)
        let compressed = try await fixture.store.audioAssets(for: fixture.meeting.id)
            .filter { $0.role == .compressed }
        #expect(compressed.isEmpty)
    }

    // MARK: - Post-compression characterization (sync, diagnostics, voice columns, workload class)

    @Test
    func compressionPersistsDerivedAssetsWithoutSyncChurnAndKeepsDiagnosticsAndVoiceStripsIntact() async throws {
        let fixture = try await CompressionStoreFixture(seconds: 4)
        defer { fixture.remove() }

        let beforeSyncGen = try await fixture.syncLocalGeneration()
        let beforeStrip = try await fixture.store.voiceColumns(for: [fixture.meeting.id])[fixture.meeting.id]
        let recorder = ResourceWorkloadEventRecorder()

        let result = try await fixture.useCase(telemetry: ResourceWorkloadTelemetry(receiver: recorder.receive))
            .execute(CompressMeetingAudioRequest(
                relativeAudioDirectory: fixture.relativeDirectory,
                workloadClass: .maintenance))

        #expect(result.bytesFreed > 0)
        #expect(try await fixture.syncLocalGeneration() == beforeSyncGen)

        let assets = try await fixture.store.audioAssets(for: fixture.meeting.id)
        let captures = assets.filter { $0.role == .capture }
        let compressed = assets.filter { $0.role == .compressed }
        #expect(captures.count == 2)
        #expect(captures.allSatisfy { $0.supersededAt == nil && $0.deletedAt == nil })
        #expect(compressed.count == 2)
        for item in compressed {
            let sourceCapture = try #require(captures.first { $0.channel == item.channel })
            #expect(item.container == "m4a")
            #expect(item.codec == "aac")
            #expect(item.sourceAssetID == sourceCapture.id)
            #expect(item.sha256?.count == 64)
            #expect(item.byteCount ?? 0 > 0)
            #expect(abs((item.durationSeconds ?? 0) - 4.0) <= 0.5)
        }

        // Voice columns stay valid after compression.
        let afterStrip = try await fixture.store.voiceColumns(for: [fixture.meeting.id])[fixture.meeting.id]
        #expect(afterStrip != nil)
        #expect(abs((afterStrip?.duration ?? 0) - (beforeStrip?.duration ?? 0)) <= 0.5)

        // Support Diagnostics exposes both capture lineage and derived compressed assets.
        let diagnostics = try await fixture.store.supportDiagnosticsSnapshot()
        let meetingDiag = try #require(diagnostics.meetings.first)
        let roles = Set(meetingDiag.audioAssets.map(\.role))
        #expect(roles.contains("capture"))
        #expect(roles.contains("compressed"))

        // Telemetry records the requested `.maintenance` workload class.
        #expect(recorder.events.contains(where: { event in
            if case .started(let started) = event {
                return started.descriptor == ResourceWorkloadDescriptor(
                    workloadClass: .maintenance, kind: .mediaExport, operation: .execute)
            }
            return false
        }))
    }
}

// MARK: - Helpers

private func outputRMS(of url: URL) throws -> Float {
    let file = try AVAudioFile(forReading: url)
    let buffer = try #require(AVAudioPCMBuffer(
        pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)))
    try file.read(into: buffer)
    let data = try #require(buffer.floatChannelData)
    var sum: Float = 0
    for channel in 0..<Int(buffer.format.channelCount) {
        for frame in 0..<Int(buffer.frameLength) { sum += data[channel][frame] * data[channel][frame] }
    }
    return (sum / Float(Int(buffer.frameLength) * Int(buffer.format.channelCount))).squareRoot()
}

private func makeTempDirectory(_ prefix: String) throws -> URL {
    let dir = FileManager.default.temporaryDirectory
        .appendingPathComponent("pv-\(prefix)-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
}

private func writePCM(
    to url: URL, sampleRate: Double, channels: UInt32, seconds: Double, audibleChannels: Set<Int>? = nil
) throws {
    let format: AVAudioFormat
    if channels > 2 {
        let layout = try #require(
            AVAudioChannelLayout(layoutTag: kAudioChannelLayoutTag_DiscreteInOrder | channels))
        format = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: sampleRate,
            interleaved: false,
            channelLayout: layout)
    } else {
        format = try #require(AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: sampleRate,
            channels: channels,
            interleaved: false))
    }
    let frames = AVAudioFrameCount(sampleRate * seconds)
    let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames))
    buffer.frameLength = frames
    if let data = buffer.floatChannelData {
        for ch in 0..<Int(channels) where audibleChannels?.contains(ch) ?? true {
            let freq = 220.0 + Double(ch) * 110.0
            for idx in 0..<Int(frames) {
                data[ch][idx] = Float(sin(2 * Double.pi * freq * Double(idx) / sampleRate) * 0.15)
            }
        }
    }
    var settings: [String: Any] = [
        AVFormatIDKey: kAudioFormatLinearPCM,
        AVSampleRateKey: sampleRate,
        AVNumberOfChannelsKey: Int(channels),
        AVLinearPCMBitDepthKey: 16,
        AVLinearPCMIsFloatKey: false,
        AVLinearPCMIsBigEndianKey: false
    ]
    if channels > 2 {
        var layout = AudioChannelLayout()
        layout.mChannelLayoutTag = kAudioChannelLayoutTag_DiscreteInOrder | channels
        settings[AVChannelLayoutKey] = Data(bytes: &layout, count: MemoryLayout<AudioChannelLayout>.size)
    }
    let file = try AVAudioFile(forWriting: url, settings: settings)
    try file.write(from: buffer)
}

private struct CompressionStoreFixture {
    let root: URL
    let relativeDirectory: String
    let directory: URL
    let systemCAF: URL
    let microphoneCAF: URL
    let store: MeetingStore
    let meeting: Meeting

    init(seconds: Double) async throws {
        let root = try makeTempDirectory("compression-store")
        let meetingID = MeetingID()
        let relativeDirectory = "Audio/\(meetingID.rawValue.uuidString)"
        let directory = root.appendingPathComponent(relativeDirectory, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        let systemCAF = directory.appendingPathComponent("system.caf")
        let microphoneCAF = directory.appendingPathComponent("microphone.caf")
        try writePCM(to: systemCAF, sampleRate: 48_000, channels: 1, seconds: seconds)
        try writePCM(to: microphoneCAF, sampleRate: 48_000, channels: 1, seconds: seconds)

        let store = try MeetingStore.inMemory()
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        let meeting = Meeting(
            id: meetingID,
            title: "Compression fixture",
            startedAt: start,
            endedAt: start.addingTimeInterval(seconds),
            audioDirectory: relativeDirectory,
            lifecycleState: .ready,
            transcriptRevision: 1)

        let sysInfo = try AudioTranscoder.inspectAudio(at: systemCAF)
        let micInfo = try AudioTranscoder.inspectAudio(at: microphoneCAF)
        let assets = [
            AudioAsset(
                meetingID: meetingID, channel: .system, role: .capture,
                relativePath: "\(relativeDirectory)/system.caf",
                container: "caf", codec: "pcm-s16le",
                sampleRate: sysInfo.sampleRate, channelCount: sysInfo.channelCount,
                durationSeconds: sysInfo.durationSeconds, byteCount: sysInfo.byteCount,
                sha256: sysInfo.sha256, healthStatus: .healthy),
            AudioAsset(
                meetingID: meetingID, channel: .microphone, role: .capture,
                relativePath: "\(relativeDirectory)/microphone.caf",
                container: "caf", codec: "pcm-s16le",
                sampleRate: micInfo.sampleRate, channelCount: micInfo.channelCount,
                durationSeconds: micInfo.durationSeconds, byteCount: micInfo.byteCount,
                sha256: micInfo.sha256, healthStatus: .healthy)
        ]

        try await store.save(meeting)
        try await store.database.write { db in
            for asset in assets {
                try AudioAssetRecord(asset).insert(db)
            }
        }
        let speaker = Speaker(meetingID: meetingID, label: "S1", isMe: false)
        let segment = TranscriptSegment(
            meetingID: meetingID, speakerID: speaker.id, channel: .system,
            text: "Hello world", startTime: 0.2, endTime: seconds - 0.2, isFinal: true)
        try await store.save([speaker])
        try await store.save([segment])

        self.root = root
        self.relativeDirectory = relativeDirectory
        self.directory = directory
        self.systemCAF = systemCAF
        self.microphoneCAF = microphoneCAF
        self.store = store
        self.meeting = meeting
    }

    func remove() {
        try? FileManager.default.removeItem(at: root)
    }

    func useCase(
        compressor: any MeetingAudioCompressing = AudioTranscoderMeetingCompressor(),
        lock: MeetingAudioDirectoryLock = MeetingAudioDirectoryLock(),
        telemetry: ResourceWorkloadTelemetry = .disabled
    ) -> CompressMeetingAudio {
        CompressMeetingAudio(
            resolver: RootChannelResolver(root: root),
            compressor: compressor,
            compressionAdmission: store,
            assetStore: store,
            lock: lock,
            telemetry: telemetry)
    }

    func reconciler(lock: MeetingAudioDirectoryLock = MeetingAudioDirectoryLock()) -> ReconcileMeetingAudio {
        ReconcileMeetingAudio(
            resolver: RootChannelResolver(root: root),
            compressor: AudioTranscoderMeetingCompressor(),
            compressionAdmission: store,
            assetStore: store,
            lock: lock)
    }

    func syncLocalGeneration() async throws -> Int64? {
        try await store.database.read { db in
            try Int64.fetchOne(
                db,
                sql: "SELECT localGeneration FROM meetingSyncState WHERE meetingID = ?",
                arguments: [meeting.id.rawValue.uuidString])
        }
    }
}

private struct RootChannelResolver: MeetingAudioChannelResolving {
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

private final class EventLog: Sendable {
    private let events = Mutex<[String]>([])

    var all: [String] { events.withLock { $0 } }
    func append(_ event: String) { events.withLock { $0.append(event) } }
}

private struct EventRecordingCompressor: MeetingAudioCompressing {
    let events: EventLog

    func totalBytes(of files: [URL]) -> Int64 { AudioTranscoder.totalBytes(of: files) }
    func compress(_ sources: [URL]) async throws -> [URL] {
        events.append("compress")
        return try await AudioTranscoder.toAAC(sources: sources)
    }
}

private struct LockProbeResolver: MeetingAudioChannelResolving {
    let events: EventLog

    func resolve(relativeAudioDirectory: String) throws -> MeetingAudioChannels {
        events.append("resolve")
        return MeetingAudioChannels(system: nil, microphone: nil)
    }
}

/// Replaces every channel with a 2 s copy, as a tail cut would.
private struct ShorterCopyTrimmer: MeetingAudioTrimming {
    let scratch: URL

    func stageTrim(_ files: [URL], cutoff: TimeInterval) async throws -> [URL] {
        var staged: [URL] = []
        for file in files {
            let wav = scratch.appendingPathComponent("cut-\(UUID().uuidString).wav")
            try writePCM(to: wav, sampleRate: 48_000, channels: 1, seconds: 2)
            let copy = try #require(try await AudioTranscoder.toAAC(sources: [wav]).first)
            let target = file.appendingPathExtension("staged")
            try FileManager.default.moveItem(at: copy, to: target)
            staged.append(target)
        }
        return staged
    }

    func commitTrim(originals: [URL], staged: [URL]) throws {
        for (original, copy) in zip(originals, staged) {
            try FileManager.default.removeItem(at: original)
            try FileManager.default.moveItem(at: copy, to: original)
        }
    }

    func discardTrim(_ staged: [URL]) {
        for file in staged { try? FileManager.default.removeItem(at: file) }
    }
}

private struct RaceInjectingCompressor: MeetingAudioCompressing {
    let onMidEncode: @Sendable () async throws -> Void

    func totalBytes(of files: [URL]) -> Int64 { AudioTranscoder.totalBytes(of: files) }
    func compress(_ sources: [URL]) async throws -> [URL] { sources }

    func compress(
        _ sources: [URL],
        beforePublish: AudioTranscoder.BeforePublishHook?,
        onPublished: AudioTranscoder.PublishedChannelsHook?
    ) async throws -> [URL] {
        try await AudioTranscoder.toAAC(
            sources: sources,
            deleteSources: true,
            beforePublish: beforePublish,
            onPublished: onPublished,
            encoder: { source, staged in
                try await onMidEncode()
                try FileManager.default.copyItem(at: source, to: staged)
            })
    }
}

private actor TwoPartyBarrier {
    private var waiter: CheckedContinuation<Void, Never>?

    func arriveAndWait() async {
        if let first = waiter {
            waiter = nil
            first.resume()
        } else {
            await withCheckedContinuation { continuation in
                waiter = continuation
            }
        }
    }
}
