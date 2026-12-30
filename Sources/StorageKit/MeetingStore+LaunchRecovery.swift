import Foundation
import GRDB
import SQLite3

/// Typed errors thrown when opening a file-backed `MeetingStore` fails a
/// schema compatibility or pre-migration safety guard.
public enum MeetingStoreOpenError: Error, LocalizedError, Equatable, Sendable {
    case schemaNewerThanApp
    case schemaNeedsMigration
    case databaseNotFound
    /// `-wal` or `-shm` is missing and this open may not recreate it. Only the app's own library
    /// can be reopened from the app.
    case needsReopen(isAppLibrary: Bool)
    /// `-wal` is missing and what is left fails SQLite's check.
    case damagedWithoutWAL
    case insufficientDiskSpaceForPreMigrationBackup(requiredBytes: UInt64, availableBytes: UInt64)

    public var errorDescription: String? {
        switch self {
        case .schemaNewerThanApp:
            "This library was opened by a newer version of Portavoz. Update Portavoz to open it safely."
        case .schemaNeedsMigration:
            "This library needs to be migrated by the Portavoz app before read-only access."
        case .databaseNotFound:
            "No Portavoz library exists at that location yet. Open Portavoz first to create it."
        case .needsReopen(isAppLibrary: true):
            """
            This library is missing its -wal or -shm file. If you copied it here, quit Portavoz and copy \
            the .sqlite, -wal and -shm files together. Otherwise, quit everything that uses it and \
            open Portavoz once; recent changes may be missing.
            """
        case .needsReopen(isAppLibrary: false):
            """
            This library is missing its -wal or -shm file. Quit Portavoz and copy the .sqlite, -wal and \
            -shm files together. If this file is all you have, quit everything that uses it, run \
            /usr/bin/sqlite3 <file> "PRAGMA quick_check" and continue only if it prints ok; recent \
            changes may be missing.
            """
        case .damagedWithoutWAL:
            """
            This library is missing its -wal file and is damaged. Quit Portavoz and copy the .sqlite, \
            -wal and -shm files together.
            """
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
            case .damagedWithoutWAL:
                return MeetingStoreOpenFailureEvidence(
                    kind: .damagedOrIncompatible,
                    authority: "sqlite",
                    numericCode: Int(ResultCode.SQLITE_CORRUPT.rawValue))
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
        let status = try Self.inspectSchema(
            at: databaseURL, mode: mode, migrator: migrator, busyTimeout: busyTimeout)
        if status.superseded {
            throw MeetingStoreOpenError.schemaNewerThanApp
        }
        switch mode {
        case .readOnly:
            if !status.completed {
                throw MeetingStoreOpenError.schemaNeedsMigration
            }
            return false
        case .readWrite(let backupBeforeMigration, let maxPreMigrationBackups):
            if backupBeforeMigration, !status.completed, status.appliedCount > 0 {
                try Self.createPreMigrationBackup(
                    of: databaseURL,
                    fromVersion: status.appliedCount,
                    maxBackups: maxPreMigrationBackups,
                    availableSpaceProvider: availableSpaceProvider)
                return true
            }
            return false
        }
    }

    private typealias SchemaStatus = (superseded: Bool, completed: Bool, appliedCount: Int)

    private static func inspectSchema(
        at databaseURL: URL,
        mode: OpenMode,
        migrator: DatabaseMigrator,
        busyTimeout: TimeInterval
    ) throws -> SchemaStatus {
        func read<T>(_ path: String, _ body: (Database) throws -> T) throws -> T {
            let inspector = try DatabaseQueue(
                path: path,
                configuration: databaseConfiguration(busyTimeout: busyTimeout, readonly: true))
            defer { try? inspector.close() }
            return try inspector.read(body)
        }
        func status(_ db: Database) throws -> SchemaStatus {
            (superseded: try migrator.hasBeenSuperseded(db),
             completed: try migrator.hasCompletedMigrations(db),
             appliedCount: try migrator.appliedMigrations(db).count)
        }

        // SQLite creates a missing `-shm` without asking, even for a read-only connection.
        func readWithWAL() throws -> SchemaStatus {
            if !hasCompanion("-shm", for: databaseURL) { try recreateCompanions(for: databaseURL) }
            return try read(databaseURL.path, status)
        }

        if hasCompanion("-wal", for: databaseURL) { return try readWithWAL() }
        do {
            return try read(databaseURL.path, status)
        } catch let error as DatabaseError where error.resultCode == .SQLITE_CANTOPEN {
            // Another process may have created `-wal` just after this attempt.
            if hasCompanion("-wal", for: databaseURL) { return try readWithWAL() }
        }

        // A copied or restored `.sqlite` alone. A copy made while the library was in use can be
        // corrupt, and once `-wal` exists nothing checks it again, so check before anyone creates it.
        let path = immutablePath(for: databaseURL)
        let unlocked = Result {
            do {
                let found = try read(path, status)
                if found.superseded { return found }
                let check = try read(path) { try String.fetchOne($0, sql: "PRAGMA quick_check(1)") }
                guard check == "ok" else { throw MeetingStoreOpenError.damagedWithoutWAL }
                return found
            } catch let error as DatabaseError where error.resultCode == .SQLITE_CORRUPT {
                throw MeetingStoreOpenError.damagedWithoutWAL
            }
        }
        // Those reads take no locks. If another process opened the library meanwhile, they may be torn.
        if hasCompanion("-wal", for: databaseURL) { return try readWithWAL() }
        let found = try unlocked.get()
        if found.superseded { return found }
        guard mode != .readOnly else {
            throw MeetingStoreOpenError.needsReopen(isAppLibrary: isDefaultDatabase(databaseURL))
        }
        try recreateCompanions(for: databaseURL)
        return try read(databaseURL.path, status)
    }

    /// SQLite keeps these files beside the one that a link points to.
    static func companionPath(_ suffix: String, for databaseURL: URL) -> String {
        databaseURL.resolvingSymlinksInPath().path + suffix
    }

    private static func hasCompanion(_ suffix: String, for databaseURL: URL) -> Bool {
        FileManager.default.fileExists(atPath: companionPath(suffix, for: databaseURL))
    }

    /// SQLite cannot open a WAL database read-only without its `-wal`, except as immutable. That
    /// mode ignores `-wal` and takes no locks, so use it only when there is no `-wal`.
    private static func immutablePath(for databaseURL: URL) -> String {
        databaseURL.absoluteString + "?immutable=1"
    }

    /// A process whose files were deleted keeps writing to them unseen. A second `-wal` or `-shm`
    /// would then split the library in two, so create them only while nobody else has it open.
    private static func recreateCompanions(for databaseURL: URL) throws {
        let isAlone = withExclusiveLock(on: databaseURL) {
            // Both may start empty. They get the library's mode and owner, as when SQLite makes them.
            var library = stat()
            guard stat(databaseURL.path, &library) == 0 else { return }
            // `-wal` goes last: whoever finds it also finds `-shm`.
            for suffix in ["-shm", "-wal"] {
                let path = companionPath(suffix, for: databaseURL)
                let file = Darwin.open(path, O_CREAT | O_EXCL | O_CLOEXEC, library.st_mode & 0o666)
                guard file >= 0 else { continue }
                _ = fchown(file, library.st_uid, library.st_gid)
                close(file)
            }
        }
        let hasBoth = ["-shm", "-wal"].allSatisfy { hasCompanion($0, for: databaseURL) }
        guard isAlone || hasBoth else {
            throw MeetingStoreOpenError.needsReopen(isAppLibrary: isDefaultDatabase(databaseURL))
        }
    }

    /// Runs `body` only if no connection, in any process, has the library open. A WAL connection
    /// keeps SQLite's shared lock on the main file until it closes. Never waits or reads the file.
    static func withExclusiveLock(on databaseURL: URL, _ body: () -> Void) -> Bool {
        var connection: OpaquePointer?
        var file: UnsafeMutablePointer<sqlite3_file>?
        defer { sqlite3_close(connection) }
        guard sqlite3_open_v2(databaseURL.path, &connection, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK,
              sqlite3_file_control(connection, "main", SQLITE_FCNTL_FILE_POINTER, &file) == SQLITE_OK,
              let file, let methods = file.pointee.pMethods?.pointee,
              let lock = methods.xLock, let unlock = methods.xUnlock
        else { return false }
        defer { _ = unlock(file, SQLITE_LOCK_NONE) }
        guard lock(file, SQLITE_LOCK_SHARED) == SQLITE_OK, lock(file, SQLITE_LOCK_EXCLUSIVE) == SQLITE_OK
        else { return false }
        body()
        return true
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
        let parentDir = databaseURL.deletingLastPathComponent()
        let dbBytes = fileSizeBytes(at: databaseURL, manager: manager)
        let walBytes = fileSizeBytes(at: URL(fileURLWithPath: databaseURL.path + "-wal"), manager: manager)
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
        defer { try? manager.removeItem(at: stageURL) }

        guard manager.createFile(
            atPath: stageURL.path,
            contents: nil,
            attributes: [.posixPermissions: 0o600])
        else {
            throw MeetingStoreRecoveryCopyError.destinationUnavailable
        }

        let source = try DatabaseQueue(
            path: databaseURL.path,
            configuration: Self.databaseConfiguration(
                busyTimeout: defaultBusyTimeout,
                readonly: true))
        let destination = try DatabaseQueue(path: stageURL.path)
        do {
            try source.backup(to: destination, pagesPerStep: 256)
            let check = try destination.read { db in
                try String.fetchOne(db, sql: "PRAGMA quick_check(1)")
            }
            guard check?.lowercased() == "ok" else {
                throw MeetingStoreRecoveryCopyError.integrityCheckFailed
            }
            try source.close()
            try destination.close()
        } catch {
            try? source.close()
            try? destination.close()
            throw error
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
        for url in allURLs where url.lastPathComponent.hasPrefix(".") && url.pathExtension == "partial" {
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
        let source = try DatabaseQueue(
            path: hasCompanion("-wal", for: stagedSourceURL)
                ? stagedSourceURL.path
                : immutablePath(for: stagedSourceURL),
            configuration: sourceConfiguration)
        let destination = try DatabaseQueue(path: stagedDatabaseURL.path)

        do {
            try source.backup(to: destination, pagesPerStep: 256)
            let integrity = try destination.read { database in
                try String.fetchAll(database, sql: "PRAGMA quick_check")
            }
            guard integrity == ["ok"] else {
                throw MeetingStoreRecoveryCopyError.integrityCheckFailed
            }
            try source.close()
            try destination.close()
        } catch {
            try? source.close()
            try? destination.close()
            throw error
        }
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
