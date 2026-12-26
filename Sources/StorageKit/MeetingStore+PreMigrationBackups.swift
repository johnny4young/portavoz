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
        guard manager.fileExists(atPath: directory.path) else { return .empty }
        let allURLs: [URL]
        do {
            allURLs = try manager.contentsOfDirectory(
                at: directory,
                includingPropertiesForKeys: [.contentModificationDateKey, .creationDateKey, .fileSizeKey],
                options: [])
        } catch {
            return PreMigrationBackupSummary(
                backups: [],
                leftoverFileCount: 0,
                leftoverBytes: 0,
                isReadable: false)
        }

        var backupEntries: [(name: String, createdAt: Date?, baseBytes: UInt64)] = []
        var backupNames: Set<String> = []
        var backupSidecars: [(parentName: String, bytes: UInt64)] = []
        var leftoverFileCount = 0
        var leftoverBytes: UInt64 = 0

        for url in allURLs {
            let name = url.lastPathComponent
            guard let kind = classifyPreMigrationManagedFile(named: name) else { continue }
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

        var sidecarBytesByBackup: [String: UInt64] = [:]
        for sidecar in backupSidecars {
            if backupNames.contains(sidecar.parentName) {
                sidecarBytesByBackup[sidecar.parentName] = saturatingAdd(
                    sidecarBytesByBackup[sidecar.parentName] ?? 0,
                    sidecar.bytes)
            } else {
                leftoverFileCount += 1
                leftoverBytes = saturatingAdd(leftoverBytes, sidecar.bytes)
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
            leftoverFileCount: leftoverFileCount,
            leftoverBytes: leftoverBytes,
            isReadable: true)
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
        guard manager.fileExists(atPath: directory.path) else { return .none }
        let allURLs: [URL]
        do {
            allURLs = try manager.contentsOfDirectory(
                at: directory,
                includingPropertiesForKeys: nil,
                options: [])
        } catch {
            return PreMigrationBackupDeletionResult(removedCount: 0, failedCount: 1)
        }

        var removedCount = 0
        var failedCount = 0
        for url in allURLs {
            guard let kind = classifyPreMigrationManagedFile(named: url.lastPathComponent) else { continue }
            do {
                try manager.removeItem(at: url)
                if case .backup = kind {
                    removedCount += 1
                }
            } catch {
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

    static func removeManagedFileAndSidecars(
        at primaryURL: URL,
        in directory: URL,
        manager: FileManager
    ) {
        try? manager.removeItem(at: primaryURL)
        let baseName = primaryURL.lastPathComponent
        for suffix in sqliteSidecarSuffixes {
            let sidecarURL = directory.appendingPathComponent(baseName + suffix)
            if manager.fileExists(atPath: sidecarURL.path) {
                try? manager.removeItem(at: sidecarURL)
            }
        }
    }

    static func prunePreMigrationBackups(
        in directory: URL,
        options: PreMigrationPruneOptions,
        manager: FileManager
    ) {
        guard let allURLs = try? manager.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.contentModificationDateKey, .creationDateKey],
            options: []
        ) else { return }

        var backupNames: Set<String> = []
        var stageNames: Set<String> = []
        var classified: [(url: URL, kind: PreMigrationManagedFile)] = []

        for url in allURLs {
            guard let kind = classifyPreMigrationManagedFile(named: url.lastPathComponent) else { continue }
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
            now: options.now,
            manager: manager)
        pruneExpiredAndExcessBackups(
            from: classified,
            in: directory,
            options: options,
            manager: manager)
    }

    static func pruneAbandonedStagesAndOrphanSidecars(
        from classified: [(url: URL, kind: PreMigrationManagedFile)],
        backupNames: Set<String>,
        stageNames: Set<String>,
        in directory: URL,
        now: Date,
        manager: FileManager
    ) {
        for (url, kind) in classified {
            guard let date = fileTimestamp(at: url),
                  now.timeIntervalSince(date) > abandonedPreMigrationStageGraceInterval else { continue }
            switch kind {
            case .stage:
                removeManagedFileAndSidecars(at: url, in: directory, manager: manager)
            case .backupSidecar(let parentName) where !backupNames.contains(parentName):
                try? manager.removeItem(at: url)
            case .stageSidecar(let parentName) where !stageNames.contains(parentName):
                try? manager.removeItem(at: url)
            case .backup, .backupSidecar, .stageSidecar:
                break
            }
        }
    }

    static func pruneExpiredAndExcessBackups(
        from classified: [(url: URL, kind: PreMigrationManagedFile)],
        in directory: URL,
        options: PreMigrationPruneOptions,
        manager: FileManager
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
                removeManagedFileAndSidecars(at: url, in: directory, manager: manager)
            } else {
                nonExpired.append((url, info))
            }
        }

        let sortedRemaining = nonExpired.sorted { sortBackupsNewestFirst($0.info, $1.info) }
        let remainingQuota = max(0, options.limit - (protectedPresent ? 1 : 0))
        for stale in sortedRemaining.dropFirst(remainingQuota) {
            removeManagedFileAndSidecars(at: stale.url, in: directory, manager: manager)
        }
    }
}
