import Foundation
import GRDB
import PortavozCore

extension MeetingStore: DataEgressEventRecorder {
    /// Persists the content-free attempt before the gateway can hand meeting
    /// material to URLSession. Missing or unknown meetings fail closed.
    public func recordDataEgressEvent(_ event: DataEgressEvent) async throws {
        // 1.x dictation polish receipts stay readable; nothing may add one.
        guard event.operation != .dictationPolish else {
            throw StorageError.invalidDataEgressEvent("dictation polish is retired")
        }
        try await database.write { db in
            try Self.validateDataEgressEvent(event)
            guard let meetingID = event.meetingID else {
                try Self.insertGlobalDataEgressEvent(event, in: db)
                return
            }
            guard try MeetingRecord.exists(
                db, key: meetingID.rawValue.uuidString)
            else { throw StorageError.meetingNotFound(meetingID) }
            try DataEgressEventRecord(event, meetingID: meetingID).insert(db)
        }
    }

    /// Cross-library receipts are intentionally separate from per-meeting
    /// receipts: one multi-meeting Ask must not make the first citation look
    /// like the sole material sent to the selected local engine.
    public func globalDataEgressEvents() async throws -> [DataEgressEvent] {
        try await database.read { database in
            let events = try GlobalDataEgressEventRecord
                .order(Column("attemptedAt"), Column("rowid"))
                .fetchAll(database)
                .map { try $0.event }
            for event in events {
                try Self.validateDataEgressEvent(event)
                _ = try Self.globalModelID(for: event)
            }
            return events
        }
    }

    public func dataEgressEvents(
        for meetingID: MeetingID
    ) async throws -> [DataEgressEvent] {
        try await database.read { db in
            try Self.fetchDataEgressEvents(for: meetingID, in: db)
        }
    }

    public func privacyReceipt(
        for meetingID: MeetingID
    ) async throws -> PrivacyReceipt? {
        try await database.read { db in
            try Self.fetchPrivacyReceipt(for: meetingID, in: db)
        }
    }

    static func fetchPrivacyReceipt(
        for meetingID: MeetingID,
        in db: Database
    ) throws -> PrivacyReceipt? {
        guard let meeting = try MeetingRecord
            .filter(Column("id") == meetingID.rawValue.uuidString)
            .filter(Column("deletedAt") == nil)
            .fetchOne(db)
        else { return nil }
        guard let trackingStartedAt = try Date.fetchOne(
            db,
            sql: "SELECT trackingStartedAt FROM privacyReceiptCoverage "
                + "WHERE id = 'meeting-content-egress'")
        else {
            throw StorageError.invalidDataEgressEvent(
                "privacy receipt coverage boundary is missing")
        }
        let storedSince = try Date.fetchOne(
            db, sql: "SELECT contentStoredSince FROM meeting WHERE id = ?",
            arguments: [meetingID.rawValue.uuidString])
        let runs = try GenerationRunRecord
            .filter(Column("meetingID") == meetingID.rawValue.uuidString)
            .order(Column("startedAt"), Column("rowid"))
            .fetchAll(db)
            .map { try $0.run }
        let syncStanding = try fetchSyncStanding(for: meetingID, in: db)
        return PrivacyReceipt(
            meetingID: meetingID,
            meetingStoredAt: storedSince ?? meeting.createdAt,
            trackingStartedAt: trackingStartedAt,
            generationRuns: runs,
            egressEvents: try fetchDataEgressEvents(for: meetingID, in: db),
            syncDisclosure: syncStanding.disclosure,
            syncEncryption: syncStanding.encryption)
    }

    /// The journal is the meeting database's own content-free record of sync
    /// standing: an acknowledged generation means the private cloud database
    /// confirmed storing this meeting's text at least once. Disabling sync
    /// keeps journal rows intact on purpose — an acknowledged upload happened,
    /// and the receipt keeps saying so.
    static func fetchSyncDisclosure(
        for meetingID: MeetingID,
        in db: Database
    ) throws -> PrivacyReceiptSyncDisclosure {
        try fetchSyncStanding(for: meetingID, in: db).disclosure
    }

    static func fetchSyncStanding(
        for meetingID: MeetingID,
        in db: Database
    ) throws -> (disclosure: PrivacyReceiptSyncDisclosure, encryption: MeetingSyncRecordEncryption) {
        guard let row = try Row.fetchOne(
            db,
            sql: """
                SELECT acknowledgedGeneration, acknowledgedEncryption
                  FROM meetingSyncState
                 WHERE meetingID = ?
                """,
            arguments: [meetingID.rawValue.uuidString])
        else { return (.noCloudCopyRecorded, .unknown) }
        let acknowledged: Int = row["acknowledgedGeneration"]
        let disclosure = syncDisclosure(acknowledgedGeneration: acknowledged)
        guard disclosure == .acknowledgedByPrivateCloud else {
            return (disclosure, .unknown)
        }
        let rawEncryption: String = row["acknowledgedEncryption"]
        return (disclosure, MeetingSyncRecordEncryption(rawValue: rawEncryption) ?? .unknown)
    }

    static func syncDisclosure(acknowledgedGeneration: Int) -> PrivacyReceiptSyncDisclosure {
        acknowledgedGeneration > 0
            ? .acknowledgedByPrivateCloud
            : .noCloudCopyRecorded
    }

    private static func fetchDataEgressEvents(
        for meetingID: MeetingID,
        in db: Database
    ) throws -> [DataEgressEvent] {
        try DataEgressEventRecord
            .filter(Column("meetingID") == meetingID.rawValue.uuidString)
            .order(Column("attemptedAt"), Column("rowid"))
            .fetchAll(db)
            .map { try $0.event }
    }

    private static func validateDataEgressEvent(_ event: DataEgressEvent) throws {
        let required = [event.destinationHost, event.providerID]
        guard required.allSatisfy({
            !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }), event.attemptedAt.timeIntervalSinceReferenceDate.isFinite else {
            throw StorageError.invalidDataEgressEvent(
                "destination, provider, or attempt time is invalid")
        }
        guard event.destinationHost.caseInsensitiveCompare(event.providerID) == .orderedSame else {
            throw StorageError.invalidDataEgressEvent(
                "provider identity does not match the destination host")
        }
        guard event.destinationScope == DataEgressDestination.scope(
            forHost: event.destinationHost)
        else {
            throw StorageError.invalidDataEgressEvent(
                "destination scope does not match the destination host")
        }
    }

    private static func insertGlobalDataEgressEvent(
        _ event: DataEgressEvent,
        in database: Database
    ) throws {
        try GlobalDataEgressEventRecord(
            event,
            modelID: globalModelID(for: event)
        ).insert(database)
    }

    private static func globalModelID(
        for event: DataEgressEvent
    ) throws -> String? {
        let modelID: String?
        switch event.operation {
        case .askAnswerGeneration:
            guard event.destinationScope == .localDevice,
                  event.dataClassification == .meetingAnswerMaterial
                    || event.dataClassification == .publicWebAnswerMaterial,
                  event.consentSource == .summaryEngineSettings,
                  let value = event.modelID?.trimmingCharacters(
                      in: .whitespacesAndNewlines),
                  !value.isEmpty
            else {
                throw StorageError.invalidDataEgressEvent(
                    "global receipts require bounded local Ask metadata")
            }
            modelID = value
        case .dictationPolish:
            guard event.destinationScope == .localDevice,
                  event.dataClassification == .dictationText,
                  event.consentSource == .dictationPolishMode,
                  let value = event.modelID?.trimmingCharacters(
                      in: .whitespacesAndNewlines),
                  !value.isEmpty
            else {
                throw StorageError.invalidDataEgressEvent(
                    "global receipts require bounded local dictation metadata")
            }
            modelID = value
        case .webSourceRetrieval:
            guard event.dataClassification == .publicWebSourceRequest,
                  event.consentSource == .explicitWebAsk,
                  event.modelID == nil
            else {
                throw StorageError.invalidDataEgressEvent(
                    "web receipts require explicit content-free metadata")
            }
            modelID = nil
        case .companionKnowledgeAnswer,
             .summaryGeneration,
             .publishGitHubGist,
             .createGitHubIssue,
             .createLinearIssue,
             .checkGitHubIssueStatus,
             .checkLinearIssueStatus:
            throw StorageError.invalidDataEgressEvent(
                "global receipts reject meeting-owned operations")
        }
        return modelID
    }
}
