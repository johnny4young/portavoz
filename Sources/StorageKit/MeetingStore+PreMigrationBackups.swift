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

    /// Returns whether no copy is left, checked by listing the folder again.
    public func deletePreMigrationBackups() async -> Bool {
        guard let databaseURL = onDiskURL else { return true }
        return await Task.detached(priority: .utility) {
            do {
                try Self.managedPreMigrationBackups(for: databaseURL).forEach(Self.remove)
                return try Self.managedPreMigrationBackups(for: databaseURL).isEmpty
            } catch {
                return false
            }
        }.value
    }

    /// Runs only after the library opened with its migrations applied. `created` is
    /// this launch's own copy, which no clock or limit may remove.
    static func prunePreMigrationBackups(
        for databaseURL: URL,
        keeping limit: Int,
        created: URL?,
        now: Date = Date()
    ) {
        guard var backups = try? managedPreMigrationBackups(for: databaseURL) else { return }
        backups.removeAll { $0.name == created?.lastPathComponent }
        var kept = created == nil ? 0 : 1
        for backup in backups {
            // Dated by a clock that has since moved back: start its age over, or it never expires.
            if backup.date > now {
                for file in backup.files {
                    try? FileManager.default.setAttributes([.modificationDate: now], ofItemAtPath: file.path)
                }
            }
            let maxAge = backup.isComplete ? preMigrationBackupMaxAge : incompletePreMigrationBackupMaxAge
            if now.timeIntervalSince(backup.date) > maxAge || (backup.isComplete && kept >= max(1, limit)) {
                remove(backup)
            } else if backup.isComplete {
                kept += 1
            }
        }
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

    /// Matches only the exact names `createPreMigrationBackup` writes, so nothing
    /// else a person keeps in the folder is ever listed or removed.
    static func managedPreMigrationBackups(for databaseURL: URL) throws -> [ManagedBackup] {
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
            /(\.?)portavoz-v\d{4,}-\d{4}-\d\d-\d\dT[\d\-]+Z?-[\dA-Fa-f]{8}\.sqlite(\.partial)?(-wal|-shm|-journal)?/
        var filesByBackup: [String: [(url: URL, date: Date, byteCount: Int64)]] = [:]
        for name in names {
            guard let match = name.wholeMatch(of: pattern),
                  match.1.isEmpty == (match.2 == nil) else { continue }
            let url = directory.appendingPathComponent(name)
            // A link or a folder is never ours.
            guard let attributes = try entryAttributes(at: url),
                  attributes[.type] as? FileAttributeType == .typeRegular else { continue }
            filesByBackup[String(name.dropLast(match.3?.count ?? 0)), default: []].append((
                url,
                attributes[.modificationDate] as? Date ?? Date(),
                (attributes[.size] as? NSNumber)?.int64Value ?? 0))
        }
        return filesByBackup.map { name, files in
            let main = files.first { $0.url.lastPathComponent == name }
            return ManagedBackup(
                name: name,
                isComplete: main != nil && !name.hasPrefix("."),
                date: main?.date ?? files.map(\.date).max() ?? Date(),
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

    /// `unlink` rather than `removeItem`, which would empty a folder put in the file's place.
    static func remove(_ backup: ManagedBackup) {
        for file in backup.files { unlink(file.path) }
    }
}
