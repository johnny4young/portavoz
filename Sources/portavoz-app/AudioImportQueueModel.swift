import ApplicationKit
import Foundation
import Observation
import PortavozCore

@MainActor
protocol AudioImportQueueClient: AnyObject {
    func observeAudioImports(offset: Int) -> AsyncThrowingStream<AudioImportQueuePage, Error>
    func admitAudioImports(_ urls: [URL]) async throws
    func makeAudioImportWorker() -> ProcessAudioImports
    func nextAudioImportWake() async throws -> Date?
    func cancelAudioImport(_ id: MeetingID) async throws
    func retryAudioImport(_ id: MeetingID) async throws
    func setMeetingExcludedFromSpotlight(_ excluded: Bool, meetingID: MeetingID) async throws
    func audioImportWorkFinished()
    /// One import settled; derived search can include it before the drain ends.
    func audioImportCompleted(_ id: MeetingID)
}

extension AudioImportQueueClient {
    func audioImportCompleted(_ id: MeetingID) {}
}

/// One process owner; closing a Library window does not cancel admitted work.
@Observable @MainActor
final class AudioImportQueueModel {
    private(set) var page = AudioImportQueuePage(entries: [], total: 0, unfinished: 0, offset: 0)
    private(set) var currentID: MeetingID?
    private(set) var phase: ImportMeetingProgress?
    private(set) var isAdmitting = false
    private(set) var isDraining = false
    private(set) var error: String?
    private(set) var offset = 0
    private(set) var storageMoveActive = false
    @ObservationIgnored private weak var client: (any AudioImportQueueClient)?
    @ObservationIgnored private var observation: Task<Void, Never>?
    @ObservationIgnored private var drain: Task<Void, Never>?
    @ObservationIgnored private var wake: Task<Void, Never>?
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var observationGeneration = 0
    @ObservationIgnored private var rerun = false
    @ObservationIgnored private var failedDrains = 0
    @ObservationIgnored private var errorFromDrain = false
    @ObservationIgnored private let failureBackoff: TimeInterval

    init(client: any AudioImportQueueClient, failureBackoff: TimeInterval = ProcessingWakeSchedule.failedDrainBackoff) {
        self.client = client
        self.failureBackoff = failureBackoff
    }

    deinit { observation?.cancel(); drain?.cancel(); wake?.cancel() }

    func start() {
        if observation == nil { observePage() }
        kick()
    }

    /// A recording or another model may have held an import back.
    func resumeHeldImports() {
        guard drain != nil || page.unfinished > 0 else { return }
        kick()
    }

    func admit(_ urls: [URL]) async throws {
        guard let client, !isAdmitting, !storageMoveActive else { throw AudioImportQueueError.busy }
        isAdmitting = true
        defer { isAdmitting = false }
        try await client.admitAudioImports(urls)
        showPage(0)
        kick()
    }

    func showPage(_ next: Int) {
        guard next >= 0 else { return }
        offset = next
        observePage()
    }

    func dismissError() {
        error = nil
        // A failed stream has ended, and a later error may have replaced its message.
        // Resume it so clearing any error cannot leave the queue without updates.
        observePage()
    }

    func cancel(_ id: MeetingID) async {
        do {
            try await client?.cancelAudioImport(id)
            if currentID == id {
                rerun = true
                drain?.cancel()
            } else { kick() }
        } catch { reportFailedAction(AudioImportQueueError.storage.localizedDescription) }
    }

    func retry(_ id: MeetingID) async {
        do {
            try await client?.retryAudioImport(id)
            kick()
        } catch { reportFailedAction(AudioImportQueueError.storage.localizedDescription) }
    }

    func setExcludedFromSpotlight(_ excluded: Bool, for id: MeetingID) async {
        let failure = L10n.text("Could not change whether Spotlight sees this meeting. Try again.")
        do {
            try await client?.setMeetingExcludedFromSpotlight(excluded, meetingID: id)
            if error == failure { dismissError() }
        } catch { reportFailedAction(failure) }
    }

    /// A drain that recovers clears only its own error, never one the user
    /// still has to act on.
    private func reportFailedAction(_ message: String) {
        errorFromDrain = false
        error = message
    }

    /// Joins native/model cleanup before another owner may start.
    func suspend() async {
        generation += 1
        rerun = false
        failedDrains = 0
        wake?.cancel()
        wake = nil
        let current = drain
        current?.cancel()
        await current?.value
        drain = nil
        isDraining = false
        currentID = nil
        phase = nil
    }

    func beginStorageMove() throws {
        guard !storageMoveActive, !isAdmitting, !isDraining, page.unfinished == 0 else {
            throw AudioImportQueueError.busy
        }
        storageMoveActive = true
    }

    func endStorageMove() { storageMoveActive = false; kick() }

    private func observePage() {
        observation?.cancel()
        observationGeneration += 1
        let revision = observationGeneration
        guard let stream = client?.observeAudioImports(offset: offset) else { return }
        observation = Task { [weak self] in
            do {
                for try await page in stream {
                    guard let self, !Task.isCancelled, revision == self.observationGeneration else { return }
                    if page.entries.isEmpty, self.offset > 0 {
                        self.showPage(max(0, self.offset - 20))
                        return
                    }
                    self.page = page
                }
            } catch {
                guard !Task.isCancelled, let self, revision == self.observationGeneration else { return }
                self.errorFromDrain = false
                self.error = AudioImportQueueError.storage.localizedDescription
            }
        }
    }

    private func kick() {
        guard !storageMoveActive, let client else { return }
        wake?.cancel()
        wake = nil
        guard drain == nil else { rerun = true; return }
        generation += 1
        let revision = generation
        let worker = client.makeAudioImportWorker()
        rerun = false
        isDraining = true
        drain = Task { [weak self] in
            var failed = false
            do {
                _ = try await worker.execute(.init(started: { [weak self] id in
                    await self?.started(id, revision: revision)
                }, progress: { [weak self] id, phase in
                    await self?.progress(id, phase: phase, revision: revision)
                }, completed: { [weak self] id in
                    await self?.completed(id, revision: revision)
                }))
            } catch {
                if !(error is CancellationError), !Task.isCancelled {
                    failed = true
                    self?.errorFromDrain = true
                    self?.error = AudioImportQueueError.storage.localizedDescription
                }
            }
            await self?.finished(revision: revision, afterDrainFailure: failed)
        }
    }

    private func started(_ id: MeetingID, revision: Int) {
        guard generation == revision else { return }
        currentID = id
        phase = nil
    }

    private func progress(_ id: MeetingID, phase: ImportMeetingProgress, revision: Int) {
        guard generation == revision, currentID == id else { return }
        self.phase = phase
    }

    private func completed(_ id: MeetingID, revision: Int) {
        guard generation == revision else { return }
        client?.audioImportCompleted(id)
    }

    private func finished(revision: Int, afterDrainFailure: Bool) async {
        guard generation == revision else { return }
        isDraining = false
        currentID = nil
        phase = nil
        client?.audioImportWorkFinished()
        failedDrains = afterDrainFailure ? failedDrains + 1 : 0
        // A drain that claimed again clears the busy-library error it recovered from.
        if !afterDrainFailure, errorFromDrain { dismissError(); errorFromDrain = false }
        if rerun { drain = nil; kick(); return }
        let next: Date?
        if afterDrainFailure {
            next = ProcessingWakeSchedule.retryDate(
                afterConsecutiveFailures: failedDrains, base: failureBackoff, at: Date())
        } else {
            // The idle lookup is still part of this owner. Retain its task so
            // suspension can cancel/join it and admission queues one replacement,
            // rather than abandoning the read while another drain starts.
            do {
                next = try await client?.nextAudioImportWake()
            } catch {
                guard generation == revision, !Task.isCancelled else { return }
                self.error = AudioImportQueueError.storage.localizedDescription
                drain = nil
                if rerun { kick() }
                return
            }
        }
        guard generation == revision else { return }
        drain = nil
        if rerun { kick(); return }
        guard !storageMoveActive, let next else { return }
        wake = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(max(0, next.timeIntervalSinceNow))) } catch { return }
            guard !Task.isCancelled else { return }
            self?.kick()
        }
    }
}

enum AudioImportQueueError: Error, LocalizedError {
    case busy, storage, partialRemoval, selectionLimit, mixedBundles, unsupportedFormat
    case preMigrationBackupsRemain, preMigrationBackupsKeptDamagedLibrary, preMigrationBackupsKeptOtherMeetings

    var errorDescription: String? {
        switch self {
        case .busy: L10n.text("Audio work is still finishing. Try again shortly.")
        case .storage: L10n.text("The import queue could not be updated. Your original files have not been changed.")
        case .partialRemoval:
            L10n.text("Some audio files could not be removed, so the meeting stayed in Recently deleted.")
        case .preMigrationBackupsRemain:
            L10n.text(
                // swiftlint:disable:next line_length
                "The meeting was deleted, but older database backups could not be removed. You can remove them in Settings → Data & privacy.")
        case .preMigrationBackupsKeptDamagedLibrary:
            L10n.text(
                // swiftlint:disable:next line_length
                "The meeting was deleted, but your library is damaged. Database backups were kept because one may be the only good version.")
        case .preMigrationBackupsKeptOtherMeetings:
            L10n.text(
                // swiftlint:disable:next line_length
                "The meeting was deleted, but it may still be in a database backup. That backup was kept because it may have meetings that aren’t in this library.")
        case .mixedBundles: L10n.text("Import a meeting bundle on its own, or choose multiple audio files.")
        case .selectionLimit: L10n.text("Choose between 1 and 1,000 audio files to import.")
        case .unsupportedFormat: L10n.text("Choose M4A, CAF, WAV, MP3, AAC, AIFF or M4B audio files to import.")
        }
    }
}
