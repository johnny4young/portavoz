import Foundation
import GRDB
import PortavozCore

extension StorageSchema {
    static func registerSpotlightExclusionMigration(in migrator: inout DatabaseMigrator) {
        migrator.registerMigration("v71") { db in
            try db.alter(table: "meeting") { t in
                t.add(column: "excludeFromSystemIndex", .boolean)
                    .notNull()
                    .defaults(to: false)
            }
            // People and commitments of purged excluded meetings; no foreign
            // key, since the two kinds share one set of unique identifiers.
            try db.create(table: "systemIndexSuppression") { t in
                t.primaryKey("entityID", .text)
            }
        }
    }
}

extension MeetingRecord {
    init(row: Row) throws {
        id = try row.decode(forColumn: "id")
        title = try row.decode(forColumn: "title")
        startedAt = try row.decode(forColumn: "startedAt")
        endedAt = try row.decode(forColumn: "endedAt")
        language = try row.decode(forColumn: "language")
        audioDirectory = try row.decode(forColumn: "audioDirectory")
        retention = try row.decode(forColumn: "retention")
        visibility = try row.decode(forColumn: "visibility")
        lifecycleState = try row.decode(forColumn: "lifecycleState")
        transcriptRevision = try row.decode(forColumn: "transcriptRevision")
        lastProcessingError = try row.decode(forColumn: "lastProcessingError")
        captureReport = try row.decode(forColumn: "captureReport")
        excludeFromSystemIndex = try row.hasColumn("excludeFromSystemIndex")
            && row.decode(forColumn: "excludeFromSystemIndex")
        systemIndexExclusionChangedAt = try row.hasColumn("systemIndexExclusionChangedAt")
            ? row.decode(forColumn: "systemIndexExclusionChangedAt") : nil
        lastSessionEndedAt = try row.hasColumn("lastSessionEndedAt")
            ? row.decode(forColumn: "lastSessionEndedAt") : nil
        createdAt = try row.decode(forColumn: "createdAt")
        updatedAt = try row.decode(forColumn: "updatedAt")
        deletedAt = try row.decode(forColumn: "deletedAt")
    }

    func encode(to container: inout PersistenceContainer) throws {
        container["id"] = id
        container["title"] = title
        container["startedAt"] = startedAt
        container["endedAt"] = endedAt
        container["language"] = language
        container["audioDirectory"] = audioDirectory
        container["retention"] = retention
        container["visibility"] = visibility
        container["lifecycleState"] = lifecycleState
        container["transcriptRevision"] = transcriptRevision
        container["lastProcessingError"] = lastProcessingError
        container["captureReport"] = captureReport
        // Omit default `false` so pre-v71 schema upgrade fixtures can insert rows
        // before v71 adds the column; explicit toggles use `setExcludeFromSystemIndex`.
        if excludeFromSystemIndex || systemIndexExclusionChangedAt != nil {
            container["excludeFromSystemIndex"] = excludeFromSystemIndex
        }
        // Likewise omitted while unknown, for fixtures older than v75.
        if let systemIndexExclusionChangedAt {
            container["systemIndexExclusionChangedAt"] = systemIndexExclusionChangedAt
        }
        if let lastSessionEndedAt { container["lastSessionEndedAt"] = lastSessionEndedAt }
        container["createdAt"] = createdAt
        container["updatedAt"] = updatedAt
        container["deletedAt"] = deletedAt
    }

    static func encodeCaptureReport(_ report: CaptureReport) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return try encoder.encode(report)
    }

    static func encode(_ policy: AudioRetentionPolicy) throws -> String {
        // JSONEncoder always emits valid UTF-8: the total conversion (never
        // nil) is intentional; the failable variant would change the contract.
        // swiftlint:disable:next optional_data_string_conversion
        String(decoding: try JSONEncoder().encode(policy), as: UTF8.self)
    }

    static func decode(_ text: String) throws -> AudioRetentionPolicy {
        try JSONDecoder().decode(AudioRetentionPolicy.self, from: Data(text.utf8))
    }
}
