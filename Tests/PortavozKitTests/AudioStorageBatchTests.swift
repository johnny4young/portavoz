import AVFoundation
import Foundation
import GRDB
import PortavozCore
import Synchronization
import Testing

@testable import ApplicationKit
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
        let processingFailure = Meeting(
            title: "Failed summary", startedAt: start.addingTimeInterval(50),
            audioDirectory: "Audio/needs-attention", lifecycleState: .needsAttention,
            lastProcessingError: "summary.generation.failed")

        for meeting in [ready, recording, activeJob, trashed, captureFailure, processingFailure] {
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

        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let agedAnchor = now.addingTimeInterval(-8 * 86_400)
        let footprint = try await InspectRecordingStorageFootprint(
            candidates: StaticCandidateList(candidates: [
                AudioCompressionCandidate(
                    meetingID: meetingID,
                    relativeAudioDirectory: "Audio/one",
                    startedAt: agedAnchor,
                    settledAnchorDate: agedAnchor)
            ]),
            scanner: StaticFootprintScanner(scan: rawScan),
            compressionNow: { now }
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
        #expect(footprint.recentUncompressedMeetingCount == 0)
    }

    @Test
    func inspectFootprintExcludesRecentMeetingsFromEligibleCountAndSavings() async throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let oldID = MeetingID()
        let recentID = MeetingID()
        let missingAnchorID = MeetingID()
        let futureID = MeetingID()
        let boundaryID = MeetingID()
        let rawBytes: Int64 = 100_000_000
        let scan = RecordingStorageRawScan(
            totalAudioBytes: rawBytes * 5,
            compressibleCandidates: [
                ScannedCompressibleCandidate(
                    meetingID: oldID, relativeAudioDirectory: "Audio/old",
                    losslessChannels: [ScannedLosslessChannel(
                        channel: .system, byteCount: rawBytes,
                        durationSeconds: 1_000, sampleRate: 48_000, channelCount: 1)]),
                ScannedCompressibleCandidate(
                    meetingID: boundaryID, relativeAudioDirectory: "Audio/boundary",
                    losslessChannels: [ScannedLosslessChannel(
                        channel: .system, byteCount: rawBytes,
                        durationSeconds: 1_000, sampleRate: 48_000, channelCount: 1)]),
                ScannedCompressibleCandidate(
                    meetingID: recentID, relativeAudioDirectory: "Audio/recent",
                    losslessChannels: [ScannedLosslessChannel(
                        channel: .system, byteCount: rawBytes,
                        durationSeconds: 1_000, sampleRate: 48_000, channelCount: 1)]),
                ScannedCompressibleCandidate(
                    meetingID: futureID, relativeAudioDirectory: "Audio/future",
                    losslessChannels: [ScannedLosslessChannel(
                        channel: .system, byteCount: rawBytes,
                        durationSeconds: 1_000, sampleRate: 48_000, channelCount: 1)]),
                ScannedCompressibleCandidate(
                    meetingID: missingAnchorID, relativeAudioDirectory: "Audio/missing",
                    losslessChannels: [ScannedLosslessChannel(
                        channel: .system, byteCount: rawBytes,
                        durationSeconds: 1_000, sampleRate: 48_000, channelCount: 1)])
            ])
        let candidates = [
            AudioCompressionCandidate(
                meetingID: oldID, relativeAudioDirectory: "Audio/old",
                startedAt: now.addingTimeInterval(-8 * 86_400),
                settledAnchorDate: now.addingTimeInterval(-8 * 86_400)),
            AudioCompressionCandidate(
                meetingID: boundaryID, relativeAudioDirectory: "Audio/boundary",
                startedAt: now.addingTimeInterval(-7 * 86_400),
                settledAnchorDate: now.addingTimeInterval(-7 * 86_400)),
            AudioCompressionCandidate(
                meetingID: recentID, relativeAudioDirectory: "Audio/recent",
                startedAt: now.addingTimeInterval(-3_600),
                settledAnchorDate: now.addingTimeInterval(-3_600)),
            AudioCompressionCandidate(
                meetingID: futureID, relativeAudioDirectory: "Audio/future",
                startedAt: now.addingTimeInterval(3_600),
                settledAnchorDate: now.addingTimeInterval(3_600))
        ]

        let footprint = try await InspectRecordingStorageFootprint(
            candidates: StaticCandidateList(candidates: candidates),
            scanner: StaticFootprintScanner(scan: scan),
            compressionNow: { now }
        ).execute(())

        #expect(footprint.compressibleMeetingCount == 2)
        #expect(footprint.compressibleDirectories == ["Audio/old", "Audio/boundary"])
        #expect(footprint.compressibleRawBytes == rawBytes * 2)
        #expect(footprint.recentUncompressedMeetingCount == 3)
        #expect(footprint.recentUncompressedDirectories == ["Audio/recent", "Audio/future", "Audio/missing"])
        #expect(footprint.recentUncompressedRawBytes == rawBytes * 3)
        #expect(footprint.recentEstimatedReclaimableBytes > 0)
        #expect(footprint.estimatedReclaimableBytes < footprint.recentEstimatedReclaimableBytes)
    }

    @Test
    func batchSkipsRecentMeetingAndCompressesAgedMeetingByDefault() async throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let fixture = try await MultiMeetingFixture(
            count: 2, seconds: 2,
            createdDates: [now.addingTimeInterval(-8 * 86_400), now.addingTimeInterval(-3_600)])
        defer { fixture.remove() }

        let result = try await fixture.batch().execute(CompressMeetingLibraryBatchRequest(now: now))

        #expect(result.totalCandidates == 1)
        #expect(result.compressedCount == 1)
        #expect(result.skippedCount == 0)
        #expect(MeetingAudioLayout.channelFile(
            named: "system", in: fixture.url(for: fixture.directories[0]))?.pathExtension == "m4a")
        #expect(MeetingAudioLayout.channelFile(
            named: "system", in: fixture.url(for: fixture.directories[1]))?.pathExtension == "caf")
    }

    @Test
    func batchSkipsExplicitRecentDirectoryWhenIncludeRecentIsFalse() async throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let fixture = try await MultiMeetingFixture(
            count: 1, seconds: 2,
            createdDates: [now.addingTimeInterval(-3_600)])
        defer { fixture.remove() }

        let result = try await fixture.batch().execute(CompressMeetingLibraryBatchRequest(
            directories: fixture.directories,
            includeRecent: false,
            now: now))

        #expect(result.totalCandidates == 1)
        #expect(result.compressedCount == 0)
        #expect(result.skippedCount == 1)
        #expect(MeetingAudioLayout.channelFile(
            named: "system", in: fixture.url(for: fixture.directories[0]))?.pathExtension == "caf")
    }

    @Test
    func batchCompressesRecentMeetingOnlyWhenIncludeRecentIsTrueAndStillSkipsNeedsAttention() async throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let fixture = try await MultiMeetingFixture(
            count: 2, seconds: 2,
            createdDates: [now.addingTimeInterval(-3_600), now.addingTimeInterval(-3_600)])
        defer { fixture.remove() }
        var attention = fixture.meetings[1]
        attention.lifecycleState = .needsAttention
        attention.lastProcessingError = "summary.generation.failed"
        try await fixture.store.save(attention)

        let result = try await fixture.batch().execute(CompressMeetingLibraryBatchRequest(
            directories: fixture.directories,
            includeRecent: true,
            now: now))

        #expect(result.totalCandidates == 2)
        #expect(result.compressedCount == 1)
        #expect(result.skippedCount == 1)
        #expect(MeetingAudioLayout.channelFile(
            named: "system", in: fixture.url(for: fixture.directories[0]))?.pathExtension == "m4a")
        #expect(MeetingAudioLayout.channelFile(
            named: "system", in: fixture.url(for: fixture.directories[1]))?.pathExtension == "caf")
    }

    @Test
    func batchSkipsMeetingReSettledAfterListing() async throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let fixture = try await MultiMeetingFixture(
            count: 1, seconds: 2,
            createdDates: [now.addingTimeInterval(-8 * 86_400)])
        defer { fixture.remove() }
        let store = fixture.store
        let meetingID = fixture.meetings[0].id

        let result = try await fixture.batch().execute(CompressMeetingLibraryBatchRequest(
            now: now,
            progress: { update in
                if update.completed == 0 {
                    do {
                        try await store.database.write { db in
                            try ProcessingJobRecord(ProcessingJob(
                                id: ProcessingJobID(),
                                meetingID: meetingID,
                                kind: .diarization,
                                inputFingerprint: "resettled",
                                state: .succeeded,
                                attempt: 1,
                                createdAt: now,
                                finishedAt: now,
                                updatedAt: now
                            )).insert(db)
                        }
                    } catch {
                        Issue.record("Failed to insert re-settled processing job: \(error)")
                    }
                }
            }))

        #expect(result.totalCandidates == 1)
        #expect(result.compressedCount == 0)
        #expect(result.skippedCount == 1)
        #expect(MeetingAudioLayout.channelFile(
            named: "system", in: fixture.url(for: fixture.directories[0]))?.pathExtension == "caf")
    }

    // MARK: - Batch compression, leases, mutex, cancellation

    @Test
    func batchSkipsLeasedMeetingsCompressesOthersAndPersistsDerivedAssets() async throws {
        let fixture = try await MultiMeetingFixture(count: 3, seconds: 4)
        defer { fixture.remove() }

        let leases = MeetingAudioPlaybackLeaseRegistry()
        let leasedDir = fixture.directories[1]
        let leaseToken = try #require(leases.acquire(relativeAudioDirectory: leasedDir))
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
        let ownToken = try #require(leases.acquire(relativeAudioDirectory: directory))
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

    @Test(.timeLimit(.minutes(1)), arguments: [
        RecordingStorageOperationKind.folderMigration, .batchCompression, .meetingCompression, .audioTrim
    ])
    func userStorageActionsPreemptBackgroundMaintenance(_ kind: RecordingStorageOperationKind) async throws {
        let fixture = try await MultiMeetingFixture(count: 1, seconds: 2)
        defer { fixture.remove() }
        let mutex = RecordingStorageOperationMutex()
        #expect(mutex.tryAcquire(.maintenance))
        let preemptions = Mutex(0)
        mutex.setMaintenancePreemption {
            preemptions.withLock { $0 += 1 }
            // Stands in for the sweep unwinding its cancelled meeting.
            Task {
                try? await Task.sleep(for: .milliseconds(100))
                mutex.release(.maintenance)
            }
        }

        do {
            switch kind {
            case .folderMigration:
                _ = try await ManageRecordingStorage(
                    storage: UnusedStorageManager(root: fixture.root), storageMutex: mutex
                ).execute(ManageRecordingStorageRequest(action: .move(to: nil)))
            case .batchCompression:
                _ = try await fixture.batch(mutex: mutex).execute()
            default:
                try await fixture.operation(
                    kind, admission: GatedAudioAdmission(openAtStart: true),
                    lock: MeetingAudioDirectoryLock(), mutex: mutex)()
            }
        } catch RecordingStorageOperationError.busy {
            Issue.record("\(kind) must preempt maintenance instead of reporting busy")
        } catch ManageRecordingStorageError.storageBusy {
            Issue.record("\(kind) must preempt maintenance instead of reporting busy")
        } catch {
            // The operation's own outcome is not under test here.
        }
        #expect(preemptions.withLock { $0 } == 1)
    }

    @Test
    func onlyUserActionsBlockedByMaintenanceTriggerPreemption() async {
        let mutex = RecordingStorageOperationMutex()
        let preemptions = Mutex(0)
        mutex.setMaintenancePreemption { preemptions.withLock { $0 += 1 } }

        #expect(mutex.tryAcquire(.batchCompression))
        #expect(await !mutex.acquirePreemptingMaintenance(.audioTrim))
        mutex.release(.batchCompression)

        #expect(mutex.tryAcquire(.maintenance))
        #expect(await !mutex.acquirePreemptingMaintenance(.reconciliation))
        #expect(await !mutex.acquirePreemptingMaintenance(.maintenance))
        #expect(await !mutex.acquirePreemptingMaintenance(.audioTrim, wait: .milliseconds(50)))
        mutex.release(.maintenance)

        #expect(preemptions.withLock { $0 } == 1, "only the trim blocked by maintenance asked it to yield")
    }

    @Test
    func batchAndFolderMigrationRespectSharedStorageMutex() async throws {
        let fixture = try await MultiMeetingFixture(count: 1, seconds: 2)
        defer { fixture.remove() }
        let mutex = RecordingStorageOperationMutex()

        // While folder migration holds the mutex, batch refuses with `.busy`.
        #expect(mutex.tryAcquire(.folderMigration))
        await #expect(throws: RecordingStorageOperationError.busy) {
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

    @Test(.timeLimit(.minutes(1)), arguments: [RecordingStorageOperationKind.meetingCompression, .audioTrim])
    func meetingAudioWorkSharesTheStorageMutexWithFolderMoves(
        _ kind: RecordingStorageOperationKind
    ) async throws {
        let fixture = try await MultiMeetingFixture(count: 1, seconds: 2)
        defer { fixture.remove() }
        let mutex = RecordingStorageOperationMutex()
        let move = ManageRecordingStorage(
            storage: UnusedStorageManager(root: fixture.root), storageMutex: mutex)
        let gate = GatedAudioAdmission()
        let run = fixture.operation(kind, admission: gate, lock: MeetingAudioDirectoryLock(), mutex: mutex)

        // A move started while the operation runs is refused.
        let running = Task { try await run() }
        await gate.waitUntilEntered()
        await #expect(throws: ManageRecordingStorageError.storageBusy) {
            _ = try await move.execute(ManageRecordingStorageRequest(action: .move(to: nil)))
        }
        gate.open()
        _ = try? await running.value
        #expect(mutex.currentOperation == nil)

        // The operation is refused while a move holds the mutex.
        #expect(mutex.tryAcquire(.folderMigration))
        await #expect(throws: RecordingStorageOperationError.busy) { try await run() }
        mutex.release(.folderMigration)
    }

    @Test(.timeLimit(.minutes(1)), arguments: [RecordingStorageOperationKind.meetingCompression, .audioTrim])
    func waitingForTheFolderLockDoesNotHoldTheStorageMutex(
        _ kind: RecordingStorageOperationKind
    ) async throws {
        let fixture = try await MultiMeetingFixture(count: 1, seconds: 2)
        defer { fixture.remove() }
        let mutex = RecordingStorageOperationMutex()
        let folderLock = MeetingAudioDirectoryLock()
        let directory = fixture.directories[0]
        let holder = GatedAudioAdmission()
        // Stands in for Refine, which holds the folder lock for a whole ASR pass.
        let refine = Task {
            try await folderLock.withLock(directory) {
                _ = try await holder.canCompressMeetingAudio(relativeAudioDirectory: directory)
            }
        }
        await holder.waitUntilEntered()

        let run = fixture.operation(
            kind, admission: GatedAudioAdmission(openAtStart: true), lock: folderLock, mutex: mutex)
        let waiting = Task { try await run() }
        while await folderLock.waiterCount(directory) == 0 { await Task.yield() }
        #expect(mutex.currentOperation == nil, "a folder-lock wait must leave moves and batches free")

        holder.open()
        try await refine.value
        _ = try? await waiting.value
        #expect(mutex.currentOperation == nil)
    }

    @Test
    func batchSkipsAMeetingThatNeedsAttentionAfterListing() async throws {
        let fixture = try await MultiMeetingFixture(count: 1, seconds: 2)
        defer { fixture.remove() }
        var flipped = fixture.meetings[0]
        flipped.lifecycleState = .needsAttention
        flipped.lastProcessingError = "summary.generation.failed"
        let store = fixture.store
        let needsAttention = flipped

        let result = try await fixture.batch().execute(CompressMeetingLibraryBatchRequest(
            progress: { update in
                // Reprocessing fails after the list is built.
                if update.completed == 0 { try? await store.save(needsAttention) }
            }))

        #expect(result.totalCandidates == 1)
        #expect(result.compressedCount == 0)
        #expect(result.skippedCount == 1)
        #expect(MeetingAudioLayout.channelFile(
            named: "system", in: fixture.url(for: fixture.directories[0]))?.pathExtension == "caf")
    }

    @Test
    func openTimeReconciliationSkipsWhileTheStorageMutexIsHeld() async throws {
        let mutex = RecordingStorageOperationMutex()
        let compressor = ReconcileProbeCompressor()
        let directory = try makeTempDir("reconcile")
        defer { try? FileManager.default.removeItem(at: directory) }
        let reconcile = ReconcileMeetingAudio(
            resolver: FixedDirectoryResolver(directory: directory), compressor: compressor,
            compressionAdmission: GatedAudioAdmission(openAtStart: true), assetStore: nil,
            lock: MeetingAudioDirectoryLock(), storageMutex: mutex)

        #expect(mutex.tryAcquire(.folderMigration))
        try await reconcile.execute("Audio/probe")
        #expect(compressor.repairs.withLock { $0 } == 0, "a held mutex defers repair")
        mutex.release(.folderMigration)

        try await reconcile.execute("Audio/probe")
        #expect(compressor.repairs.withLock { $0 } == 1)
        #expect(mutex.currentOperation == nil)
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

/// Admission that parks the first check until `open()`, then denies.
private final class GatedAudioAdmission: MeetingAudioCompressionChecking, MeetingAudioTrimStore, Sendable {
    private let entered = AsyncStream<Void>.makeStream()
    private let released = Mutex<(open: Bool, waiter: CheckedContinuation<Void, Never>?)>((false, nil))

    init(openAtStart: Bool = false) {
        released.withLock { $0.open = openAtStart }
    }

    func waitUntilEntered() async {
        var iterator = entered.stream.makeAsyncIterator()
        _ = await iterator.next()
    }

    func open() {
        let waiter = released.withLock { state -> CheckedContinuation<Void, Never>? in
            state.open = true
            defer { state.waiter = nil }
            return state.waiter
        }
        waiter?.resume()
    }

    private func pass() async -> Bool {
        entered.continuation.yield(())
        await withCheckedContinuation { continuation in
            let resumeNow = released.withLock { state -> Bool in
                if state.open { return true }
                state.waiter = continuation
                return false
            }
            if resumeNow { continuation.resume() }
        }
        return false
    }

    func canCompressMeetingAudio(relativeAudioDirectory: String) async throws -> Bool { await pass() }

    func canTrimMeetingAudio(meetingID: MeetingID, relativeAudioDirectory: String) async throws -> Bool {
        await pass()
    }

    func trimMeetingTail(meetingID: MeetingID, expectedTranscriptRevision: Int, cutoff: TimeInterval) async throws {
        Issue.record("a denied trim must not write the transcript")
    }
}

private struct UnusedTrimmer: MeetingAudioTrimming {
    func stageTrim(_ files: [URL], cutoff: TimeInterval) async throws -> [URL] {
        Issue.record("a denied trim must not stage copies")
        return []
    }
    func commitTrim(originals: [URL], staged: [URL]) throws {}
    func discardTrim(_ staged: [URL]) {}
}

private struct FixedDirectoryResolver: MeetingAudioChannelResolving {
    let directory: URL
    func resolve(relativeAudioDirectory: String) throws -> MeetingAudioChannels {
        MeetingAudioChannels(system: nil, microphone: nil)
    }
    func resolveDirectory(relativeAudioDirectory: String) throws -> URL? { directory }
}

/// Always asks for repair and counts the denied-admission cleanup it triggers.
private final class ReconcileProbeCompressor: MeetingAudioCompressing, Sendable {
    let repairs = Mutex(0)
    func totalBytes(of files: [URL]) -> Int64 { 0 }
    func compress(_ sources: [URL]) async throws -> [URL] { [] }
    func needsReconciliation(in directory: URL, losslessExtensions: Set<String>) -> Bool { true }
    func removeAbandonedStagingFiles(in directory: URL) { repairs.withLock { $0 += 1 } }
}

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
    func forgetUnavailableRecordingRoot() async throws {}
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

    init(count: Int, seconds: Double, createdDates: [Date]? = nil) async throws {
        let root = try makeTempDir("multi")
        let store = try MeetingStore.inMemory()
        var meetings: [Meeting] = []
        var directories: [String] = []
        let baseStart = Date(timeIntervalSince1970: 1_700_000_000)
        let defaultCreatedAt = Date().addingTimeInterval(-8 * 86_400)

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
            let createdAt = createdDates?[idx] ?? defaultCreatedAt
            try await store.database.write { db in
                try db.execute(
                    sql: "UPDATE meeting SET createdAt = ? WHERE id = ?",
                    arguments: [createdAt, id.rawValue.uuidString])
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

    /// The first meeting's Meeting Detail compression or tail trim, denied at admission.
    func operation(
        _ kind: RecordingStorageOperationKind,
        admission: GatedAudioAdmission,
        lock: MeetingAudioDirectoryLock,
        mutex: RecordingStorageOperationMutex
    ) -> @Sendable () async throws -> Void {
        let directory = directories[0]
        let meetingID = meetings[0].id
        if kind == .audioTrim {
            let trim = TrimMeetingAudioTail(
                resolver: BatchRootResolver(root: root), trimmer: UnusedTrimmer(),
                store: admission, lock: lock, storageMutex: mutex)
            let request = TrimMeetingAudioTailRequest(
                meetingID: meetingID, relativeAudioDirectory: directory, transcriptRevision: 1,
                segments: [TranscriptSegment(
                    meetingID: meetingID, channel: .system, text: "Only line",
                    startTime: 0, endTime: 10, isFinal: true)],
                duration: 9_000)
            return { _ = try await trim.execute(request) }
        }
        let compress = CompressMeetingAudio(
            resolver: BatchRootResolver(root: root), compressor: AudioTranscoderMeetingCompressor(),
            compressionAdmission: admission, lock: lock, storageMutex: mutex)
        return { _ = try await compress.execute(CompressMeetingAudioRequest(relativeAudioDirectory: directory)) }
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
