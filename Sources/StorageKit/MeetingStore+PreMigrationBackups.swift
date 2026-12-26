import Darwin
import Foundation
import PortavozCore

extension MeetingStore {
    /// Default age ceiling for automatic pre-migration database backups (14 days).
    public static let defaultPreMigrationBackupMaxAge: TimeInterval = 14 * 86_400
    /// Grace window before abandoned `.partial` stages or orphaned sidecars are pruned at launch.
    static let abandonedPreMigrationStageGraceInterval: TimeInterval = 86_400

    /// Ensures `backupRoot` is a real, non-symlinked directory with `0700` permissions,
    /// creating it atomically when missing and failing closed on symlinks or non-directories.
    static func ensureSafePreMigrationDirectory(at backupRoot: URL) throws {
        let dirFD: Int32
        switch openPreMigrationDirectory(at: backupRoot) {
        case .opened(let fd):
            dirFD = fd
        case .missing:
            let path = normalizedPathWithoutTrailingSlashes(for: backupRoot)
            if Darwin.mkdir(path, 0o700) != 0, errno != EEXIST {
                throw MeetingStoreRecoveryCopyError.destinationUnavailable
            }
            guard case .opened(let fd) = openPreMigrationDirectory(at: backupRoot) else {
                throw MeetingStoreRecoveryCopyError.destinationUnavailable
            }
            dirFD = fd
        case .nonDirectory, .inaccessible:
            throw MeetingStoreRecoveryCopyError.destinationUnavailable
        }
        defer { Darwin.close(dirFD) }
        guard Darwin.fchmod(dirFD, 0o700) == 0 else {
            throw MeetingStoreRecoveryCopyError.destinationUnavailable
        }
    }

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
            protectedBackupName: protectedBackupName(for: protectedBackupURL, in: backupRoot))
        prunePreMigrationBackups(in: backupRoot, options: options)
    }

    /// Summarizes Portavoz-managed files in `pre-migration/` for `databaseURL`.
    public static func preMigrationBackupSummary(for databaseURL: URL) -> PreMigrationBackupSummary {
        let directory = preMigrationBackupDirectory(for: databaseURL)
        return withPinnedPreMigrationDirectory(at: directory) { dirFD, entryNames in
            summarizePreMigrationEntries(entryNames, in: dirFD)
        } onOpenFailure: { failure in
            switch failure {
            case .missing:
                return .empty
            case .nonDirectory, .inaccessible:
                return PreMigrationBackupSummary(
                    backups: [],
                    leftoverFileCount: 0,
                    leftoverBytes: 0,
                    isReadable: false)
            }
        }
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
        let directory = preMigrationBackupDirectory(for: databaseURL)
        return withPinnedPreMigrationDirectory(at: directory) { dirFD, entryNames in
            var removedCount = 0
            var failedCount = 0
            for name in entryNames {
                guard let kind = classifyPreMigrationManagedFile(named: name) else { continue }
                switch unlinkPreMigrationRegularFile(named: name, in: dirFD) {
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
        } onOpenFailure: { failure in
            switch failure {
            case .missing:
                return .none
            case .nonDirectory, .inaccessible:
                return PreMigrationBackupDeletionResult(removedCount: 0, failedCount: 1)
            }
        }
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
        let protectedBackupName: String?
    }

    struct BackupSummaryEntry {
        let name: String
        let createdAt: Date?
        let baseBytes: UInt64
    }

    struct ClassifiedPreMigrationEntry {
        let name: String
        let kind: PreMigrationManagedFile
        let timestamp: Date?
    }

    enum PreMigrationDirectoryOpenResult {
        case opened(Int32)
        case missing
        case nonDirectory
        case inaccessible
    }

    enum PreMigrationDirectoryOpenFailure {
        case missing
        case nonDirectory
        case inaccessible
    }

    enum PreMigrationEntryStat {
        case regularFile(size: UInt64, timestamp: Date?)
        case nonRegular
        case missing
        case inaccessible
    }

    enum PreMigrationUnlinkOutcome {
        case removed
        case skipped
        case failed
    }

    static let sqliteSidecarSuffixes = ["-wal", "-shm", "-journal"]

    static func summarizePreMigrationEntries(
        _ entryNames: [String],
        in dirFD: Int32
    ) -> PreMigrationBackupSummary {
        var backupEntries: [BackupSummaryEntry] = []
        var backupNames: Set<String> = []
        var backupSidecars: [(parentName: String, bytes: UInt64)] = []
        var leftoverFileCount = 0
        var leftoverBytes: UInt64 = 0

        for name in entryNames {
            guard let kind = classifyPreMigrationManagedFile(named: name) else { continue }
            let size: UInt64
            let entryTimestamp: Date?
            switch statPreMigrationEntry(named: name, in: dirFD) {
            case .regularFile(let fileSize, let timestamp):
                size = fileSize
                entryTimestamp = timestamp
            case .nonRegular, .missing:
                continue
            case .inaccessible:
                return PreMigrationBackupSummary(
                    backups: [],
                    leftoverFileCount: 0,
                    leftoverBytes: 0,
                    isReadable: false)
            }
            switch kind {
            case .backup(let backupName):
                backupNames.insert(backupName)
                backupEntries.append(BackupSummaryEntry(
                    name: backupName,
                    createdAt: entryTimestamp,
                    baseBytes: size))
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
        backupEntries: [BackupSummaryEntry],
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

    /// Strips trailing slashes so `open(..., O_NOFOLLOW)` inspects the entry itself rather than traversing a symlink.
    static func normalizedPathWithoutTrailingSlashes(for url: URL) -> String {
        var path = url.path
        while path.count > 1, path.hasSuffix("/") {
            path.removeLast()
        }
        return path
    }

    static func openPreMigrationDirectory(at url: URL) -> PreMigrationDirectoryOpenResult {
        let dirFD = Darwin.open(
            normalizedPathWithoutTrailingSlashes(for: url),
            O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        if dirFD >= 0 {
            return .opened(dirFD)
        }
        switch errno {
        case ENOENT:
            return .missing
        case ENOTDIR, ELOOP:
            return .nonDirectory
        default:
            return .inaccessible
        }
    }

    /// Pins `pre-migration/` to a single directory fd (`O_DIRECTORY | O_NOFOLLOW`),
    /// reads its entries via `fdopendir`/`readdir`, and runs `body` while `dirFD` remains open.
    static func withPinnedPreMigrationDirectory<Result>(
        at url: URL,
        _ body: (_ dirFD: Int32, _ entryNames: [String]) -> Result,
        onOpenFailure: (PreMigrationDirectoryOpenFailure) -> Result
    ) -> Result {
        let dirFD: Int32
        switch openPreMigrationDirectory(at: url) {
        case .opened(let fd):
            dirFD = fd
        case .missing:
            return onOpenFailure(.missing)
        case .nonDirectory:
            return onOpenFailure(.nonDirectory)
        case .inaccessible:
            return onOpenFailure(.inaccessible)
        }
        // `fdopendir` takes ownership of `dirFD` only on success; close manually on failure.
        guard let dirStream = Darwin.fdopendir(dirFD) else {
            Darwin.close(dirFD)
            return onOpenFailure(.inaccessible)
        }
        defer { Darwin.closedir(dirStream) }

        guard let entryNames = readEntryNames(from: dirStream) else {
            return onOpenFailure(.inaccessible)
        }
        return body(dirFD, entryNames)
    }

    static func readEntryNames(from dirStream: UnsafeMutablePointer<DIR>) -> [String]? {
        var names: [String] = []
        while true {
            errno = 0
            guard let entry = Darwin.readdir(dirStream) else {
                return errno == 0 ? names : nil
            }
            let nameLength = Int(entry.pointee.d_namlen)
            let maxLength = MemoryLayout.size(ofValue: entry.pointee.d_name)
            guard nameLength > 0, nameLength <= maxLength else { continue }
            let name: String? = withUnsafePointer(to: &entry.pointee.d_name) { namePtr in
                namePtr.withMemoryRebound(to: UInt8.self, capacity: nameLength) { bytes in
                    String(
                        bytes: UnsafeBufferPointer(start: bytes, count: nameLength),
                        encoding: .utf8)
                }
            }
            guard let name,
                  name != ".",
                  name != "..",
                  !name.contains("/"),
                  !name.contains("\0") else { continue }
            names.append(name)
        }
    }

    static func statPreMigrationEntry(named name: String, in dirFD: Int32) -> PreMigrationEntryStat {
        var info = stat()
        guard Darwin.fstatat(dirFD, name, &info, AT_SYMLINK_NOFOLLOW) == 0 else {
            return errno == ENOENT ? .missing : .inaccessible
        }
        guard (info.st_mode & S_IFMT) == S_IFREG else {
            return .nonRegular
        }
        let size = info.st_size > 0 ? UInt64(info.st_size) : 0
        return .regularFile(size: size, timestamp: timestamp(from: info))
    }

    static func timestamp(from info: stat) -> Date? {
        date(from: info.st_mtimespec) ?? date(from: info.st_birthtimespec)
    }

    static func date(from spec: timespec) -> Date? {
        guard spec.tv_nsec >= 0, spec.tv_nsec < 1_000_000_000 else { return nil }
        guard spec.tv_sec != 0 || spec.tv_nsec != 0 else { return nil }
        let seconds = TimeInterval(spec.tv_sec) + TimeInterval(spec.tv_nsec) / 1_000_000_000
        return Date(timeIntervalSince1970: seconds)
    }

    /// Removes a regular managed file via `unlinkat(dirFD, ..., 0)` after `fstatat(..., AT_SYMLINK_NOFOLLOW)`,
    /// eliminating parent-symlink TOCTOU and ensuring directories and symlinks are never removed.
    @discardableResult
    static func unlinkPreMigrationRegularFile(
        named name: String,
        in dirFD: Int32
    ) -> PreMigrationUnlinkOutcome {
        switch statPreMigrationEntry(named: name, in: dirFD) {
        case .regularFile:
            break
        case .nonRegular, .missing:
            return .skipped
        case .inaccessible:
            return .failed
        }
        if Darwin.unlinkat(dirFD, name, 0) == 0 {
            return .removed
        }
        return errno == ENOENT ? .skipped : .failed
    }

    static func removeManagedFileAndSidecars(named primaryName: String, in dirFD: Int32) {
        unlinkPreMigrationRegularFile(named: primaryName, in: dirFD)
        for suffix in sqliteSidecarSuffixes {
            unlinkPreMigrationRegularFile(named: primaryName + suffix, in: dirFD)
        }
    }

    static func protectedBackupName(for protectedBackupURL: URL?, in backupRoot: URL) -> String? {
        guard let protectedBackupURL else { return nil }
        let parent = protectedBackupURL.deletingLastPathComponent()
        let sameParent = parent.standardizedFileURL == backupRoot.standardizedFileURL
            || parent.resolvingSymlinksInPath().standardizedFileURL
                == backupRoot.resolvingSymlinksInPath().standardizedFileURL
        guard sameParent else { return nil }
        let name = protectedBackupURL.lastPathComponent
        guard !name.isEmpty, name != ".", name != "..", !name.contains("/") else { return nil }
        return name
    }

    static func prunePreMigrationBackups(
        in directory: URL,
        options: PreMigrationPruneOptions
    ) {
        withPinnedPreMigrationDirectory(at: directory) { dirFD, entryNames in
            var backupNames: Set<String> = []
            var stageNames: Set<String> = []
            var classified: [ClassifiedPreMigrationEntry] = []

            for name in entryNames {
                guard let kind = classifyPreMigrationManagedFile(named: name),
                      case .regularFile(_, let entryTimestamp) = statPreMigrationEntry(
                          named: name,
                          in: dirFD) else { continue }
                classified.append(ClassifiedPreMigrationEntry(
                    name: name,
                    kind: kind,
                    timestamp: entryTimestamp))
                if case .backup(let backupName) = kind {
                    backupNames.insert(backupName)
                } else if case .stage(let stageName) = kind {
                    stageNames.insert(stageName)
                }
            }

            pruneAbandonedStagesAndOrphanSidecars(
                from: classified,
                backupNames: backupNames,
                stageNames: stageNames,
                in: dirFD,
                now: options.now)
            pruneExpiredAndExcessBackups(
                from: classified,
                in: dirFD,
                options: options)
        } onOpenFailure: { _ in }
    }

    static func pruneAbandonedStagesAndOrphanSidecars(
        from classified: [ClassifiedPreMigrationEntry],
        backupNames: Set<String>,
        stageNames: Set<String>,
        in dirFD: Int32,
        now: Date
    ) {
        for entry in classified {
            guard let date = entry.timestamp,
                  now.timeIntervalSince(date) > abandonedPreMigrationStageGraceInterval else { continue }
            switch entry.kind {
            case .stage:
                removeManagedFileAndSidecars(named: entry.name, in: dirFD)
            case .backupSidecar(let parentName) where !backupNames.contains(parentName):
                unlinkPreMigrationRegularFile(named: entry.name, in: dirFD)
            case .stageSidecar(let parentName) where !stageNames.contains(parentName):
                unlinkPreMigrationRegularFile(named: entry.name, in: dirFD)
            case .backup, .backupSidecar, .stageSidecar:
                break
            }
        }
    }

    static func pruneExpiredAndExcessBackups(
        from classified: [ClassifiedPreMigrationEntry],
        in dirFD: Int32,
        options: PreMigrationPruneOptions
    ) {
        var protectedPresent = false
        var nonExpired: [PreMigrationBackupInfo] = []

        for entry in classified {
            guard case .backup(let name) = entry.kind else { continue }
            if let protectedName = options.protectedBackupName, name == protectedName {
                protectedPresent = true
                continue
            }
            let info = PreMigrationBackupInfo(id: name, createdAt: entry.timestamp, byteCount: 0)
            if let date = info.createdAt, options.now.timeIntervalSince(date) > options.maxAge {
                removeManagedFileAndSidecars(named: name, in: dirFD)
            } else {
                nonExpired.append(info)
            }
        }

        let sortedRemaining = nonExpired.sorted(by: sortBackupsNewestFirst)
        let remainingQuota = max(0, options.limit - (protectedPresent ? 1 : 0))
        for stale in sortedRemaining.dropFirst(remainingQuota) {
            removeManagedFileAndSidecars(named: stale.id, in: dirFD)
        }
    }
}
