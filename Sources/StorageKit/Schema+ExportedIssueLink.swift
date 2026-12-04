import GRDB
import PortavozCore

extension StorageSchema {
    /// v69: persists exported GitHub/Linear issue links with cached on-demand
    /// remote status and admits explicit status-check receipts into the
    /// meeting-owned `dataEgressEvent` ledger.
    static func registerExportedIssueLinkMigration(
        in migrator: inout DatabaseMigrator
    ) {
        migrator.registerMigration("v69") { database in
            try createExportedIssueLinkTable(in: database)
            try admitIssueStatusCheckEgress(in: database)
        }
    }

    private static func createExportedIssueLinkTable(
        in database: Database
    ) throws {
        let providers = ExportedIssueProvider.allCases
            .map { "'\($0.rawValue)'" }
            .joined(separator: ", ")
        let states = ExportedIssueRemoteState.allCases
            .map { "'\($0.rawValue)'" }
            .joined(separator: ", ")
        try database.create(table: "exportedIssueLink") { table in
            table.primaryKey("id", .text)
            table.column("meetingID", .text).notNull()
                .references("meeting", onDelete: .cascade)
            table.column("actionItemID", .text).notNull()
            table.column("commitmentID", .text)
                .references("commitment", onDelete: .setNull)
            table.column("provider", .text).notNull()
                .check(sql: "provider IN (\(providers))")
            table.column("externalRef", .text).notNull()
                .check(sql: "length(trim(externalRef)) BETWEEN 1 AND 200")
            table.column("issueURL", .text).notNull()
                .check(sql: "issueURL LIKE 'https://%' AND length(issueURL) <= 500")
            table.column("remoteState", .text).notNull().defaults(to: "open")
                .check(sql: "remoteState IN (\(states))")
            table.column("remoteStateCheckedAt", .datetime)
            table.column("exportedAt", .datetime).notNull()
            table.column("updatedAt", .datetime).notNull()
                .check(sql: "updatedAt >= exportedAt")
            table.uniqueKey(["actionItemID", "provider", "issueURL"])
        }
        try database.create(
            index: "exportedIssueLink_on_meetingID",
            on: "exportedIssueLink",
            columns: ["meetingID"])
        try database.create(
            index: "exportedIssueLink_on_actionItemID",
            on: "exportedIssueLink",
            columns: ["actionItemID"])
        try database.create(
            index: "exportedIssueLink_on_commitmentID",
            on: "exportedIssueLink",
            columns: ["commitmentID"])
        try database.create(
            index: "exportedIssueLink_on_provider_updatedAt",
            on: "exportedIssueLink",
            columns: ["provider", "updatedAt"])
    }

    /// Expands `dataEgressEvent` CHECK constraints to admit explicit on-demand
    /// GitHub/Linear issue status checks while keeping all existing rows,
    /// columns, foreign key, and index intact.
    private static func admitIssueStatusCheckEgress(
        in database: Database
    ) throws {
        try database.create(table: "dataEgressEvent_v69") { table in
            table.primaryKey("id", .text)
            table.column("meetingID", .text).notNull()
                .references("meeting", onDelete: .cascade)
            table.column("operation", .text).notNull().check(
                sql: "operation IN ('companion-knowledge-answer', 'summary-generation', "
                    + "'publish-github-gist', 'create-github-issue', 'create-linear-issue', "
                    + "'check-github-issue-status', 'check-linear-issue-status')")
            table.column("destinationScope", .text).notNull().check(
                sql: "destinationScope IN ('local-device', 'remote')")
            table.column("destinationHost", .text).notNull().check(
                sql: "length(trim(destinationHost)) > 0")
            table.column("dataClassification", .text).notNull().check(
                sql: "dataClassification IN ('meeting-question-only', "
                    + "'meeting-summary-material', 'meeting-export-document', "
                    + "'meeting-action-item', 'exported-issue-reference')")
            table.column("consentSource", .text).notNull().check(
                sql: "consentSource IN ('companion-byok-settings', "
                    + "'explicit-companion-client', 'summary-engine-settings', "
                    + "'explicit-summary-provider', 'explicit-gist-publish', "
                    + "'explicit-github-issue-publish', 'explicit-linear-issue-publish', "
                    + "'explicit-issue-status-check')")
            table.column("providerID", .text).notNull().check(
                sql: "length(trim(providerID)) > 0")
            table.column("modelID", .text)
            table.column("attemptedAt", .datetime).notNull()
        }
        try database.execute(sql: """
            INSERT INTO dataEgressEvent_v69 (
                rowid, id, meetingID, operation, destinationScope, destinationHost,
                dataClassification, consentSource, providerID, modelID, attemptedAt)
            SELECT rowid, id, meetingID, operation, destinationScope, destinationHost,
                dataClassification, consentSource, providerID, modelID, attemptedAt
            FROM dataEgressEvent
            """)
        try database.drop(table: "dataEgressEvent")
        try database.execute(
            sql: "ALTER TABLE dataEgressEvent_v69 RENAME TO dataEgressEvent")
        try database.create(
            index: "dataEgressEvent_on_meetingID_attemptedAt",
            on: "dataEgressEvent",
            columns: ["meetingID", "attemptedAt"])
    }
}
