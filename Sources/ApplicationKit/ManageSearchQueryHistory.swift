import Foundation
import PortavozCore
import StorageKit

/// Narrow persistence port for device-local search query history and policy.
public protocol SearchQueryHistoryStoring: Sendable {
    func searchQueryHistoryState(
        scope: SearchQueryScope,
        limit: Int
    ) async throws -> SearchQueryHistoryState

    func searchQueryHistorySettingsState() async throws -> SearchQueryHistorySettingsState

    func observeSearchQueryHistory(
        scope: SearchQueryScope,
        limit: Int
    ) -> AsyncThrowingStream<SearchQueryHistoryState, Error>

    func observeSearchQueryHistorySettings()
        -> AsyncThrowingStream<SearchQueryHistorySettingsState, Error>

    @discardableResult
    func recordSearchQuery(
        _ rawQuery: String,
        scope: SearchQueryScope,
        at timestamp: Date,
        maxEntries: Int,
        expectedGeneration: Int?
    ) async throws -> SearchQueryHistoryRecordOutcome

    func removeSearchQuery(id: UUID) async throws

    func clearSearchQueryHistory(
        scope: SearchQueryScope?,
        at timestamp: Date
    ) async throws -> SearchQueryHistorySettingsState

    @discardableResult
    func setSearchQueryPersistenceEnabled(
        _ enabled: Bool,
        at timestamp: Date
    ) async throws -> SearchQueryHistorySettingsState
}

extension MeetingStore: SearchQueryHistoryStoring {}

/// Application owner for persisting, recalling, and erasing local search queries.
/// All state lives only on this device and never crosses sync or export paths.
public struct ManageSearchQueryHistory: Sendable {
    private let store: any SearchQueryHistoryStoring
    private let now: @Sendable () -> Date
    private let maxEntries: Int

    public init(
        store: any SearchQueryHistoryStoring,
        now: @escaping @Sendable () -> Date = Date.init,
        maxEntries: Int = SearchQueryNormalizer.defaultMaximumStoredEntries
    ) {
        self.store = store
        self.now = now
        self.maxEntries = max(1, min(maxEntries, SearchQueryNormalizer.defaultMaximumStoredEntries))
    }

    public static func local(
        store: MeetingStore,
        now: @escaping @Sendable () -> Date = Date.init
    ) -> Self {
        Self(store: store, now: now)
    }

    public func loadHistory(
        scope: SearchQueryScope,
        limit: Int? = nil
    ) async throws -> SearchQueryHistoryState {
        let resolvedLimit = clampedLimit(limit)
        return try await store.searchQueryHistoryState(scope: scope, limit: resolvedLimit)
    }

    public func loadSettings() async throws -> SearchQueryHistorySettingsState {
        try await store.searchQueryHistorySettingsState()
    }

    public func observeHistory(
        scope: SearchQueryScope,
        limit: Int? = nil
    ) -> AsyncThrowingStream<SearchQueryHistoryState, Error> {
        store.observeSearchQueryHistory(scope: scope, limit: clampedLimit(limit))
    }

    public func observeSettings() -> AsyncThrowingStream<SearchQueryHistorySettingsState, Error> {
        store.observeSearchQueryHistorySettings()
    }

    @discardableResult
    public func record(
        _ query: String,
        scope: SearchQueryScope,
        expectedGeneration: Int? = nil
    ) async throws -> SearchQueryHistoryRecordOutcome {
        try await store.recordSearchQuery(
            query,
            scope: scope,
            at: now(),
            maxEntries: maxEntries,
            expectedGeneration: expectedGeneration)
    }

    public func remove(id: UUID) async throws {
        try await store.removeSearchQuery(id: id)
    }

    @discardableResult
    public func clear(
        scope: SearchQueryScope? = nil
    ) async throws -> SearchQueryHistorySettingsState {
        try await store.clearSearchQueryHistory(scope: scope, at: now())
    }

    @discardableResult
    public func setPersistenceEnabled(
        _ enabled: Bool
    ) async throws -> SearchQueryHistorySettingsState {
        try await store.setSearchQueryPersistenceEnabled(enabled, at: now())
    }

    private func clampedLimit(_ limit: Int?) -> Int {
        guard let limit else { return maxEntries }
        return max(0, min(limit, maxEntries))
    }
}
