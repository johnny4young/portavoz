import ApplicationKit
import Foundation
import GRDB
import PlatformKit
import PortavozCore
@testable import StorageKit
import Synchronization
import Testing

struct AudioOrphanAuditTests {
    /// Files keep today's change time, so tests age them by moving the clock.
    private static let auditDate = Date().addingTimeInterval(72 * 3_600)
    private static let orphanA = "AAAAAAAA-0000-4000-8000-000000000001"
    private static let orphanB = "BBBBBBBB-0000-4000-8000-000000000002"

    @Test
    func orphanAuditProtectsLiveTrashedImportStagingFreshAndSymlinkedFolders() async throws {
        let store = try MeetingStore.inMemory()
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("pv-orphans-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }

        let defaultRoot = base.appendingPathComponent("default", isDirectory: true)
        let customRoot = base.appendingPathComponent("custom", isDirectory: true)
        let outside = base.appendingPathComponent("outside", isDirectory: true)
        try FileManager.default.createDirectory(at: defaultRoot.appendingPathComponent("Audio"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: customRoot.appendingPathComponent("Audio"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        try Data("secret".utf8).write(to: outside.appendingPathComponent("keep.txt"))

        let now = Self.auditDate
        let oldTime = now.addingTimeInterval(-48 * 3_600)
        let recentTime = now.addingTimeInterval(-3_600)

        // 1. Live meeting → protected.
        let liveID = MeetingID()
        let liveDir = "Audio/\(liveID.rawValue.uuidString)"
        try await store.save(Meeting(
            id: liveID, title: "Live", startedAt: oldTime, endedAt: oldTime.addingTimeInterval(60),
            audioDirectory: liveDir, lifecycleState: .ready))
        try makeAgedAudioFolder(under: customRoot, name: liveID.rawValue.uuidString, file: "system.m4a", size: 500, mtime: oldTime)

        // 2. Trashed meeting → protected.
        let trashedID = MeetingID()
        let trashedDir = "Audio/\(trashedID.rawValue.uuidString)"
        try await store.save(Meeting(
            id: trashedID, title: "Trashed", startedAt: oldTime, endedAt: oldTime.addingTimeInterval(60),
            audioDirectory: trashedDir, lifecycleState: .ready))
        try await store.delete(trashedID)
        try makeAgedAudioFolder(under: customRoot, name: trashedID.rawValue.uuidString, file: "system.caf", size: 600, mtime: oldTime)

        // 3. Nested import (`Audio/<m>/Imports/<copy>`) → prefix match protects entire `Audio/<m>`!
        let importID = MeetingID()
        let copyID = UUID()
        let importRequest = AudioImportRequest(
            meetingID: importID,
            copyID: copyID,
            title: "Imported",
            fileExtension: "caf",
            sourceByteCount: 700,
            sourceModifiedAt: oldTime,
            sourceBookmark: Data("bm".utf8),
            preferences: ImportMeetingPreferencesSnapshot(
                transcriptLanguage: .automatic,
                summaryLanguage: .followSpokenLanguage,
                summaryFallbackLanguage: .english,
                vocabulary: []))
        try await store.save(Meeting(
            id: importID, title: "Imported", startedAt: oldTime, endedAt: nil,
            audioDirectory: nil, lifecycleState: .processing))
        try await store.database.write { db in
            var inputRecord = try AudioImportInputRecord.admission(importRequest)
            let jobID = UUID().uuidString
            inputRecord.jobID = jobID
            try db.execute(
                sql: """
                    INSERT INTO processingJob (
                        id, meetingID, kind, state, priority, progress, attempt, maxAttempts,
                        inputFingerprint, createdAt, updatedAt
                    ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                    """,
                arguments: [
                    jobID, importID.rawValue.uuidString,
                    ProcessingJobKind.audioImport.rawValue, ProcessingJobState.pending.rawValue,
                    0, 0.0, 0, 3, inputRecord.inputFingerprint, oldTime, oldTime
                ])
            try inputRecord.insert(db)
        }
        let nestedImportDir = customRoot.appendingPathComponent(importRequest.copyDirectory, isDirectory: true)
        try FileManager.default.createDirectory(at: nestedImportDir, withIntermediateDirectories: true)
        let nestedFile = nestedImportDir.appendingPathComponent("system.caf")
        try Data(repeating: 0x01, count: 700).write(to: nestedFile)
        try setMtime(oldTime, on: [
            nestedFile,
            nestedImportDir,
            nestedImportDir.deletingLastPathComponent(),
            nestedImportDir.deletingLastPathComponent().deletingLastPathComponent()
        ])

        // 4. Unreferenced folder containing `<ch>.partial.caf` → explicitly excluded even when > 24 h old!
        try makeAgedAudioFolder(under: customRoot, name: "CCCCCCCC-0000-4000-8000-000000000003", file: "system.partial.caf", size: 800, mtime: oldTime)

        // 5. Unreferenced folder whose parent is > 48 h old, but nested file modified 1 h ago → recursive max mtime protects it!
        let freshNestedParent = customRoot.appendingPathComponent("Audio/DDDDDDDD-0000-4000-8000-000000000004", isDirectory: true)
        let freshNestedSub = freshNestedParent.appendingPathComponent("Imports/\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: freshNestedSub, withIntermediateDirectories: true)
        let freshNestedFile = freshNestedSub.appendingPathComponent("system.caf")
        try Data(repeating: 0x02, count: 900).write(to: freshNestedFile)
        try setMtime(oldTime, on: [freshNestedParent, freshNestedSub])
        try setMtime(recentTime, on: [freshNestedFile])

        // 6. Symlinked directory and directory containing an internal symlink → rejected/skipped!
        try FileManager.default.createSymbolicLink(
            at: customRoot.appendingPathComponent("Audio/EEEEEEEE-0000-4000-8000-000000000005"),
            withDestinationURL: outside)
        let internalSymlinkDir = customRoot.appendingPathComponent("Audio/FFFFFFFF-0000-4000-8000-000000000006", isDirectory: true)
        try FileManager.default.createDirectory(at: internalSymlinkDir, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(
            at: internalSymlinkDir.appendingPathComponent("system.caf"),
            withDestinationURL: outside.appendingPathComponent("keep.txt"))
        try setMtime(oldTime, on: [internalSymlinkDir])

        // 7. Dot-prefixed migration quarantine directory → skipped!
        try makeAgedAudioFolder(under: customRoot, name: ".superseded-A-123", file: "system.caf", size: 400, mtime: oldTime)

        // 8. Genuine aged orphans across both custom and default roots → detected!
        try makeAgedAudioFolder(under: customRoot, name: Self.orphanA, file: "system.caf", size: 1_234, mtime: oldTime)
        try makeAgedAudioFolder(under: defaultRoot, name: Self.orphanB, file: "microphone.m4a", size: 2_345, mtime: oldTime)

        let location = RecordingsLocation(
            defaultRoot: defaultRoot,
            markerURL: base.appendingPathComponent("recordings-root.txt"))
        try location.setRoot(customRoot)

        let referenced = try await store.referencedAudioDirectories()
        let audit = try location.auditOrphanAudioDirectories(
            referencedDirectories: referenced,
            now: now,
            graceInterval: RecordingsLocation.defaultOrphanGraceInterval)

        #expect(audit.pausedForUnavailableRoot == false)
        #expect(audit.orphans.map(\.relativePath) == ["Audio/\(Self.orphanA)", "Audio/\(Self.orphanB)"])
        #expect(audit.totalOrphanBytes == 1_234 + 2_345)
    }

    @Test
    func orphanAuditAndCleanupPauseWhenCustomRootIsUnavailable() async throws {
        let store = try MeetingStore.inMemory()
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("pv-orphan-unmounted-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }

        let now = Self.auditDate
        let oldTime = now.addingTimeInterval(-48 * 3_600)
        try makeAgedAudioFolder(under: base, name: Self.orphanA, file: "system.caf", size: 500, mtime: oldTime)

        let location = RecordingsLocation(
            defaultRoot: base,
            markerURL: base.appendingPathComponent("recordings-root.txt"))
        let missingRoot = base.appendingPathComponent("unplugged-drive", isDirectory: true)
        try location.setRoot(missingRoot)

        let audit = try location.auditOrphanAudioDirectories(
            referencedDirectories: [],
            now: now)
        #expect(audit.pausedForUnavailableRoot == true)
        #expect(audit.orphans.isEmpty)

        let cleaner = CleanOrphanAudioDirectories(
            referencedDirectories: store,
            files: LocalOrphanFiles(location: location),
            playbackLeases: MeetingAudioPlaybackLeaseRegistry(),
            storageMutex: RecordingStorageOperationMutex())
        await #expect(throws: CleanOrphanAudioError.customRootUnavailable(missingRoot.path)) {
            _ = try await cleaner.execute(CleanOrphanAudioRequest(
                confirmedDirectories: ["Audio/\(Self.orphanA)", "Audio/\(Self.orphanB)"], now: now))
        }
        #expect(FileManager.default.fileExists(atPath: base.appendingPathComponent("Audio/\(Self.orphanA)/system.caf").path))
    }

    @Test
    func cleanOrphanAudioRespectsMutexLeasesAndAntiTOCTOUReAudit() async throws {
        let store = try MeetingStore.inMemory()
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("pv-orphan-clean-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }

        let now = Self.auditDate
        let oldTime = now.addingTimeInterval(-48 * 3_600)
        try makeAgedAudioFolder(under: base, name: Self.orphanA, file: "system.caf", size: 4_000, mtime: oldTime)
        try makeAgedAudioFolder(under: base, name: Self.orphanB, file: "system.caf", size: 3_000, mtime: oldTime)

        let location = RecordingsLocation(
            defaultRoot: base,
            markerURL: base.appendingPathComponent("recordings-root.txt"))
        let leases = MeetingAudioPlaybackLeaseRegistry()
        let mutex = RecordingStorageOperationMutex()
        let cleaner = CleanOrphanAudioDirectories(
            referencedDirectories: store,
            files: LocalOrphanFiles(location: location),
            directoryLock: MeetingAudioDirectoryLock(),
            playbackLeases: leases,
            storageMutex: mutex)

        // Busy mutex refuses cleanly.
        #expect(mutex.tryAcquire(.folderMigration))
        await #expect(throws: RecordingStorageOperationError.busy) {
            _ = try await cleaner.execute(CleanOrphanAudioRequest(
                confirmedDirectories: ["Audio/\(Self.orphanA)", "Audio/\(Self.orphanB)"], now: now))
        }
        mutex.release(.folderMigration)

        // Leased folder is skipped while unleased orphan is deleted.
        let token = try #require(leases.acquire(relativeAudioDirectory: "Audio/\(Self.orphanB)"))
        let result = try await cleaner.execute(CleanOrphanAudioRequest(
                confirmedDirectories: ["Audio/\(Self.orphanA)", "Audio/\(Self.orphanB)"], now: now))
        #expect(result.trashedCount == 1)
        #expect(result.trashedBytes == 4_000)
        #expect(result.skippedCount == 1)
        #expect(result.failedCount == 0)
        #expect(!FileManager.default.fileExists(atPath: base.appendingPathComponent("Audio/\(Self.orphanA)").path))
        #expect(FileManager.default.fileExists(atPath: base.appendingPathComponent("Audio/\(Self.orphanB)").path))

        // Releasing lease lets a follow-up cleanup remove it.
        leases.release(token)
        let second = try await cleaner.execute(CleanOrphanAudioRequest(
                confirmedDirectories: ["Audio/\(Self.orphanA)", "Audio/\(Self.orphanB)"], now: now))
        #expect(second.trashedCount == 1)
        #expect(second.trashedBytes == 3_000)
        #expect(!FileManager.default.fileExists(atPath: base.appendingPathComponent("Audio/\(Self.orphanB)").path))
    }

    @Test
    func auditOffersOnlyFoldersThatHoldNothingButMeetingAudio() throws {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("pv-orphan-foreign-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: base) }
        let location = RecordingsLocation(
            defaultRoot: base, markerURL: base.appendingPathComponent("recordings-root.txt"))
        let now = Self.auditDate
        let old = Date().addingTimeInterval(-3_600)
        try makeAgedAudioFolder(under: base, name: "Podcast Masters", file: "system.wav", size: 10, mtime: old)
        let mixed = UUID().uuidString
        try makeAgedAudioFolder(under: base, name: mixed, file: "system.caf", size: 10, mtime: old)
        try makeAgedAudioFolder(under: base, name: mixed, file: "notes.txt", size: 10, mtime: old)
        let imported = UUID().uuidString
        try makeAgedAudioFolder(
            under: base, name: "\(imported)/Imports/\(UUID().uuidString)", file: "system.mp4", size: 10, mtime: old)
        try makeAgedAudioFolder(under: base, name: Self.orphanA, file: "microphone.wav", size: 10, mtime: old)
        try makeAgedAudioFolder(under: base, name: Self.orphanA, file: ".DS_Store", size: 10, mtime: old)

        let audit = try location.auditOrphanAudioDirectories(referencedDirectories: [], now: now)

        #expect(Set(audit.orphans.map(\.relativePath)) == ["Audio/\(imported)", "Audio/\(Self.orphanA)"])
    }

    @Test
    func aDatePreservingCopyStaysInsideTheGraceWindow() throws {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("pv-orphan-copied-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: base) }
        let location = RecordingsLocation(
            defaultRoot: base, markerURL: base.appendingPathComponent("recordings-root.txt"))
        try makeAgedAudioFolder(
            under: base, name: Self.orphanA, file: "system.caf", size: 10,
            mtime: Date().addingTimeInterval(-30 * 86_400))

        #expect(try location.auditOrphanAudioDirectories(referencedDirectories: []).orphans.isEmpty)
        #expect(try location.auditOrphanAudioDirectories(
            referencedDirectories: [], now: Self.auditDate).count == 1)
    }

    @Test
    func cleanupRemovesOnlyTheConfirmedFolders() async throws {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("pv-orphan-confirmed-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: base) }
        for name in [Self.orphanA, Self.orphanB] {
            try makeAgedAudioFolder(under: base, name: name, file: "system.caf", size: 10, mtime: Date())
        }
        let cleaner = CleanOrphanAudioDirectories(
            referencedDirectories: try MeetingStore.inMemory(),
            files: LocalOrphanFiles(location: RecordingsLocation(
                defaultRoot: base, markerURL: base.appendingPathComponent("recordings-root.txt"))),
            directoryLock: MeetingAudioDirectoryLock(),
            playbackLeases: MeetingAudioPlaybackLeaseRegistry(),
            storageMutex: RecordingStorageOperationMutex())

        let result = try await cleaner.execute(CleanOrphanAudioRequest(
            confirmedDirectories: ["Audio/\(Self.orphanA)"], now: Self.auditDate))

        #expect(result.trashedCount == 1)
        #expect(FileManager.default.fileExists(
            atPath: base.appendingPathComponent("Audio/\(Self.orphanB)/system.caf").path))
    }

    @Test
    func cleanupMovesFoldersToTheTrashAndKeepsThemWhenTheMoveFails() async throws {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("pv-orphan-trash-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: base) }
        try makeAgedAudioFolder(under: base, name: Self.orphanA, file: "system.caf", size: 10, mtime: Date())
        let location = RecordingsLocation(
            defaultRoot: base, markerURL: base.appendingPathComponent("recordings-root.txt"))
        let store = try MeetingStore.inMemory()
        func clean(_ files: LocalOrphanFiles) async throws -> CleanOrphanAudioResult {
            try await CleanOrphanAudioDirectories(
                referencedDirectories: store, files: files,
                directoryLock: MeetingAudioDirectoryLock(),
                playbackLeases: MeetingAudioPlaybackLeaseRegistry(),
                storageMutex: RecordingStorageOperationMutex()
            ).execute(CleanOrphanAudioRequest(
                confirmedDirectories: ["Audio/\(Self.orphanA)"], now: Self.auditDate))
        }
        let original = base.appendingPathComponent("Audio/\(Self.orphanA)/system.caf")

        let refused = try await clean(LocalOrphanFiles(
            location: location, trash: { _ in throw CocoaError(.featureUnsupported) }))
        #expect(refused == CleanOrphanAudioResult(failedCount: 1))
        #expect(FileManager.default.fileExists(atPath: original.path))

        let moved = try await clean(LocalOrphanFiles(location: location))
        #expect(moved == CleanOrphanAudioResult(trashedCount: 1, trashedBytes: 10))
        #expect(!FileManager.default.fileExists(atPath: original.path))
        #expect(FileManager.default.fileExists(
            atPath: LocalOrphanFiles.trashed(Self.orphanA, beside: base)
                .appendingPathComponent("system.caf").path))
    }

    @Test(arguments: [true, false])
    func aCopyThatCannotMoveDoesNotHideTheOtherRoot(customRootFails: Bool) async throws {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("pv-orphan-two-roots-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: base) }
        let custom = base.appendingPathComponent("custom", isDirectory: true)
        let fallback = base.appendingPathComponent("default", isDirectory: true)
        try makeAgedAudioFolder(under: custom, name: Self.orphanA, file: "system.caf", size: 10, mtime: Date())
        try makeAgedAudioFolder(under: fallback, name: Self.orphanA, file: "system.caf", size: 7, mtime: Date())
        let marker = base.appendingPathComponent("recordings-root.txt")
        try custom.path.write(to: marker, atomically: true, encoding: .utf8)
        let location = RecordingsLocation(defaultRoot: fallback, markerURL: marker)
        #expect(location.activeRoots().map(\.lastPathComponent) == ["custom", "default"])

        let failing = customRootFails ? custom : fallback
        let moving = customRootFails ? fallback : custom
        let failingPrefix = failing.path + "/"
        let result = try await CleanOrphanAudioDirectories(
            referencedDirectories: try MeetingStore.inMemory(),
            files: LocalOrphanFiles(location: location, trash: { folder in
                if folder.path.hasPrefix(failingPrefix) { throw CocoaError(.featureUnsupported) }
                try LocalOrphanFiles.moveToTestTrash(folder)
            }),
            directoryLock: MeetingAudioDirectoryLock(),
            playbackLeases: MeetingAudioPlaybackLeaseRegistry(),
            storageMutex: RecordingStorageOperationMutex()
        ).execute(CleanOrphanAudioRequest(
            confirmedDirectories: ["Audio/\(Self.orphanA)"], now: Self.auditDate))

        #expect(result == CleanOrphanAudioResult(
            trashedCount: 1, trashedBytes: customRootFails ? 7 : 10, failedCount: 1))
        let file = "Audio/\(Self.orphanA)/system.caf"
        #expect(FileManager.default.fileExists(atPath: failing.appendingPathComponent(file).path))
        #expect(!FileManager.default.fileExists(atPath: moving.appendingPathComponent(file).path))
        #expect(FileManager.default.fileExists(
            atPath: LocalOrphanFiles.trashed(Self.orphanA, beside: moving)
                .appendingPathComponent("system.caf").path))
    }

    @Test
    func aCancelledAuditStopsWalking() async throws {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("pv-orphan-cancel-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: base) }
        try makeAgedAudioFolder(under: base, name: Self.orphanA, file: "system.caf", size: 10, mtime: Date())
        let location = RecordingsLocation(
            defaultRoot: base, markerURL: base.appendingPathComponent("recordings-root.txt"))
        let audit = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try location.auditOrphanAudioDirectories(referencedDirectories: [])
        }
        await #expect(throws: CancellationError.self) { _ = try await audit.value }
    }

    @Test
    func leakClosuresRemoveEmptyFoldersOnFailedStartStopImportAndMigration() async throws {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("pv-leaks-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }

        // 1. Failed audio import acquisition prunes empty `Imports/` and `<meetingID>/` parents.
        let importRoot = base.appendingPathComponent("import-root", isDirectory: true)
        try FileManager.default.createDirectory(at: importRoot, withIntermediateDirectories: true)
        let sourceFile = base.appendingPathComponent("source.caf")
        try Data(repeating: 0x33, count: 128).write(to: sourceFile)
        let importFiles = LocalAudioImportFiles(root: importRoot)
        let importMeetingID = MeetingID()
        let request = try await importFiles.prepareSelection(
            sourceFile,
            meetingID: importMeetingID,
            title: "Import Leak",
            preferences: ImportMeetingPreferencesSnapshot(
                transcriptLanguage: .automatic,
                summaryLanguage: .followSpokenLanguage,
                summaryFallbackLanguage: .english,
                vocabulary: []))
        // Use an unsafe extension so copySelectedAudio creates `Audio/<m>/Imports/<c>`
        // and then hits its rollback catch block, proving empty parents are pruned.
        let failingRequest = AudioImportRequest(
            meetingID: importMeetingID,
            copyID: request.copyID,
            title: request.title,
            fileExtension: "bad/ext",
            sourceByteCount: request.sourceByteCount,
            sourceModifiedAt: request.sourceModifiedAt,
            sourceBookmark: try #require(request.sourceBookmark),
            preferences: request.preferences)
        await #expect(throws: AudioImportFileError.invalidSource) {
            _ = try await importFiles.copySelectedAudio(failingRequest)
        }
        #expect(!FileManager.default.fileExists(
            atPath: importRoot.appendingPathComponent("Audio/\(importMeetingID.rawValue.uuidString)").path))

        // 2. Failed recording migration into a fresh folder prunes the empty destination `Audio/` shell.
        let origin = base.appendingPathComponent("origin", isDirectory: true)
        let dest = base.appendingPathComponent("dest", isDirectory: true)
        try makeAgedAudioFolder(under: origin, name: "meeting-move", file: "system.caf", size: 64, mtime: Date())
        let location = RecordingsLocation(
            defaultRoot: origin,
            markerURL: base.appendingPathComponent("marker.txt"))
        #expect(throws: CocoaError.self) {
            _ = try location.performMigration(
                from: origin,
                to: dest,
                commitRoot: { throw CocoaError(.fileWriteNoPermission) })
        }
        #expect(!FileManager.default.fileExists(atPath: dest.appendingPathComponent("Audio").path))
        #expect(FileManager.default.fileExists(atPath: origin.appendingPathComponent("Audio/meeting-move/system.caf").path))

        // 3. StopRecording discarding an unstarted shell removes its empty audio directory.
        let store = try MeetingStore.inMemory()
        let emptyID = MeetingID()
        let emptyDir = "Audio/\(emptyID.rawValue.uuidString)"
        let reserved = Meeting(
            id: emptyID, title: "Empty", startedAt: Date(), endedAt: nil,
            audioDirectory: emptyDir, lifecycleState: .recording)
        let reservedAsset = AudioAsset(
            meetingID: emptyID,
            channel: .microphone,
            role: .capture,
            relativePath: "\(emptyDir)/microphone.partial.caf",
            healthStatus: .pending)
        try await store.reserveRecording(reserved, assets: [reservedAsset], calendarEventID: nil)
        let stopFiles = SpyRecordingAudioFiles()
        let stopUseCase = StopRecording(
            audioFiles: stopFiles,
            store: store,
            lifecycle: NoopStopLifecycle())
        let outcome = await stopUseCase.execute(StopRecordingRequest(
            recordingShell: reserved,
            reservedAssets: [reservedAsset],
            captions: [],
            contextItems: [],
            companionCards: [],
            capture: StopRecordingCapture(publishedFiles: [:]),
            voiceprint: nil))
        if case .noAudioCaptured = outcome {
            // Expected.
        } else {
            Issue.record("Expected .noAudioCaptured, got \(outcome)")
        }
        #expect(stopFiles.removedDirectories == [emptyDir])
    }

    private func makeAgedAudioFolder(
        under root: URL,
        name: String,
        file: String,
        size: Int,
        mtime: Date
    ) throws {
        let dir = root.appendingPathComponent("Audio/\(name)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let fileURL = dir.appendingPathComponent(file)
        try Data(repeating: 0x0A, count: size).write(to: fileURL)
        try setMtime(mtime, on: [fileURL, dir])
    }

    private func setMtime(_ date: Date, on urls: [URL]) throws {
        for url in urls {
            try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: url.path)
        }
    }
}

private struct LocalOrphanFiles: OrphanAudioFiles {
    let location: RecordingsLocation
    var trash: @Sendable (URL) throws -> Void = moveToTestTrash

    static func trashed(_ name: String, beside root: URL) -> URL {
        root.appendingPathComponent("test-trash/\(name)", isDirectory: true)
    }

    /// `<root>/Audio/<name>` moves to `<root>/test-trash/<name>`.
    static let moveToTestTrash: @Sendable (URL) throws -> Void = { folder in
        let root = folder.deletingLastPathComponent().deletingLastPathComponent()
        let target = trashed(folder.lastPathComponent, beside: root)
        try FileManager.default.createDirectory(
            at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: folder, to: target)
    }

    func unavailableCustomRootPath() async -> String? {
        location.unavailableConfiguredRoot()?.path
    }

    func auditOrphanAudioDirectories(
        referencedDirectories: Set<String>,
        now: Date,
        graceInterval: TimeInterval
    ) async throws -> OrphanAudioAudit {
        try location.auditOrphanAudioDirectories(
            referencedDirectories: referencedDirectories,
            now: now,
            graceInterval: graceInterval)
    }

    func moveAudioDirectoryToTrash(_ relativePath: String) async throws -> AudioTrashOutcome {
        try location.trashAudioDirectory(relativePath, using: trash)
    }
}

private final class SpyRecordingAudioFiles: StartRecordingAudioFiles, StopRecordingAudioFiles {
    private let removals = Mutex<[String]>([])

    var removedDirectories: [String] {
        removals.withLock { $0 }
    }

    func captureFileExists(relativePath: String) async -> Bool { false }

    func removeEmptyAudioDirectory(_ relativePath: String) async {
        removals.withLock { $0.append(relativePath) }
    }
}

private struct NoopStopLifecycle: StopRecordingLifecycle {
    func kickPostCaptureProcessing() async {}
    func scheduleRecordingEngineRelease() async {}
}
