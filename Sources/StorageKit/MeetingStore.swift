import Foundation
import GRDB
import PortavozCore
import SQLite3

public enum StorageError: Error, LocalizedError {
    /// D4: the database never stores invalid paths or escapes the audio root.
    case absolutePathRejected(String)
    case meetingNotFound(MeetingID)
    case invalidImportedMeeting(String)
    case invalidRefinedMeeting(String)
    case invalidTrimCutoff(TimeInterval)
    case audioTrimUnavailable(MeetingID)
    case meetingMergeUnavailable(String)
    case meetingMergeOverlap
    case meetingMergeSynced
    case meetingMergeAudioElsewhere
    case meetingMergeCaptureUnfinished
    case meetingMergeTranscriptUnfinished
    case meetingMergeTranscriptWithoutAudio
    case staleMergeRevision(meetingID: MeetingID, expected: Int, actual: Int)
    case invalidSemanticEmbedding(String)
    case invalidDerivedMaintenanceJob(String)
    case invalidTranscriptCorrection(String)
    case invalidCommitment(String)
    case invalidMeetingQuestion(String)
    case invalidDecisionCommitmentBlocker(String)
    case invalidSkillOffer(String)
    case invalidStandingSkillRule(String)
    case invalidStandingSkillExecution(String)
    case missingLegacyDictationPolicy
    case legacyDictationHorizonUnavailable
    case staleRefineDraft(meetingID: MeetingID, expected: Int, actual: Int)
    case invalidRecordingReservation(String)
    case invalidAudioAsset(String)
    case invalidProcessingJob(String)
    case invalidGenerationRun(String)
    case invalidDataEgressEvent(String)
    case invalidSyncState(String)
    case invalidPersonLink(String)
    case invalidTopicContinuity(String)
    case invalidDecisionContinuity(String)
    case invalidSummaryClaim(String)
    case processingJobNotFound(ProcessingJobID)
    case processingJobLeaseLost(ProcessingJobID)
    case processingJobInputChanged(ProcessingJobID)
    /// A summary job's speakers were renamed while it ran.
    case summarySpeakersChanged(ProcessingJobID)
    case derivedMaintenanceJobNotFound(DerivedMaintenanceJobID)
    case derivedMaintenanceJobLeaseLost(DerivedMaintenanceJobID)
    /// Persisted identity is immutable. Corrupt rows must fail loudly rather
    /// than being assigned a fresh UUID and silently becoming another entity.
    case invalidPersistedUUID(table: String, column: String, value: String)
    case invalidPersistedValue(table: String, column: String, value: String)

    public var errorDescription: String? {
        switch self {
        case .absolutePathRejected(let path):
            return "audio paths must be relative to the audio root, got: \(path)"
        case .meetingNotFound(let id):
            return "no such meeting: \(id.rawValue.uuidString)"
        case .invalidImportedMeeting(let reason):
            return "invalid imported meeting: \(reason)"
        case .invalidRefinedMeeting(let reason):
            return "invalid refined meeting: \(reason)"
        case .invalidTrimCutoff(let cutoff):
            return "invalid audio trim point: \(cutoff)"
        case .audioTrimUnavailable:
            return "audio can only be trimmed when the meeting is ready and has no active processing jobs"
        case .meetingMergeUnavailable(let reason):
            return "meetings cannot be merged: \(reason)"
        case .meetingMergeOverlap:
            return "meetings cannot be merged: they overlap in time"
        case .meetingMergeSynced:
            return "meetings cannot be merged: one of them is or may be synced"
        case .meetingMergeAudioElsewhere:
            return "meetings cannot be merged: this Mac never had the audio of one of them"
        case .meetingMergeCaptureUnfinished:
            return "meetings cannot be merged: an interrupted recording is not recovered yet"
        case .meetingMergeTranscriptUnfinished:
            return "meetings cannot be merged: the transcript or voices of one of them are not finished"
        case .meetingMergeTranscriptWithoutAudio:
            return "meetings cannot be merged: one has a transcript without audio and the other has audio"
        case .staleMergeRevision(let meetingID, let expected, let actual):
            return "merge for \(meetingID.rawValue.uuidString) expected transcript revision "
                + "\(expected), current revision is \(actual)"
        case .invalidSemanticEmbedding(let reason):
            return "invalid semantic embedding publication: \(reason)"
        case .invalidDerivedMaintenanceJob(let reason):
            return "invalid derived maintenance job: \(reason)"
        case .invalidTranscriptCorrection(let reason):
            return "invalid transcript correction: \(reason)"
        case .invalidCommitment(let reason):
            return "invalid commitment continuity: \(reason)"
        case .invalidMeetingQuestion(let reason):
            return "invalid meeting question continuity: \(reason)"
        case .invalidDecisionCommitmentBlocker(let reason):
            return "invalid decision-to-commitment blocker continuity: \(reason)"
        case .invalidSkillOffer(let reason):
            return "invalid Skill offer authority: \(reason)"
        case .invalidStandingSkillRule(let reason):
            return "invalid standing Skill rule: \(reason)"
        case .invalidStandingSkillExecution(let reason):
            return "invalid standing Skill execution: \(reason)"
        case .missingLegacyDictationPolicy:
            return "the legacy dictation history policy row is missing"
        case .legacyDictationHorizonUnavailable:
            return "the legacy dictation stats horizon could not be computed"
        case .staleRefineDraft(let meetingID, let expected, let actual):
            return "refine draft for \(meetingID.rawValue.uuidString) expected transcript revision "
                + "\(expected), current revision is \(actual)"
        case .invalidRecordingReservation(let reason):
            return "invalid recording reservation: \(reason)"
        case .invalidAudioAsset(let reason):
            return "invalid audio asset: \(reason)"
        case .invalidProcessingJob(let reason):
            return "invalid processing job: \(reason)"
        case .invalidGenerationRun(let reason):
            return "invalid generation run: \(reason)"
        case .invalidDataEgressEvent(let reason):
            return "invalid data egress event: \(reason)"
        case .invalidSyncState(let reason):
            return "invalid sync state: \(reason)"
        case .invalidPersonLink(let reason):
            return "invalid canonical person link: \(reason)"
        case .invalidTopicContinuity(let reason):
            return "invalid topic continuity: \(reason)"
        case .invalidDecisionContinuity(let reason):
            return "invalid decision continuity: \(reason)"
        case .invalidSummaryClaim(let reason):
            return "invalid summary claim: \(reason)"
        case .processingJobNotFound(let id):
            return "no such processing job: \(id.rawValue.uuidString)"
        case .processingJobLeaseLost(let id):
            return "processing job lease is no longer owned: \(id.rawValue.uuidString)"
        case .processingJobInputChanged(let id):
            return "processing job input changed before completion: \(id.rawValue.uuidString)"
        case .summarySpeakersChanged(let id):
            return "summary speakers were renamed before completion: \(id.rawValue.uuidString)"
        case .derivedMaintenanceJobNotFound(let id):
            return "no such derived maintenance job: \(id.rawValue.uuidString)"
        case .derivedMaintenanceJobLeaseLost(let id):
            return "derived maintenance lease is no longer owned: \(id.rawValue.uuidString)"
        case .invalidPersistedUUID(let table, let column, let value):
            return "invalid persisted UUID in \(table).\(column): \(value)"
        case .invalidPersistedValue(let table, let column, let value):
            return "invalid persisted value in \(table).\(column): \(value)"
        }
    }
}

/// Everything persisted about one meeting.
public struct MeetingDetail: Sendable {
    public let meeting: Meeting
    public let speakers: [Speaker]
    public let segments: [TranscriptSegment]
    public let summaries: [SummaryInfo]

    public init(
        meeting: Meeting,
        speakers: [Speaker],
        segments: [TranscriptSegment],
        summaries: [SummaryInfo]
    ) {
        self.meeting = meeting
        self.speakers = speakers
        self.segments = segments
        self.summaries = summaries
    }
}

/// Snapshot metadata (the markdown itself loads via `summary(...)`).
public struct SummaryInfo: Sendable {
    public let recipeID: String
    public let language: String
    public let version: Int
    public let createdAt: Date
}

/// One authoritative transcript search projection.
///
/// Lexical and identity-only projections leave `semanticSimilarity` absent.
/// Exact semantic search supplies its profile-local cosine value so research
/// observers can measure retrieval without making Storage the admission-policy
/// owner.
public struct SearchHit: Sendable {
    public let meetingID: MeetingID
    public let meetingTitle: String
    /// Stable identity of the visible retrieval unit. Accepted and replacement
    /// rows use the accepted segment UUID; split parts use their part UUID and
    /// merges use their correction UUID.
    public let resultID: UUID
    /// Ordered immutable accepted evidence from which this result was composed.
    public let sourceSegmentIDs: [UUID]
    /// Compatibility name for consumers whose retrieval unit predates
    /// cardinality-changing transcript corrections.
    public var segmentID: UUID { resultID }
    /// Complete segment content for retrieval; UI surfaces should prefer the
    /// highlighted, bounded `snippet` below.
    public let text: String
    /// Matched terms wrapped in [brackets] by FTS5.
    public let snippet: String
    public let startTime: TimeInterval
    /// Revision of the meeting transcript that produced this evidence.
    public let transcriptRevision: Int
    /// Profile-local cosine evidence produced by exact semantic search only.
    /// It is not a product relevance threshold and must not be compared across
    /// embedding profiles.
    public let semanticSimilarity: Float?

    init(
        meetingID: MeetingID,
        meetingTitle: String,
        segmentID: UUID,
        text: String,
        snippet: String,
        startTime: TimeInterval,
        transcriptRevision: Int,
        semanticSimilarity: Float? = nil
    ) {
        self.meetingID = meetingID
        self.meetingTitle = meetingTitle
        self.resultID = segmentID
        sourceSegmentIDs = [segmentID]
        self.text = text
        self.snippet = snippet
        self.startTime = startTime
        self.transcriptRevision = transcriptRevision
        self.semanticSimilarity = semanticSimilarity
    }

    init(
        meetingID: MeetingID,
        meetingTitle: String,
        resultID: UUID,
        sourceSegmentIDs: [UUID],
        text: String,
        snippet: String,
        startTime: TimeInterval,
        transcriptRevision: Int,
        semanticSimilarity: Float? = nil
    ) {
        self.meetingID = meetingID
        self.meetingTitle = meetingTitle
        self.resultID = resultID
        self.sourceSegmentIDs = sourceSegmentIDs
        self.text = text
        self.snippet = snippet
        self.startTime = startTime
        self.transcriptRevision = transcriptRevision
        self.semanticSimilarity = semanticSimilarity
    }
}

/// The SQLite-backed store (GRDB + FTS5, D4 contract in `StorageSchema`).
/// All writes stamp `updatedAt`; user-visible deletion is a tombstone. D37's
/// empty pre-capture reservation is the sole guarded rollback exception.
///
/// The CRUD surface is split across `MeetingStore+Summaries.swift`,
/// `MeetingStore+Search.swift`, and other extensions — this core file keeps
/// the meeting/speaker/segment and context-item paths.
public final class MeetingStore: Sendable {
    public enum OpenMode: Equatable, Sendable {
        case readWrite(backupBeforeMigration: Bool = true, maxPreMigrationBackups: Int = 5)
        case readOnly
    }

    static let defaultBusyTimeout: TimeInterval = 5

    /// Internal (not `private`) so the extension files above can reach it;
    /// still never exposed publicly.
    let database: any DatabaseWriter
    let isReadOnly: Bool
    let busyTimeoutMilliseconds: Int
    let semanticVectorCache: SemanticVectorPackCache

    /// The platform Application Support container under `Portavoz/portavoz.sqlite`.
    public static var defaultDatabaseURL: URL {
        URL.applicationSupportDirectory
            .appendingPathComponent("Portavoz/portavoz.sqlite")
    }

    public convenience init(
        databaseURL: URL,
        mode: OpenMode = .readWrite()
    ) throws {
        try self.init(
            databaseURL: databaseURL,
            ownsParentDirectory: Self.isDefaultDatabase(databaseURL),
            mode: mode,
            migrator: StorageSchema.migrator(),
            busyTimeout: Self.defaultBusyTimeout)
    }

    /// Opens and migrates a file-backed store off the caller's actor.
    public static func open(databaseURL: URL) async throws -> MeetingStore {
        try await Task.detached(priority: .userInitiated) {
            try MeetingStore(databaseURL: databaseURL)
        }.value
    }

    /// `ownsParentDirectory` also tightens a folder that already exists; a
    /// caller-chosen database path never changes its folder's mode.
    init(
        databaseURL: URL,
        ownsParentDirectory: Bool,
        mode: OpenMode = .readWrite(),
        migrator: DatabaseMigrator = StorageSchema.migrator(),
        busyTimeout: TimeInterval = MeetingStore.defaultBusyTimeout,
        availableSpaceProvider: ((URL) -> UInt64?)? = nil
    ) throws {
        let manager = FileManager.default
        let canonicalURL = Self.canonicalDatabaseURL(for: databaseURL)
        let existingSize = (try? manager.attributesOfItem(atPath: canonicalURL.path)[.size] as? NSNumber)?
            .uint64Value ?? 0
        let walSize = (try? manager.attributesOfItem(atPath: canonicalURL.path + "-wal")[.size] as? NSNumber)?
            .uint64Value ?? 0
        let hasExistingDatabase = manager.fileExists(atPath: canonicalURL.path)
            && (existingSize > 0 || walSize > 0)

        var createdBackup = false
        if hasExistingDatabase {
            createdBackup = try Self.guardExistingDatabaseSchema(
                at: databaseURL,
                mode: mode,
                migrator: migrator,
                busyTimeout: busyTimeout,
                availableSpaceProvider: availableSpaceProvider)
        } else if mode == .readOnly {
            throw MeetingStoreOpenError.databaseNotFound
        }

        if case .readWrite = mode {
            let parent = databaseURL.deletingLastPathComponent()
            try manager.createDirectory(
                at: parent,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700])
            if ownsParentDirectory {
                try? manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: parent.path)
            }
        }

        let isReadOnly = mode == .readOnly
        self.isReadOnly = isReadOnly
        self.busyTimeoutMilliseconds = max(0, Int((busyTimeout * 1_000).rounded()))
        self.semanticVectorCache = SemanticVectorPackCache()
        defer {
            if !isReadOnly {
                Self.restrictDatabaseFilePermissions(at: databaseURL)
            }
        }
        let pool = try Self.openDatabasePool(
            at: databaseURL,
            busyTimeout: busyTimeout,
            isReadOnly: isReadOnly)
        self.database = pool
        if case .readWrite(_, let maxPreMigrationBackups) = mode {
            Self.restrictDatabaseFilePermissions(at: databaseURL)
            // Re-check inside a write barrier to close any TOCTOU gap with a newer app.
            let superseded = try pool.barrierWriteWithoutTransaction { db in
                try migrator.hasBeenSuperseded(db)
            }
            if superseded {
                throw MeetingStoreOpenError.schemaNewerThanApp
            }
            try migrator.migrate(pool)
            if createdBackup {
                Self.prunePreMigrationBackups(for: databaseURL, keeping: maxPreMigrationBackups)
            }
        }
    }

    static func restrictDatabaseFilePermissions(at databaseURL: URL) {
        let fileManager = FileManager.default
        let canonicalPath = Self.canonicalDatabaseURL(for: databaseURL).path
        let paths = [
            canonicalPath,
            canonicalPath + "-wal",
            canonicalPath + "-shm",
            canonicalPath + "-journal"
        ]
        for path in paths where fileManager.fileExists(atPath: path) {
            try? fileManager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path)
        }
    }

    /// Ephemeral store for tests and previews. Clones a single process-wide
    /// pre-migrated SQLite template via `sqlite3_backup` so tests avoid
    /// replaying every schema migration per instance.
    public static func inMemory() throws -> MeetingStore {
        let queue = try DatabaseQueue(
            configuration: Self.databaseConfiguration(busyTimeout: Self.defaultBusyTimeout))
        try MeetingStoreInMemoryTemplate.shared.clone(into: queue)
        try queue.write { db in
            try db.execute(
                sql: "UPDATE privacyReceiptCoverage SET trackingStartedAt = ? WHERE id = ?",
                arguments: [Date(), "meeting-content-egress"])
        }
        return MeetingStore(preMigratedDatabase: queue)
    }

    private init(preMigratedDatabase: any DatabaseWriter) {
        self.database = preMigratedDatabase
        self.isReadOnly = false
        self.busyTimeoutMilliseconds = max(0, Int((Self.defaultBusyTimeout * 1_000).rounded()))
        self.semanticVectorCache = SemanticVectorPackCache()
    }

    /// Releases the transient packed semantic vector cache without touching SQLite rows.
    public func releaseSemanticSearchCache() {
        semanticVectorCache.clear()
    }

    /// One lazily migrated empty in-memory database per process, copied into
    /// each `MeetingStore.inMemory()` via SQLite's online backup API.
    private final class MeetingStoreInMemoryTemplate: @unchecked Sendable {
        static let shared = MeetingStoreInMemoryTemplate()

        private let lock = NSLock()
        private var template: DatabaseQueue?

        func clone(into destination: DatabaseQueue) throws {
            let source = try lock.withLock { () -> DatabaseQueue in
                if let existing = template { return existing }
                let fresh = try DatabaseQueue(
                    configuration: MeetingStore.databaseConfiguration(
                        busyTimeout: MeetingStore.defaultBusyTimeout))
                try StorageSchema.migrator().migrate(fresh)
                template = fresh
                return fresh
            }
            try source.backup(to: destination)
        }
    }

    // MARK: - Meetings

    /// Insert-or-update; `createdAt` survives updates, `updatedAt` bumps.
    public func save(_ meeting: Meeting) async throws {
        if let path = meeting.audioDirectory { try StoredAudioPath.validate(path) }
        try await database.write { db in
            let now = Date()
            let existing = try MeetingRecord.fetchOne(
                db, key: meeting.id.rawValue.uuidString)
            var record = try MeetingRecord(
                meeting, createdAt: existing?.createdAt ?? now, updatedAt: now,
                deletedAt: existing?.deletedAt)
            if let existing {
                record.excludeFromSystemIndex = existing.excludeFromSystemIndex
            }
            try record.save(db)
        }
    }

    /// Writes the title alone: the caller's copy may predate a merge or a
    /// re-transcription, and saving it whole would undo them.
    public func renameMeeting(_ meetingID: MeetingID, title: String) async throws {
        try await database.write { db in
            try db.execute(
                sql: "UPDATE meeting SET title = ?, updatedAt = ? WHERE id = ? AND deletedAt IS NULL",
                arguments: [title, Date(), meetingID.rawValue.uuidString])
            guard db.changesCount > 0 else { throw StorageError.meetingNotFound(meetingID) }
        }
    }

    public func save(_ speakers: [Speaker]) async throws {
        try await database.write { db in
            let now = Date()
            for speaker in speakers {
                let existing = try SpeakerRecord.fetchOne(
                    db, key: speaker.id.rawValue.uuidString)
                var record = SpeakerRecord(
                    speaker, createdAt: existing?.createdAt ?? now, updatedAt: now)
                record.deletedAt = existing?.deletedAt
                try record.save(db)
            }
        }
    }

    public func save(_ segments: [TranscriptSegment]) async throws {
        try await database.write { db in
            let now = Date()
            for segment in segments {
                let existing = try SegmentRecord.fetchOne(db, key: segment.id.uuidString)
                var record = SegmentRecord(
                    segment, createdAt: existing?.createdAt ?? now, updatedAt: now)
                record.deletedAt = existing?.deletedAt
                record.generationRunID = existing?.generationRunID
                // Text unchanged → the stored embedding stays valid.
                if existing?.text == segment.text {
                    record.embedding = existing?.embedding
                    record.embeddingFingerprint = existing?.embeddingFingerprint
                }
                try record.save(db)
                try Self.syncSegmentWordsOnDirectSave(
                    segment, saved: record, existing: existing, in: db)
            }
        }
    }

    public func meetings(includeDeleted: Bool = false) async throws -> [Meeting] {
        try await database.read { db in
            try Self.fetchMeetings(in: db, includeDeleted: includeDeleted)
        }
    }

    /// Bounded newest-first live roots for command and protocol interfaces.
    public func meetings(limit: Int) async throws -> [Meeting] {
        guard limit > 0 else { return [] }
        return try await database.read { db in
            try MeetingRecord
                .filter(Column("deletedAt") == nil)
                .order(Column("startedAt").desc)
                .limit(limit)
                .fetchAll(db)
                .map { try $0.meeting }
        }
    }

    /// Live meetings that started inside one half-open range. Used by the
    /// daily title sequence, which needs the count and never the rows.
    public func liveMeetingCount(startedIn range: Range<Date>) async throws -> Int {
        try await database.read { db in
            try MeetingRecord
                .filter(Column("deletedAt") == nil)
                .filter(Column("startedAt") >= range.lowerBound)
                .filter(Column("startedAt") < range.upperBound)
                .fetchCount(db)
        }
    }

    /// Content-free aggregate used by launch eligibility and local receipts.
    /// Avoids materializing an entire library when only its cardinality matters.
    public func liveMeetingCount() async throws -> Int {
        try await database.read { db in
            try MeetingRecord
                .filter(Column("deletedAt") == nil)
                .fetchCount(db)
        }
    }

    static func fetchMeetings(
        in database: Database,
        includeDeleted: Bool = false
    ) throws -> [Meeting] {
        var request = MeetingRecord.order(Column("startedAt").desc)
        if !includeDeleted {
            request = request.filter(Column("deletedAt") == nil)
        }
        return try request.fetchAll(database).map { try $0.meeting }
    }

    public func detail(_ id: MeetingID) async throws -> MeetingDetail? {
        try await database.read { try Self.fetchDetail(id, in: $0) }
    }

    static func fetchDetail(_ id: MeetingID, in db: Database) throws -> MeetingDetail? {
        guard let core = try fetchMeetingReviewCore(id, in: db) else { return nil }
        let summaries = try SummaryRecord
            .filter(Column("meetingID") == id.rawValue.uuidString)
            .filter(Column("deletedAt") == nil)
            .order(
                Column("createdAt").desc, Column("version").desc,
                Column("recipeID").asc, Column("id").asc)
            .fetchAll(db)
            .map {
                SummaryInfo(
                    recipeID: $0.recipeID, language: $0.language,
                    version: $0.version, createdAt: $0.createdAt)
            }
        return MeetingDetail(
            meeting: core.meeting, speakers: core.speakers,
            segments: core.segments, summaries: summaries)
    }

    /// Atomically retires a meeting's current transcript (tombstones, D4)
    /// and installs a new cast of segments + speakers; summaries stay intact.
    public func replaceCast(
        for id: MeetingID,
        speakers: [Speaker],
        segments: [TranscriptSegment]
    ) async throws {
        let key = id.rawValue.uuidString
        try await database.write { db in
            guard try MeetingRecord.exists(db, key: key) else { throw StorageError.meetingNotFound(id) }
            let now = Date()
            try db.execute(
                sql: "UPDATE segment SET deletedAt = ?, updatedAt = ? WHERE meetingID = ? AND deletedAt IS NULL",
                arguments: [now, now, key])
            try db.execute(
                sql: "UPDATE speaker SET deletedAt = ?, updatedAt = ? WHERE meetingID = ? AND deletedAt IS NULL",
                arguments: [now, now, key])
            for speaker in speakers {
                try SpeakerRecord(speaker, createdAt: now, updatedAt: now).save(db)
            }
            for segment in segments {
                try SegmentRecord(segment, createdAt: now, updatedAt: now).save(db)
                try Self.syncSegmentWords(segment, in: db)
            }
            try Self.deleteTombstonedSegmentWords(meetingKey: key, in: db)
        }
    }

    /// Tombstone, never a hard delete (sync needs to see it, D4).
    public func delete(_ id: MeetingID) async throws {
        try await database.write { db in
            try db.execute(
                sql: "UPDATE meeting SET deletedAt = ?, updatedAt = ? WHERE id = ?",
                arguments: [Date(), Date(), id.rawValue.uuidString])
        }
    }

    // MARK: - Trash (soft-deleted meetings)

    /// A soft-deleted meeting and when it was deleted — the "Recently
    /// deleted" list. Tombstones already exist for sync (D4); this just
    /// surfaces them.
    public struct DeletedMeeting: Sendable, Identifiable {
        public let meeting: Meeting
        public let deletedAt: Date
        public var id: MeetingID { meeting.id }
    }

    public func deletedMeetings() async throws -> [DeletedMeeting] {
        try await database.read { db in
            try Self.fetchDeletedMeetings(in: db)
        }
    }

    /// Fresh, single-row authority before destructive filesystem work. A stale
    /// trash-row snapshot must not authorize deleting a restored meeting.
    public func deletedMeeting(_ id: MeetingID) async throws -> DeletedMeeting? {
        try await database.read { db in
            guard let record = try MeetingRecord.fetchOne(db, key: id.rawValue.uuidString),
                  let deletedAt = record.deletedAt else { return nil }
            return DeletedMeeting(meeting: try record.meeting, deletedAt: deletedAt)
        }
    }

    static func fetchDeletedMeetings(in database: Database) throws -> [DeletedMeeting] {
        try MeetingRecord
            .filter(Column("deletedAt") != nil)
            .order(Column("deletedAt").desc)
            .fetchAll(database)
            .compactMap { record in
                guard let deletedAt = record.deletedAt else { return nil }
                return DeletedMeeting(meeting: try record.meeting, deletedAt: deletedAt)
            }
    }

    /// Undeletes: clearing the meeting's tombstone brings everything back —
    /// children were never tombstoned (queries filter through the meeting).
    public func restore(_ id: MeetingID) async throws {
        try await database.write { db in
            try db.execute(
                sql: "UPDATE meeting SET deletedAt = NULL, updatedAt = ? WHERE id = ?",
                arguments: [Date(), id.rawValue.uuidString])
        }
    }

    /// Permanently removes a SOFT-DELETED meeting and all its rows (the
    /// FTS index cleans itself via GRDB's synchronize triggers). Refuses
    /// live meetings — purging must always go through the trash. Deleting
    /// the audio folder on disk is the caller's job (paths are app-side).
    public func purge(_ id: MeetingID) async throws {
        let key = id.rawValue.uuidString
        try await database.write { db in
            guard
                let record = try MeetingRecord.fetchOne(db, key: key),
                record.deletedAt != nil
            else { return }
            // `transcriptCorrection.supersedesCorrectionID` is a self-reference
            // with RESTRICT, which SQLite checks per row. Editing one line twice
            // builds such a chain, and the meeting cascade would then delete the
            // superseded parent before its successor within the same statement.
            // Deferring to commit lets the whole cascade unwind first; the
            // constraint is still enforced, just once the statement is done.
            try db.execute(sql: "PRAGMA defer_foreign_keys = ON")
            try Self.suppressEntitiesOfExcludedMeeting(key, in: db)
            let tables = ["actionItem", "summary", "contextItem", "companionCard", "segment", "speaker"]
            for table in tables {
                try db.execute(
                    sql: "DELETE FROM \(table) WHERE meetingID = ?", arguments: [key])
            }
            // No foreign key reaches this table, and an import keeps its vocabulary there.
            try db.execute(sql: "DELETE FROM outboxEvent WHERE aggregateID = ?", arguments: [key])
            try db.execute(sql: "DELETE FROM meeting WHERE id = ?", arguments: [key])
        }
    }

    // MARK: - Context items (D28: the user's notes = intent)

    public func save(_ items: [ContextItem]) async throws {
        try await database.write { db in
            let now = Date()
            for item in items {
                let existing = try ContextItemRecord.fetchOne(db, key: item.id.uuidString)
                var record = ContextItemRecord(
                    item, createdAt: existing?.createdAt ?? now, updatedAt: now)
                record.deletedAt = existing?.deletedAt
                try record.save(db)
            }
        }
    }

    public func contextItems(for id: MeetingID) async throws -> [ContextItem] {
        try await database.read { db in
            try ContextItemRecord
                .filter(Column("meetingID") == id.rawValue.uuidString)
                .filter(Column("deletedAt") == nil)
                .order(Column("timestamp"))
                .fetchAll(db)
                .map { try $0.item }
        }
    }

    public func deleteContextItem(_ id: UUID) async throws {
        try await database.write { db in
            try db.execute(
                sql: "UPDATE contextItem SET deletedAt = ?, updatedAt = ? WHERE id = ?",
                arguments: [Date(), Date(), id.uuidString])
        }
    }
}

extension MeetingStore {
    static func openDatabasePool(
        at databaseURL: URL,
        busyTimeout: TimeInterval,
        isReadOnly: Bool
    ) throws -> DatabasePool {
        do {
            return try DatabasePool(
                path: databaseURL.path,
                configuration: Self.databaseConfiguration(
                    busyTimeout: busyTimeout,
                    readonly: isReadOnly,
                    persistWAL: !isReadOnly))
        } catch let error as DatabaseError
            where isReadOnly
            && error.resultCode == .SQLITE_CANTOPEN
            && !Self.hasWALSidecars(at: databaseURL)
            && FileManager.default.isReadableFile(
                atPath: Self.canonicalDatabaseURL(for: databaseURL).path) {
            throw MeetingStoreOpenError.needsReopen
        }
    }

    static func databaseConfiguration(
        busyTimeout: TimeInterval,
        readonly: Bool = false,
        persistWAL: Bool = false
    ) -> Configuration {
        var configuration = Configuration()
        configuration.readonly = readonly
        configuration.busyMode = busyTimeout > 0 ? .timeout(busyTimeout) : .immediateError
        let busyMilliseconds = max(0, Int((busyTimeout * 1_000).rounded()))
        configuration.prepareDatabase { database in
            try database.execute(sql: "PRAGMA busy_timeout = \(busyMilliseconds)")
            // DatabasePool runs prepareDatabase on readers too; keep write-only
            // privacy and persistent-WAL settings on writer connections only.
            if !database.configuration.readonly {
                try database.execute(sql: "PRAGMA secure_delete = ON")
                if persistWAL {
                    var flag: CInt = 1
                    let code = withUnsafeMutablePointer(to: &flag) { pointer in
                        sqlite3_file_control(
                            database.sqliteConnection,
                            nil,
                            SQLITE_FCNTL_PERSIST_WAL,
                            pointer)
                    }
                    guard code == SQLITE_OK else {
                        throw DatabaseError(resultCode: ResultCode(rawValue: code))
                    }
                    try database.execute(sql: "PRAGMA journal_size_limit = 0")
                }
            }
        }
        return configuration
    }
}

enum StoredAudioPath {
    static func validate(_ path: String) throws {
        let components = path.split(separator: "/", omittingEmptySubsequences: false)
        guard !path.isEmpty, !path.hasPrefix("/"), !components.contains("..") else {
            throw StorageError.absolutePathRejected(path)
        }
    }
}
