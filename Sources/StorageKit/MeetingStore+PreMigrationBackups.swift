import Darwin
import Foundation
import GRDB
import PortavozCore

extension MeetingStore {
    static let preMigrationBackupMaxAge: TimeInterval = 14 * 86_400
    /// An interrupted copy may still belong to another process until it is this old.
    static let incompletePreMigrationBackupMaxAge: TimeInterval = 86_400

    /// Copies on disk, newest first. An interrupted copy counts too: it holds the same text.
    public func preMigrationBackups() async throws -> [PreMigrationBackup] {
        guard let databaseURL = onDiskURL else { return [] }
        return try await Task.detached(priority: .utility) {
            try Self.managedPreMigrationBackups(for: databaseURL).map {
                PreMigrationBackup(id: $0.name, createdAt: $0.date, byteCount: $0.byteCount)
            }
        }.value
    }

    /// Deletes every copy, as the user confirmed. Returns whether none is left.
    public func deletePreMigrationBackups() async -> Bool {
        await deletePreMigrationBackups(requiringSoundDatabase: false)
    }

    /// Keeps every copy when this database is damaged: one of them may be the only good version.
    public func deletePreMigrationBackupsIfDatabaseIsSound() async -> Bool {
        await deletePreMigrationBackups(requiringSoundDatabase: true)
    }

    /// Applies the age limit after opening, because the database check can take seconds.
    /// Returns whether no expired copy is left.
    public func deleteExpiredPreMigrationBackups() async -> Bool {
        guard let databaseURL = onDiskURL else { return true }
        return await Task.detached(priority: .utility) { [database, createdPreMigrationBackup] in
            Self.prunePreMigrationBackups(
                for: databaseURL, checking: database, created: createdPreMigrationBackup)
        }.value
    }

    /// Runs only after the library opened with its migrations applied. `created` is
    /// this launch's own copy, which no clock or limit may remove. Pass no `database`
    /// only when it was just found sound.
    @discardableResult
    static func prunePreMigrationBackups(
        for databaseURL: URL,
        checking database: (any DatabaseReader)?,
        keeping limit: Int = .max,
        created: URL? = nil,
        now: Date = Date()
    ) -> Bool {
        guard var backups = try? managedPreMigrationBackups(for: databaseURL, now: now) else { return false }
        backups.removeAll { $0.name == created?.lastPathComponent }
        var kept = created == nil ? 0 : 1
        var stale: [ManagedBackup] = []
        for backup in backups {
            // Named by a clock that ran ahead: count its age from now, or it never expires.
            if backup.date > now {
                for file in backup.files {
                    try? FileManager.default.setAttributes([.modificationDate: now], ofItemAtPath: file.path)
                }
            }
            let maxAge = backup.isComplete ? preMigrationBackupMaxAge : incompletePreMigrationBackupMaxAge
            if now.timeIntervalSince(backup.date) > maxAge || (backup.isComplete && kept >= max(1, limit)) {
                stale.append(backup)
            } else if backup.isComplete {
                kept += 1
            }
        }
        return remove(stale, ifSound: database)
    }

    /// Reads the whole file, about 2.5 seconds per gigabyte on an Apple silicon Mac.
    static func isSound(_ db: Database) throws -> Bool {
        try String.fetchOne(db, sql: "PRAGMA quick_check(1)")?.lowercased() == "ok"
    }
}

private extension MeetingStore {
    /// One copy with any SQLite sidecars. It is incomplete while it is a `.partial`
    /// stage, or when only its sidecars are left.
    struct ManagedBackup {
        let name: String
        let isComplete: Bool
        let date: Date
        let byteCount: Int64
        let files: [URL]
    }

    var onDiskURL: URL? {
        (database as? DatabasePool).map { URL(fileURLWithPath: $0.path) }
    }

    func deletePreMigrationBackups(requiringSoundDatabase: Bool) async -> Bool {
        guard let databaseURL = onDiskURL else { return true }
        return await Task.detached(priority: .utility) { [database] in
            do {
                let backups = try Self.managedPreMigrationBackups(for: databaseURL)
                guard Self.remove(backups, ifSound: requiringSoundDatabase ? database : nil) else { return false }
                return try Self.managedPreMigrationBackups(for: databaseURL).isEmpty
            } catch {
                return false
            }
        }.value
    }

    /// Matches only the exact names `createPreMigrationBackup` writes, so nothing
    /// else a person keeps in the folder is ever listed or removed.
    static func managedPreMigrationBackups(for databaseURL: URL, now: Date = Date()) throws -> [ManagedBackup] {
        let directory = preMigrationBackupDirectory(for: databaseURL)
        let names: [String]
        do {
            names = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        } catch {
            // A link whose folder is missing, such as on an unplugged disk, may still have copies.
            guard try entryAttributes(at: directory) == nil else { throw error }
            return []
        }
        let pattern =
            /(\.?)portavoz-v\d{4,}-(\d{4}-\d\d-\d\dT\d{6})-[\dA-Fa-f]{8}\.sqlite(\.partial)?(-wal|-shm|-journal)?/
        let formatter = preMigrationBackupStampFormatter()
        var filesByBackup: [String: [(url: URL, date: Date, byteCount: Int64)]] = [:]
        for name in names {
            guard let match = name.wholeMatch(of: pattern),
                  match.1.isEmpty == (match.3 == nil),
                  let stamp = formatter.date(from: String(match.2)) else { continue }
            let url = directory.appendingPathComponent(name)
            let attributes: [FileAttributeKey: Any]
            do {
                guard let found = try entryAttributes(at: url) else { continue }
                attributes = found
            } catch {
                attributes = [:]
            }
            // A link or a folder is never ours. A file that cannot be inspected may be.
            guard attributes.isEmpty || attributes[.type] as? FileAttributeType == .typeRegular else { continue }
            // The name keeps the creation date whatever later clocks do to the file.
            filesByBackup[String(name.dropLast(match.4?.count ?? 0)), default: []].append((
                url,
                stamp <= now ? stamp : attributes[.modificationDate] as? Date ?? stamp,
                (attributes[.size] as? NSNumber)?.int64Value ?? 0))
        }
        return filesByBackup.map { name, files in
            let main = files.first { $0.url.lastPathComponent == name }
            return ManagedBackup(
                name: name,
                isComplete: main != nil && !name.hasPrefix("."),
                date: main?.date ?? files.map(\.date).max() ?? now,
                byteCount: files.reduce(0) { $0 + $1.byteCount },
                files: files.map(\.url))
        }.sorted { ($0.date, $0.name) > ($1.date, $1.name) }
    }

    /// Attributes of the entry itself, never of a link's target; `nil` only when there is no entry.
    static func entryAttributes(at url: URL) throws -> [FileAttributeKey: Any]? {
        do {
            return try FileManager.default.attributesOfItem(atPath: url.path)
        } catch CocoaError.fileReadNoSuchFile {
            return nil
        }
    }

    /// Removes what it can and returns whether all of it went. With a `database`, checks
    /// first that it is sound, and only when there is something to remove.
    static func remove(_ backups: [ManagedBackup], ifSound database: (any DatabaseReader)?) -> Bool {
        guard !backups.isEmpty else { return true }
        if let database, (try? database.read(isSound)) != true { return false }
        // `unlink` rather than `removeItem`, which would empty a folder put in the file's place.
        let failures = backups.flatMap(\.files).filter { unlink($0.path) != 0 && errno != ENOENT }
        return failures.isEmpty
    }
}
