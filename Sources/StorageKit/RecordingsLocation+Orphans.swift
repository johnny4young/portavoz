import Darwin
import Foundation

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

    /// Audits every active recording root for unreferenced `Audio/<name>` folders
    /// older than `graceInterval` (by recursive maximum `mtime`).
    ///
    /// Safety invariants:
    /// - Pauses immediately when a configured custom root is unavailable.
    /// - Prefix-matches every referenced `Audio/<seg>` or `Audio/<seg>/...` path.
    /// - Excludes dot-prefixed entries (`.DS_Store`, `.superseded-*`, `.partial-*`).
    /// - Excludes any folder containing capture staging `<channel>.partial.caf`.
    /// - Rejects and never follows symbolic links anywhere under `Audio/`.
    public func auditOrphanAudioDirectories(
        referencedDirectories: Set<String>,
        now: Date = Date(),
        graceInterval: TimeInterval = defaultOrphanGraceInterval
    ) throws -> OrphanAudioAudit {
        if unavailableConfiguredRoot() != nil {
            return OrphanAudioAudit(pausedForUnavailableRoot: true)
        }
        return Self.auditOrphanAudioDirectories(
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
    ) -> OrphanAudioAudit {
        let referencedTopLevel = MeetingStore.referencedTopLevelAudioDirectoryNames(
            from: referencedDirectories)

        var candidatesByRelative: [String: OrphanAggregate] = [:]
        var disqualified: Set<String> = []

        for root in deduplicatedRoots(roots) {
            let audioRoot = root.appendingPathComponent("Audio", isDirectory: true)
            guard directoryEntryType(atPath: audioRoot.path) == .directory else { continue }
            guard let names = try? FileManager.default.contentsOfDirectory(atPath: audioRoot.path) else {
                continue
            }
            for name in names {
                guard !name.isEmpty, !name.hasPrefix("."), name != "..", !name.contains("/") else {
                    continue
                }
                guard !referencedTopLevel.contains(name) else { continue }
                let relative = "Audio/\(name)"
                if disqualified.contains(relative) { continue }

                let folderURL = audioRoot.appendingPathComponent(name, isDirectory: true)
                switch inspectCandidateDirectory(at: folderURL) {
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
        case missing
        case directory
        case regular
        case symlink
        case other
    }

    private static func inspectCandidateDirectory(at directory: URL) -> CandidateInspection {
        guard let rootMeta = statEntry(atPath: directory.path), rootMeta.kind == .directory else {
            return .disqualified
        }
        var totalBytes: Int64 = 0
        var maxModifiedAt = rootMeta.modifiedAt
        var stack: [URL] = [directory]

        while let current = stack.popLast() {
            guard let children = try? FileManager.default.contentsOfDirectory(atPath: current.path) else {
                return .disqualified
            }
            for childName in children {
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
                    stack.append(childURL)
                case .regular:
                    if isCaptureStagingFilename(childName) {
                        return .disqualified
                    }
                    totalBytes += meta.byteCount
                case .missing, .other:
                    return .disqualified
                }
            }
        }
        return .eligible(byteCount: totalBytes, maxModifiedAt: maxModifiedAt)
    }

    /// Capture staging uses non-hidden `<channel>.partial.caf` (distinct from
    /// compression's hidden `.<channel>.<uuid>.partial.m4a`).
    private static func isCaptureStagingFilename(_ filename: String) -> Bool {
        !filename.hasPrefix(".") && filename.lowercased().hasSuffix(".partial.caf")
    }

    private static func deduplicatedRoots(_ roots: [URL]) -> [URL] {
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

    private static func directoryEntryType(atPath path: String) -> EntryKind {
        statEntry(atPath: path)?.kind ?? .missing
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
        let seconds = TimeInterval(info.st_mtimespec.tv_sec)
            + TimeInterval(info.st_mtimespec.tv_nsec) / 1_000_000_000
        return (kind, Int64(max(0, info.st_size)), Date(timeIntervalSince1970: seconds))
    }
}
