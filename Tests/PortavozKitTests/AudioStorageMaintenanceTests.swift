import AVFoundation
import ApplicationKit
import AudioPlaybackKit
import Foundation
import GRDB
import IntegrationsKit
import PortavozCore
@testable import StorageKit
import Synchronization
import Testing

struct AudioStorageMaintenanceTests {
    @Test
    func unknownStoredPolicyValuesDecodeToSafeDefaultsAndStayOutOfPortableSettings() {
        #expect(AudioAutoCompressionSetting.decode(rawValue: nil) == .manual)
        #expect(AudioAutoCompressionSetting.decode(rawValue: "") == .manual)
        #expect(AudioAutoCompressionSetting.decode(rawValue: "afterProcessing") == .manual)
        #expect(AudioAutoCompressionSetting.decode(rawValue: "999") == .manual)
        #expect(AudioAutoCompressionSetting.decode(rawValue: "7") == .after7Days)
        #expect(AudioAutoCompressionSetting.decode(rawValue: "30") == .after30Days)

        #expect(AudioRetentionSetting.decode(rawValue: nil) == .keep)
        #expect(AudioRetentionSetting.decode(rawValue: "") == .keep)
        #expect(AudioRetentionSetting.decode(rawValue: "1") == .keep)
        #expect(AudioRetentionSetting.decode(rawValue: "deleteNow") == .keep)
        #expect(AudioRetentionSetting.decode(rawValue: "30") == .after30Days)
        #expect(AudioRetentionSetting.decode(rawValue: "90") == .after90Days)
        #expect(AudioRetentionSetting.decode(rawValue: "180") == .after180Days)
        #expect(AudioRetentionSetting.decode(rawValue: "365") == .after365Days)

        // Enabling or shortening asks for confirmation; lengthening or turning off does not.
        #expect(AudioRetentionSetting.after30Days.requiresConfirmation(changingFrom: .keep) == true)
        #expect(AudioRetentionSetting.after365Days.requiresConfirmation(changingFrom: .keep) == true)
        #expect(AudioRetentionSetting.after30Days.requiresConfirmation(changingFrom: .after90Days) == true)
        #expect(AudioRetentionSetting.after90Days.requiresConfirmation(changingFrom: .after30Days) == false)
        #expect(AudioRetentionSetting.keep.requiresConfirmation(changingFrom: .after30Days) == false)
        #expect(AudioRetentionSetting.after90Days.requiresConfirmation(changingFrom: .after90Days) == false)

        let portableKeys = Set(PortableSettingsKey.allCases.map(\.rawValue))
        #expect(!portableKeys.contains(AudioAutoCompressionSetting.defaultsKey))
        #expect(!portableKeys.contains(AudioRetentionSetting.defaultsKey))
        #expect(!portableKeys.contains("audioAutoCompression"))
        #expect(!portableKeys.contains("audioRetention"))
    }

    @Test
    func importWithOldSourceDateIsProtectedByLocalSettledAnchorClockAcrossAllConsumers() async throws {
        let store = try MeetingStore.inMemory()
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let fourHundredDaysAgo = now.addingTimeInterval(-400 * 86_400)
        let tenDaysAgo = now.addingTimeInterval(-10 * 86_400)

        let id = MeetingID()
        let dir = "Audio/\(id.rawValue.uuidString)"
        let meeting = Meeting(
            id: id,
            title: "Imported Historical Call",
            startedAt: fourHundredDaysAgo,
            endedAt: fourHundredDaysAgo.addingTimeInterval(1_800),
            audioDirectory: dir,
            lifecycleState: .ready,
            transcriptRevision: 1)
        try await store.save(meeting)
        // Simulate an import created 10 days ago on this Mac whose recording date was 400 days ago.
        try await store.database.write { db in
            try db.execute(
                sql: "UPDATE meeting SET createdAt = ? WHERE id = ?",
                arguments: [tenDaysAgo, id.rawValue.uuidString])
        }

        let retention30Cutoff = now.addingTimeInterval(-30 * 86_400)
        let retention7Cutoff = now.addingTimeInterval(-7 * 86_400)

        // 10 days since local import < 30 days → NOT expired for retention or confirmation count.
        #expect(try await store.audioRetentionCandidates(olderThan: retention30Cutoff).isEmpty)
        #expect(try await CountExpiredAudioCandidates(store: store).execute((.after30Days, now)) == 0)

        // 10 days >= 7 days → eligible for 7-day auto-compression, NOT 30-day auto-compression.
        let candidates = try await store.audioCompressionCandidates()
        let candidate = try #require(candidates.first(where: { $0.meetingID == id }))
        #expect(candidate.settledAnchorDate <= retention7Cutoff)
        #expect(candidate.settledAnchorDate > retention30Cutoff)

        // Advance clock by 21 more days (31 days since local import) → now eligible for 30-day retention!
        let later = now.addingTimeInterval(21 * 86_400)
        let laterCutoff = later.addingTimeInterval(-30 * 86_400)
        #expect(try await store.audioRetentionCandidates(olderThan: laterCutoff).map(\.meetingID) == [id])
        #expect(try await CountExpiredAudioCandidates(store: store).execute((.after30Days, later)) == 1)
    }

    @Test
    func maxSucceededJobFinishedAtProtectsSyncReplayedOldCreatedAt() async throws {
        let store = try MeetingStore.inMemory()
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let sixtyDaysAgo = now.addingTimeInterval(-60 * 86_400)
        let fiveDaysAgo = now.addingTimeInterval(-5 * 86_400)

        let id = MeetingID()
        let dir = "Audio/\(id.rawValue.uuidString)"
        try await store.save(Meeting(
            id: id,
            title: "Replayed CreatedAt",
            startedAt: sixtyDaysAgo,
            endedAt: sixtyDaysAgo.addingTimeInterval(600),
            audioDirectory: dir,
            lifecycleState: .ready,
            transcriptRevision: 1))
        try await store.database.write { db in
            try db.execute(
                sql: "UPDATE meeting SET createdAt = ? WHERE id = ?",
                arguments: [sixtyDaysAgo, id.rawValue.uuidString])
            try db.execute(
                sql: """
                    INSERT INTO processingJob (
                        id, meetingID, kind, state, priority, progress, attempt, maxAttempts,
                        inputFingerprint, createdAt, updatedAt, startedAt, finishedAt
                    ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                    """,
                arguments: [
                    UUID().uuidString, id.rawValue.uuidString,
                    ProcessingJobKind.summary.rawValue, ProcessingJobState.succeeded.rawValue,
                    0, 1.0, 1, 3, "fp-1",
                    fiveDaysAgo, fiveDaysAgo, fiveDaysAgo, fiveDaysAgo
                ])
        }

        let cutoff30 = now.addingTimeInterval(-30 * 86_400)
        #expect(try await store.audioRetentionCandidates(olderThan: cutoff30).isEmpty)
        #expect(try await CountExpiredAudioCandidates(store: store).execute((.after30Days, now)) == 0)
    }

    @Test
    func hardenedRemoveAudioDirectoryRejectsTraversalAndSymlinksAndPrunesNestedImportParents() throws {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("pv-remove-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }

        let root = base.appendingPathComponent("root", isDirectory: true)
        let outside = base.appendingPathComponent("outside", isDirectory: true)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        let outsideFile = outside.appendingPathComponent("secret.txt")
        try Data("keep".utf8).write(to: outsideFile)

        // Invalid paths must fail before touching disk.
        for bad in ["", "/", "/Audio/abc", "Audio/abc/", "Audio/../outside", "Other/abc", "Audio/a\\b", "Audio/."] {
            #expect(throws: AudioDirectoryRemovalError.self) {
                try RecordingsLocation.removeAudioDirectory(bad, in: [root])
            }
        }

        // Symlinked target directory must be rejected without touching the symlink destination.
        let audioDir = root.appendingPathComponent("Audio", isDirectory: true)
        try FileManager.default.createDirectory(at: audioDir, withIntermediateDirectories: true)
        let symlinkTarget = audioDir.appendingPathComponent("linked-meeting")
        try FileManager.default.createSymbolicLink(at: symlinkTarget, withDestinationURL: outside)
        #expect(throws: AudioDirectoryRemovalError.self) {
            try RecordingsLocation.removeAudioDirectory("Audio/linked-meeting", in: [root])
        }
        #expect(FileManager.default.fileExists(atPath: outsideFile.path))

        // Nested import directory `Audio/<m>/Imports/<c>` removes target AND prunes empty parents below Audio/.
        let nested = root.appendingPathComponent("Audio/meeting-1/Imports/copy-1", isDirectory: true)
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        try Data("audio".utf8).write(to: nested.appendingPathComponent("system.m4a"))
        try RecordingsLocation.removeAudioDirectory("Audio/meeting-1/Imports/copy-1", in: [root])
        #expect(!FileManager.default.fileExists(atPath: nested.path))
        #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("Audio/meeting-1/Imports").path))
        #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("Audio/meeting-1").path))
        #expect(FileManager.default.fileExists(atPath: audioDir.path))

        // A refusal in one root still removes the same directory from the other root.
        let fallback = base.appendingPathComponent("fallback", isDirectory: true)
        let fallbackCopy = fallback.appendingPathComponent("Audio/linked-meeting", isDirectory: true)
        try FileManager.default.createDirectory(at: fallbackCopy, withIntermediateDirectories: true)
        #expect(throws: AudioDirectoryRemovalError.self) {
            try RecordingsLocation.removeAudioDirectory("Audio/linked-meeting", in: [root, fallback])
        }
        #expect(!FileManager.default.fileExists(atPath: fallbackCopy.path))
        #expect(FileManager.default.fileExists(atPath: outsideFile.path))
    }

    @Test
    func retentionRemovesNestedAudioPreservesTranscriptSearchVoiceStripAndLeavesSyncUntouched() async throws {
        let store = try MeetingStore.inMemory()
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("pv-retention-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }

        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let oldDate = now.addingTimeInterval(-45 * 86_400)
        let id = MeetingID()
        let copyID = UUID()
        let relativeDir = "Audio/\(id.rawValue.uuidString)/Imports/\(copyID.uuidString)"
        let absDir = base.appendingPathComponent(relativeDir, isDirectory: true)
        try FileManager.default.createDirectory(at: absDir, withIntermediateDirectories: true)
        let fileURL = absDir.appendingPathComponent("system.caf")
        try writeMonoCAF(to: fileURL, seconds: 2)

        let meeting = Meeting(
            id: id,
            title: "Retention Preserved Meeting",
            startedAt: oldDate,
            endedAt: oldDate.addingTimeInterval(600),
            audioDirectory: relativeDir,
            retention: .keep,
            lifecycleState: .ready,
            transcriptRevision: 1)
        try await store.save(meeting)
        let speaker = Speaker(meetingID: id, label: "S1", displayName: "Alex", isMe: false)
        try await store.save([speaker])
        let segment = TranscriptSegment(
            meetingID: id,
            speakerID: speaker.id,
            channel: .system,
            text: "Quarterly retention verification phrase.",
            startTime: 10,
            endTime: 25,
            isFinal: true)
        try await store.save([segment])
        try await store.database.write { db in
            try db.execute(
                sql: "UPDATE meeting SET createdAt = ? WHERE id = ?",
                arguments: [oldDate, id.rawValue.uuidString])
            var importRequest = AudioImportRequest(
                meetingID: id,
                copyID: copyID,
                title: "Retention Preserved Meeting",
                fileExtension: "caf",
                sourceByteCount: 64_000,
                sourceModifiedAt: oldDate,
                sourceBookmark: Data("bookmark".utf8),
                preferences: ImportMeetingPreferencesSnapshot(
                    transcriptLanguage: .automatic,
                    summaryLanguage: .followSpokenLanguage,
                    summaryFallbackLanguage: .english,
                    vocabulary: []))
            let jobID = UUID().uuidString
            var inputRecord = try AudioImportInputRecord.admission(importRequest)
            inputRecord.jobID = jobID
            importRequest.sourceBookmark = nil
            importRequest.copiedAudioDirectory = relativeDir
            importRequest.copiedAudioDigest = String(repeating: "a", count: 64)
            try inputRecord.replacePayload(importRequest)
            try db.execute(
                sql: """
                    INSERT INTO processingJob (
                        id, meetingID, kind, state, priority, progress, attempt, maxAttempts,
                        inputFingerprint, createdAt, updatedAt, startedAt, finishedAt
                    ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                    """,
                arguments: [
                    jobID, id.rawValue.uuidString,
                    ProcessingJobKind.audioImport.rawValue, ProcessingJobState.succeeded.rawValue,
                    0, 1.0, 1, 3, inputRecord.inputFingerprint, oldDate, oldDate, oldDate, oldDate
                ])
            try inputRecord.insert(db)
            try db.execute(
                sql: """
                    INSERT INTO audioAsset (
                        id, meetingID, channel, role, relativePath, container, codec,
                        sampleRate, channelCount, durationSeconds, byteCount, sha256,
                        healthStatus, createdAt, updatedAt
                    ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                    """,
                arguments: [
                    UUID().uuidString, id.rawValue.uuidString,
                    AudioChannel.system.rawValue, AudioAssetRole.capture.rawValue,
                    "\(relativeDir)/system.caf", "caf", "pcm",
                    16_000.0, 1, 600.0, 64_000, String(repeating: "b", count: 64),
                    AudioAssetHealthStatus.healthy.rawValue, oldDate, oldDate
                ])
        }

        let syncGenBefore: Int? = try await store.database.read { db in
            try Int.fetchOne(
                db,
                sql: "SELECT localGeneration FROM meetingSyncState WHERE meetingID = ?",
                arguments: [id.rawValue.uuidString])
        }

        let location = RecordingsLocation(
            defaultRoot: base,
            markerURL: base.appendingPathComponent("recordings-root.txt"))
        let maintenance = makeMaintenance(store: store, root: base, location: location)
        let result = try await maintenance.execute(RunAudioStorageMaintenanceRequest(
            autoCompression: .manual,
            retention: .after30Days,
            now: now))

        #expect(result.deletedAudioCount == 1)
        #expect(result.compressedCount == 0)
        #expect(!FileManager.default.fileExists(atPath: absDir.path))
        #expect(!FileManager.default.fileExists(atPath: base.appendingPathComponent("Audio/\(id.rawValue.uuidString)").path))

        let updatedDetail = try #require(try await store.detail(id))
        #expect(updatedDetail.meeting.audioDirectory == nil)
        #expect(updatedDetail.meeting.retention == .keep)

        let liveAssetCount: Int = try await store.database.read { db in
            try Int.fetchOne(
                db,
                sql: "SELECT COUNT(*) FROM audioAsset WHERE meetingID = ? AND deletedAt IS NULL",
                arguments: [id.rawValue.uuidString]) ?? -1
        }
        #expect(liveAssetCount == 0)

        let syncGenAfter: Int? = try await store.database.read { db in
            try Int.fetchOne(
                db,
                sql: "SELECT localGeneration FROM meetingSyncState WHERE meetingID = ?",
                arguments: [id.rawValue.uuidString])
        }
        #expect(syncGenAfter == syncGenBefore)

        // Voice strip falls back to endedAt - startedAt (600 s) when all audioAsset rows are tombstoned.
        let strips = try await store.voiceColumns(for: [id])
        let strip = try #require(strips[id])
        #expect(strip.duration == 600)

        // FTS5 search and Markdown export keep working after audio retention.
        let hits = try await store.search("verification", limit: 10)
        #expect(hits.contains(where: { $0.meetingID == id }))
        let markdown = MeetingExporter.markdown(
            meeting: updatedDetail.meeting,
            speakers: updatedDetail.speakers,
            segments: updatedDetail.segments)
        #expect(markdown.contains("Quarterly retention verification phrase."))
    }

    @Test
    func retentionPausesWithZeroDBOrDiskChangesWhenCustomRootIsUnavailable() async throws {
        let store = try MeetingStore.inMemory()
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("pv-unmounted-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }

        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let oldDate = now.addingTimeInterval(-60 * 86_400)
        let id = MeetingID()
        let dir = "Audio/\(id.rawValue.uuidString)"
        let absDir = base.appendingPathComponent(dir, isDirectory: true)
        try FileManager.default.createDirectory(at: absDir, withIntermediateDirectories: true)
        try writeMonoCAF(to: absDir.appendingPathComponent("system.caf"), seconds: 1)

        try await store.save(Meeting(
            id: id, title: "Old Call", startedAt: oldDate, endedAt: oldDate.addingTimeInterval(60),
            audioDirectory: dir, lifecycleState: .ready, transcriptRevision: 1))
        try await store.database.write { db in
            try db.execute(
                sql: "UPDATE meeting SET createdAt = ? WHERE id = ?",
                arguments: [oldDate, id.rawValue.uuidString])
        }

        let location = RecordingsLocation(
            defaultRoot: base,
            markerURL: base.appendingPathComponent("recordings-root.txt"))
        try location.setRoot(base.appendingPathComponent("disconnected-volume", isDirectory: true))

        let maintenance = makeMaintenance(store: store, root: base, location: location)
        let result = try await maintenance.execute(RunAudioStorageMaintenanceRequest(
            autoCompression: .after7Days,
            retention: .after30Days,
            now: now))

        #expect(result.pausedForUnavailableRoot == true)
        #expect(result.deletedAudioCount == 0)
        #expect(result.compressedCount == 0)
        #expect(try await store.detail(id)?.meeting.audioDirectory == dir)
        #expect(FileManager.default.fileExists(atPath: absDir.appendingPathComponent("system.caf").path))
    }

    @Test
    func autoCompressionRespectsAgeLeaseBudgetCaptureGateAndMutex() async throws {
        let store = try MeetingStore.inMemory()
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("pv-auto-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }

        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let tenDaysAgo = now.addingTimeInterval(-10 * 86_400)
        let twoDaysAgo = now.addingTimeInterval(-2 * 86_400)

        let oldA = MeetingID()
        let oldB = MeetingID()
        let fresh = MeetingID()
        for (id, date) in [(oldA, tenDaysAgo), (oldB, tenDaysAgo.addingTimeInterval(60)), (fresh, twoDaysAgo)] {
            let dir = "Audio/\(id.rawValue.uuidString)"
            let absDir = base.appendingPathComponent(dir, isDirectory: true)
            try FileManager.default.createDirectory(at: absDir, withIntermediateDirectories: true)
            try writeMonoCAF(to: absDir.appendingPathComponent("system.caf"), seconds: 1)
            try await store.save(Meeting(
                id: id, title: "Call", startedAt: date, endedAt: date.addingTimeInterval(60),
                audioDirectory: dir, lifecycleState: .ready, transcriptRevision: 1))
            try await store.database.write { db in
                try db.execute(
                    sql: "UPDATE meeting SET createdAt = ? WHERE id = ?",
                    arguments: [date, id.rawValue.uuidString])
            }
        }

        let location = RecordingsLocation(
            defaultRoot: base,
            markerURL: base.appendingPathComponent("recordings-root.txt"))
        let leases = MeetingAudioPlaybackLeaseRegistry()
        let mutex = RecordingStorageOperationMutex()

        // Capture gate pauses immediately.
        let pausedSweep = makeMaintenance(
            store: store, root: base, location: location, leases: leases, mutex: mutex,
            gate: DurableMaintenanceGate { _, _ in .pause })
        let paused = try await pausedSweep.execute(RunAudioStorageMaintenanceRequest(
            autoCompression: .after7Days, retention: .keep, now: now))
        #expect(paused.pausedForCapture == true)
        #expect(paused.compressedCount == 0)

        // Busy mutex skips cleanly.
        #expect(mutex.tryAcquire(.folderMigration))
        let normalSweep = makeMaintenance(
            store: store, root: base, location: location, leases: leases, mutex: mutex)
        let busy = try await normalSweep.execute(RunAudioStorageMaintenanceRequest(
            autoCompression: .after7Days, retention: .keep, now: now))
        #expect(busy.skippedBecauseBusy == true)
        mutex.release(.folderMigration)

        // Lease on oldA skips oldA; budget of 1 compresses oldB and stops; fresh is too new.
        let leaseToken = try #require(leases.acquire(relativeAudioDirectory: "Audio/\(oldA.rawValue.uuidString)"))
        let first = try await normalSweep.execute(RunAudioStorageMaintenanceRequest(
            autoCompression: .after7Days,
            retention: .keep,
            now: now,
            budget: AudioStorageMaintenanceBudget(maxMeetingsPerSweep: 1, maxDurationSeconds: 60)))
        #expect(first.skippedCount == 1)
        #expect(first.compressedCount == 1)
        #expect(FileManager.default.fileExists(
            atPath: base.appendingPathComponent("Audio/\(oldA.rawValue.uuidString)/system.caf").path))
        #expect(FileManager.default.fileExists(
            atPath: base.appendingPathComponent("Audio/\(oldB.rawValue.uuidString)/system.m4a").path))
        #expect(FileManager.default.fileExists(
            atPath: base.appendingPathComponent("Audio/\(fresh.rawValue.uuidString)/system.caf").path))

        // Release lease → next sweep compresses oldA while leaving fresh uncompressed.
        leases.release(leaseToken)
        let second = try await normalSweep.execute(RunAudioStorageMaintenanceRequest(
            autoCompression: .after7Days, retention: .keep, now: now))
        #expect(second.compressedCount == 1)
        #expect(FileManager.default.fileExists(
            atPath: base.appendingPathComponent("Audio/\(oldA.rawValue.uuidString)/system.m4a").path))
        #expect(FileManager.default.fileExists(
            atPath: base.appendingPathComponent("Audio/\(fresh.rawValue.uuidString)/system.caf").path))
    }

    @Test
    func retentionStopsDeletingOnceThePolicyIsLengthenedOrSetToKeepMidSweep() async throws {
        for changed in [AudioRetentionSetting.keep, .after365Days] {
            let store = try MeetingStore.inMemory()
            let base = try makeScratchRoot()
            defer { try? FileManager.default.removeItem(at: base) }
            let now = Date(timeIntervalSince1970: 1_800_000_000)
            let first = try await seedExpiredMeeting(store: store, base: base, now: now)
            let second = try await seedExpiredMeeting(store: store, base: base, now: now)
            let location = RecordingsLocation(
                defaultRoot: base, markerURL: base.appendingPathComponent("recordings-root.txt"))
            let policy = Mutex(AudioRetentionSetting.after30Days)
            let files = TestRetentionFiles(location: location) { _ in
                policy.withLock { $0 = changed }
            }
            let maintenance = makeMaintenance(
                store: store, root: base, location: location, retentionFiles: files,
                currentRetention: { policy.withLock { $0 } })

            let result = try await maintenance.execute(RunAudioStorageMaintenanceRequest(
                autoCompression: .manual, retention: .after30Days, now: now))

            #expect(result.deletedAudioCount == 1)
            var kept: [String] = []
            for meeting in [first, second] {
                if let directory = try await rawAudioDirectory(store: store, id: meeting.id) {
                    kept.append(directory)
                }
            }
            #expect(kept.count == 1)
            for directory in kept {
                #expect(FileManager.default.fileExists(atPath: base.appendingPathComponent(directory).path))
            }
        }
    }

    @Test
    func retentionClearsRowsForRemovedAudioWhenTheMeetingIsTrashedOrTheSweepCancelled() async throws {
        for cancelsSweep in [false, true] {
            let store = try MeetingStore.inMemory()
            let base = try makeScratchRoot()
            defer { try? FileManager.default.removeItem(at: base) }
            let now = Date(timeIntervalSince1970: 1_800_000_000)
            let meeting = try await seedExpiredMeeting(store: store, base: base, now: now)
            let location = RecordingsLocation(
                defaultRoot: base, markerURL: base.appendingPathComponent("recordings-root.txt"))
            let files = TestRetentionFiles(location: location) { _ in
                if cancelsSweep {
                    withUnsafeCurrentTask { $0?.cancel() }
                } else {
                    try await store.delete(meeting.id)
                }
            }
            let maintenance = makeMaintenance(
                store: store, root: base, location: location, retentionFiles: files)

            let sweep = Task {
                try await maintenance.execute(RunAudioStorageMaintenanceRequest(
                    autoCompression: .manual, retention: .after30Days, now: now))
            }
            _ = try await sweep.value

            #expect(!FileManager.default.fileExists(atPath: base.appendingPathComponent(meeting.directory).path))
            #expect(try await rawAudioDirectory(store: store, id: meeting.id) == nil)
            let liveAssets: Int = try await store.database.read { db in
                try Int.fetchOne(
                    db,
                    sql: "SELECT COUNT(*) FROM audioAsset WHERE meetingID = ? AND deletedAt IS NULL",
                    arguments: [meeting.id.rawValue.uuidString]) ?? -1
            }
            #expect(liveAssets == 0)
        }
    }

    @Test
    func purgeKeepsFilesAndTheTrashedRowWhenAudioSitsBehindASymlink() async throws {
        let store = try MeetingStore.inMemory()
        let base = try makeScratchRoot()
        defer { try? FileManager.default.removeItem(at: base) }
        let root = base.appendingPathComponent("root", isDirectory: true)
        let outside = base.appendingPathComponent("outside", isDirectory: true)
        let id = MeetingID()
        let file = outside.appendingPathComponent("\(id.rawValue.uuidString)/system.caf")
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try writeMonoCAF(to: file, seconds: 1)
        try FileManager.default.createSymbolicLink(
            at: root.appendingPathComponent("Audio"), withDestinationURL: outside)
        try await store.save(Meeting(
            id: id, title: "Linked", startedAt: Date(), endedAt: Date(),
            audioDirectory: "Audio/\(id.rawValue.uuidString)", lifecycleState: .ready, transcriptRevision: 1))
        try await store.delete(id)

        let result = try await PurgeMeeting(store: store, audioFiles: TestPurgeFiles(root: root))
            .execute(PurgeMeetingRequest(meetingID: id))

        #expect(!result.audioRemovalSucceeded)
        #expect(FileManager.default.fileExists(atPath: file.path))
        #expect(try await store.meetingPurgeCandidate(id) != nil)
    }

    @Test
    func sweepReleasesTheStorageMutexBetweenMeetings() async throws {
        let store = try MeetingStore.inMemory()
        let base = try makeScratchRoot()
        defer { try? FileManager.default.removeItem(at: base) }
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let first = try await seedExpiredMeeting(store: store, base: base, now: now)
        let second = try await seedExpiredMeeting(store: store, base: base, now: now)
        let location = RecordingsLocation(
            defaultRoot: base, markerURL: base.appendingPathComponent("recordings-root.txt"))
        let mutex = RecordingStorageOperationMutex()
        let checkpoints = Mutex(0)
        let userGotATurn = Mutex(false)
        let gate = DurableMaintenanceGate { _, phase in
            guard phase == .checkpoint else { return .proceed }
            let count = checkpoints.withLock { value -> Int in
                value += 1
                return value
            }
            // Between the two meetings a user storage action must be able to start.
            if count == 2 { userGotATurn.withLock { $0 = mutex.tryAcquire(.audioTrim) } }
            return .proceed
        }
        let maintenance = makeMaintenance(store: store, root: base, location: location, mutex: mutex, gate: gate)

        let result = try await maintenance.execute(RunAudioStorageMaintenanceRequest(
            autoCompression: .manual, retention: .after30Days, now: now))
        mutex.release(.audioTrim)

        #expect(userGotATurn.withLock { $0 })
        #expect(result.deletedAudioCount == 1)
        #expect(result.skippedBecauseBusy)
        var kept = 0
        for meeting in [first, second] {
            if try await rawAudioDirectory(store: store, id: meeting.id) != nil { kept += 1 }
        }
        #expect(kept == 1)
    }

    @Test
    func cancellingTheSweepDuringAnEncodeKeepsTheOriginalCAF() async throws {
        let store = try MeetingStore.inMemory()
        let base = try makeScratchRoot()
        defer { try? FileManager.default.removeItem(at: base) }
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let meeting = try await seedExpiredMeeting(store: store, base: base, now: now)
        let location = RecordingsLocation(
            defaultRoot: base, markerURL: base.appendingPathComponent("recordings-root.txt"))
        let staged = AsyncStream<Void>.makeStream()
        let maintenance = makeMaintenance(
            store: store, root: base, location: location,
            compressor: HookedTranscoderCompressor(beforePublish: {
                staged.continuation.yield(())
                try await Task.sleep(for: .seconds(60))
            }))

        let sweep = Task {
            try await maintenance.execute(RunAudioStorageMaintenanceRequest(
                autoCompression: .after7Days, retention: .keep, now: now))
        }
        var signals = staged.stream.makeAsyncIterator()
        try #require(await signals.next() != nil)
        sweep.cancel()
        let result = try await sweep.value

        let directory = base.appendingPathComponent(meeting.directory, isDirectory: true)
        let remaining = try FileManager.default.contentsOfDirectory(atPath: directory.path).sorted()
        #expect(result.compressedCount == 0)
        #expect(remaining == ["system.caf"])
    }

    @Test
    func retentionRemovalRefusesNewPlaybackLeasesUntilItFinishes() async throws {
        let store = try MeetingStore.inMemory()
        let base = try makeScratchRoot()
        defer { try? FileManager.default.removeItem(at: base) }
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let meeting = try await seedExpiredMeeting(store: store, base: base, now: now)
        let location = RecordingsLocation(
            defaultRoot: base, markerURL: base.appendingPathComponent("recordings-root.txt"))
        let leases = MeetingAudioPlaybackLeaseRegistry()
        let openedDuringRemoval = Mutex<Bool?>(nil)
        let files = TestRetentionFiles(location: location) { directory in
            let token = leases.acquire(relativeAudioDirectory: directory)
            openedDuringRemoval.withLock { $0 = token != nil }
            if let token { leases.release(token) }
        }
        let maintenance = makeMaintenance(
            store: store, root: base, location: location, retentionFiles: files, leases: leases)

        let result = try await maintenance.execute(RunAudioStorageMaintenanceRequest(
            autoCompression: .manual, retention: .after30Days, now: now))

        #expect(result.deletedAudioCount == 1)
        #expect(openedDuringRemoval.withLock { $0 } == false)
        let after = try #require(leases.acquire(relativeAudioDirectory: meeting.directory))
        leases.release(after)
        let held = try #require(leases.acquire(relativeAudioDirectory: meeting.directory))
        #expect(!leases.reserveForRemoval(meeting.directory), "an open lease blocks a removal reservation")
        leases.release(held)
    }

    @Test
    func autoCompressionRechecksTheSettledAgeUnderTheFolderLock() async throws {
        let store = try MeetingStore.inMemory()
        let base = try makeScratchRoot()
        defer { try? FileManager.default.removeItem(at: base) }
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let meeting = try await seedExpiredMeeting(store: store, base: base, now: now)
        // Listed as old, then re-settled (as a finished Refine would) before the folder lock.
        let stale = StaleAnchorCandidates(store: store)
        try await store.database.write { db in
            try db.execute(
                sql: "UPDATE meeting SET createdAt = ? WHERE id = ?",
                arguments: [now, meeting.id.rawValue.uuidString])
        }
        let location = RecordingsLocation(
            defaultRoot: base, markerURL: base.appendingPathComponent("recordings-root.txt"))
        let maintenance = makeMaintenance(store: store, root: base, location: location, candidates: stale)

        let result = try await maintenance.execute(RunAudioStorageMaintenanceRequest(
            autoCompression: .after7Days, retention: .keep, now: now))

        let directory = base.appendingPathComponent(meeting.directory, isDirectory: true)
        #expect(result.compressedCount == 0)
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path) == ["system.caf"])
    }

    @Test
    func failedMeetingsSpendBudgetAndAreSkippedUntilRelaunch() async throws {
        let store = try MeetingStore.inMemory()
        let base = try makeScratchRoot()
        defer { try? FileManager.default.removeItem(at: base) }
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        _ = try await seedExpiredMeeting(store: store, base: base, now: now)
        _ = try await seedExpiredMeeting(store: store, base: base, now: now)
        let ordered = try await store.audioRetentionCandidates(olderThan: now)
        let broken = try #require(ordered.first?.relativeAudioDirectory)
        let location = RecordingsLocation(
            defaultRoot: base, markerURL: base.appendingPathComponent("recordings-root.txt"))
        let files = FailingRetentionFiles(location: location, failing: broken)
        let failures = AudioMaintenanceFailureMemory()
        let maintenance = makeMaintenance(
            store: store, root: base, location: location, retentionFiles: files, failures: failures)
        let request = RunAudioStorageMaintenanceRequest(
            autoCompression: .manual, retention: .after30Days, now: now,
            budget: AudioStorageMaintenanceBudget(maxMeetingsPerSweep: 1, maxDurationSeconds: 60))

        let first = try await maintenance.execute(request)
        let second = try await maintenance.execute(request)

        #expect(first.failedCount == 1)
        #expect(first.deletedAudioCount == 0)
        #expect(first.hitBudgetLimit)
        #expect(second.failedCount == 0)
        #expect(second.deletedAudioCount == 1)
        #expect(files.attempts(at: broken) == 1)
        #expect(failures.contains(broken))
    }

    @Test
    func autoCompressionStopsOnceThePolicyIsSetToManualOrLengthenedMidSweep() async throws {
        for changed in [AudioAutoCompressionSetting.manual, .after30Days] {
            let store = try MeetingStore.inMemory()
            let base = try makeScratchRoot()
            defer { try? FileManager.default.removeItem(at: base) }
            let now = Date(timeIntervalSince1970: 1_800_000_000)
            let first = try await seedExpiredMeeting(store: store, base: base, now: now, ageDays: 10)
            let second = try await seedExpiredMeeting(store: store, base: base, now: now, ageDays: 10)
            let location = RecordingsLocation(
                defaultRoot: base, markerURL: base.appendingPathComponent("recordings-root.txt"))
            let policy = Mutex(AudioAutoCompressionSetting.after7Days)
            let maintenance = makeMaintenance(
                store: store, root: base, location: location,
                compressor: HookedTranscoderCompressor(afterCompress: { policy.withLock { $0 = changed } }),
                currentAutoCompression: { policy.withLock { $0 } })

            let result = try await maintenance.execute(RunAudioStorageMaintenanceRequest(
                autoCompression: .after7Days, retention: .keep, now: now))

            #expect(result.compressedCount == 1, "\(changed)")
            var lossless = 0
            for meeting in [first, second] {
                let directory = base.appendingPathComponent(meeting.directory, isDirectory: true)
                if try FileManager.default.contentsOfDirectory(atPath: directory.path).contains("system.caf") {
                    lossless += 1
                }
            }
            #expect(lossless == 1, "\(changed)")
        }
    }

    @Test
    func removalFailsOnAnInaccessiblePathOrAnUnavailableCustomRoot() async throws {
        let base = try makeScratchRoot()
        defer { try? FileManager.default.removeItem(at: base) }
        let audio = base.appendingPathComponent("root/Audio", isDirectory: true)
        try FileManager.default.createDirectory(
            at: audio.appendingPathComponent("meeting"), withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: audio.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: audio.path) }
        #expect(throws: AudioDirectoryRemovalError.self) {
            try RecordingsLocation.removeAudioDirectory("Audio/meeting", in: [base.appendingPathComponent("root")])
        }

        // The audio lives only on the unplugged drive: the tombstone stays.
        let store = try MeetingStore.inMemory()
        let location = RecordingsLocation(
            defaultRoot: base, markerURL: base.appendingPathComponent("recordings-root.txt"))
        try location.setRoot(base.appendingPathComponent("unplugged-volume", isDirectory: true))
        let unplugged = try await seedTrashedMeeting(store: store, title: "Unplugged")

        let result = try await PurgeMeeting(store: store, audioFiles: TestLocationPurgeFiles(location: location))
            .execute(PurgeMeetingRequest(meetingID: unplugged.id))

        #expect(!result.audioRemovalSucceeded)
        #expect(try await store.meetingPurgeCandidate(unplugged.id) != nil)
    }

    @Test
    func purgeSucceedsForAudioRecordedUnderTheFallbackRootWhileTheCustomRootIsMissing() async throws {
        let base = try makeScratchRoot()
        defer { try? FileManager.default.removeItem(at: base) }
        let store = try MeetingStore.inMemory()
        let location = RecordingsLocation(
            defaultRoot: base, markerURL: base.appendingPathComponent("recordings-root.txt"))
        // A stale marker: the custom folder was deleted, so recordings fell back to the default root.
        try location.setRoot(base.appendingPathComponent("deleted-folder", isDirectory: true))
        let meeting = try await seedTrashedMeeting(store: store, title: "Fallback")
        let audio = base.appendingPathComponent(meeting.directory, isDirectory: true)
        try FileManager.default.createDirectory(at: audio, withIntermediateDirectories: true)
        try Data([1]).write(to: audio.appendingPathComponent("system.caf"))

        let result = try await PurgeMeeting(store: store, audioFiles: TestLocationPurgeFiles(location: location))
            .execute(PurgeMeetingRequest(meetingID: meeting.id))

        #expect(result.audioRemovalSucceeded)
        #expect(try await store.meetingPurgeCandidate(meeting.id) == nil)
        #expect(!FileManager.default.fileExists(atPath: audio.path))
    }

    @Test
    func reclaimsASupersededFolderOnlyAfterItsHoldExpires() async throws {
        let store = try MeetingStore.inMemory()
        let base = try makeScratchRoot()
        defer { try? FileManager.default.removeItem(at: base) }
        let relativeDir = "Audio/\(UUID().uuidString)"
        let folder = base.appendingPathComponent(relativeDir, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let expiry = Date(timeIntervalSince1970: 1_790_000_000)
        try await store.database.write { db in
            try db.execute(
                sql: "INSERT INTO audioDirectoryHold (relativeDirectory, meetingID, expiresAt) VALUES (?, ?, ?)",
                arguments: [relativeDir, UUID().uuidString, expiry])
        }
        let location = RecordingsLocation(
            defaultRoot: base, markerURL: base.appendingPathComponent("recordings-root.txt"))
        let maintenance = makeMaintenance(store: store, root: base, location: location)
        func sweep(at now: Date) async throws -> AudioStorageMaintenanceResult {
            try await maintenance.execute(RunAudioStorageMaintenanceRequest(
                autoCompression: .manual, retention: .keep, now: now))
        }

        _ = try await sweep(at: expiry.addingTimeInterval(-1))
        #expect(FileManager.default.fileExists(atPath: folder.path))

        let result = try await sweep(at: expiry.addingTimeInterval(1))
        #expect(result.deletedAudioCount == 1)
        #expect(!FileManager.default.fileExists(atPath: folder.path))
        #expect(try await store.expiredAudioDirectoryHolds(at: .distantFuture).isEmpty)
    }

    @Test
    func aHeldOriginalStaysWhileItsMergedCopyCannotBeRead() async throws {
        let store = try MeetingStore.inMemory()
        let base = try makeScratchRoot()
        defer { try? FileManager.default.removeItem(at: base) }
        let expiry = Date(timeIntervalSince1970: 1_790_000_000)
        let merged = try await seedExpiredMeeting(store: store, base: base, now: expiry, ageDays: 1)
        let held = "Audio/\(UUID().uuidString)"
        let folder = base.appendingPathComponent(held, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try await store.database.write { db in
            try db.execute(
                sql: "INSERT INTO audioDirectoryHold (relativeDirectory, meetingID, expiresAt) VALUES (?, ?, ?)",
                arguments: [held, merged.id.rawValue.uuidString, expiry])
        }
        let maintenance = makeMaintenance(
            store: store, root: base,
            location: RecordingsLocation(
                defaultRoot: base, markerURL: base.appendingPathComponent("recordings-root.txt")))
        func sweep() async throws -> Bool {
            _ = try await maintenance.execute(RunAudioStorageMaintenanceRequest(
                autoCompression: .manual, retention: .keep, now: expiry.addingTimeInterval(1)))
            return FileManager.default.fileExists(atPath: folder.path)
        }
        let copy = base.appendingPathComponent(merged.directory).appendingPathComponent("system.caf")
        let audio = try Data(contentsOf: copy)

        try Data("damaged".utf8).write(to: copy)
        #expect(try await sweep())
        try FileManager.default.removeItem(at: copy)
        #expect(try await sweep())
        #expect(try await store.expiredAudioDirectoryHolds(at: .distantFuture) == [held])

        try audio.write(to: copy)
        #expect(try await !sweep())
    }

    private func seedTrashedMeeting(
        store: MeetingStore,
        title: String
    ) async throws -> (id: MeetingID, directory: String) {
        let id = MeetingID()
        let directory = "Audio/\(id.rawValue.uuidString)"
        try await store.save(Meeting(
            id: id, title: title, startedAt: Date(), endedAt: Date(),
            audioDirectory: directory, lifecycleState: .ready, transcriptRevision: 1))
        try await store.delete(id)
        return (id, directory)
    }

    private func makeScratchRoot() throws -> URL {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("pv-retention-race-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        return base
    }

    private func seedExpiredMeeting(
        store: MeetingStore,
        base: URL,
        now: Date,
        ageDays: Double = 60
    ) async throws -> (id: MeetingID, directory: String) {
        let oldDate = now.addingTimeInterval(-ageDays * 86_400)
        let id = MeetingID()
        let directory = "Audio/\(id.rawValue.uuidString)"
        let absDir = base.appendingPathComponent(directory, isDirectory: true)
        try FileManager.default.createDirectory(at: absDir, withIntermediateDirectories: true)
        try writeMonoCAF(to: absDir.appendingPathComponent("system.caf"), seconds: 1)
        try await store.save(Meeting(
            id: id, title: "Old Call", startedAt: oldDate, endedAt: oldDate.addingTimeInterval(60),
            audioDirectory: directory, lifecycleState: .ready, transcriptRevision: 1))
        try await store.database.write { db in
            try db.execute(
                sql: "UPDATE meeting SET createdAt = ? WHERE id = ?",
                arguments: [oldDate, id.rawValue.uuidString])
            try db.execute(
                sql: """
                    INSERT INTO audioAsset (
                        id, meetingID, channel, role, relativePath, container, codec,
                        sampleRate, channelCount, durationSeconds, byteCount, sha256,
                        healthStatus, createdAt, updatedAt
                    ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                    """,
                arguments: [
                    UUID().uuidString, id.rawValue.uuidString,
                    AudioChannel.system.rawValue, AudioAssetRole.capture.rawValue,
                    "\(directory)/system.caf", "caf", "pcm",
                    16_000.0, 1, 60.0, 32_000, String(repeating: "b", count: 64),
                    AudioAssetHealthStatus.healthy.rawValue, oldDate, oldDate
                ])
        }
        return (id, directory)
    }

    private func rawAudioDirectory(store: MeetingStore, id: MeetingID) async throws -> String? {
        try await store.database.read { db in
            try String.fetchOne(
                db,
                sql: "SELECT audioDirectory FROM meeting WHERE id = ?",
                arguments: [id.rawValue.uuidString])
        }
    }

    private func makeMaintenance(
        store: MeetingStore,
        root: URL,
        location: RecordingsLocation,
        retentionFiles: (any AudioRetentionFiles)? = nil,
        leases: MeetingAudioPlaybackLeaseRegistry = MeetingAudioPlaybackLeaseRegistry(),
        mutex: RecordingStorageOperationMutex = RecordingStorageOperationMutex(),
        gate: DurableMaintenanceGate = .unrestricted,
        compressor: any MeetingAudioCompressing = AudioTranscoderMeetingCompressor(),
        candidates: (any AudioCompressionCandidateListing)? = nil,
        failures: AudioMaintenanceFailureMemory = AudioMaintenanceFailureMemory(),
        currentRetention: (@Sendable () -> AudioRetentionSetting)? = nil,
        currentAutoCompression: (@Sendable () -> AudioAutoCompressionSetting)? = nil
    ) -> RunAudioStorageMaintenance {
        RunAudioStorageMaintenance(
            candidates: candidates ?? store,
            scanner: TestFootprintScanner(location: location),
            retentionStore: store,
            retentionFiles: retentionFiles ?? TestRetentionFiles(location: location),
            resolver: TestChannelResolver(root: root),
            compressor: compressor,
            compressionAdmission: store,
            assetStore: store,
            directoryLock: MeetingAudioDirectoryLock(),
            playbackLeases: leases,
            storageMutex: mutex,
            maintenanceGate: gate,
            currentRetention: currentRetention,
            currentAutoCompression: currentAutoCompression,
            failures: failures)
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

private struct TestRetentionFiles: AudioRetentionFiles {
    let location: RecordingsLocation
    /// Runs after each removal, inside the sweep's folder lock.
    var afterRemoval: (@Sendable (String) async throws -> Void)?

    init(location: RecordingsLocation, afterRemoval: (@Sendable (String) async throws -> Void)? = nil) {
        self.location = location
        self.afterRemoval = afterRemoval
    }

    func unavailableCustomRootPath() async -> String? {
        location.unavailableConfiguredRoot()?.path
    }

    func removeAudioDirectory(_ relativePath: String) async throws {
        try location.removeAudioDirectory(relativePath)
        try await afterRemoval?(relativePath)
    }
}

/// Lists the store's candidates with an anchor far in the past.
private struct StaleAnchorCandidates: AudioCompressionCandidateListing {
    let store: MeetingStore

    func audioCompressionCandidates() async throws -> [AudioCompressionCandidate] {
        try await store.audioCompressionCandidates().map {
            AudioCompressionCandidate(
                meetingID: $0.meetingID,
                relativeAudioDirectory: $0.relativeAudioDirectory,
                startedAt: $0.startedAt,
                settledAnchorDate: .distantPast,
                channelAssets: $0.channelAssets)
        }
    }
}

private final class FailingRetentionFiles: AudioRetentionFiles {
    struct Refused: Error {}

    let location: RecordingsLocation
    let failing: String
    private let attemptsByDirectory = Mutex<[String: Int]>([:])

    init(location: RecordingsLocation, failing: String) {
        self.location = location
        self.failing = failing
    }

    func attempts(at directory: String) -> Int {
        attemptsByDirectory.withLock { $0[directory, default: 0] }
    }

    func unavailableCustomRootPath() async -> String? {
        location.unavailableConfiguredRoot()?.path
    }

    func removeAudioDirectory(_ relativePath: String) async throws {
        attemptsByDirectory.withLock { $0[relativePath, default: 0] += 1 }
        if relativePath == failing { throw Refused() }
        try location.removeAudioDirectory(relativePath)
    }
}

/// Mirrors the app's purge adapter, which removes through the shared location.
private struct TestLocationPurgeFiles: MeetingAudioFiles {
    let location: RecordingsLocation

    func removeAudioDirectory(_ relativePath: String) async throws {
        try location.removeAudioDirectory(relativePath)
    }
}

private struct TestPurgeFiles: MeetingAudioFiles {
    let root: URL

    func removeAudioDirectory(_ relativePath: String) async throws {
        try RecordingsLocation.removeAudioDirectory(relativePath, in: [root])
    }
}

/// The real transcoder, held after staging until the sweep is cancelled.
/// The real transcoder with test hooks before publication and after each compression.
private struct HookedTranscoderCompressor: MeetingAudioCompressing {
    var beforePublish: (@Sendable () async throws -> Void)?
    var afterCompress: (@Sendable () -> Void)?
    private let base = AudioTranscoderMeetingCompressor()

    init(
        beforePublish: (@Sendable () async throws -> Void)? = nil,
        afterCompress: (@Sendable () -> Void)? = nil
    ) {
        self.beforePublish = beforePublish
        self.afterCompress = afterCompress
    }

    func totalBytes(of files: [URL]) -> Int64 { base.totalBytes(of: files) }
    func compress(_ sources: [URL]) async throws -> [URL] { try await base.compress(sources) }

    func compress(
        _ sources: [URL],
        beforePublish: AudioTranscoder.BeforePublishHook?,
        onPublished: AudioTranscoder.PublishedChannelsHook?
    ) async throws -> [URL] {
        let testHook = self.beforePublish
        let published = try await base.compress(
            sources,
            beforePublish: {
                try await testHook?()
                try await beforePublish?()
            },
            onPublished: onPublished)
        afterCompress?()
        return published
    }

    func removeAbandonedStagingFiles(in directory: URL) { base.removeAbandonedStagingFiles(in: directory) }

    func needsReconciliation(in directory: URL, losslessExtensions: Set<String>) -> Bool {
        base.needsReconciliation(in: directory, losslessExtensions: losslessExtensions)
    }

    func reconcileSettledDirectory(
        _ directory: URL,
        losslessExtensions: Set<String>,
        recordedDigests: [String: String]
    ) throws -> AudioTranscoder.DirectoryReconciliation? {
        try base.reconcileSettledDirectory(
            directory, losslessExtensions: losslessExtensions, recordedDigests: recordedDigests)
    }

    func losslessChannelFiles(in directory: URL, losslessExtensions: Set<String>) -> [URL] {
        base.losslessChannelFiles(in: directory, losslessExtensions: losslessExtensions)
    }

    func removeFiles(_ urls: [URL]) { base.removeFiles(urls) }
}

private struct TestChannelResolver: MeetingAudioChannelResolving {
    let root: URL

    func resolve(relativeAudioDirectory: String) throws -> MeetingAudioChannels {
        let directory = root.appendingPathComponent(relativeAudioDirectory, isDirectory: true)
        return MeetingAudioChannels(
            system: MeetingAudioLayout.channelFile(named: "system", in: directory),
            microphone: MeetingAudioLayout.channelFile(named: "microphone", in: directory))
    }

    func resolveDirectory(relativeAudioDirectory: String) throws -> URL? {
        root.appendingPathComponent(relativeAudioDirectory, isDirectory: true)
    }
}

private struct TestFootprintScanner: RecordingStorageFootprintScanning {
    let location: RecordingsLocation

    func unavailableCustomRootPath() async -> String? {
        location.unavailableConfiguredRoot()?.path
    }

    func scanAudioStorage(
        candidates: [AudioCompressionCandidate]
    ) async throws -> RecordingStorageRawScan {
        let unavailable = location.unavailableConfiguredRoot()?.path
        var scanned: [ScannedCompressibleCandidate] = []
        var total: Int64 = 0
        for candidate in candidates {
            let dir = location.resolve(candidate.relativeAudioDirectory)
            var channels: [ScannedLosslessChannel] = []
            for channel in [AudioChannel.system, .microphone] {
                guard let url = MeetingAudioLayout.channelFile(named: channel.rawValue, in: dir),
                      MeetingAudioLayout.losslessChannelExtensions.contains(url.pathExtension.lowercased()),
                      let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
                      let size = attrs[.size] as? NSNumber
                else { continue }
                total += size.int64Value
                channels.append(ScannedLosslessChannel(
                    channel: channel,
                    byteCount: size.int64Value,
                    durationSeconds: 1.0,
                    sampleRate: 16_000,
                    channelCount: 1))
            }
            if !channels.isEmpty {
                scanned.append(ScannedCompressibleCandidate(
                    meetingID: candidate.meetingID,
                    relativeAudioDirectory: candidate.relativeAudioDirectory,
                    losslessChannels: channels))
            }
        }
        return RecordingStorageRawScan(
            totalAudioBytes: total,
            unavailableCustomRootPath: unavailable,
            compressibleCandidates: scanned)
    }
}
