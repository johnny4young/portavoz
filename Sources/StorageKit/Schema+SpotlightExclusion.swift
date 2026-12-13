import Foundation
import GRDB

extension StorageSchema {
    static func registerSpotlightExclusionMigration(in migrator: inout DatabaseMigrator) {
        migrator.registerMigration("v71") { db in
            try db.alter(table: "meeting") { t in
                t.add(column: "excludeFromSystemIndex", .boolean)
                    .notNull()
                    .defaults(to: false)
            }
        }
    }
}

extension MeetingRecord {
    init(row: Row) throws {
        id = row["id"]
        title = row["title"]
        startedAt = row["startedAt"]
        endedAt = row["endedAt"]
        language = row["language"]
        audioDirectory = row["audioDirectory"]
        retention = row["retention"]
        visibility = row["visibility"]
        lifecycleState = row["lifecycleState"]
        transcriptRevision = row["transcriptRevision"]
        lastProcessingError = row["lastProcessingError"]
        captureReport = row["captureReport"]
        excludeFromSystemIndex = (row["excludeFromSystemIndex"] as Bool?) ?? false
        createdAt = row["createdAt"]
        updatedAt = row["updatedAt"]
        deletedAt = row["deletedAt"]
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
        if excludeFromSystemIndex {
            container["excludeFromSystemIndex"] = true
        }
        container["createdAt"] = createdAt
        container["updatedAt"] = updatedAt
        container["deletedAt"] = deletedAt
    }
}
