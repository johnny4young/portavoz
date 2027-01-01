import ApplicationKit
import Foundation
import IntegrationsKit
import PortavozCore
import StorageKit
import UniformTypeIdentifiers

extension UTType {
    /// The `.portavoz` interchange file (declared in Info.plist).
    static let meetingBundle = UTType(
        exportedAs: MeetingBundle.typeIdentifier, conformingTo: .data)
}

extension AppServices {
    /// Imports a `.portavoz` file as a NEW meeting (fresh IDs throughout —
    /// importing the same file twice yields two independent meetings).
    /// Optional audio and Companion cards travel as additive v1 fields.
    func importBundle(from url: URL) async throws -> MeetingID {
        let meetingID = try await importMeetingBundleUseCase.execute(
            ImportMeetingBundleRequest(sourceURL: url))
        requestSearchReconciliation()
        return meetingID
    }

    private var importMeetingBundleUseCase: ImportMeetingBundle {
        ImportMeetingBundle(
            documents: AppImportMeetingBundleDocuments(),
            files: AppImportMeetingBundleFiles(root: audioRoot),
            store: store)
    }

    /// Streams one `.portavoz` archive to a private temporary file (v2 when
    /// audio is included, keeping memory bounded by chunk size) and returns
    /// any channels that existed on disk but could not be read.
    func exportMeetingBundleArchive(
        meetingID: MeetingID,
        includeAudio: Bool
    ) async throws -> ExportMeetingBundleArchiveOutcome {
        let destination = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(StagedExportFile.filenamePrefix)\(UUID().uuidString).portavoz")
        return try await exportMeetingBundleUseCase.exportArchive(
            ExportMeetingBundleRequest(
                meetingID: meetingID,
                includeAudio: includeAudio),
            to: destination)
    }

    private var exportMeetingBundleUseCase: ExportMeetingBundle {
        ExportMeetingBundle(
            store: store,
            files: AppExportMeetingBundleFiles(location: recordingsLocation),
            documents: AppExportMeetingBundleDocuments(),
            playbackLeases: audioPlaybackLeases)
    }
}

private struct AppExportMeetingBundleFiles: ExportMeetingBundleFiles {
    let location: RecordingsLocation

    func readBundleAudio(
        from relativeDirectory: String
    ) async -> [ExportMeetingBundleAttachment] {
        let directory = location.resolve(relativeDirectory)
        return await Task.detached(priority: .utility) {
            [AudioChannel.system, .microphone].compactMap { channel in
                guard let url = MeetingAudioLayout.channelFile(
                    named: channel.rawValue,
                    in: directory),
                    let data = try? Data(contentsOf: url, options: .mappedIfSafe)
                else { return nil }
                return ExportMeetingBundleAttachment(
                    channel: channel,
                    fileExtension: url.pathExtension,
                    data: data)
            }
        }.value
    }
    func scanBundleAudio(
        from relativeDirectory: String
    ) async -> ExportMeetingBundleAudioScan {
        let directory = location.resolve(relativeDirectory)
        return await Task.detached(priority: .utility) {
            var readable: [ExportMeetingBundleFileAttachment] = []
            var unreadable: [AudioChannel] = []
            for channel in [AudioChannel.system, .microphone] {
                guard let url = MeetingAudioLayout.channelFile(
                    named: channel.rawValue,
                    in: directory)
                else { continue }
                do {
                    let handle = try FileHandle(forReadingFrom: url)
                    try? handle.close()
                    if let attachment = ExportMeetingBundleFileAttachment(
                        channel: channel,
                        fileExtension: url.pathExtension,
                        sourceURL: url) {
                        readable.append(attachment)
                    } else {
                        unreadable.append(channel)
                    }
                } catch {
                    unreadable.append(channel)
                }
            }
            return ExportMeetingBundleAudioScan(
                readableFiles: readable,
                unreadableChannels: unreadable)
        }.value
    }
}

private struct AppExportMeetingBundleDocuments: ExportMeetingBundleDocuments {
    func encodeMeetingBundle(
        _ document: ExportMeetingBundleDocument
    ) async throws -> Data {
        try await Task.detached(priority: .utility) {
            let audioFiles = document.attachments.map {
                MeetingBundle.AudioAttachment(
                    name: $0.channel.rawValue,
                    fileExtension: $0.fileExtension,
                    data: $0.data)
            }
            return try MeetingBundle(
                meeting: document.meeting,
                speakers: document.speakers,
                segments: document.segments,
                summary: document.summary,
                contextItems: document.contextItems,
                companionCards: document.companionCards,
                audioFiles: audioFiles.isEmpty ? nil : audioFiles)
                .encoded()
        }.value
    }

    func writeMeetingBundleArchive(
        content: ExportMeetingBundleContent,
        audioFiles: [ExportMeetingBundleFileAttachment],
        to destinationURL: URL
    ) async throws {
        try await Task.detached(priority: .utility) {
            let bundle = MeetingBundle(
                meeting: content.meeting,
                speakers: content.speakers,
                segments: content.segments,
                summary: content.summary,
                contextItems: content.contextItems,
                companionCards: content.companionCards)
            if audioFiles.isEmpty {
                let data = try bundle.encoded()
                try data.write(to: destinationURL, options: .atomic)
                try? FileManager.default.setAttributes(
                    [.posixPermissions: 0o600], ofItemAtPath: destinationURL.path)
            } else {
                let sources = audioFiles.map {
                    MeetingBundleArchive.SourceAudioFile(
                        name: $0.channel.rawValue,
                        fileExtension: $0.fileExtension,
                        sourceURL: $0.sourceURL)
                }
                try MeetingBundleArchive.writeV2(
                    bundle: bundle,
                    audioFiles: sources,
                    to: destinationURL)
            }
        }.value
    }
}

private let stagedImportPrefix = "portavoz-import-stage-"

private struct AppImportMeetingBundleDocuments: ImportMeetingBundleDocuments {
    func readRemappedBundle(
        from source: URL
    ) async throws -> ImportedMeetingBundleDocument {
        try await Task.detached(priority: .utility) {
            let stageDir = FileManager.default.temporaryDirectory
                .appendingPathComponent("\(stagedImportPrefix)\(UUID().uuidString)", isDirectory: true)
            do {
                let result = try MeetingBundleArchive.readBundle(
                    from: source,
                    extractAudioTo: stageDir)
                let bundle = result.bundle.remappedForImport()
                let attachments: [ImportedMeetingBundleAttachment]
                if !result.extractedAudio.isEmpty {
                    attachments = try result.extractedAudio.map {
                        try ImportedMeetingBundleAttachment(
                            name: $0.name,
                            fileExtension: $0.fileExtension,
                            data: Data(),
                            stagedFileURL: $0.fileURL)
                    }
                } else {
                    try? FileManager.default.removeItem(at: stageDir)
                    attachments = try (bundle.audioFiles ?? []).map {
                        try ImportedMeetingBundleAttachment(
                            name: $0.name,
                            fileExtension: $0.fileExtension,
                            data: $0.data)
                    }
                }
                return try ImportedMeetingBundleDocument(
                    meeting: bundle.meeting,
                    speakers: bundle.speakers,
                    segments: bundle.segments,
                    summary: bundle.summary,
                    contextItems: bundle.contextItems,
                    companionCards: bundle.companionCards ?? [],
                    attachments: attachments)
            } catch {
                try? FileManager.default.removeItem(at: stageDir)
                throw error
            }
        }.value
    }
}

struct AppImportMeetingBundleFiles: ImportMeetingBundleFiles {
    let root: URL

    func stageBundleAudio(
        _ attachments: [ImportedMeetingBundleAttachment],
        meetingID: MeetingID
    ) async throws -> ImportedMeetingBundleAudio {
        let root = root
        let task = Task.detached(priority: .utility) {
            let relativeDirectory = "Audio/\(meetingID.rawValue.uuidString)"
            let directory = root.appendingPathComponent(
                relativeDirectory,
                isDirectory: true)
            let files = FileManager.default
            let stageDirs = Set(attachments.compactMap { $0.stagedFileURL?.deletingLastPathComponent() })
            defer {
                for dir in stageDirs {
                    try? files.removeItem(at: dir)
                }
            }
            guard !files.fileExists(atPath: directory.path) else {
                throw ImportMeetingBundleError.audioDirectoryAlreadyExists(
                    relativeDirectory)
            }
            do {
                try Task.checkCancellation()
                try files.createDirectory(
                    at: directory,
                    withIntermediateDirectories: true,
                    attributes: [.posixPermissions: 0o700])
                for attachment in attachments {
                    try Task.checkCancellation()
                    let filename =
                        "\(attachment.channel.rawValue).\(attachment.fileExtension)"
                    let file = directory.appendingPathComponent(filename)
                    if let stagedURL = attachment.stagedFileURL {
                        try files.moveItem(at: stagedURL, to: file)
                    } else {
                        try attachment.data.write(to: file, options: .atomic)
                    }
                    try? files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
                }
                try Task.checkCancellation()
                return ImportedMeetingBundleAudio(
                    relativeDirectory: relativeDirectory)
            } catch {
                try? files.removeItem(at: directory)
                throw error
            }
        }
        return try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            task.cancel()
        }
    }

    func discardBundleAudio(_ audio: ImportedMeetingBundleAudio) async throws {
        let root = root
        let relativeDirectory = audio.relativeDirectory
        try await Task.detached(priority: .utility) {
            try RecordingsLocation.removeAudioDirectory(relativeDirectory, in: [root])
        }.value
    }
}

extension AppServices {
    /// Permanently removes a trashed meeting: its stored rows (FTS cleans via
    /// triggers), its audio folder on disk, and the database copies that hold it.
    /// When `allowTextOnlyWhenRootUnavailable` is true and every failed folder
    /// is on the missing custom root, the row is purged and those relative paths
    /// are queued in `pendingAudioRemoval`.
    @discardableResult
    func purgeMeeting(
        meetingID: MeetingID,
        allowTextOnlyWhenRootUnavailable: Bool = false
    ) async throws -> PurgeMeetingOutcome {
        let request = PurgeMeetingRequest(
            meetingID: meetingID,
            allowTextOnlyWhenRootUnavailable: allowTextOnlyWhenRootUnavailable)
        defer { requestSearchReconciliation() }
        do {
            let result = try await meetingPurge.purge(request)
            await databaseBackups.refreshAfterPurge(result.backupRemoval)
            if result.outcome == .audioRemovalFailed {
                throw AudioImportQueueError.partialRemoval
            }
            switch result.backupRemoval {
            case .finished: break
            case .failed: throw AudioImportQueueError.preMigrationBackupsRemain
            case .keptDamagedLibrary: throw AudioImportQueueError.preMigrationBackupsKeptDamagedLibrary
            case .keptOtherMeetings: throw AudioImportQueueError.preMigrationBackupsKeptOtherMeetings
            }
            return result.outcome
        } catch AudioImportFileError.acquisitionBusy {
            throw AudioImportQueueError.busy
        }
    }

    /// Empties tombstones older than 30 days (rows + audio) and drains any
    /// deferred audio removals whose custom root has returned.
    func purgeExpiredTrash() async {
        await Self.removeAbandonedBundleStages()
        pendingAudioRemovalCoordinator.trigger()
        await pendingAudioRemovalCoordinator.waitForIdle()
    }

    @discardableResult
    func runPendingAudioRemovalAndExpiredPurgePass() async -> PendingAudioRemovalCoordinator.Outcome {
        let drain = try? await drainPendingAudioRemovals()
        let wasBusy = drain?.wasBusy ?? false
        let cutoff = Date().addingTimeInterval(-30 * 86_400)
        if !wasBusy,
           let result = try? await meetingPurge.expired(cutoff),
           result.purgedCount > 0 {
            requestSearchReconciliation()
            await databaseBackups.refreshAfterPurge(result.backupRemoval)
        }
        let status = await loadTrashDriveStatus(cutoff: cutoff)
        return PendingAudioRemovalCoordinator.Outcome(wasBusy: wasBusy, trashStatus: status)
    }

    /// Deletes meeting copies that a crash left in the temporary folder. The
    /// day of grace protects a copy another running Portavoz is still using.
    static func removeAbandonedBundleStages(
        in directory: URL = FileManager.default.temporaryDirectory,
        olderThan cutoff: Date = Date().addingTimeInterval(-86_400)
    ) async {
        await Task.detached(priority: .utility) {
            let files = FileManager.default
            let items = (try? files.contentsOfDirectory(
                at: directory, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
            for item in items
            where [StagedExportFile.filenamePrefix, stagedImportPrefix].contains(
                where: item.lastPathComponent.hasPrefix) {
                let modified = try? item.resourceValues(
                    forKeys: [.contentModificationDateKey]).contentModificationDate
                if let modified, modified < cutoff { try? files.removeItem(at: item) }
            }
        }.value
    }
}
