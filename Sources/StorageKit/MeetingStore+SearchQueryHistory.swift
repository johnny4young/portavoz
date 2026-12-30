import Foundation
import GRDB
import PortavozCore

extension MeetingStore {
    public static let maximumStoredSearchQueries = SearchQueryNormalizer.defaultMaximumStoredEntries

    /// Reads the current local query-history state for one scope, ordered most-recent-first.
    public func searchQueryHistoryState(
        scope: SearchQueryScope,
        limit: Int = maximumStoredSearchQueries
    ) async throws -> SearchQueryHistoryState {
        let clampedLimit = Self.clampedSearchHistoryLimit(limit)
        return try await database.read { db in
            try Self.fetchSearchQueryHistoryState(in: db, scope: scope, limit: clampedLimit)
        }
    }

    /// Reads the current persistence toggle, generation fence, and total saved count.
    public func searchQueryHistorySettingsState() async throws -> SearchQueryHistorySettingsState {
        try await database.read { db in
            try Self.fetchSearchQueryHistorySettingsState(in: db)
        }
    }

    /// Observes local query-history changes for one search surface.
    public func observeSearchQueryHistory(
        scope: SearchQueryScope,
        limit: Int = maximumStoredSearchQueries
    ) -> AsyncThrowingStream<SearchQueryHistoryState, Error> {
        let clampedLimit = Self.clampedSearchHistoryLimit(limit)
        let observation = ValueObservation.tracking(
            regions: [
                Table("searchQueryHistoryPolicy"),
                Table("searchQueryHistory")
            ],
            fetch: { db in
                try Self.fetchSearchQueryHistoryState(in: db, scope: scope, limit: clampedLimit)
            })
        return observedStream(observation)
    }

    /// Observes global search-history settings and saved count across scopes.
    public func observeSearchQueryHistorySettings()
        -> AsyncThrowingStream<SearchQueryHistorySettingsState, Error> {
        let observation = ValueObservation.tracking(
            regions: [
                Table("searchQueryHistoryPolicy"),
                Table("searchQueryHistory")
            ],
            fetch: { db in
                try Self.fetchSearchQueryHistorySettingsState(in: db)
            })
        return observedStream(observation)
    }

    /// Persists one normalized query for a scope, deduplicating case/diacritic variants,
    /// bumping recency, and enforcing the per-scope cap in one serialized SQLite write.
    @discardableResult
    public func recordSearchQuery(
        _ rawQuery: String,
        scope: SearchQueryScope,
        at timestamp: Date = Date(),
        maxEntries: Int = maximumStoredSearchQueries,
        expectedGeneration: Int? = nil
    ) async throws -> SearchQueryHistoryRecordOutcome {
        guard timestamp.timeIntervalSinceReferenceDate.isFinite else {
            throw StorageError.invalidPersistedValue(
                table: "searchQueryHistory",
                column: "lastSearchedAt",
                value: String(timestamp.timeIntervalSinceReferenceDate))
        }
        guard let displayQuery = SearchQueryNormalizer.normalizeDisplay(rawQuery),
              let canonicalKey = SearchQueryNormalizer.canonicalKey(displayQuery)
        else {
            return .ignored
        }
        let clampedCap = max(1, min(maxEntries, Self.maximumStoredSearchQueries))
        try Task.checkCancellation()

        return try await database.write { db in
            let policy = try Self.fetchSearchHistoryPolicy(in: db)
            guard policy.isEnabled else { return .disabled }
            if let expectedGeneration, policy.generation != expectedGeneration {
                return .staleGeneration
            }

            let maxSequence = try Int.fetchOne(
                db,
                sql: "SELECT COALESCE(MAX(sequence), 0) FROM searchQueryHistory") ?? 0
            let nextSequence = maxSequence + 1

            try db.execute(
                sql: """
                    INSERT INTO searchQueryHistory (
                        id, scope, query, normalizedQuery, lastSearchedAt, sequence
                    ) VALUES (?, ?, ?, ?, ?, ?)
                    ON CONFLICT(scope, normalizedQuery) DO UPDATE SET
                        query = excluded.query,
                        lastSearchedAt = excluded.lastSearchedAt,
                        sequence = excluded.sequence
                    """,
                arguments: [
                    UUID().uuidString,
                    scope.rawValue,
                    displayQuery,
                    canonicalKey,
                    timestamp,
                    nextSequence
                ])

            try db.execute(
                sql: """
                    DELETE FROM searchQueryHistory
                    WHERE scope = ?
                      AND id NOT IN (
                          SELECT id FROM searchQueryHistory
                          WHERE scope = ?
                          ORDER BY sequence DESC
                          LIMIT ?
                      )
                    """,
                arguments: [scope.rawValue, scope.rawValue, clampedCap])

            return .recorded
        }
    }

    /// Removes one saved search query by identity.
    public func removeSearchQuery(id: UUID) async throws {
        let deleted = try await database.write { db in
            try Self.eraseSearchQueries(where: "id = ?", arguments: [id.uuidString], in: db)
        }
        if deleted {
            _ = await checkpointWALForErasureIfPossible()
        }
    }

    /// Clears saved search queries for one scope or all scopes and advances the policy generation
    /// in the same transaction so deferred writes from before the clear are fenced out.
    public func clearSearchQueryHistory(
        scope: SearchQueryScope? = nil,
        at timestamp: Date = Date()
    ) async throws -> SearchQueryHistorySettingsState {
        guard timestamp.timeIntervalSinceReferenceDate.isFinite else {
            throw StorageError.invalidPersistedValue(
                table: "searchQueryHistoryPolicy",
                column: "updatedAt",
                value: String(timestamp.timeIntervalSinceReferenceDate))
        }
        let (state, deleted) = try await database.write { db -> (SearchQueryHistorySettingsState, Bool) in
            let deletedRows = if let scope {
                try Self.eraseSearchQueries(where: "scope = ?", arguments: [scope.rawValue], in: db)
            } else {
                try Self.eraseSearchQueries(in: db)
            }
            try db.execute(
                sql: """
                    UPDATE searchQueryHistoryPolicy
                    SET generation = generation + 1,
                        updatedAt = MAX(updatedAt, ?)
                    WHERE id = 1
                    """,
                arguments: [timestamp])
            guard db.changesCount == 1 else {
                throw StorageError.invalidPersistedValue(
                    table: "searchQueryHistoryPolicy",
                    column: "id",
                    value: "missing singleton")
            }
            return (try Self.fetchSearchQueryHistorySettingsState(in: db), deletedRows)
        }
        if deleted {
            _ = await checkpointWALForErasureIfPossible()
        }
        return state
    }

    /// Enables or disables future query persistence and advances generation atomically.
    /// When `enabled == false` and `clearExisting == true`, also clears all saved rows
    /// in the same transaction and checkpoints the WAL afterwards.
    @discardableResult
    public func setSearchQueryPersistenceEnabled(
        _ enabled: Bool,
        clearExisting: Bool = false,
        at timestamp: Date = Date()
    ) async throws -> SearchQueryHistorySettingsState {
        guard timestamp.timeIntervalSinceReferenceDate.isFinite else {
            throw StorageError.invalidPersistedValue(
                table: "searchQueryHistoryPolicy",
                column: "updatedAt",
                value: String(timestamp.timeIntervalSinceReferenceDate))
        }
        let (state, deleted) = try await database.write { db -> (SearchQueryHistorySettingsState, Bool) in
            let deletedRows = try !enabled && clearExisting && Self.eraseSearchQueries(in: db)
            try db.execute(
                sql: """
                    UPDATE searchQueryHistoryPolicy
                    SET isEnabled = ?,
                        generation = generation + 1,
                        updatedAt = MAX(updatedAt, ?)
                    WHERE id = 1
                    """,
                arguments: [enabled, timestamp])
            guard db.changesCount == 1 else {
                throw StorageError.invalidPersistedValue(
                    table: "searchQueryHistoryPolicy",
                    column: "id",
                    value: "missing singleton")
            }
            return (try Self.fetchSearchQueryHistorySettingsState(in: db), deletedRows)
        }
        if deleted {
            _ = await checkpointWALForErasureIfPossible()
        }
        return state
    }
}

private extension MeetingStore {
    struct SearchHistoryPolicyRow: FetchableRecord, Decodable {
        let isEnabled: Bool
        let generation: Int
    }

    /// Erases the matching rows and returns whether there were any. It empties the table and
    /// reinserts the rest, because after a partial `DELETE` SQLite can leave stale copies of the
    /// erased text in the unused part of pages that still hold other rows.
    static func eraseSearchQueries(
        where condition: String = "TRUE",
        arguments: StatementArguments = [],
        in db: Database
    ) throws -> Bool {
        let columns = "id, scope, query, normalizedQuery, lastSearchedAt, sequence"
        let kept = try Row.fetchAll(
            db,
            sql: "SELECT \(columns) FROM searchQueryHistory WHERE NOT (\(condition))",
            arguments: arguments)
        let total = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM searchQueryHistory") ?? 0
        guard kept.count < total else { return false }
        try db.execute(sql: "DELETE FROM searchQueryHistory")
        for row in kept {
            try db.execute(
                sql: "INSERT INTO searchQueryHistory (\(columns)) VALUES (?, ?, ?, ?, ?, ?)",
                arguments: StatementArguments(row.databaseValues))
        }
        return true
    }

    static func clampedSearchHistoryLimit(_ limit: Int) -> Int {
        max(0, min(limit, maximumStoredSearchQueries))
    }

    static func fetchSearchHistoryPolicy(in db: Database) throws -> SearchHistoryPolicyRow {
        guard let row = try SearchHistoryPolicyRow.fetchOne(
            db,
            sql: "SELECT isEnabled, generation FROM searchQueryHistoryPolicy WHERE id = 1")
        else {
            throw StorageError.invalidPersistedValue(
                table: "searchQueryHistoryPolicy",
                column: "id",
                value: "missing singleton")
        }
        guard row.generation >= 0 else {
            throw StorageError.invalidPersistedValue(
                table: "searchQueryHistoryPolicy",
                column: "generation",
                value: String(row.generation))
        }
        return row
    }

    static func fetchSearchQueryHistoryState(
        in db: Database,
        scope: SearchQueryScope,
        limit: Int
    ) throws -> SearchQueryHistoryState {
        let policy = try fetchSearchHistoryPolicy(in: db)
        guard limit > 0 else {
            return SearchQueryHistoryState(
                isPersistenceEnabled: policy.isEnabled,
                generation: policy.generation,
                entries: [])
        }
        let rows = try Row.fetchAll(
            db,
            sql: """
                SELECT id, scope, query, lastSearchedAt
                FROM searchQueryHistory
                WHERE scope = ?
                ORDER BY sequence DESC
                LIMIT ?
                """,
            arguments: [scope.rawValue, limit])
        let entries = try rows.map { row in
            let id = try PersistedIdentity.required(
                row["id"],
                table: "searchQueryHistory",
                column: "id")
            let rawScope: String = row["scope"]
            guard let decodedScope = SearchQueryScope(rawValue: rawScope) else {
                throw StorageError.invalidPersistedValue(
                    table: "searchQueryHistory",
                    column: "scope",
                    value: rawScope)
            }
            let query: String = row["query"]
            guard let normalized = SearchQueryNormalizer.normalizeDisplay(query) else {
                throw StorageError.invalidPersistedValue(
                    table: "searchQueryHistory",
                    column: "query",
                    value: query)
            }
            let lastSearchedAt: Date = row["lastSearchedAt"]
            guard lastSearchedAt.timeIntervalSinceReferenceDate.isFinite else {
                throw StorageError.invalidPersistedValue(
                    table: "searchQueryHistory",
                    column: "lastSearchedAt",
                    value: String(lastSearchedAt.timeIntervalSinceReferenceDate))
            }
            return SearchQueryHistoryEntry(
                id: id,
                scope: decodedScope,
                query: normalized,
                lastSearchedAt: lastSearchedAt)
        }
        return SearchQueryHistoryState(
            isPersistenceEnabled: policy.isEnabled,
            generation: policy.generation,
            entries: entries)
    }

    static func fetchSearchQueryHistorySettingsState(
        in db: Database
    ) throws -> SearchQueryHistorySettingsState {
        let policy = try fetchSearchHistoryPolicy(in: db)
        let totalCount = try Int.fetchOne(
            db,
            sql: "SELECT COUNT(*) FROM searchQueryHistory") ?? 0
        guard totalCount >= 0 else {
            throw StorageError.invalidPersistedValue(
                table: "searchQueryHistory",
                column: "count",
                value: String(totalCount))
        }
        return SearchQueryHistorySettingsState(
            isPersistenceEnabled: policy.isEnabled,
            generation: policy.generation,
            totalCount: totalCount)
    }
}
