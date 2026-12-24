import ApplicationKit
import AudioCaptureKit
import DiarizationKit
import Foundation
import OSLog
import StorageKit

extension AppServices {
    func audioInputOptions() async -> [AudioInputOption] {
        (try? await LoadAudioInputOptions(inputs: AppAudioInputListing()).execute(())) ?? []
    }

    func recordingStorageLocation() async -> RecordingStorageLocation {
        let result = try? await ManageRecordingStorage(
            storage: AppRecordingStorageManager(location: recordingsLocation),
            storageMutex: recordingStorageMutex
        ).execute(ManageRecordingStorageRequest(action: .inspect))
        guard case .location(let location) = result else {
            return RecordingStorageLocation(
                currentRoot: recordingsLocation.currentRoot(),
                defaultRoot: recordingsLocation.defaultRoot,
                isCustom: recordingsLocation.isCustom,
                unavailableCustomRootPath: recordingsLocation.unavailableConfiguredRoot()?.path)
        }
        return location
    }

    func updateRecordingStorage(
        _ action: ManageRecordingStorageAction,
        progress: @escaping @MainActor (RecordingStorageProgress) -> Void
    ) async throws -> (location: RecordingStorageLocation, recordingCount: Int) {
        try audioImports.beginStorageMove()
        defer { audioImports.endStorageMove() }
        guard try await store.audioImportQueuePage(limit: 1).unfinished == 0 else {
            throw AudioImportQueueError.busy
        }
        let result = try await ManageRecordingStorage(
            // Settings is a separate scene with no recording-phase gate, so
            // the move is reachable mid-capture. Moving a live meeting's
            // directory across volumes copies and then unlinks it underneath
            // the open writers, so the phase gate below is backed by an
            // explicit reservation sampled just before the first rename.
            storage: AppRecordingStorageManager(
                location: recordingsLocation,
                reservedDirectoryNames: { [recording] in
                    await MainActor.run { recording.reservedAudioDirectoryNames }
                }),
            activity: AppRecordingStorageActivity(recording: recording),
            storageMutex: recordingStorageMutex
        ).execute(ManageRecordingStorageRequest(
            action: action,
            progress: { update in
                await MainActor.run { progress(update) }
            }))
        guard case .moved(let location, let recordingCount) = result else {
            preconditionFailure("Recording storage update returned an inspection result")
        }
        return (location, recordingCount)
    }

    func rememberedVoiceSummaries() async throws -> [RememberedVoiceSummary] {
        let arguments = ProcessInfo.processInfo.arguments
        let usesTemporaryStore = arguments.contains("-use-temp-store")
        let result = try await ManageRememberedVoices(
            catalog: AppRememberedVoiceCatalog(
                gallery: voiceGallery,
                usesTemporaryStore: usesTemporaryStore,
                simulateUnavailable: usesTemporaryStore
                    && arguments.contains("-simulate-voice-storage-unavailable"),
                simulateSampleVoices: usesTemporaryStore
                    && arguments.contains("-simulate-remembered-voices"))
        ).execute(.list)
        guard case .voices(let voices) = result else { return [] }
        return voices
    }

    /// False when the voice was no longer there to confirm.
    func confirmRememberedVoiceConsent(id: UUID, consent: VoiceConsent) async throws -> Bool {
        let arguments = ProcessInfo.processInfo.arguments
        let usesTemporaryStore = arguments.contains("-use-temp-store")
        let result = try await ManageRememberedVoices(
            catalog: AppRememberedVoiceCatalog(
                gallery: voiceGallery,
                usesTemporaryStore: usesTemporaryStore,
                simulateUnavailable: usesTemporaryStore
                    && arguments.contains("-simulate-voice-storage-unavailable"),
                simulateSampleVoices: usesTemporaryStore
                    && arguments.contains("-simulate-remembered-voices"))
        ).execute(.confirmConsent(id, consent))
        return result == .updated
    }

    func removeRememberedVoice(id: UUID) async throws {
        let arguments = ProcessInfo.processInfo.arguments
        let usesTemporaryStore = arguments.contains("-use-temp-store")
        _ = try await ManageRememberedVoices(
            catalog: AppRememberedVoiceCatalog(
                gallery: voiceGallery,
                usesTemporaryStore: usesTemporaryStore,
                simulateUnavailable: usesTemporaryStore
                    && arguments.contains("-simulate-voice-storage-unavailable"),
                simulateSampleVoices: usesTemporaryStore
                    && arguments.contains("-simulate-remembered-voices"))
        ).execute(.remove(id))
    }

    func removeAllRememberedVoices() async throws {
        let arguments = ProcessInfo.processInfo.arguments
        let usesTemporaryStore = arguments.contains("-use-temp-store")
        _ = try await ManageRememberedVoices(
            catalog: AppRememberedVoiceCatalog(
                gallery: voiceGallery,
                usesTemporaryStore: usesTemporaryStore,
                simulateUnavailable: usesTemporaryStore
                    && arguments.contains("-simulate-voice-storage-unavailable"),
                simulateSampleVoices: usesTemporaryStore
                    && arguments.contains("-simulate-remembered-voices"))
        ).execute(.removeAll)
    }

    /// Runs at launch, before a purge or "Forget all voices" can delete the
    /// gallery that marks an install as already using automatic naming.
    func latchVoiceAutoNamingPreference() {
        guard !usesTemporaryMeetingStore else { return }
        VoiceAutoNamingPreference.latchIfUnset(existingVoiceGalleryExists: voiceGallery.exists)
    }

    /// Reading the gallery deletes its expired voices. Without this, one could
    /// outlive its date until a meeting or Settings happened to read it.
    func purgeExpiredVoices() {
        guard !usesTemporaryMeetingStore, voiceGallery.exists else { return }
        Task.detached(priority: .utility) { [voiceGallery] in
            do {
                _ = try voiceGallery.voices()
            } catch {
                Logger(subsystem: "app.portavoz.mac", category: "voice-gallery")
                    .error("Voices could not be read to purge expired ones")
            }
        }
    }
}

private struct AppAudioInputListing: AudioInputListing {
    func audioInputOptions() async throws -> [AudioInputOption] {
        try await Task.detached(priority: .utility) {
            try AudioDeviceCatalog.inputDevices().map {
                AudioInputOption(uid: $0.uid, name: $0.name)
            }
        }.value
    }
}

@MainActor
struct AppRecordingStorageActivity: RecordingStorageActivity {
    let recording: RecordingController

    /// `processing` counts as busy: post-capture workers still read the
    /// meeting's audio, and publication resolves paths under the current root.
    func recordingStorageIsBusy() async -> Bool {
        switch recording.phase {
        case .preparing, .recording, .processing: true
        case .idle, .done, .failed: false
        }
    }
}

private struct AppRecordingStorageManager: RecordingStorageManaging {
    private let location: RecordingsLocation

    /// Directory names that must stay where they are because their writers are
    /// live. `ManageRecordingStorage` samples the recording phase once before
    /// the move; sampling again here, immediately before the first rename,
    /// narrows the window in which a capture started after that check could
    /// have its directory moved out from under it.
    private let reservedDirectoryNames: @Sendable () async -> Set<String>

    init(
        location: RecordingsLocation,
        reservedDirectoryNames: @escaping @Sendable () async -> Set<String> = { [] }
    ) {
        self.location = location
        self.reservedDirectoryNames = reservedDirectoryNames
    }

    func recordingStorageLocation() async -> RecordingStorageLocation {
        RecordingStorageLocation(
            currentRoot: location.currentRoot(),
            defaultRoot: location.defaultRoot,
            isCustom: location.isCustom,
            unavailableCustomRootPath: location.unavailableConfiguredRoot()?.path)
    }

    func migrateRecordingStorage(
        to destination: URL?,
        progress: @escaping RecordingStorageProgressHandler
    ) async throws -> Int {
        let reserved = await reservedDirectoryNames()
        let (updates, continuation) = AsyncStream<RecordingStorageProgress>.makeStream()
        let progressTask = Task {
            for await update in updates {
                await progress(update)
            }
        }
        do {
            let moved = try await Task.detached(priority: .userInitiated) {
                try location.migrateRoot(
                    to: destination,
                    skipping: reserved
                ) { completed, total in
                    continuation.yield(RecordingStorageProgress(
                        completed: completed,
                        total: total))
                }
            }.value
            continuation.finish()
            await progressTask.value
            return moved
        } catch {
            continuation.finish()
            await progressTask.value
            // Translated here rather than leaked upward: presentation reads
            // ApplicationKit errors, and a bare StorageKit error would render
            // as an opaque description under a "nothing was lost" message that
            // is false for exactly this case.
            if case RecordingsMigrationError.stranded(let count, let at, _) = error {
                throw ManageRecordingStorageError.recordingsStranded(
                    count: count,
                    path: at.path)
            }
            if case RecordingsMigrationError.recordingsInUse = error {
                throw ManageRecordingStorageError.recordingInProgress
            }
            if case RecordingsMigrationError.customRootUnavailable(let at) = error {
                throw ManageRecordingStorageError.customRootUnavailable(path: at.path)
            }
            throw error
        }
    }

    func forgetUnavailableRecordingRoot() async throws {
        try location.forgetUnavailableRoot()
    }
}

private struct AppRememberedVoiceCatalog: RememberedVoiceCatalogManaging {
    let gallery: VoiceGallery
    let usesTemporaryStore: Bool
    let simulateUnavailable: Bool
    let simulateSampleVoices: Bool

    func rememberedVoiceSummaries() async throws -> [RememberedVoiceSummary] {
        if simulateUnavailable {
            throw VoiceprintStore.VoiceprintError.missingKey
        }
        if simulateSampleVoices {
            let now = Date()
            return [
                RememberedVoiceSummary(
                    id: UUID(uuidString: "00000000-0000-0000-0000-000000000438") ?? UUID(),
                    name: "Ana",
                    createdAt: now.addingTimeInterval(-90 * 24 * 60 * 60),
                    consentedAt: nil,
                    expiresAt: nil),
                RememberedVoiceSummary(
                    id: UUID(uuidString: "00000000-0000-0000-0000-000000000439") ?? UUID(),
                    name: "Carlos",
                    createdAt: now.addingTimeInterval(-170 * 24 * 60 * 60),
                    consentedAt: now.addingTimeInterval(-170 * 24 * 60 * 60),
                    expiresAt: now.addingTimeInterval(10 * 24 * 60 * 60))
            ]
        }
        guard !usesTemporaryStore else { return [] }
        return try await Task.detached(priority: .utility) {
            try gallery.voices().map {
                RememberedVoiceSummary(
                    id: $0.id,
                    name: $0.name,
                    createdAt: $0.createdAt,
                    consentedAt: $0.consentedAt,
                    consentNote: $0.consentNote,
                    expiresAt: $0.expiresAt)
            }
        }.value
    }

    func confirmRememberedVoiceConsent(id: UUID, consent: VoiceConsent) async throws -> Bool {
        guard !usesTemporaryStore else { return true }
        return try await Task.detached(priority: .utility) {
            try gallery.confirmConsent(
                id: id,
                consentedAt: consent.confirmedAt,
                consentNote: consent.note,
                expiresAt: consent.expiresAt)
        }.value
    }

    func removeRememberedVoice(id: UUID) async throws {
        guard !usesTemporaryStore else { return }
        try await Task.detached(priority: .utility) {
            try gallery.remove(id: id)
        }.value
    }

    func removeAllRememberedVoices() async throws {
        guard !usesTemporaryStore else { return }
        try await Task.detached(priority: .utility) {
            try gallery.deleteAll()
        }.value
    }
}
