import Foundation
import GRDB
import SQLite3

/// Typed errors thrown when opening a file-backed `MeetingStore` fails a
/// schema compatibility or pre-migration safety guard.
public enum MeetingStoreOpenError: Error, LocalizedError, Equatable, Sendable {
    case schemaNewerThanApp
    case schemaNeedsMigration
    case databaseNotFound
    case needsReopen
    case insufficientDiskSpaceForPreMigrationBackup(requiredBytes: UInt64, availableBytes: UInt64)

    public var errorDescription: String? {
        switch self {
        case .schemaNewerThanApp:
            "This library was opened by a newer version of Portavoz. Update Portavoz to open it safely."
        case .schemaNeedsMigration:
            "This library needs to be migrated by the Portavoz app before read-only access."
        case .databaseNotFound:
            "No Portavoz library exists at that location yet. Open Portavoz first to create it."
        case .needsReopen:
            "Open Portavoz once so the CLI and MCP can read this library."
        case .insufficientDiskSpaceForPreMigrationBackup:
            "Not enough free disk space to back up the library before migrating."
        }
    }
}

/// Content-free failure evidence that can be shown or exported when the
/// writable application database cannot open. Raw SQLite messages and SQL are
/// deliberately excluded because they can contain local paths or user data.
public struct MeetingStoreOpenFailureEvidence: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable {
        case busy
        case damagedOrIncompatible = "damaged-or-incompatible"
        case schemaNewerThanApp = "schema-newer-than-app"
        case inputOutput = "input-output"
        case permission
        case storageUnavailable = "storage-unavailable"
        case unknown
    }

    public let kind: Kind
    public let authority: String
    public let numericCode: Int

    public init(kind: Kind, authority: String, numericCode: Int) {
        self.kind = kind
        self.authority = authority
        self.numericCode = numericCode
    }
}

public enum MeetingStoreRecoveryCopyError: Error, Equatable, Sendable {
    case destinationUnavailable
    case integrityCheckFailed
    case sourceChanged
    case sourceUnavailable
}

extension MeetingStore {
    /// Reduces an arbitrary launch error to bounded, content-free evidence.
    public static func openFailureEvidence(
        for error: any Error
    ) -> MeetingStoreOpenFailureEvidence {
        if let openError = error as? MeetingStoreOpenError {
            switch openError {
            case .schemaNewerThanApp:
                return MeetingStoreOpenFailureEvidence(
                    kind: .schemaNewerThanApp,
                    authority: "portavoz-schema",
                    numericCode: StorageSchema.version)
            case .schemaNeedsMigration:
                return MeetingStoreOpenFailureEvidence(
                    kind: .damagedOrIncompatible,
                    authority: "portavoz-schema",
                    numericCode: StorageSchema.version)
            case .databaseNotFound:
                return MeetingStoreOpenFailureEvidence(
                    kind: .storageUnavailable,
                    authority: "portavoz-storage",
                    numericCode: Int(ENOENT))
            case .needsReopen:
                return MeetingStoreOpenFailureEvidence(
                    kind: .storageUnavailable,
                    authority: "sqlite",
                    numericCode: Int(ResultCode.SQLITE_CANTOPEN.rawValue))
            case .insufficientDiskSpaceForPreMigrationBackup:
                return MeetingStoreOpenFailureEvidence(
                    kind: .storageUnavailable,
                    authority: "portavoz-storage",
                    numericCode: Int(ENOSPC))
            }
        }
        guard let databaseError = error as? DatabaseError else {
            let systemError = error as NSError
            return MeetingStoreOpenFailureEvidence(
                kind: .unknown,
                authority: "system",
                numericCode: systemError.code)
        }

        let resultCode = databaseError.resultCode
        return MeetingStoreOpenFailureEvidence(
            kind: openFailureKind(for: resultCode),
            authority: "sqlite",
            numericCode: Int(databaseError.extendedResultCode.rawValue))
    }

    /// Moves the write-ahead log into the database and truncates it, so erased
    /// text no longer sits in `-wal`. Uses a short per-attempt busy timeout
    /// with retries outside the writer queue to avoid stalling concurrent writes.
    @discardableResult
    public func checkpoint(
        maxAttempts: Int = 3,
        attemptBusyTimeoutMilliseconds: Int = 200,
        retryDelay: Duration = .milliseconds(250)
    ) async -> Bool {
        guard !isReadOnly else { return false }
        let attempts = max(1, maxAttempts)
        let restoreMilliseconds = busyTimeoutMilliseconds
        let checkpointTimeout = min(restoreMilliseconds, max(0, attemptBusyTimeoutMilliseconds))
        for attempt in 0..<attempts {
            guard !Task.isCancelled else { return false }
            let outcome = await runCheckpointAttempt(
                timeoutMilliseconds: checkpointTimeout,
                restoreMilliseconds: restoreMilliseconds)
            switch outcome {
            case .cleared: return true
            case .notWAL, .failed: return false
            case .busy:
                if attempt + 1 < attempts {
                    try? await Task.sleep(for: retryDelay)
                    if Task.isCancelled { return false }
                }
            }
        }
        return false
    }

    static func canonicalDatabaseURL(for url: URL) -> URL {
        url.standardizedFileURL.resolvingSymlinksInPath()
    }

    static func hasWALSidecars(at url: URL) -> Bool {
        let canonical = canonicalDatabaseURL(for: url)
        let manager = FileManager.default
        return manager.fileExists(atPath: canonical.path + "-wal")
            && manager.fileExists(atPath: canonical.path + "-shm")
    }

    static func hasNonEmptyWAL(at url: URL) -> Bool {
        let canonical = canonicalDatabaseURL(for: url)
        return fileSizeBytes(at: URL(fileURLWithPath: canonical.path + "-wal"), manager: .default) > 0
    }

    static func canUseImmutableFallback(at url: URL, error: any Error) -> Bool {
        guard let databaseError = error as? DatabaseError,
              databaseError.resultCode == .SQLITE_CANTOPEN
        else { return false }
        let canonical = canonicalDatabaseURL(for: url)
        return !hasWALSidecars(at: canonical)
            && !hasNonEmptyWAL(at: canonical)
            && FileManager.default.isReadableFile(atPath: canonical.path)
    }

    static func immutableReadOnlyURI(for url: URL) -> String {
        canonicalDatabaseURL(for: url).absoluteString + "?immutable=1"
    }

    static func withReadOnlyInspectionQueue<T>(
        at databaseURL: URL,
        busyTimeout: TimeInterval,
        _ body: (DatabaseQueue, _ usedImmutableFallback: Bool) throws -> T
    ) throws -> T {
        func run(path: String, usedImmutableFallback: Bool) throws -> T {
            let queue = try DatabaseQueue(
                path: path,
                configuration: Self.databaseConfiguration(busyTimeout: busyTimeout, readonly: true))
            do {
                let result = try body(queue, usedImmutableFallback)
                try queue.close()
                return result
            } catch {
                try? queue.close()
                throw error
            }
        }

        do {
            return try run(path: databaseURL.path, usedImmutableFallback: false)
        } catch where Self.canUseImmutableFallback(at: databaseURL, error: error) {
            return try run(
                path: Self.immutableReadOnlyURI(for: databaseURL),
                usedImmutableFallback: true)
        }
    }

    private struct SchemaInspectionStatus {
        let superseded: Bool
        let completed: Bool
        let appliedCount: Int
    }

    /// Inspects an existing database file through a strictly read-only
    /// connection so a newer-version file is rejected without modifying a byte,
    /// and backs up any database with pending migrations before writing.
    @discardableResult
    static func guardExistingDatabaseSchema(
        at databaseURL: URL,
        mode: OpenMode,
        migrator: DatabaseMigrator,
        busyTimeout: TimeInterval,
        availableSpaceProvider: ((URL) -> UInt64?)?
    ) throws -> Bool {
        let inspection: (status: SchemaInspectionStatus, usedImmutableFallback: Bool)
        do {
            inspection = try Self.withReadOnlyInspectionQueue(
                at: databaseURL,
                busyTimeout: busyTimeout
            ) { inspector, usedImmutableFallback in
                let status = try inspector.read { db in
                    SchemaInspectionStatus(
                        superseded: try migrator.hasBeenSuperseded(db),
                        completed: try migrator.hasCompletedMigrations(db),
                        appliedCount: try migrator.appliedMigrations(db).count)
                }
                return (status, usedImmutableFallback)
            }
        } catch let error as DatabaseError
            where mode == .readOnly
            && error.resultCode == .SQLITE_CANTOPEN
            && !Self.hasWALSidecars(at: databaseURL)
            && Self.hasNonEmptyWAL(at: databaseURL)
            && FileManager.default.isReadableFile(
                atPath: Self.canonicalDatabaseURL(for: databaseURL).path) {
            throw MeetingStoreOpenError.needsReopen
        }

        if inspection.status.superseded {
            throw MeetingStoreOpenError.schemaNewerThanApp
        }
        switch mode {
        case .readOnly:
            if inspection.usedImmutableFallback {
                throw MeetingStoreOpenError.needsReopen
            }
            if !inspection.status.completed {
                throw MeetingStoreOpenError.schemaNeedsMigration
            }
            return false
        case .readWrite(let backupBeforeMigration, let maxPreMigrationBackups):
            if backupBeforeMigration, !inspection.status.completed, inspection.status.appliedCount > 0 {
                try Self.createPreMigrationBackup(
                    of: databaseURL,
                    fromVersion: inspection.status.appliedCount,
                    maxBackups: maxPreMigrationBackups,
                    availableSpaceProvider: availableSpaceProvider)
                return true
            }
            return false
        }
    }

    /// Directory beside a database file where automatic pre-migration backups live.
    public static func preMigrationBackupDirectory(for databaseURL: URL) -> URL {
        databaseURL.deletingLastPathComponent()
            .appendingPathComponent("pre-migration", isDirectory: true)
    }

    /// Creates a quick-checked SQLite online backup of `databaseURL` inside
    /// `pre-migration/` before pending migrations run, checking free space
    /// first. Pruning runs separately once migration succeeds so repeated
    /// failed launches cannot evict older healthy checkpoints.
    @discardableResult
    static func createPreMigrationBackup(
        of databaseURL: URL,
        fromVersion appliedCount: Int,
        maxBackups: Int = 5,
        at timestamp: Date = Date(),
        availableSpaceProvider: ((URL) -> UInt64?)? = nil
    ) throws -> URL {
        _ = maxBackups
        let manager = FileManager.default
        let canonicalURL = canonicalDatabaseURL(for: databaseURL)
        let parentDir = databaseURL.deletingLastPathComponent()
        let dbBytes = fileSizeBytes(at: canonicalURL, manager: manager)
        let walBytes = fileSizeBytes(at: URL(fileURLWithPath: canonicalURL.path + "-wal"), manager: manager)
        // Reserve room for both the backup copy and SQLite migration headroom.
        let requiredBytes = requiredBackupBytes(dbBytes: dbBytes, walBytes: walBytes)
        let availableBytes = availableSpaceProvider?(parentDir)
            ?? volumeAvailableBytes(at: parentDir)
        if let availableBytes, availableBytes < requiredBytes {
            throw MeetingStoreOpenError.insufficientDiskSpaceForPreMigrationBackup(
                requiredBytes: requiredBytes,
                availableBytes: availableBytes)
        }

        let backupRoot = preMigrationBackupDirectory(for: databaseURL)
        try manager.createDirectory(
            at: backupRoot,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700])
        try manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: backupRoot.path)

        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withFullDate, .withTime, .withDashSeparatorInDate]
        let stamp = formatter.string(from: timestamp).replacingOccurrences(of: ":", with: "-")
        let paddedVersion = String(format: "%04d", max(0, appliedCount))
        let name = "portavoz-v\(paddedVersion)-\(stamp)-\(UUID().uuidString.prefix(8)).sqlite"
        let stageURL = backupRoot.appendingPathComponent(".\(name).partial")
        let finalURL = backupRoot.appendingPathComponent(name)
        defer { Self.removeDatabaseFiles(at: stageURL, manager: manager) }

        try Self.withReadOnlyInspectionQueue(
            at: databaseURL,
            busyTimeout: defaultBusyTimeout
        ) { source, _ in
            Self.removeDatabaseFiles(at: stageURL, manager: manager)
            guard manager.createFile(
                atPath: stageURL.path,
                contents: nil,
                attributes: [.posixPermissions: 0o600])
            else {
                throw MeetingStoreRecoveryCopyError.destinationUnavailable
            }
            try Self.backupAndVerify(from: source, to: stageURL, singleResultQuickCheck: true)
        }
        try manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: stageURL.path)
        try manager.moveItem(at: stageURL, to: finalURL)
        try manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: finalURL.path)
        return finalURL
    }

    static func prunePreMigrationBackups(
        for databaseURL: URL,
        keeping limit: Int
    ) {
        let manager = FileManager.default
        let backupRoot = preMigrationBackupDirectory(for: databaseURL)
        prunePreMigrationBackups(in: backupRoot, keeping: max(1, limit), manager: manager)
    }

    private static func fileSizeBytes(at url: URL, manager: FileManager) -> UInt64 {
        guard let attributes = try? manager.attributesOfItem(atPath: url.path),
              let number = attributes[.size] as? NSNumber else { return 0 }
        return number.uint64Value
    }

    private static func requiredBackupBytes(dbBytes: UInt64, walBytes: UInt64) -> UInt64 {
        let doubled = dbBytes.multipliedReportingOverflow(by: 2)
        let base = doubled.overflow ? UInt64.max : doubled.partialValue
        let withWAL = base.addingReportingOverflow(walBytes)
        let withWALClamped = withWAL.overflow ? UInt64.max : withWAL.partialValue
        let withHeadroom = withWALClamped.addingReportingOverflow(4 * 1024 * 1024)
        return withHeadroom.overflow ? UInt64.max : withHeadroom.partialValue
    }

    private static func volumeAvailableBytes(at url: URL) -> UInt64? {
        let keys: Set<URLResourceKey> = [
            .volumeAvailableCapacityKey,
            .volumeAvailableCapacityForImportantUsageKey
        ]
        guard let values = try? url.resourceValues(forKeys: keys) else { return nil }
        if let important = values.volumeAvailableCapacityForImportantUsage, important >= 0 {
            return UInt64(important)
        }
        if let regular = values.volumeAvailableCapacity, regular >= 0 {
            return UInt64(regular)
        }
        return nil
    }

    private static func prunePreMigrationBackups(
        in directory: URL,
        keeping limit: Int,
        manager: FileManager
    ) {
        guard let allURLs = try? manager.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: []
        ) else { return }
        for url in allURLs where Self.isPartialPreMigrationArtifact(url) {
            try? manager.removeItem(at: url)
        }
        let backups = allURLs
            .filter { !$0.lastPathComponent.hasPrefix(".") && $0.pathExtension == "sqlite" }
            .sorted { lhs, rhs in
                let lDate = (try? lhs.resourceValues(forKeys: [.contentModificationDateKey])
                    .contentModificationDate) ?? .distantPast
                let rDate = (try? rhs.resourceValues(forKeys: [.contentModificationDateKey])
                    .contentModificationDate) ?? .distantPast
                if lDate != rDate { return lDate > rDate }
                return lhs.lastPathComponent > rhs.lastPathComponent
            }
        guard backups.count > limit else { return }
        for stale in backups.dropFirst(limit) {
            try? manager.removeItem(at: stale)
        }
    }

    /// Creates one standalone SQLite snapshot. The failed authority and its
    /// committed WAL are copied with filesystem reads into a private stage;
    /// only that snapshot is opened by SQLite, read-only, for online backup.
    /// The authority is never migrated, renamed, deleted, or written.
    /// Publication is a same-directory rename from the hidden stage, and an
    /// existing destination is never replaced.
    public static func makeReadOnlyRecoveryCopy(
        of sourceURL: URL,
        in destinationRoot: URL,
        at timestamp: Date = Date()
    ) async throws -> URL {
        try await Task.detached(priority: .utility) {
            try makeReadOnlyRecoveryCopySynchronously(
                of: sourceURL,
                in: destinationRoot,
                at: timestamp)
        }.value
    }
}

private extension MeetingStore {
    static func openFailureKind(
        for resultCode: ResultCode
    ) -> MeetingStoreOpenFailureEvidence.Kind {
        switch resultCode {
        case .SQLITE_BUSY, .SQLITE_LOCKED:
            .busy
        case .SQLITE_CORRUPT, .SQLITE_FORMAT, .SQLITE_NOTADB, .SQLITE_SCHEMA:
            .damagedOrIncompatible
        case .SQLITE_IOERR, .SQLITE_CANTOPEN:
            .inputOutput
        case .SQLITE_PERM, .SQLITE_AUTH, .SQLITE_READONLY:
            .permission
        case .SQLITE_FULL, .SQLITE_NOMEM:
            .storageUnavailable
        default:
            .unknown
        }
    }

    static func makeReadOnlyRecoveryCopySynchronously(
        of sourceURL: URL,
        in destinationRoot: URL,
        at timestamp: Date
    ) throws -> URL {
        let manager = FileManager.default
        let canonicalSource = sourceURL.standardizedFileURL.resolvingSymlinksInPath()
        let sourceValues = try? canonicalSource.resourceValues(
            forKeys: [.isRegularFileKey])
        guard sourceValues?.isRegularFile == true else {
            throw MeetingStoreRecoveryCopyError.sourceUnavailable
        }

        let canonicalDestination = destinationRoot.standardizedFileURL
            .resolvingSymlinksInPath()
        let destinationValues = try? canonicalDestination.resourceValues(
            forKeys: [.isDirectoryKey])
        guard destinationValues?.isDirectory == true else {
            throw MeetingStoreRecoveryCopyError.destinationUnavailable
        }

        let stageURL = canonicalDestination.appendingPathComponent(
            ".portavoz-recovery-\(UUID().uuidString)",
            isDirectory: true)
        let finalURL = availableRecoveryDirectory(
            in: canonicalDestination,
            at: timestamp,
            manager: manager)
        try manager.createDirectory(
            at: stageURL,
            withIntermediateDirectories: false,
            attributes: [.posixPermissions: 0o700])
        var published = false
        defer {
            if !published {
                try? manager.removeItem(at: stageURL)
            }
        }

        // SQLite read-only connections may still need shared-memory state for
        // a WAL database. Snapshot the authority and its committed WAL with
        // filesystem reads first, so SQLite can create or update only private
        // stage sidecars and can never touch the failed source directory.
        let stagedSourceURL = stageURL.appendingPathComponent("source.sqlite")
        try copySourceSnapshot(
            from: canonicalSource,
            to: stagedSourceURL,
            manager: manager)

        let stagedDatabaseURL = stageURL.appendingPathComponent("portavoz.sqlite")
        try createVerifiedRecoveryDatabase(
            from: stagedSourceURL,
            at: stagedDatabaseURL)
        try manager.setAttributes(
            [.posixPermissions: 0o600],
            ofItemAtPath: stagedDatabaseURL.path)
        Self.restrictDatabaseFilePermissions(at: stagedDatabaseURL)
        try removePrivateSourceSnapshot(
            at: stagedSourceURL,
            manager: manager)
        try manager.moveItem(at: stageURL, to: finalURL)
        published = true
        return finalURL
    }

    static func createVerifiedRecoveryDatabase(
        from stagedSourceURL: URL,
        at stagedDatabaseURL: URL
    ) throws {
        var sourceConfiguration = Configuration()
        sourceConfiguration.readonly = true
        sourceConfiguration.busyMode = .timeout(5)

        func attemptBackup(from sourcePath: String) throws {
            Self.removeDatabaseFiles(at: stagedDatabaseURL, manager: .default)
            let source = try DatabaseQueue(
                path: sourcePath,
                configuration: sourceConfiguration)
            do {
                try Self.backupAndVerify(from: source, to: stagedDatabaseURL, singleResultQuickCheck: false)
                try source.close()
            } catch {
                try? source.close()
                throw error
            }
        }

        do {
            try attemptBackup(from: stagedSourceURL.path)
        } catch where Self.canUseImmutableFallback(at: stagedSourceURL, error: error) {
            try attemptBackup(from: Self.immutableReadOnlyURI(for: stagedSourceURL))
        }
    }

    enum CheckpointAttemptOutcome: Sendable {
        case cleared, busy, notWAL, failed
    }

    func runCheckpointAttempt(
        timeoutMilliseconds: Int,
        restoreMilliseconds: Int
    ) async -> CheckpointAttemptOutcome {
        do {
            return try await database.writeWithoutTransaction { db in
                // Use SQLite's C API directly so restoring busy_timeout in defer
                // still runs even after GRDB flags the connection cancelled.
                sqlite3_busy_timeout(db.sqliteConnection, CInt(clamping: timeoutMilliseconds))
                defer {
                    sqlite3_busy_timeout(db.sqliteConnection, CInt(clamping: restoreMilliseconds))
                }
                let result = try db.checkpoint(.truncate)
                if result.walFrameCount < 0 { return .notWAL }
                return result.walFrameCount == 0 ? .cleared : .busy
            }
        } catch let error as DatabaseError
            where error.resultCode == .SQLITE_BUSY || error.resultCode == .SQLITE_LOCKED {
            return .busy
        } catch {
            return .failed
        }
    }

    static func backupAndVerify(
        from source: DatabaseQueue,
        to destinationURL: URL,
        singleResultQuickCheck: Bool
    ) throws {
        let destination = try DatabaseQueue(path: destinationURL.path)
        do {
            try source.backup(to: destination, pagesPerStep: 256)
            // Switch the copy out of WAL before verification so the backup is a
            // self-contained single file with no orphaned -wal/-shm sidecars.
            let journalMode = try destination.writeWithoutTransaction { db in
                try String.fetchOne(db, sql: "PRAGMA journal_mode = DELETE")
            }
            guard journalMode?.lowercased() == "delete" else {
                throw MeetingStoreRecoveryCopyError.integrityCheckFailed
            }
            let passed = try destination.read { db -> Bool in
                if singleResultQuickCheck {
                    return try String.fetchOne(db, sql: "PRAGMA quick_check(1)")?.lowercased() == "ok"
                }
                return try String.fetchAll(db, sql: "PRAGMA quick_check") == ["ok"]
            }
            guard passed else {
                throw MeetingStoreRecoveryCopyError.integrityCheckFailed
            }
            try destination.close()
            Self.removeDatabaseSidecars(at: destinationURL, manager: .default)
        } catch {
            try? destination.close()
            throw error
        }
    }

    static func removeDatabaseSidecars(at url: URL, manager: FileManager) {
        for suffix in ["-wal", "-shm", "-journal"] {
            try? manager.removeItem(atPath: url.path + suffix)
        }
    }

    static func removeDatabaseFiles(at url: URL, manager: FileManager) {
        try? manager.removeItem(at: url)
        removeDatabaseSidecars(at: url, manager: manager)
    }

    static func isPartialPreMigrationArtifact(_ url: URL) -> Bool {
        let name = url.lastPathComponent
        guard name.hasPrefix(".") else { return false }
        return name.hasSuffix(".partial")
            || name.hasSuffix(".partial-wal")
            || name.hasSuffix(".partial-shm")
            || name.hasSuffix(".partial-journal")
    }

    static func availableRecoveryDirectory(
        in root: URL,
        at timestamp: Date,
        manager: FileManager
    ) -> URL {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withFullDate, .withTime, .withDashSeparatorInDate]
        let safeTimestamp = formatter.string(from: timestamp)
            .replacingOccurrences(of: ":", with: "-")
        let baseName = "Portavoz Database Recovery \(safeTimestamp)"
        for suffix in 1...100 {
            let name = suffix == 1 ? baseName : "\(baseName) \(suffix)"
            let candidate = root.appendingPathComponent(name, isDirectory: true)
            if !manager.fileExists(atPath: candidate.path) {
                return candidate
            }
        }
        return root.appendingPathComponent(
            "\(baseName) \(UUID().uuidString)",
            isDirectory: true)
    }

    static func copySourceSnapshot(
        from sourceURL: URL,
        to stagedSourceURL: URL,
        manager: FileManager
    ) throws {
        let evidenceBefore = sourceSnapshotEvidence(
            at: sourceURL,
            manager: manager)
        try manager.copyItem(at: sourceURL, to: stagedSourceURL)
        try manager.setAttributes(
            [.posixPermissions: 0o600],
            ofItemAtPath: stagedSourceURL.path)

        let sourceWAL = URL(fileURLWithPath: sourceURL.path + "-wal")
        if manager.fileExists(atPath: sourceWAL.path) {
            let values = try? sourceWAL.resourceValues(
                forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            guard values?.isRegularFile == true,
                  values?.isSymbolicLink != true else {
                throw MeetingStoreRecoveryCopyError.sourceUnavailable
            }
            let stagedWAL = URL(fileURLWithPath: stagedSourceURL.path + "-wal")
            try manager.copyItem(at: sourceWAL, to: stagedWAL)
            try manager.setAttributes(
                [.posixPermissions: 0o600],
                ofItemAtPath: stagedWAL.path)
        }
        guard sourceSnapshotEvidence(at: sourceURL, manager: manager)
            == evidenceBefore else {
            throw MeetingStoreRecoveryCopyError.sourceChanged
        }
    }

    static func removePrivateSourceSnapshot(
        at stagedSourceURL: URL,
        manager: FileManager
    ) throws {
        let parent = stagedSourceURL.deletingLastPathComponent()
        let prefix = stagedSourceURL.lastPathComponent
        let artifacts = try manager.contentsOfDirectory(
            at: parent,
            includingPropertiesForKeys: nil)
        for artifact in artifacts where artifact.lastPathComponent.hasPrefix(prefix) {
            try manager.removeItem(at: artifact)
        }
    }

    static func sourceSnapshotEvidence(
        at sourceURL: URL,
        manager: FileManager
    ) -> [String: SourceArtifactEvidence] {
        ["database", "wal"].reduce(into: [:]) { result, kind in
            let url = kind == "database"
                ? sourceURL
                : URL(fileURLWithPath: sourceURL.path + "-wal")
            guard let attributes = try? manager.attributesOfItem(
                atPath: url.path),
                  let size = (attributes[.size] as? NSNumber)?.uint64Value,
                  let modifiedAt = attributes[.modificationDate] as? Date else {
                return
            }
            result[kind] = SourceArtifactEvidence(
                size: size,
                modifiedAt: modifiedAt)
        }
    }
}

private struct SourceArtifactEvidence: Equatable {
    let size: UInt64
    let modifiedAt: Date
}
