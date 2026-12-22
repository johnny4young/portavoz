import Darwin
import Foundation
import PortavozCore

/// One top-level `Audio/<name>` directory that is unreferenced by the database,
/// free of capture staging files and symlinks, and past the safety grace window.
public struct OrphanAudioDirectory: Equatable, Sendable {
    public let relativePath: String
    public let byteCount: Int64
    public let latestModifiedAt: Date

    public init(relativePath: String, byteCount: Int64, latestModifiedAt: Date) {
        self.relativePath = relativePath
        self.byteCount = byteCount
        self.latestModifiedAt = latestModifiedAt
    }
}

/// Result of auditing active recording roots for leftover audio folders.
public struct OrphanAudioAudit: Equatable, Sendable {
    public let orphans: [OrphanAudioDirectory]
    public let totalOrphanBytes: Int64
    public let pausedForUnavailableRoot: Bool

    public var count: Int { orphans.count }

    public init(
        orphans: [OrphanAudioDirectory] = [],
        totalOrphanBytes: Int64 = 0,
        pausedForUnavailableRoot: Bool = false
    ) {
        self.orphans = orphans
        self.totalOrphanBytes = totalOrphanBytes
        self.pausedForUnavailableRoot = pausedForUnavailableRoot
    }
}

extension RecordingsLocation {
    public static let defaultOrphanGraceInterval: TimeInterval = 86_400

    /// Audits every active recording root for unreferenced `Audio/<uuid>` folders
    /// older than `graceInterval`.
    ///
    /// The chosen root may hold the user's own `Audio/` files, so a folder
    /// qualifies only when it is named like a meeting and contains nothing but
    /// finished meeting audio: capture staging, symlinks, and unknown files
    /// disqualify it. Pauses while a configured custom root is unavailable.
    public func auditOrphanAudioDirectories(
        referencedDirectories: Set<String>,
        now: Date = Date(),
        graceInterval: TimeInterval = defaultOrphanGraceInterval
    ) throws -> OrphanAudioAudit {
        if unavailableConfiguredRoot() != nil {
            return OrphanAudioAudit(pausedForUnavailableRoot: true)
        }
        return try Self.auditOrphanAudioDirectories(
            in: activeRoots(),
            referencedDirectories: referencedDirectories,
            now: now,
            graceInterval: graceInterval)
    }

    static func auditOrphanAudioDirectories(
        in roots: [URL],
        referencedDirectories: Set<String>,
        now: Date = Date(),
        graceInterval: TimeInterval = defaultOrphanGraceInterval
    ) throws -> OrphanAudioAudit {
        let referencedIDs = MeetingStore.referencedAudioFolderIDs(from: referencedDirectories)

        var candidatesByRelative: [String: OrphanAggregate] = [:]
        var disqualified: Set<String> = []

        for root in deduplicated(roots) {
            let audioRoot = root.appendingPathComponent("Audio", isDirectory: true)
            guard (try? linkStatus(atPath: audioRoot.path)) == .directory else { continue }
            guard let names = try? FileManager.default.contentsOfDirectory(atPath: audioRoot.path) else {
                continue
            }
            for name in names {
                try Task.checkCancellation()
                guard let id = UUID(uuidString: name), !referencedIDs.contains(id) else { continue }
                let relative = "Audio/\(name)"
                if disqualified.contains(relative) { continue }

                let folderURL = audioRoot.appendingPathComponent(name, isDirectory: true)
                switch try inspectCandidateDirectory(at: folderURL) {
                case .disqualified:
                    disqualified.insert(relative)
                    candidatesByRelative.removeValue(forKey: relative)
                case .eligible(let bytes, let maxModifiedAt):
                    if var existing = candidatesByRelative[relative] {
                        existing.byteCount += bytes
                        existing.latestModifiedAt = max(existing.latestModifiedAt, maxModifiedAt)
                        candidatesByRelative[relative] = existing
                    } else {
                        candidatesByRelative[relative] = OrphanAggregate(
                            byteCount: bytes,
                            latestModifiedAt: maxModifiedAt)
                    }
                }
            }
        }

        let orphans: [OrphanAudioDirectory] = candidatesByRelative.compactMap { relative, agg in
            guard now.timeIntervalSince(agg.latestModifiedAt) >= graceInterval else { return nil }
            return OrphanAudioDirectory(
                relativePath: relative,
                byteCount: agg.byteCount,
                latestModifiedAt: agg.latestModifiedAt)
        }.sorted { $0.relativePath < $1.relativePath }

        let totalBytes = orphans.reduce(Int64(0)) { $0 + $1.byteCount }
        return OrphanAudioAudit(
            orphans: orphans,
            totalOrphanBytes: totalBytes,
            pausedForUnavailableRoot: false)
    }

    private struct OrphanAggregate {
        var byteCount: Int64
        var latestModifiedAt: Date
    }

    private enum CandidateInspection {
        case disqualified
        case eligible(byteCount: Int64, maxModifiedAt: Date)
    }

    private enum EntryKind {
        case directory
        case regular
        case symlink
        case other
    }

    private static func inspectCandidateDirectory(at directory: URL) throws -> CandidateInspection {
        guard let rootMeta = statEntry(atPath: directory.path), rootMeta.kind == .directory else {
            return .disqualified
        }
        var totalBytes: Int64 = 0
        var maxModifiedAt = rootMeta.modifiedAt
        var stack: [(url: URL, path: [String])] = [(directory, [])]

        while let (current, path) = stack.popLast() {
            guard let children = try? FileManager.default.contentsOfDirectory(atPath: current.path) else {
                return .disqualified
            }
            for childName in children {
                try Task.checkCancellation()
                let childURL = current.appendingPathComponent(childName)
                guard let meta = statEntry(atPath: childURL.path) else {
                    return .disqualified
                }
                if meta.modifiedAt > maxModifiedAt {
                    maxModifiedAt = meta.modifiedAt
                }
                switch meta.kind {
                case .symlink:
                    return .disqualified
                case .directory:
                    guard isMeetingAudioSubfolder(childName, in: path) else { return .disqualified }
                    stack.append((childURL, path + [childName]))
                case .regular:
                    guard isMeetingAudioFile(childName, in: path) else { return .disqualified }
                    totalBytes += meta.byteCount
                case .other:
                    return .disqualified
                }
            }
        }
        return .eligible(byteCount: totalBytes, maxModifiedAt: maxModifiedAt)
    }

    /// `Imports/<copy uuid>` is the only nesting Portavoz creates.
    private static func isMeetingAudioSubfolder(_ name: String, in path: [String]) -> Bool {
        path.isEmpty ? name == "Imports" : path.count == 1 && UUID(uuidString: name) != nil
    }

    private static func isMeetingAudioFile(_ name: String, in path: [String]) -> Bool {
        if name == ".DS_Store" { return true }
        guard path.count != 1 else { return false }
        let parts = name.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 2, AudioChannel(rawValue: parts[0]) != nil else { return false }
        // An import keeps the extension of whatever audio the user selected.
        return path.isEmpty
            ? MeetingAudioLayout.channelExtensions.contains(parts[1])
            : AudioImportRequest.isSafeFileExtension(parts[1])
    }

    private static func statEntry(atPath path: String) -> (kind: EntryKind, byteCount: Int64, modifiedAt: Date)? {
        var info = stat()
        guard lstat(path, &info) == 0 else { return nil }
        let mode = info.st_mode & S_IFMT
        let kind: EntryKind
        if mode == S_IFLNK {
            kind = .symlink
        } else if mode == S_IFDIR {
            kind = .directory
        } else if mode == S_IFREG {
            kind = .regular
        } else {
            kind = .other
        }
        // A date-preserving copy keeps an old mtime; its change time is still new.
        let seconds = [info.st_mtimespec, info.st_ctimespec].map {
            TimeInterval($0.tv_sec) + TimeInterval($0.tv_nsec) / 1_000_000_000
        }
        return (kind, Int64(max(0, info.st_size)), Date(timeIntervalSince1970: max(seconds[0], seconds[1])))
    }
}
