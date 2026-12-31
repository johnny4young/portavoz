import Darwin
import Foundation

/// Typed errors thrown when refusing to remove an invalid or symlinked audio path.
public enum AudioDirectoryRemovalError: Error, LocalizedError, Equatable, Sendable {
    case invalidRelativePath(String)
    case symlinkRejected(String)
    case notADirectory(String)
    case inaccessible(String)
    case rootUnavailable(String)

    public var errorDescription: String? {
        switch self {
        case .invalidRelativePath(let path):
            "Invalid audio directory path: \(path)"
        case .symlinkRejected(let path):
            "Refused to follow symbolic link inside audio storage: \(path)"
        case .notADirectory(let path):
            "Audio storage target is not a directory: \(path)"
        case .inaccessible(let path):
            "Audio storage path could not be inspected: \(path)"
        case .rootUnavailable(let path):
            "The recordings folder is unavailable: \(path)"
        }
    }
}

/// What happened to the copies of one audio folder across the active roots.
public struct AudioTrashOutcome: Equatable, Sendable {
    public var movedCopies: Int
    public var movedBytes: Int64
    public var keptCopies: Int

    public init(movedCopies: Int = 0, movedBytes: Int64 = 0, keptCopies: Int = 0) {
        self.movedCopies = movedCopies
        self.movedBytes = movedBytes
        self.keptCopies = keptCopies
    }
}

extension RecordingsLocation {
    /// Removes a validated `Audio/...` directory across every active root,
    /// rejecting symlinks at every path component and pruning empty parent
    /// directories strictly below `Audio/`. While a configured custom root is
    /// unavailable, succeeds only if a reachable root held the directory;
    /// otherwise its audio may be on the missing drive, so it refuses.
    public func removeAudioDirectory(_ relativePath: String) throws {
        let roots = activeRoots()
        guard let unavailable = unavailableConfiguredRoot() else {
            try Self.removeAudioDirectory(relativePath, in: roots)
            return
        }
        let segments = try Self.validatedAudioDirectorySegments(relativePath)
        let foundReachable = roots.contains { root in
            let path = segments.reduce(root) { $0.appendingPathComponent($1) }.path
            return (try? FileManager.default.attributesOfItem(atPath: path)) != nil
        }
        try Self.removeAudioDirectory(relativePath, in: roots)
        guard foundReachable else { throw AudioDirectoryRemovalError.rootUnavailable(unavailable.path) }
    }

    /// Read-only preflight matching `removeAudioDirectory`: validates segments
    /// and rejects symlinks/non-directories across every active root without
    /// deleting anything, throwing `rootUnavailable` only when no active root
    /// holds the directory while a custom root is missing.
    public func validateAudioDirectoryRemoval(_ relativePath: String) throws {
        let segments = try Self.validatedAudioDirectorySegments(relativePath)
        var foundReachable = false
        for root in Self.deduplicated(activeRoots())
        where try Self.existingDirectory(segments: segments, in: root) != nil {
            foundReachable = true
        }
        if !foundReachable, let unavailable = unavailableConfiguredRoot() {
            throw AudioDirectoryRemovalError.rootUnavailable(unavailable.path)
        }
    }

    /// True when any active root has an entry at `relativePath`, without
    /// following symlinks. Inaccessible entries count as reachable so they are
    /// never misclassified as waiting on a missing external volume.
    public func hasReachableAudioDirectory(_ relativePath: String) -> Bool {
        guard let segments = try? Self.validatedAudioDirectorySegments(relativePath) else {
            return false
        }
        return activeRoots().contains { root in
            let path = segments.reduce(root) { $0.appendingPathComponent($1) }.path
            do {
                return try Self.linkStatus(atPath: path) != .missing
            } catch {
                return true
            }
        }
    }

    /// Shared hardened removal helper used by both permanent purge and audio
    /// retention. Missing directories are an idempotent no-op. Every root is
    /// attempted before the first refusal is rethrown.
    public static func removeAudioDirectory(
        _ relativePath: String,
        in roots: [URL]
    ) throws {
        let segments = try validatedAudioDirectorySegments(relativePath)
        var firstError: (any Error)?
        for root in deduplicated(roots) {
            do {
                try removeAudioDirectory(segments: segments, in: root)
            } catch {
                firstError = firstError ?? error
            }
        }
        if let firstError { throw firstError }
    }

    /// Removes `Audio/...` from each root only when it holds nothing, so a
    /// discard that missed a capture file can never delete it.
    public static func removeEmptyAudioDirectory(_ relativePath: String, in roots: [URL]) {
        guard let segments = try? validatedAudioDirectorySegments(relativePath) else { return }
        for root in deduplicated(roots) {
            _ = rmdir(segments.reduce(root) { $0.appendingPathComponent($1) }.path)
        }
    }

    static func validatedAudioDirectorySegments(_ relativePath: String) throws -> [String] {
        guard !relativePath.isEmpty,
              !relativePath.hasPrefix("/"),
              !relativePath.hasSuffix("/"),
              !relativePath.contains("\\"),
              !relativePath.contains("\0")
        else {
            throw AudioDirectoryRemovalError.invalidRelativePath(relativePath)
        }
        let segments = relativePath.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard segments.count >= 2,
              segments[0] == "Audio",
              segments.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." })
        else {
            throw AudioDirectoryRemovalError.invalidRelativePath(relativePath)
        }
        return segments
    }

    static func deduplicated(_ roots: [URL]) -> [URL] {
        var seen: Set<String> = []
        var result: [URL] = []
        for root in roots {
            let key = root.standardizedFileURL.path
            if seen.insert(key).inserted {
                result.append(root)
            }
        }
        return result
    }

    /// Hands a validated `Audio/...` directory in each active root to `trash`.
    /// A copy that cannot be moved stays in place, never deleted, and does not
    /// stop the other root's copy from being tried.
    public func trashAudioDirectory(
        _ relativePath: String,
        using trash: (URL) throws -> Void
    ) throws -> AudioTrashOutcome {
        let segments = try Self.validatedAudioDirectorySegments(relativePath)
        if let unavailable = unavailableConfiguredRoot() {
            throw AudioDirectoryRemovalError.rootUnavailable(unavailable.path)
        }
        var outcome = AudioTrashOutcome()
        for root in activeRoots() {
            do {
                guard let directory = try Self.existingDirectory(segments: segments, in: root) else { continue }
                guard case .eligible(let byteCount, _) = try Self.inspectCandidateDirectory(at: directory) else {
                    outcome.keptCopies += 1
                    continue
                }
                try trash(directory)
                outcome.movedCopies += 1
                outcome.movedBytes += byteCount
            } catch {
                outcome.keptCopies += 1
            }
        }
        return outcome
    }

    /// Nil when missing; refuses a symlink or non-directory at any component.
    private static func existingDirectory(segments: [String], in root: URL) throws -> URL? {
        var cursor = root
        for segment in segments {
            cursor = cursor.appendingPathComponent(segment, isDirectory: true)
            let status = try linkStatus(atPath: cursor.path)
            switch status {
            case .missing:
                return nil
            case .symlink:
                throw AudioDirectoryRemovalError.symlinkRejected(cursor.path)
            case .directory:
                continue
            case .other:
                throw AudioDirectoryRemovalError.notADirectory(cursor.path)
            }
        }

        return cursor
    }

    private static func removeAudioDirectory(segments: [String], in root: URL) throws {
        guard let cursor = try existingDirectory(segments: segments, in: root) else { return }
        try FileManager.default.removeItem(at: cursor)

        // Prune empty intermediate parents (e.g. Imports/ and <meeting>/)
        // strictly below `Audio/`. `rmdir` never removes a non-empty directory.
        let pruneDepth = max(0, segments.count - 2)
        var parent = cursor.deletingLastPathComponent()
        for _ in 0..<pruneDepth {
            guard (try? linkStatus(atPath: parent.path)) == .directory else { break }
            guard rmdir(parent.path) == 0 else { break }
            parent = parent.deletingLastPathComponent()
        }
    }

    enum LinkStatus: Equatable {
        case missing
        case directory
        case symlink
        case other
    }

    /// Only ENOENT means missing; any other `lstat` failure must not pass as removed.
    static func linkStatus(atPath path: String) throws -> LinkStatus {
        var info = stat()
        guard lstat(path, &info) == 0 else {
            if errno == ENOENT { return .missing }
            throw AudioDirectoryRemovalError.inaccessible(path)
        }
        let mode = info.st_mode & S_IFMT
        if mode == S_IFLNK { return .symlink }
        if mode == S_IFDIR { return .directory }
        return .other
    }
}
