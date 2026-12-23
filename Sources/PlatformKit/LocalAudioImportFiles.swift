import Darwin
import Foundation
import PortavozCore

/// Native file operations for the nonsandboxed Mac app. Every supplied URL
/// comes from explicit selection or the application's recording root.
public struct LocalAudioImportFiles: AudioImportFiles {
    let root: URL
    /// Read-only fallback for already published copies, matching
    /// `RecordingsLocation.resolve`: an unplugged custom root makes the app
    /// write to the default root, and a later resume must still find that copy.
    let fallbackRoot: URL?

    public init(root: URL, fallbackRoot: URL? = nil) {
        self.root = root.standardizedFileURL.resolvingSymlinksInPath()
        let fallback = fallbackRoot?.standardizedFileURL.resolvingSymlinksInPath()
        self.fallbackRoot = fallback == self.root ? nil : fallback
    }

    public func prepareSelection(
        _ source: URL, meetingID: MeetingID, title: String,
        preferences: ImportMeetingPreferencesSnapshot
    ) async throws -> AudioImportRequest {
        try await Self.offMainActor {
            try Task.checkCancellation()
            let source = source.standardizedFileURL.resolvingSymlinksInPath()
            let metadata = try AudioImportSourceMetadata.read(source)
            let fileExtension = source.pathExtension.isEmpty ? "m4a" : source.pathExtension.lowercased()
            guard AudioImportRequest.isSafeFileExtension(fileExtension) else {
                throw AudioImportFileError.invalidSource
            }
            #if os(macOS)
            let options: URL.BookmarkCreationOptions = [.withoutImplicitSecurityScope]
            #else
            let options: URL.BookmarkCreationOptions = []
            #endif
            let bookmark = try source.bookmarkData(
                options: options, includingResourceValuesForKeys: [.fileResourceIdentifierKey], relativeTo: nil)
            return AudioImportRequest(
                meetingID: meetingID, title: title, fileExtension: fileExtension,
                sourceByteCount: metadata.size, sourceModifiedAt: metadata.modifiedAt,
                sourceBookmark: bookmark, preferences: preferences)
        }
    }

    public func copySelectedAudio(_ input: AudioImportRequest) async throws -> AudioImportCopy {
        try await Self.offMainActor {
            try Task.checkCancellation()
            guard let bookmark = input.sourceBookmark,
                  input.copiedAudioDirectory == nil, input.copiedAudioDigest == nil else {
                throw AudioImportFileError.invalidSource
            }
            var stale = false
            let source: URL
            do {
                source = try URL(resolvingBookmarkData: bookmark, options: [.withoutUI, .withoutMounting],
                                 relativeTo: nil, bookmarkDataIsStale: &stale)
            } catch {
                throw AudioImportFileError.sourceUnavailable
            }
            let before = try AudioImportSourceMetadata.read(source)
            guard before.matches(input) else { throw AudioImportFileError.sourceChanged }
            let identityKeys: Set<URLResourceKey> = [.fileResourceIdentifierKey]
            let selectedValues = URL.resourceValues(forKeys: identityKeys, fromBookmarkData: bookmark)
            guard let admitted = selectedValues?.fileResourceIdentifier,
                  let current = try source.resourceValues(forKeys: identityKeys).fileResourceIdentifier,
                  admitted.isEqual(current) else { throw AudioImportFileError.sourceChanged }
            let relative = input.copyDirectory
            let directory = try ownedDirectory(relative, meetingID: input.meetingID, createParents: true)
            let files = FileManager.default
            // Only an unpublished, durably reserved stage reaches this method.
            // Source validation precedes reclamation so an unavailable source
            // does not destroy the last, possibly complete staged bytes.
            if files.fileExists(atPath: directory.path) { try files.removeItem(at: directory) }
            try files.createDirectory(
                at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            do {
                let destination = try audioURL(in: directory, fileExtension: input.fileExtension)
                let digest = try AudioImportFileTransfer.copy(from: source, to: destination, expectedSize: before.size)
                try? files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: destination.path)
                let afterIdentity = try URL(fileURLWithPath: source.path)
                    .resourceValues(forKeys: identityKeys).fileResourceIdentifier
                guard try AudioImportSourceMetadata.read(source) == before,
                      let afterIdentity, admitted.isEqual(afterIdentity) else {
                    throw AudioImportFileError.sourceChanged
                }
                return AudioImportCopy(fileURL: destination, relativeDirectory: relative, digest: digest)
            } catch {
                try? files.removeItem(at: directory)
                // Prune empty `Imports/` and `<meetingID>/` parents so a failed or
                // cancelled import never leaves empty folders behind under `Audio/`.
                let importsParent = directory.deletingLastPathComponent()
                let meetingParent = importsParent.deletingLastPathComponent()
                if rmdir(importsParent.path) == 0 {
                    _ = rmdir(meetingParent.path)
                }
                throw error
            }
        }
    }

    public func verifyOwnedAudio(_ input: AudioImportRequest) async throws -> AudioImportCopy {
        try await Self.offMainActor {
            try Task.checkCancellation()
            guard input.sourceBookmark == nil, let relative = input.copiedAudioDirectory,
                  let expected = input.copiedAudioDigest else { throw AudioImportFileError.invalidOwnedCopy }
            var directory = try ownedDirectory(relative, meetingID: input.meetingID, createParents: false)
            if !FileManager.default.fileExists(atPath: directory.path), let fallbackRoot {
                let fallback = try ownedDirectory(
                    relative, meetingID: input.meetingID, createParents: false, base: fallbackRoot)
                if FileManager.default.fileExists(atPath: fallback.path) { directory = fallback }
            }
            let file = try audioURL(in: directory, fileExtension: input.fileExtension)
            let metadata = try AudioImportSourceMetadata.read(file)
            guard metadata.size == input.sourceByteCount else { throw AudioImportFileError.invalidOwnedCopy }
            let digest = try AudioImportFileTransfer.digest(file, expectedSize: metadata.size)
            guard digest == expected, try AudioImportSourceMetadata.read(file) == metadata else {
                throw AudioImportFileError.invalidOwnedCopy
            }
            return AudioImportCopy(fileURL: file, relativeDirectory: relative, digest: digest)
        }
    }

    static func offMainActor<Value: Sendable>(
        _ operation: @escaping @Sendable () throws -> Value
    ) async throws -> Value {
        // A detached task does not inherit cancellation. Reject an already
        // cancelled caller before it can race the cancellation handler.
        try Task.checkCancellation()
        let task = Task.detached(priority: .utility, operation: operation)
        return try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
    }

    private func ownedDirectory(
        _ relative: String, meetingID: MeetingID, createParents: Bool, base: URL? = nil
    ) throws -> URL {
        let root = base ?? self.root
        let parts = relative.split(separator: "/", omittingEmptySubsequences: false)
        guard root.isFileURL, parts.count == 4, parts[0] == "Audio",
              parts[1] == Substring(meetingID.rawValue.uuidString), parts[2] == "Imports",
              let attempt = UUID(uuidString: String(parts[3])), attempt.uuidString == parts[3] else {
            throw AudioImportFileError.invalidOwnedCopy
        }
        var directory = root
        for (index, part) in parts.enumerated() {
            directory.appendPathComponent(String(part), isDirectory: true)
            guard directory.resolvingSymlinksInPath().path == directory.standardizedFileURL.path else {
                throw AudioImportFileError.invalidOwnedCopy
            }
            if createParents, index < parts.count - 1 {
                try FileManager.default.createDirectory(
                    at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            }
        }
        return directory
    }

    private func audioURL(in directory: URL, fileExtension: String) throws -> URL {
        guard AudioImportRequest.isSafeFileExtension(fileExtension) else {
            throw AudioImportFileError.invalidSource
        }
        let url = directory.appendingPathComponent("system.\(fileExtension)")
        guard url.resolvingSymlinksInPath().path == url.standardizedFileURL.path else {
            throw AudioImportFileError.invalidOwnedCopy
        }
        return url
    }
}
