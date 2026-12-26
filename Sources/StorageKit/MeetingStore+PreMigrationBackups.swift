import Darwin
import Foundation
import PortavozCore

extension MeetingStore {
    /// Default age ceiling for automatic pre-migration database backups (14 days).
    public static let defaultPreMigrationBackupMaxAge: TimeInterval = 14 * 86_400
    /// Grace window before abandoned `.partial` stages or orphaned sidecars are pruned at launch.
    static let abandonedPreMigrationStageGraceInterval: TimeInterval = 86_400

    static func prunePreMigrationBackups(
        for databaseURL: URL,
        keeping limit: Int,
        maxAge: TimeInterval = defaultPreMigrationBackupMaxAge,
        now: Date = Date(),
        excluding protectedBackupURL: URL? = nil
    ) {
        let backupRoot = preMigrationBackupDirectory(for: databaseURL)
        let options = PreMigrationPruneOptions(
            limit: max(1, limit),
            maxAge: max(0, maxAge),
            now: now,
            protectedBackupURL: protectedBackupURL)
        prunePreMigrationBackups(in: backupRoot, options: options, manager: FileManager.default)
    }

    /// Summarizes Portavoz-managed files in `pre-migration/` for `databaseURL`.
    public static func preMigrationBackupSummary(for databaseURL: URL) -> PreMigrationBackupSummary {
        let manager = FileManager.default
        let directory = preMigrationBackupDirectory(for: databaseURL)
        switch preMigrationDirectoryKind(at: directory) {
        case .missing:
            return .empty
        case .nonDirectory, .inaccessible:
            return PreMigrationBackupSummary(
                backups: [],
                leftoverFileCount: 0,
                leftoverBytes: 0,
                isReadable: false)
        case .directory:
            break
        }
        let allURLs: [URL]
        do {
            allURLs = try manager.contentsOfDirectory(
                at: directory,
                includingPropertiesForKeys: [.contentModificationDateKey, .creationDateKey, .fileSizeKey],
                options: [])
        } catch where isFileNotFoundError(error) {
            return .empty
        } catch {
            return PreMigrationBackupSummary(
                backups: [],
                leftoverFileCount: 0,
                leftoverBytes: 0,
                isReadable: false)
        }
        return summarizePreMigrationEntries(allURLs, manager: manager)
    }

    /// Inspects pre-migration database backups off the caller's actor.
    public func preMigrationBackupSummary() async -> PreMigrationBackupSummary {
        guard let databaseURL else { return .empty }
        return await Task.detached(priority: .utility) {
            Self.preMigrationBackupSummary(for: databaseURL)
        }.value
    }

    /// Removes all Portavoz-managed files in `pre-migration/` for `databaseURL`,
    /// leaving any unrelated user files untouched.
    public static func deletePreMigrationBackups(for databaseURL: URL) -> PreMigrationBackupDeletionResult {
        let manager = FileManager.default
        let directory = preMigrationBackupDirectory(for: databaseURL)
        switch preMigrationDirectoryKind(at: directory) {
        case .missing:
            return .none
        case .nonDirectory, .inaccessible:
            return PreMigrationBackupDeletionResult(removedCount: 0, failedCount: 1)
        case .directory:
            break
        }
        let allURLs: [URL]
        do {
            allURLs = try manager.contentsOfDirectory(
                at: directory,
                includingPropertiesForKeys: nil,
                options: [])
        } catch where isFileNotFoundError(error) {
            return .none
        } catch {
            return PreMigrationBackupDeletionResult(removedCount: 0, failedCount: 1)
        }

        var removedCount = 0
        var failedCount = 0
        for url in allURLs {
            guard let kind = classifyPreMigrationManagedFile(named: url.lastPathComponent) else { continue }
            switch unlinkPreMigrationRegularFile(at: url) {
            case .removed:
                if case .backup = kind {
                    removedCount += 1
                }
            case .skipped:
                continue
            case .failed:
                failedCount += 1
            }
        }
        return PreMigrationBackupDeletionResult(removedCount: removedCount, failedCount: failedCount)
    }

    /// Removes all Portavoz-managed pre-migration backups off the caller's actor.
    public func deletePreMigrationBackups() async -> PreMigrationBackupDeletionResult {
        guard let databaseURL else { return .none }
        return await Task.detached(priority: .utility) {
            Self.deletePreMigrationBackups(for: databaseURL)
        }.value
    }
}

private extension MeetingStore {
    enum PreMigrationManagedFile {
        case backup(name: String)
        case stage(name: String)
        case backupSidecar(parentName: String)
        case stageSidecar(parentName: String)
    }

    struct PreMigrationPruneOptions {
        let limit: Int
        let maxAge: TimeInterval
        let now: Date
        let protectedBackupURL: URL?
    }

    static let sqliteSidecarSuffixes = ["-wal", "-shm", "-journal"]

    static func summarizePreMigrationEntries(
        _ allURLs: [URL],
        manager: FileManager
    ) -> PreMigrationBackupSummary {
        var backupEntries: [(name: String, createdAt: Date?, baseBytes: UInt64)] = []
        var backupNames: Set<String> = []
        var backupSidecars: [(parentName: String, bytes: UInt64)] = []
        var leftoverFileCount = 0
        var leftoverBytes: UInt64 = 0

        for url in allURLs {
            guard let kind = classifyPreMigrationManagedFile(named: url.lastPathComponent) else { continue }
            switch preMigrationEntryKind(at: url) {
            case .regularFile:
                break
            case .nonRegular, .missing:
                continue
            case .inaccessible:
                return PreMigrationBackupSummary(
                    backups: [],
                    leftoverFileCount: 0,
                    leftoverBytes: 0,
                    isReadable: false)
            }
            let size = preMigrationFileSizeBytes(at: url, manager: manager)
            switch kind {
            case .backup(let backupName):
                backupNames.insert(backupName)
                backupEntries.append((backupName, fileTimestamp(at: url), size))
            case .backupSidecar(let parentName):
                backupSidecars.append((parentName, size))
            case .stage, .stageSidecar:
                leftoverFileCount += 1
                leftoverBytes = saturatingAdd(leftoverBytes, size)
            }
        }

        return assemblePreMigrationSummary(
            backupEntries: backupEntries,
            backupNames: backupNames,
            backupSidecars: backupSidecars,
            leftoverFileCount: leftoverFileCount,
            leftoverBytes: leftoverBytes)
    }

    static func assemblePreMigrationSummary(
        backupEntries: [(name: String, createdAt: Date?, baseBytes: UInt64)],
        backupNames: Set<String>,
        backupSidecars: [(parentName: String, bytes: UInt64)],
        leftoverFileCount: Int,
        leftoverBytes: UInt64
    ) -> PreMigrationBackupSummary {
        var sidecarBytesByBackup: [String: UInt64] = [:]
        var totalLeftoverCount = leftoverFileCount
        var totalLeftoverBytes = leftoverBytes

        for sidecar in backupSidecars {
            if backupNames.contains(sidecar.parentName) {
                sidecarBytesByBackup[sidecar.parentName] = saturatingAdd(
                    sidecarBytesByBackup[sidecar.parentName] ?? 0,
                    sidecar.bytes)
            } else {
                totalLeftoverCount += 1
                totalLeftoverBytes = saturatingAdd(totalLeftoverBytes, sidecar.bytes)
            }
        }

        let backups = backupEntries.map { entry in
            PreMigrationBackupInfo(
                id: entry.name,
                createdAt: entry.createdAt,
                byteCount: saturatingAdd(entry.baseBytes, sidecarBytesByBackup[entry.name] ?? 0))
        }.sorted(by: sortBackupsNewestFirst)

        return PreMigrationBackupSummary(
            backups: backups,
            leftoverFileCount: totalLeftoverCount,
            leftoverBytes: totalLeftoverBytes,
            isReadable: true)
    }

    static func classifyPreMigrationManagedFile(named name: String) -> PreMigrationManagedFile? {
        if !name.hasPrefix("."), name.hasPrefix("portavoz-v"), name.hasSuffix(".sqlite") {
            return .backup(name: name)
        }
        if name.hasPrefix(".portavoz-v"), name.hasSuffix(".sqlite.partial") {
            return .stage(name: name)
        }
        for suffix in sqliteSidecarSuffixes {
            if !name.hasPrefix("."),
               name.hasPrefix("portavoz-v"),
               name.hasSuffix(".sqlite\(suffix)") {
                return .backupSidecar(parentName: String(name.dropLast(suffix.count)))
            }
            if name.hasPrefix(".portavoz-v"),
               name.hasSuffix(".sqlite.partial\(suffix)") {
                return .stageSidecar(parentName: String(name.dropLast(suffix.count)))
            }
        }
        return nil
    }

    static func preMigrationFileSizeBytes(at url: URL, manager: FileManager) -> UInt64 {
        guard let attributes = try? manager.attributesOfItem(atPath: url.path),
              let number = attributes[.size] as? NSNumber else { return 0 }
        return number.uint64Value
    }

    static func fileTimestamp(at url: URL) -> Date? {
        guard let values = try? url.resourceValues(
            forKeys: [.contentModificationDateKey, .creationDateKey]) else {
            return nil
        }
        return values.contentModificationDate ?? values.creationDate
    }

    static func saturatingAdd(_ lhs: UInt64, _ rhs: UInt64) -> UInt64 {
        let sum = lhs.addingReportingOverflow(rhs)
        return sum.overflow ? UInt64.max : sum.partialValue
    }

    static func sortBackupsNewestFirst(
        _ lhs: PreMigrationBackupInfo,
        _ rhs: PreMigrationBackupInfo
    ) -> Bool {
        switch (lhs.createdAt, rhs.createdAt) {
        case let (lDate?, rDate?) where lDate != rDate:
            return lDate > rDate
        case (_?, nil):
            return true
        case (nil, _?):
            return false
        default:
            return lhs.id > rhs.id
        }
    }

    enum PreMigrationDirectoryKind {
        case directory
        case missing
        case nonDirectory
        case inaccessible
    }

    enum PreMigrationEntryKind {
        case regularFile
        case nonRegular
        case missing
        case inaccessible
    }

    enum PreMigrationUnlinkOutcome {
        case removed
        case skipped
        case failed
    }

    /// Strips trailing slashes so `lstat` inspects the path entry itself rather than traversing a symlink.
    static func lstatPath(for url: URL) -> String {
        var path = url.path
        while path.count > 1, path.hasSuffix("/") {
            path.removeLast()
        }
        return path
    }

    /// Uses `lstat` on `pre-migration/` itself so a symlinked or non-directory root fails closed.
    static func preMigrationDirectoryKind(at url: URL) -> PreMigrationDirectoryKind {
        var info = stat()
        guard lstat(lstatPath(for: url), &info) == 0 else {
            return errno == ENOENT ? .missing : .inaccessible
        }
        return (info.st_mode & S_IFMT) == S_IFDIR ? .directory : .nonDirectory
    }

    /// Uses `lstat` so symlinks are never followed and directories or special files are ignored.
    static func preMigrationEntryKind(at url: URL) -> PreMigrationEntryKind {
        var info = stat()
        guard lstat(lstatPath(for: url), &info) == 0 else {
            return errno == ENOENT ? .missing : .inaccessible
        }
        return (info.st_mode & S_IFMT) == S_IFREG ? .regularFile : .nonRegular
    }

    /// Removes a regular managed file with POSIX `unlink` after checking `lstat`,
    /// so directories can never be recursively deleted even under TOCTOU and symlinks are skipped.
    @discardableResult
    static func unlinkPreMigrationRegularFile(at url: URL) -> PreMigrationUnlinkOutcome {
        switch preMigrationEntryKind(at: url) {
        case .regularFile:
            break
        case .nonRegular, .missing:
            return .skipped
        case .inaccessible:
            return .failed
        }
        if Darwin.unlink(lstatPath(for: url)) == 0 {
            return .removed
        }
        return errno == ENOENT ? .skipped : .failed
    }

    static func isFileNotFoundError(_ error: Error) -> Bool {
        if let cocoa = error as? CocoaError,
           cocoa.code == .fileNoSuchFile || cocoa.code == .fileReadNoSuchFile {
            return true
        }
        if let posix = error as? POSIXError, posix.code == .ENOENT {
            return true
        }
        let nsError = error as NSError
        if nsError.domain == NSCocoaErrorDomain,
           nsError.code == NSFileNoSuchFileError || nsError.code == NSFileReadNoSuchFileError {
            return true
        }
        if nsError.domain == NSPOSIXErrorDomain, nsError.code == Int(ENOENT) {
            return true
        }
        if let underlying = nsError.userInfo[NSUnderlyingErrorKey] as? Error {
            return isFileNotFoundError(underlying)
        }
        return false
    }

    static func removeManagedFileAndSidecars(
        at primaryURL: URL,
        in directory: URL
    ) {
        unlinkPreMigrationRegularFile(at: primaryURL)
        let baseName = primaryURL.lastPathComponent
        for suffix in sqliteSidecarSuffixes {
            let sidecarURL = directory.appendingPathComponent(baseName + suffix)
            unlinkPreMigrationRegularFile(at: sidecarURL)
        }
    }

    static func prunePreMigrationBackups(
        in directory: URL,
        options: PreMigrationPruneOptions,
        manager: FileManager
    ) {
        guard preMigrationDirectoryKind(at: directory) == .directory else { return }
        guard let allURLs = try? manager.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.contentModificationDateKey, .creationDateKey],
            options: []
        ) else { return }

        var backupNames: Set<String> = []
        var stageNames: Set<String> = []
        var classified: [(url: URL, kind: PreMigrationManagedFile)] = []

        for url in allURLs {
            guard let kind = classifyPreMigrationManagedFile(named: url.lastPathComponent),
                  preMigrationEntryKind(at: url) == .regularFile else { continue }
            classified.append((url, kind))
            if case .backup(let name) = kind {
                backupNames.insert(name)
            } else if case .stage(let name) = kind {
                stageNames.insert(name)
            }
        }

        pruneAbandonedStagesAndOrphanSidecars(
            from: classified,
            backupNames: backupNames,
            stageNames: stageNames,
            in: directory,
            now: options.now)
        pruneExpiredAndExcessBackups(
            from: classified,
            in: directory,
            options: options)
    }

    static func pruneAbandonedStagesAndOrphanSidecars(
        from classified: [(url: URL, kind: PreMigrationManagedFile)],
        backupNames: Set<String>,
        stageNames: Set<String>,
        in directory: URL,
        now: Date
    ) {
        for (url, kind) in classified {
            guard let date = fileTimestamp(at: url),
                  now.timeIntervalSince(date) > abandonedPreMigrationStageGraceInterval else { continue }
            switch kind {
            case .stage:
                removeManagedFileAndSidecars(at: url, in: directory)
            case .backupSidecar(let parentName) where !backupNames.contains(parentName):
                unlinkPreMigrationRegularFile(at: url)
            case .stageSidecar(let parentName) where !stageNames.contains(parentName):
                unlinkPreMigrationRegularFile(at: url)
            case .backup, .backupSidecar, .stageSidecar:
                break
            }
        }
    }

    static func pruneExpiredAndExcessBackups(
        from classified: [(url: URL, kind: PreMigrationManagedFile)],
        in directory: URL,
        options: PreMigrationPruneOptions
    ) {
        let protectedStandardized = options.protectedBackupURL?.standardizedFileURL
        var protectedPresent = false
        var nonExpired: [(url: URL, info: PreMigrationBackupInfo)] = []

        for (url, kind) in classified {
            guard case .backup(let name) = kind else { continue }
            if let protectedStandardized, url.standardizedFileURL == protectedStandardized {
                protectedPresent = true
                continue
            }
            let info = PreMigrationBackupInfo(id: name, createdAt: fileTimestamp(at: url), byteCount: 0)
            if let date = info.createdAt, options.now.timeIntervalSince(date) > options.maxAge {
                removeManagedFileAndSidecars(at: url, in: directory)
            } else {
                nonExpired.append((url, info))
            }
        }

        let sortedRemaining = nonExpired.sorted { sortBackupsNewestFirst($0.info, $1.info) }
        let remainingQuota = max(0, options.limit - (protectedPresent ? 1 : 0))
        for stale in sortedRemaining.dropFirst(remainingQuota) {
            removeManagedFileAndSidecars(at: stale.url, in: directory)
        }
    }
}
