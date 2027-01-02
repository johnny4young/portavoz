import AVFoundation
import ApplicationKit
import Foundation
import PortavozCore
import Synchronization
import Testing

@testable import portavoz_app
@testable import StorageKit

@MainActor
struct AudioStorageSettingsModelTests {
    @Test
    func batchCompressionSurvivesViewLifecycleNotifiesLedgerAndRefreshesFootprint() async throws {
        let gate = ContinuationGate()
        let client = StubAudioStorageClient(
            initialFootprint: RecordingStorageFootprint(
                totalAudioBytes: 200_000_000,
                compressibleMeetingCount: 2,
                compressibleRawBytes: 200_000_000,
                estimatedReclaimableBytes: 180_000_000,
                compressibleDirectories: ["Audio/a", "Audio/b"]),
            postBatchFootprint: RecordingStorageFootprint(
                totalAudioBytes: 20_000_000,
                compressibleMeetingCount: 0,
                compressibleRawBytes: 0,
                estimatedReclaimableBytes: 0,
                compressibleDirectories: []),
            batchHandler: { progress in
                progress(AudioBatchCompressionProgress(
                    completed: 1, total: 2, compressedCount: 1, bytesFreed: 90_000_000))
                await gate.wait()
                progress(AudioBatchCompressionProgress(
                    completed: 2, total: 2, compressedCount: 2, bytesFreed: 180_000_000))
                return AudioBatchCompressionResult(
                    compressedCount: 2, skippedCount: 0, failedCount: 0,
                    totalCandidates: 2, bytesFreed: 180_000_000,
                    wasCancelled: false, stoppedForRecording: false)
            })

        let model = AudioStorageSettingsModel(client: client)
        await model.refresh()
        #expect(model.footprint?.compressibleMeetingCount == 2)

        model.startBatchCompression()
        #expect(model.isCompressingBatch)

        // Attempt to start a folder relocation while batch runs: must be ignored while busy.
        model.moveRecordings(to: nil)
        #expect(model.isMigrating == false)

        gate.resume()
        await model.waitForBatch()

        #expect(model.isCompressingBatch == false)
        #expect(model.footprint?.compressibleMeetingCount == 0)
        #expect(model.batchStatus?.contains("2") == true)
        #expect(client.storageChangedNotifications == 1)
    }

    @Test
    func batchCompressionRefusesToStartWhenCustomRootIsUnavailable() async {
        let client = StubAudioStorageClient(
            initialFootprint: RecordingStorageFootprint(
                totalAudioBytes: 50_000_000,
                compressibleMeetingCount: 1,
                compressibleRawBytes: 50_000_000,
                estimatedReclaimableBytes: 45_000_000,
                unavailableCustomRootPath: "/Volumes/Unplugged/Portavoz",
                compressibleDirectories: ["Audio/a"]),
            postBatchFootprint: RecordingStorageFootprint(
                totalAudioBytes: 50_000_000, compressibleMeetingCount: 1,
                compressibleRawBytes: 50_000_000, estimatedReclaimableBytes: 45_000_000),
            batchHandler: { _ in
                Issue.record("Batch compression must not start when custom root is unavailable")
                return AudioBatchCompressionResult(
                    compressedCount: 0, skippedCount: 0, failedCount: 0,
                    totalCandidates: 0, bytesFreed: 0, wasCancelled: false, stoppedForRecording: false)
            })

        let model = AudioStorageSettingsModel(client: client)
        await model.refresh()
        model.startBatchCompression()
        #expect(model.isCompressingBatch == false)
    }

    @Test(.timeLimit(.minutes(1)))
    func cancelledBatchStillRefreshesTheFootprint() async {
        let gate = ContinuationGate()
        let client = StubAudioStorageClient(
            initialFootprint: RecordingStorageFootprint(
                totalAudioBytes: 100, compressibleMeetingCount: 2,
                compressibleRawBytes: 100, estimatedReclaimableBytes: 90,
                compressibleDirectories: ["Audio/a", "Audio/b"]),
            postBatchFootprint: RecordingStorageFootprint(
                totalAudioBytes: 60, compressibleMeetingCount: 1,
                compressibleRawBytes: 50, estimatedReclaimableBytes: 45,
                compressibleDirectories: ["Audio/b"]),
            batchHandler: { _ in
                await gate.wait()
                return AudioBatchCompressionResult(
                    compressedCount: 1, skippedCount: 0, failedCount: 0,
                    totalCandidates: 2, bytesFreed: 40, wasCancelled: true, stoppedForRecording: false)
            })
        let model = AudioStorageSettingsModel(client: client)
        await model.refresh()

        model.startBatchCompression()
        model.cancelBatchCompression()
        gate.resume()
        await model.waitForBatch()

        #expect(!model.footprintFailed)
        #expect(model.footprint?.compressibleMeetingCount == 1)
    }

    @Test(.timeLimit(.minutes(1)))
    func batchRescansWhenAPreBatchScanIsStillRunning() async {
        let gate = ContinuationGate()
        let client = StubAudioStorageClient(
            initialFootprint: RecordingStorageFootprint(
                totalAudioBytes: 100, compressibleMeetingCount: 1,
                compressibleRawBytes: 100, estimatedReclaimableBytes: 90,
                compressibleDirectories: ["Audio/a"]),
            postBatchFootprint: RecordingStorageFootprint(
                totalAudioBytes: 10, compressibleMeetingCount: 0,
                compressibleRawBytes: 0, estimatedReclaimableBytes: 0),
            batchHandler: { _ in
                AudioBatchCompressionResult(
                    compressedCount: 1, skippedCount: 0, failedCount: 0,
                    totalCandidates: 1, bytesFreed: 90, wasCancelled: false, stoppedForRecording: false)
            })
        client.footprintGate = gate
        let model = AudioStorageSettingsModel(client: client)
        let paneScan = Task { await model.refresh() }
        while !client.footprintLoadStarted { await Task.yield() }

        model.startBatchCompression()
        while !client.completedBatch { await Task.yield() }
        gate.resume()
        await model.waitForBatch()
        await paneScan.value

        #expect(model.footprint == client.postBatchFootprint)
    }

    @Test
    func batchResultReportsFailedMeetings() {
        let failures = L10n.format("%d meetings couldn't be compressed.", 2)
        let allFailed = AudioStorageSettingsModel.formatBatchResult(AudioBatchCompressionResult(
            compressedCount: 0, skippedCount: 0, failedCount: 2,
            totalCandidates: 2, bytesFreed: 0, wasCancelled: false, stoppedForRecording: false))
        #expect(allFailed == failures)

        let mixed = AudioStorageSettingsModel.formatBatchResult(AudioBatchCompressionResult(
            compressedCount: 1, skippedCount: 0, failedCount: 2,
            totalCandidates: 3, bytesFreed: 1_000_000, wasCancelled: false, stoppedForRecording: false))
        #expect(mixed.hasSuffix(failures))

        let skipped = AudioStorageSettingsModel.formatBatchResult(AudioBatchCompressionResult(
            compressedCount: 0, skippedCount: 1, failedCount: 0,
            totalCandidates: 1, bytesFreed: 0, wasCancelled: false, stoppedForRecording: false))
        #expect(skipped == L10n.text("1 meeting skipped."))

        // Recent uncompressed meetings may remain when the default batch finds nothing.
        let nothingAged = AudioStorageSettingsModel.formatBatchResult(AudioBatchCompressionResult(
            compressedCount: 0, skippedCount: 0, failedCount: 0,
            totalCandidates: 0, bytesFreed: 0, wasCancelled: false, stoppedForRecording: false))
        #expect(nothingAged == L10n.text("No recordings older than 7 days are ready to compress."))
    }

    @Test
    func failedFootprintScanReplacesTheSpinnerAndStaleFigures() async {
        let client = StubAudioStorageClient(
            initialFootprint: RecordingStorageFootprint(
                totalAudioBytes: 1, compressibleMeetingCount: 0,
                compressibleRawBytes: 0, estimatedReclaimableBytes: 0),
            postBatchFootprint: RecordingStorageFootprint(
                totalAudioBytes: 1, compressibleMeetingCount: 0,
                compressibleRawBytes: 0, estimatedReclaimableBytes: 0),
            batchHandler: { _ in
                AudioBatchCompressionResult(
                    compressedCount: 0, skippedCount: 0, failedCount: 0,
                    totalCandidates: 0, bytesFreed: 0, wasCancelled: false, stoppedForRecording: false)
            })
        let model = AudioStorageSettingsModel(client: client)
        await model.refresh()
        #expect(model.footprint != nil)

        client.footprintFailure = CocoaError(.fileReadNoPermission)
        await model.refresh()
        #expect(model.footprint == nil)
        #expect(model.footprintFailed)

        client.footprintFailure = nil
        await model.refresh()
        #expect(model.footprint != nil)
        #expect(!model.footprintFailed)
    }

    @Test
    func footprintScanHonorsCallerCancellation() async {
        let scanner = AppRecordingStorageFootprintScanner(location: RecordingsLocation(
            defaultRoot: FileManager.default.temporaryDirectory
                .appendingPathComponent("pv-cancel-\(UUID().uuidString)", isDirectory: true),
            markerURL: FileManager.default.temporaryDirectory
                .appendingPathComponent("pv-cancel-\(UUID().uuidString).txt")))
        let scan = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await scanner.scanAudioStorage(candidates: [])
        }
        await #expect(throws: CancellationError.self) { try await scan.value }
    }

    @Test
    func footprintScannerWalksBothRootsSkipsSymlinksAndDetectsUnavailableMarker() async throws {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("pv-scanner-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }

        let defaultRoot = base.appendingPathComponent("default", isDirectory: true)
        let customRoot = base.appendingPathComponent("custom", isDirectory: true)
        let outsideFile = base.appendingPathComponent("outside.wav")
        try Data(repeating: 0x11, count: 100_000).write(to: outsideFile)

        let id1 = MeetingID()
        let id2 = MeetingID()
        let dir1 = customRoot.appendingPathComponent("Audio/\(id1.rawValue.uuidString)", isDirectory: true)
        let dir2 = defaultRoot.appendingPathComponent("Audio/\(id2.rawValue.uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir1, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: dir2, withIntermediateDirectories: true)

        let caf1 = dir1.appendingPathComponent("system.caf")
        let caf2 = dir2.appendingPathComponent("system.caf")
        try writeMonoCAF(to: caf1, seconds: 2)
        try writeMonoCAF(to: caf2, seconds: 2)
        try FileManager.default.createSymbolicLink(
            at: dir1.appendingPathComponent("microphone.wav"), withDestinationURL: outsideFile)

        let marker = base.appendingPathComponent("recordings-root.txt")
        let location = RecordingsLocation(defaultRoot: defaultRoot, markerURL: marker)
        try location.setRoot(customRoot)

        let scanner = AppRecordingStorageFootprintScanner(location: location)
        let candidates = [
            AudioCompressionCandidate(
                meetingID: id1, relativeAudioDirectory: "Audio/\(id1.rawValue.uuidString)",
                startedAt: Date()),
            AudioCompressionCandidate(
                meetingID: id2, relativeAudioDirectory: "Audio/\(id2.rawValue.uuidString)",
                startedAt: Date())
        ]
        let scan = try await scanner.scanAudioStorage(candidates: candidates)
        let bytes1 = try #require(try FileManager.default.attributesOfItem(atPath: caf1.path)[.size] as? NSNumber).int64Value
        let bytes2 = try #require(try FileManager.default.attributesOfItem(atPath: caf2.path)[.size] as? NSNumber).int64Value

        #expect(scan.unavailableCustomRootPath == nil)
        #expect(scan.totalAudioBytes == bytes1 + bytes2)
        #expect(scan.compressibleCandidates.count == 2)
        // Symlink microphone.wav must be ignored; legacy header fallback supplies duration.
        #expect(scan.compressibleCandidates.allSatisfy { $0.losslessChannels.count == 1 })
        #expect(scan.compressibleCandidates.allSatisfy { ($0.losslessChannels.first?.durationSeconds ?? 0) > 1.5 })

        // Point marker at missing custom root → scanner reports it cleanly.
        let missingRoot = base.appendingPathComponent("disconnected-disk", isDirectory: true)
        try location.setRoot(missingRoot)
        let missingScan = try await scanner.scanAudioStorage(candidates: candidates)
        #expect(missingScan.unavailableCustomRootPath == missingRoot.path)
    }

    @Test
    func retentionConfirmationOnlyPromptsWhenEnablingOrShortening() async {
        let client = StubAudioStorageClient(
            initialFootprint: RecordingStorageFootprint(
                totalAudioBytes: 100, compressibleMeetingCount: 0,
                compressibleRawBytes: 0, estimatedReclaimableBytes: 0),
            postBatchFootprint: RecordingStorageFootprint(
                totalAudioBytes: 100, compressibleMeetingCount: 0,
                compressibleRawBytes: 0, estimatedReclaimableBytes: 0),
            batchHandler: { _ in
                AudioBatchCompressionResult(
                    compressedCount: 0, skippedCount: 0, failedCount: 0,
                    totalCandidates: 0, bytesFreed: 0, wasCancelled: false, stoppedForRecording: false)
            })
        client.affectedRetentionCount = 4
        let model = AudioStorageSettingsModel(client: client)

        // Enabling retention (.keep → .after30Days) prompts with exact count.
        model.requestRetentionChange(to: .after30Days)
        await model.waitForRetentionCount()
        #expect(model.retention == .keep)
        #expect(model.pendingRetentionConfirmation == RetentionConfirmationRequest(
            target: .after30Days, affectedMeetingCount: 4))

        // Cancelling keeps the old setting and schedules no maintenance.
        model.cancelPendingRetentionChange()
        #expect(model.pendingRetentionConfirmation == nil)
        #expect(model.retention == .keep)
        #expect(client.maintenanceSchedules == 0)

        // Confirming persists and kicks maintenance.
        model.requestRetentionChange(to: .after30Days)
        await model.waitForRetentionCount()
        model.confirmPendingRetentionChange()
        #expect(model.retention == .after30Days)
        #expect(client.savedRetention == .after30Days)
        #expect(client.maintenanceSchedules == 1)

        // Lengthening (.after30Days → .after90Days) applies immediately without confirmation.
        model.requestRetentionChange(to: .after90Days)
        #expect(model.pendingRetentionConfirmation == nil)
        #expect(model.retention == .after90Days)
        #expect(client.savedRetention == .after90Days)
        #expect(client.maintenanceSchedules == 2)

        // Shortening (.after90Days → .after30Days) prompts again.
        client.affectedRetentionCount = 2
        model.requestRetentionChange(to: .after30Days)
        await model.waitForRetentionCount()
        #expect(model.pendingRetentionConfirmation == RetentionConfirmationRequest(
            target: .after30Days, affectedMeetingCount: 2))
        model.cancelPendingRetentionChange()

        // Returning to .keep applies immediately without confirmation or sweep.
        model.requestRetentionChange(to: .keep)
        #expect(model.pendingRetentionConfirmation == nil)
        #expect(model.retention == .keep)
        #expect(client.savedRetention == .keep)
        #expect(client.maintenanceSchedules == 2)

        // Auto-compression updates immediately and schedules maintenance when non-manual.
        model.setAutoCompression(.after7Days)
        #expect(model.autoCompression == .after7Days)
        #expect(client.savedAutoCompression == .after7Days)
        #expect(client.maintenanceSchedules == 3)
    }

    @Test(.timeLimit(.minutes(1)))
    func maintenanceModelCoalescesTriggersAndStaysInertForTemporaryStore() async {
        let disabledRuns = Mutex(0)
        let disabled = AudioStorageMaintenanceModel(
            isDisabled: true,
            observesWake: false,
            runSweep: {
                disabledRuns.withLock { $0 += 1 }
                return AudioStorageMaintenanceResult()
            })
        disabled.start()
        disabled.scheduleSweep()
        disabled.maintenanceMayResume()
        await disabled.waitForSweep()
        #expect(disabledRuns.withLock { $0 } == 0)

        let gate = ContinuationGate()
        let runs = Mutex(0)
        var mutatedCount = 0
        let active = AudioStorageMaintenanceModel(
            isDisabled: false,
            periodicInterval: .seconds(3600),
            continuationDelay: .seconds(3600),
            observesWake: false,
            runSweep: {
                let count = runs.withLock { value -> Int in
                    value += 1
                    return value
                }
                if count == 1 { await gate.wait() }
                return AudioStorageMaintenanceResult(deletedAudioCount: 1)
            },
            onStorageMutated: { mutatedCount += 1 })
        defer { active.stop() }

        active.start()
        while runs.withLock({ $0 }) == 0 { await Task.yield() }
        // Multiple bursts while one sweep is running coalesce into a single rerun.
        active.scheduleSweep()
        active.scheduleSweep()
        active.scheduleSweep()
        gate.resume()
        await active.waitForSweep()
        // Wait for the single coalesced rerun to finish as well.
        while runs.withLock({ $0 }) < 2 { await Task.yield() }
        await active.waitForSweep()

        #expect(runs.withLock { $0 } == 2)
        #expect(mutatedCount == 2)
    }

    @Test(.timeLimit(.minutes(1)))
    func maintenanceModelIgnoresTriggersOutsideStartAndStop() async {
        let runs = Mutex(0)
        let model = AudioStorageMaintenanceModel(
            isDisabled: false,
            periodicInterval: .seconds(3600),
            continuationDelay: .milliseconds(1),
            observesWake: false,
            runSweep: {
                runs.withLock { $0 += 1 }
                return AudioStorageMaintenanceResult()
            })

        model.scheduleSweep()
        await model.waitForSweep()
        #expect(runs.withLock { $0 } == 0)

        model.start()
        await model.waitForSweep()
        model.stop()
        let afterStop = runs.withLock { $0 }
        model.scheduleSweep()
        try? await Task.sleep(for: .milliseconds(50))
        await model.waitForSweep()
        #expect(afterStop == 1)
        #expect(runs.withLock { $0 } == afterStop)
    }

    @Test(.timeLimit(.minutes(1)))
    func captureStartCancelsTheRunningSweep() async {
        let started = Mutex(false)
        let cancelled = Mutex(false)
        let model = AudioStorageMaintenanceModel(
            isDisabled: false,
            periodicInterval: .seconds(3600),
            continuationDelay: .seconds(3600),
            observesWake: false,
            runSweep: {
                started.withLock { $0 = true }
                do {
                    try await Task.sleep(for: .seconds(20))
                } catch {
                    cancelled.withLock { $0 = true }
                }
                return AudioStorageMaintenanceResult()
            })
        defer { model.stop() }

        model.start()
        while !started.withLock({ $0 }) { await Task.yield() }
        model.suspendForCapture()
        await model.waitForSweep()

        #expect(cancelled.withLock { $0 })
    }

    @Test(.timeLimit(.minutes(1)))
    func yieldingToAUserStorageActionCancelsTheSweepAndResumesLater() async {
        let runs = Mutex(0)
        let cancelled = Mutex(false)
        let model = AudioStorageMaintenanceModel(
            isDisabled: false,
            periodicInterval: .seconds(3600),
            continuationDelay: .milliseconds(1),
            observesWake: false,
            runSweep: {
                let count = runs.withLock { value -> Int in
                    value += 1
                    return value
                }
                if count == 1 {
                    do {
                        try await Task.sleep(for: .seconds(20))
                    } catch {
                        cancelled.withLock { $0 = true }
                    }
                }
                return AudioStorageMaintenanceResult()
            })
        defer { model.stop() }

        model.start()
        while runs.withLock({ $0 }) == 0 { await Task.yield() }
        model.yieldToUserStorageAction()
        let deadline = ContinuousClock.now + .seconds(5)
        while runs.withLock({ $0 }) < 2, ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(5))
        }
        await model.waitForSweep()

        #expect(cancelled.withLock { $0 })
        #expect(runs.withLock { $0 } == 2)
    }

    @Test(.timeLimit(.minutes(1)))
    func maintenanceModelRetriesASweepSkippedAsBusy() async {
        let runs = Mutex(0)
        let model = AudioStorageMaintenanceModel(
            isDisabled: false,
            periodicInterval: .seconds(3600),
            continuationDelay: .milliseconds(1),
            observesWake: false,
            runSweep: {
                let count = runs.withLock { value -> Int in
                    value += 1
                    return value
                }
                return AudioStorageMaintenanceResult(skippedBecauseBusy: count == 1)
            })
        defer { model.stop() }

        model.start()
        let deadline = ContinuousClock.now + .seconds(5)
        while runs.withLock({ $0 }) < 2, ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(5))
        }
        await model.waitForSweep()
        #expect(runs.withLock { $0 } == 2)
    }

    @Test
    func aTemporaryLibraryNeverAuditsTheRealAudioRoot() {
        let library = MeetingStore.defaultDatabaseURL.deletingLastPathComponent()
        let real = RecordingsLocation(
            defaultRoot: library, markerURL: library.appendingPathComponent("recordings-root.txt"))
        let scratch = FileManager.default.temporaryDirectory
        let redirected = RecordingsLocation(
            defaultRoot: scratch, markerURL: scratch.appendingPathComponent("recordings-root.txt"))

        #expect(!AppOrphanAudioFiles.canAudit(usesTemporaryStore: true, location: real))
        #expect(AppOrphanAudioFiles.canAudit(usesTemporaryStore: true, location: redirected))
        #expect(AppOrphanAudioFiles.canAudit(usesTemporaryStore: false, location: real))
    }

    @Test
    func discardingARecordingRemovesOnlyAnEmptyAudioFolder() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("pv-discard-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let empty = "Audio/\(UUID().uuidString)"
        let occupied = "Audio/\(UUID().uuidString)"
        for directory in [empty, occupied] {
            try FileManager.default.createDirectory(
                at: root.appendingPathComponent(directory), withIntermediateDirectories: true)
        }
        let capture = root.appendingPathComponent("\(occupied)/system.partial.caf")
        try Data([1]).write(to: capture)

        let files = AppRecordingAudioFiles(location: RecordingsLocation(
            defaultRoot: root,
            markerURL: root.appendingPathComponent("recordings-root.txt")))
        await files.removeEmptyAudioDirectory(empty)
        await files.removeEmptyAudioDirectory(occupied)

        #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent(empty).path))
        #expect(FileManager.default.fileExists(atPath: capture.path))
    }

    @Test
    func aCancelledBundleImportStillRemovesItsExtractedAudio() async throws {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("pv-bundle-cancel-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: base) }
        let stage = base.appendingPathComponent("stage", isDirectory: true)
        try FileManager.default.createDirectory(at: stage, withIntermediateDirectories: true)
        let staged = stage.appendingPathComponent("system.caf")
        try Data([1]).write(to: staged)
        let attachment = try ImportedMeetingBundleAttachment(
            name: "system", fileExtension: "caf", data: Data(), stagedFileURL: staged)
        let files = AppImportMeetingBundleFiles(root: base.appendingPathComponent("root", isDirectory: true))

        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await files.stageBundleAudio([attachment], meetingID: MeetingID())
        }
        await #expect(throws: CancellationError.self) { _ = try await task.value }
        #expect(!FileManager.default.fileExists(atPath: stage.path))
    }

    @Test
    func orphanCleanupRequiresConfirmationRefreshesFootprintAndNotifiesLedger() async {
        let client = StubAudioStorageClient(
            initialFootprint: RecordingStorageFootprint(
                totalAudioBytes: 50_000_000,
                compressibleMeetingCount: 0,
                compressibleRawBytes: 0,
                estimatedReclaimableBytes: 0,
                orphanDirectories: ["Audio/old-1", "Audio/old-2"],
                orphanBytes: 12_000_000),
            postBatchFootprint: RecordingStorageFootprint(
                totalAudioBytes: 38_000_000,
                compressibleMeetingCount: 0,
                compressibleRawBytes: 0,
                estimatedReclaimableBytes: 0,
                orphanBytes: 0),
            batchHandler: { _ in
                AudioBatchCompressionResult(
                    compressedCount: 0, skippedCount: 0, failedCount: 0,
                    totalCandidates: 0, bytesFreed: 0, wasCancelled: false, stoppedForRecording: false)
            })
        client.orphanCleanupResult = CleanOrphanAudioResult(
            trashedCount: 2, trashedBytes: 12_000_000, skippedCount: 0, failedCount: 0)
        let model = AudioStorageSettingsModel(client: client)
        await model.refresh()
        #expect(model.footprint?.orphanDirectoryCount == 2)

        model.requestOrphanCleanup()
        #expect(model.isShowingOrphanCleanupConfirmation == true)
        #expect(client.orphanCleanupCalls == 0)

        model.cancelOrphanCleanupConfirmation()
        #expect(model.isShowingOrphanCleanupConfirmation == false)
        #expect(client.orphanCleanupCalls == 0)

        model.requestOrphanCleanup()
        // A folder that ages in while the dialog is open was never confirmed.
        client.footprintOverride = RecordingStorageFootprint(
            totalAudioBytes: 50_000_000, compressibleMeetingCount: 0, compressibleRawBytes: 0,
            estimatedReclaimableBytes: 0, orphanDirectories: ["Audio/old-1", "Audio/old-2", "Audio/old-3"])
        await model.refresh()
        client.footprintOverride = nil
        model.confirmOrphanCleanup()
        await model.waitForOrphanCleanup()

        #expect(client.orphanCleanupCalls == 1)
        #expect(client.confirmedOrphans == ["Audio/old-1", "Audio/old-2"])
        #expect(model.footprint?.orphanDirectoryCount == 0)
        #expect(model.orphanCleanupStatus?.contains("2") == true)
        #expect(model.orphanCleanupStatus?.contains("macOS") == true)
        #expect(client.storageChangedNotifications == 1)
    }

    @Test(arguments: [true, false])
    func anOpenOrphanOfferIsWithdrawnOnceNothingBacksIt(footprintFails: Bool) async {
        func footprint(_ orphans: Set<String>) -> RecordingStorageFootprint {
            RecordingStorageFootprint(
                totalAudioBytes: 0, compressibleMeetingCount: 0, compressibleRawBytes: 0,
                estimatedReclaimableBytes: 0, orphanDirectories: orphans)
        }
        let client = StubAudioStorageClient(
            initialFootprint: footprint(["Audio/old-1"]),
            postBatchFootprint: footprint([]),
            batchHandler: { _ in
                AudioBatchCompressionResult(
                    compressedCount: 0, skippedCount: 0, failedCount: 0,
                    totalCandidates: 0, bytesFreed: 0, wasCancelled: false, stoppedForRecording: false)
            })
        let model = AudioStorageSettingsModel(client: client)
        await model.refresh()
        model.requestOrphanCleanup()

        if footprintFails {
            client.footprintFailure = CocoaError(.fileReadNoPermission)
        } else {
            client.footprintOverride = footprint([])
        }
        await model.refresh()
        #expect(!model.isShowingOrphanCleanupConfirmation)
        #expect(model.orphanCleanupOffer == nil)

        client.footprintFailure = nil
        client.footprintOverride = nil
        await model.refresh()
        #expect(model.footprint?.orphanDirectoryCount == 1)
        #expect(!model.isShowingOrphanCleanupConfirmation)
        model.confirmOrphanCleanup()
        await model.waitForOrphanCleanup()
        #expect(client.orphanCleanupCalls == 0)
    }

    @Test
    func recentBatchCompressionRequiresConfirmationAndUsesSnapshotDirectories() async {
        let client = StubAudioStorageClient(
            initialFootprint: RecordingStorageFootprint(
                totalAudioBytes: 120_000_000,
                compressibleMeetingCount: 0,
                compressibleRawBytes: 0,
                estimatedReclaimableBytes: 0,
                recentUncompressedMeetingCount: 2,
                recentUncompressedRawBytes: 120_000_000,
                recentEstimatedReclaimableBytes: 108_000_000,
                recentUncompressedDirectories: ["Audio/r1", "Audio/r2"]),
            postBatchFootprint: RecordingStorageFootprint(
                totalAudioBytes: 12_000_000,
                compressibleMeetingCount: 0,
                compressibleRawBytes: 0,
                estimatedReclaimableBytes: 0),
            batchHandler: { _ in
                AudioBatchCompressionResult(
                    compressedCount: 2, skippedCount: 0, failedCount: 0,
                    totalCandidates: 2, bytesFreed: 108_000_000,
                    wasCancelled: false, stoppedForRecording: false)
            })
        let model = AudioStorageSettingsModel(client: client)
        await model.refresh()

        model.requestRecentBatchCompression()
        #expect(model.isShowingRecentBatchConfirmation)
        #expect(client.batchCallCount == 0)

        model.cancelRecentBatchCompression()
        #expect(!model.isShowingRecentBatchConfirmation)
        #expect(model.recentBatchOffer == nil)
        #expect(client.batchCallCount == 0)

        model.requestRecentBatchCompression()
        // A new recent meeting appearing behind the open dialog was never confirmed.
        client.footprintOverride = RecordingStorageFootprint(
            totalAudioBytes: 180_000_000,
            compressibleMeetingCount: 0,
            compressibleRawBytes: 0,
            estimatedReclaimableBytes: 0,
            recentUncompressedMeetingCount: 3,
            recentUncompressedRawBytes: 180_000_000,
            recentEstimatedReclaimableBytes: 162_000_000,
            recentUncompressedDirectories: ["Audio/r1", "Audio/r2", "Audio/r3"])
        await model.refresh()
        client.footprintOverride = nil

        model.confirmRecentBatchCompression()
        await model.waitForBatch()

        #expect(client.batchCallCount == 1)
        #expect(client.lastBatchDirectories == ["Audio/r1", "Audio/r2"])
        #expect(client.lastBatchIncludeRecent == true)
        #expect(model.batchStatus?.contains("2") == true)
    }

    @Test
    func recentBatchCompressionPreservesStatusOnCancelAndCompressesOnlyRecentWhenMixed() async {
        var calls = 0
        let client = StubAudioStorageClient(
            initialFootprint: RecordingStorageFootprint(
                totalAudioBytes: 200_000_000,
                compressibleMeetingCount: 1,
                compressibleRawBytes: 100_000_000,
                estimatedReclaimableBytes: 90_000_000,
                recentUncompressedMeetingCount: 1,
                recentUncompressedRawBytes: 100_000_000,
                recentEstimatedReclaimableBytes: 90_000_000,
                recentUncompressedDirectories: ["Audio/r1"]),
            postBatchFootprint: RecordingStorageFootprint(
                totalAudioBytes: 110_000_000,
                compressibleMeetingCount: 0,
                compressibleRawBytes: 0,
                estimatedReclaimableBytes: 0,
                recentUncompressedMeetingCount: 1,
                recentUncompressedRawBytes: 100_000_000,
                recentEstimatedReclaimableBytes: 90_000_000,
                recentUncompressedDirectories: ["Audio/r1"]),
            batchHandler: { _ in
                calls += 1
                return AudioBatchCompressionResult(
                    compressedCount: 1, skippedCount: 0, failedCount: 0,
                    totalCandidates: 1, bytesFreed: 90_000_000,
                    wasCancelled: false, stoppedForRecording: false)
            })
        let model = AudioStorageSettingsModel(client: client)
        await model.refresh()

        model.startBatchCompression()
        await model.waitForBatch()
        let priorStatus = model.batchStatus
        #expect(priorStatus?.contains("1") == true)

        model.requestRecentBatchCompression()
        #expect(model.isShowingRecentBatchConfirmation)
        #expect(model.batchStatus == priorStatus)

        model.cancelRecentBatchCompression()
        #expect(model.batchStatus == priorStatus)
        #expect(calls == 1)

        // With both aged and recent present before any batch runs, confirming recent still targets only recent.
        client.footprintOverride = RecordingStorageFootprint(
            totalAudioBytes: 200_000_000,
            compressibleMeetingCount: 1,
            compressibleRawBytes: 100_000_000,
            estimatedReclaimableBytes: 90_000_000,
            recentUncompressedMeetingCount: 1,
            recentUncompressedRawBytes: 100_000_000,
            recentEstimatedReclaimableBytes: 90_000_000,
            recentUncompressedDirectories: ["Audio/r1"])
        await model.refresh()
        client.footprintOverride = nil

        model.requestRecentBatchCompression()
        model.confirmRecentBatchCompression()
        await model.waitForBatch()

        #expect(calls == 2)
        #expect(client.lastBatchDirectories == ["Audio/r1"])
        #expect(client.lastBatchIncludeRecent == true)
    }

    @Test(arguments: [0, 1, 2, 3])
    func staleRecentBatchOfferIsWithdrawnWhenFootprintHasNoRecentOrFails(mode: Int) async {
        let initial = RecordingStorageFootprint(
            totalAudioBytes: 50_000_000,
            compressibleMeetingCount: 0,
            compressibleRawBytes: 0,
            estimatedReclaimableBytes: 0,
            recentUncompressedMeetingCount: 1,
            recentUncompressedRawBytes: 50_000_000,
            recentEstimatedReclaimableBytes: 45_000_000,
            recentUncompressedDirectories: ["Audio/r1"])
        let client = StubAudioStorageClient(
            initialFootprint: initial,
            postBatchFootprint: RecordingStorageFootprint(
                totalAudioBytes: 0, compressibleMeetingCount: 0,
                compressibleRawBytes: 0, estimatedReclaimableBytes: 0),
            batchHandler: { _ in
                AudioBatchCompressionResult(
                    compressedCount: 0, skippedCount: 0, failedCount: 0,
                    totalCandidates: 0, bytesFreed: 0, wasCancelled: false, stoppedForRecording: false)
            })
        let model = AudioStorageSettingsModel(client: client)
        await model.refresh()
        model.requestRecentBatchCompression()
        #expect(model.isShowingRecentBatchConfirmation)

        switch mode {
        case 0:
            client.footprintOverride = RecordingStorageFootprint(
                totalAudioBytes: 0, compressibleMeetingCount: 0,
                compressibleRawBytes: 0, estimatedReclaimableBytes: 0)
        case 1:
            client.footprintOverride = RecordingStorageFootprint(
                totalAudioBytes: 50_000_000, compressibleMeetingCount: 0,
                compressibleRawBytes: 0, estimatedReclaimableBytes: 0,
                unavailableCustomRootPath: "/Volumes/Unplugged/Portavoz",
                recentUncompressedMeetingCount: 1,
                recentUncompressedRawBytes: 50_000_000,
                recentEstimatedReclaimableBytes: 45_000_000,
                recentUncompressedDirectories: ["Audio/r1"])
        case 2:
            client.footprintFailure = CocoaError(.fileReadNoPermission)
        default:
            // Replaced with a different recent meeting; the snapshotted offer has zero overlap.
            client.footprintOverride = RecordingStorageFootprint(
                totalAudioBytes: 50_000_000, compressibleMeetingCount: 0,
                compressibleRawBytes: 0, estimatedReclaimableBytes: 0,
                recentUncompressedMeetingCount: 1,
                recentUncompressedRawBytes: 50_000_000,
                recentEstimatedReclaimableBytes: 45_000_000,
                recentUncompressedDirectories: ["Audio/r2"])
        }
        await model.refresh()
        #expect(!model.isShowingRecentBatchConfirmation)
        #expect(model.recentBatchOffer == nil)

        client.footprintOverride = nil
        client.footprintFailure = nil
        model.confirmRecentBatchCompression()
        await model.waitForBatch()
        #expect(client.batchCallCount == 0)
    }

    // MARK: - Default folder while the custom root comes and goes

    /// A custom root holding one recording, plus a model that reads the real disk.
    private func makeCustomRoot() throws -> (
        base: URL, location: RecordingsLocation, custom: URL, unplugged: URL,
        client: StubAudioStorageClient, model: AudioStorageSettingsModel
    ) {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("default-folder-\(UUID().uuidString)", isDirectory: true)
        let custom = base.appendingPathComponent("Drive", isDirectory: true)
        try FileManager.default.createDirectory(
            at: custom.appendingPathComponent("Audio/x"), withIntermediateDirectories: true)
        try Data([1]).write(to: custom.appendingPathComponent("Audio/x/system.caf"))
        let location = RecordingsLocation(root: base.appendingPathComponent("Default", isDirectory: true))
        try FileManager.default.createDirectory(at: location.defaultRoot, withIntermediateDirectories: true)
        try location.setRoot(custom)
        let empty = RecordingStorageFootprint(
            totalAudioBytes: 0, compressibleMeetingCount: 0,
            compressibleRawBytes: 0, estimatedReclaimableBytes: 0)
        let client = StubAudioStorageClient(initialFootprint: empty, postBatchFootprint: empty) { _ in
            throw CancellationError()
        }
        client.recordings = location
        return (
            base, location, custom, base.appendingPathComponent("Unplugged", isDirectory: true),
            client, AudioStorageSettingsModel(client: client))
    }

    @Test
    func defaultFolderAsksWhenTheDriveWasUnpluggedAfterTheLastRefresh() async throws {
        let (base, location, custom, unplugged, client, model) = try makeCustomRoot()
        defer { try? FileManager.default.removeItem(at: base) }
        await model.refresh()
        #expect(!model.isCustomRootUnavailable)
        try FileManager.default.moveItem(at: custom, to: unplugged)

        model.requestDefaultFolder()
        await model.waitForMigration()
        #expect(model.disconnectedRootToForget == custom.path)
        #expect(location.configuredCustomRoot() != nil, "nothing changes until the user confirms")

        model.cancelDefaultFolder()
        await model.refreshIfRootAvailabilityChanged()
        #expect(client.footprintLoads == 2, "the figures must not describe the connected folder")

        model.requestDefaultFolder()
        await model.waitForMigration()
        #expect(client.footprintLoads == 2, "nothing changed since the last scan")
        model.confirmDefaultFolder()
        await model.waitForMigration()
        #expect(location.configuredCustomRoot() == nil)
        #expect(!model.isCustomRootUnavailable)
        #expect(!model.isBusy)
    }

    @Test
    func confirmingAfterTheDriveCameBackKeepsItsRecordings() async throws {
        let (base, location, custom, unplugged, _, model) = try makeCustomRoot()
        defer { try? FileManager.default.removeItem(at: base) }
        try FileManager.default.moveItem(at: custom, to: unplugged)
        await model.refresh()
        #expect(!model.canChangeLocation)
        model.requestDefaultFolder()
        await model.waitForMigration()
        #expect(model.disconnectedRootToForget != nil)
        try FileManager.default.moveItem(at: unplugged, to: custom)

        model.confirmDefaultFolder()
        await model.waitForMigration()
        #expect(location.currentRoot().path == custom.path)
        #expect(FileManager.default.fileExists(atPath: custom.appendingPathComponent("Audio/x/system.caf").path))
        #expect(model.canChangeLocation)
        #expect(model.migrationStatus == nil)
    }

    @Test
    func reconnectingTheDriveReenablesChangeAndWithdrawsTheDialog() async throws {
        let (base, _, custom, unplugged, _, model) = try makeCustomRoot()
        defer { try? FileManager.default.removeItem(at: base) }
        try FileManager.default.moveItem(at: custom, to: unplugged)
        await model.refresh()
        model.requestDefaultFolder()
        await model.waitForMigration()
        try FileManager.default.moveItem(at: unplugged, to: custom)

        await model.refreshIfRootAvailabilityChanged()
        #expect(model.canChangeLocation)
        #expect(model.disconnectedRootToForget == nil)
    }

    @Test
    func defaultFolderMovesRecordingsOnlyFromAConnectedDrive() async throws {
        let (base, location, _, _, _, model) = try makeCustomRoot()
        defer { try? FileManager.default.removeItem(at: base) }
        await model.refresh()
        model.requestDefaultFolder()
        await model.waitForMigration()
        #expect(model.disconnectedRootToForget == nil)
        #expect(!location.isCustom)
        #expect(FileManager.default.fileExists(
            atPath: location.defaultRoot.appendingPathComponent("Audio/x/system.caf").path))
    }

    @Test
    func theAppForgetsTheDisconnectedRootOnDisk() async throws {
        let services = try AppServices(arguments: ["-use-temp-store"], environment: [:])
        let location = services.recordingsLocation
        defer { try? FileManager.default.removeItem(at: location.defaultRoot) }
        try FileManager.default.createDirectory(at: location.defaultRoot, withIntermediateDirectories: true)
        let missing = location.defaultRoot.appendingPathComponent("Unplugged", isDirectory: true)
        try location.setRoot(missing)

        #expect(await services.recordingStorageLocation().unavailableCustomRootPath == missing.path)

        let updated = try await services.updateRecordingStorage(.forgetUnavailableRoot) { _ in }
        #expect(location.configuredCustomRoot() == nil)
        #expect(updated.location.unavailableCustomRootPath == nil)
    }

    @Test
    func forgetRootMessageWarnsAboutAutomaticDeletionOnlyWhenItIsOn() {
        let kept = AudioStorageSettingsModel.forgetRootMessage(path: "/Volumes/X", retention: .keep)
        let expiring = AudioStorageSettingsModel.forgetRootMessage(path: "/Volumes/X", retention: .after30Days)
        #expect(kept.contains("/Volumes/X"))
        #expect(expiring.hasPrefix(kept))
        #expect(expiring.count > kept.count)
    }

    private func writeMonoCAF(to url: URL, seconds: Double) throws {
        let rate = 16_000.0
        let format = try #require(AVAudioFormat(
            commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 1, interleaved: false))
        let frames = AVAudioFrameCount(rate * seconds)
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames))
        buffer.frameLength = frames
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

@MainActor
private final class StubAudioStorageClient: AudioStorageSettingsClient {
    let initialFootprint: RecordingStorageFootprint
    let postBatchFootprint: RecordingStorageFootprint
    let batchHandler: @MainActor (@escaping @MainActor (AudioBatchCompressionProgress) -> Void) async throws -> AudioBatchCompressionResult
    private(set) var completedBatch = false
    private(set) var footprintLoads = 0
    var footprintLoadStarted: Bool { footprintLoads > 0 }
    var footprintFailure: (any Error)?
    var footprintOverride: RecordingStorageFootprint?
    var footprintGate: ContinuationGate?
    private(set) var storageChangedNotifications = 0
    var savedAutoCompression: AudioAutoCompressionSetting = .manual
    var savedRetention: AudioRetentionSetting = .keep
    var affectedRetentionCount = 0
    var orphanCleanupResult = CleanOrphanAudioResult()
    private(set) var orphanCleanupCalls = 0
    private(set) var confirmedOrphans: Set<String> = []
    private(set) var maintenanceSchedules = 0
    private(set) var batchCallCount = 0
    private(set) var lastBatchDirectories: [String]?
    private(set) var lastBatchIncludeRecent: Bool?

    init(
        initialFootprint: RecordingStorageFootprint,
        postBatchFootprint: RecordingStorageFootprint,
        batchHandler: @escaping @MainActor (@escaping @MainActor (AudioBatchCompressionProgress) -> Void) async throws -> AudioBatchCompressionResult
    ) {
        self.initialFootprint = initialFootprint
        self.postBatchFootprint = postBatchFootprint
        self.batchHandler = batchHandler
    }

    /// When set, location reads and moves act on this real location.
    var recordings: RecordingsLocation?

    func loadLocation() async -> RecordingStorageLocation {
        if let recordings {
            return RecordingStorageLocation(
                currentRoot: recordings.currentRoot(),
                defaultRoot: recordings.defaultRoot,
                isCustom: recordings.isCustom,
                unavailableCustomRootPath: recordings.unavailableConfiguredRoot()?.path)
        }
        let url = URL(fileURLWithPath: "/tmp/portavoz-stub")
        return RecordingStorageLocation(currentRoot: url, defaultRoot: url, isCustom: false)
    }

    func loadFootprint() async throws -> RecordingStorageFootprint {
        // Like the real scanner, a cancelled caller gets no footprint.
        try Task.checkCancellation()
        if let footprintFailure { throw footprintFailure }
        // The scan reads the library before any slow work, as the real scanner does.
        let snapshot = footprintOverride ?? (completedBatch ? postBatchFootprint : initialFootprint)
        footprintLoads += 1
        if let gate = footprintGate {
            footprintGate = nil
            await gate.wait()
        }
        return snapshot
    }

    func moveStorage(
        to destination: URL?,
        progress: @escaping @MainActor (RecordingStorageProgress) -> Void
    ) async throws -> (location: RecordingStorageLocation, recordingCount: Int) {
        let moved = try recordings?.migrateRoot(to: destination) ?? 0
        return (await loadLocation(), moved)
    }

    func forgetUnavailableRoot() async throws -> RecordingStorageLocation {
        try recordings?.forgetUnavailableRoot()
        return await loadLocation()
    }

    func compressBatch(
        directories: [String]?,
        includeRecent: Bool,
        progress: @escaping @MainActor (AudioBatchCompressionProgress) -> Void
    ) async throws -> AudioBatchCompressionResult {
        batchCallCount += 1
        lastBatchDirectories = directories
        lastBatchIncludeRecent = includeRecent
        let result = try await batchHandler(progress)
        completedBatch = true
        return result
    }

    func cleanOrphanAudioDirectories(_ confirmed: Set<String>) async throws -> CleanOrphanAudioResult {
        confirmedOrphans = confirmed
        orphanCleanupCalls += 1
        completedBatch = true
        return orphanCleanupResult
    }

    func loadAutoCompression() -> AudioAutoCompressionSetting {
        savedAutoCompression
    }

    func saveAutoCompression(_ setting: AudioAutoCompressionSetting) {
        savedAutoCompression = setting
    }

    func loadRetention() -> AudioRetentionSetting {
        savedRetention
    }

    func saveRetention(_ setting: AudioRetentionSetting) {
        savedRetention = setting
    }

    func countExpiredAudioCandidates(for setting: AudioRetentionSetting) async throws -> Int {
        affectedRetentionCount
    }

    func scheduleMaintenanceSweep() {
        maintenanceSchedules += 1
    }

    func notifyStorageChanged() {
        storageChangedNotifications += 1
    }
}

private final class ContinuationGate: Sendable {
    private let state = Mutex<(resumed: Bool, continuation: CheckedContinuation<Void, Never>?)>((false, nil))

    func wait() async {
        await withCheckedContinuation { continuation in
            let shouldResumeNow = state.withLock { current -> Bool in
                if current.resumed { return true }
                current.continuation = continuation
                return false
            }
            if shouldResumeNow { continuation.resume() }
        }
    }

    func resume() {
        let pending = state.withLock { current -> CheckedContinuation<Void, Never>? in
            current.resumed = true
            let cont = current.continuation
            current.continuation = nil
            return cont
        }
        pending?.resume()
    }
}
