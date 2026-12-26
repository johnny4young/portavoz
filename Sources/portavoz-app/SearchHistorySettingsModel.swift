import ApplicationKit
import Foundation
import Observation
import PortavozCore

/// Process-scoped Settings owner for device-local search query history policy and erasure.
/// Updates visible state only after persistence confirms the write.
@MainActor
@Observable
final class SearchHistorySettingsModel {
    struct Client: Sendable {
        var observeSettings: @Sendable () -> AsyncThrowingStream<SearchQueryHistorySettingsState, Error>
        var setPersistenceEnabled: @Sendable (Bool, Bool) async throws -> SearchQueryHistorySettingsState
        var clearAll: @Sendable () async throws -> SearchQueryHistorySettingsState
    }

    enum PersistenceToggleDecision: Equatable {
        case ignore
        case confirmDisable
        case apply(Bool)
    }

    private(set) var isPersistenceEnabled = true
    private(set) var totalCount = 0
    private(set) var hasLoadedSnapshot = false
    private(set) var isUpdating = false
    private(set) var errorMessage: String?

    @ObservationIgnored private let client: Client
    @ObservationIgnored private var latestGeneration = -1
    @ObservationIgnored private var activeObservationToken = 0

    var canEditPersistence: Bool {
        hasLoadedSnapshot && !isUpdating
    }

    init(client: Client) {
        self.client = client
    }

    convenience init(manager: ManageSearchQueryHistory) {
        self.init(client: Client(
            observeSettings: { manager.observeSettings() },
            setPersistenceEnabled: { enabled, clearExisting in
                try await manager.setPersistenceEnabled(enabled, clearExisting: clearExisting)
            },
            clearAll: { try await manager.clear(scope: nil) }))
    }

    func observe() async {
        activeObservationToken += 1
        let token = activeObservationToken
        hasLoadedSnapshot = false
        defer {
            if activeObservationToken == token {
                hasLoadedSnapshot = false
            }
        }
        do {
            for try await state in client.observeSettings() {
                guard !Task.isCancelled, activeObservationToken == token else { return }
                if apply(state) {
                    hasLoadedSnapshot = true
                }
            }
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled, activeObservationToken == token else { return }
            errorMessage = L10n.text("Could not load search history settings.")
        }
    }

    func persistenceToggleDecision(for newValue: Bool) -> PersistenceToggleDecision {
        guard canEditPersistence, newValue != isPersistenceEnabled else {
            return .ignore
        }
        if !newValue && totalCount > 0 {
            return .confirmDisable
        }
        return .apply(newValue)
    }

    func setPersistenceEnabled(_ enabled: Bool, clearExisting: Bool = false) async {
        guard !isUpdating else { return }
        isUpdating = true
        defer { isUpdating = false }
        do {
            let confirmed = try await client.setPersistenceEnabled(enabled, clearExisting)
            _ = apply(confirmed)
            errorMessage = nil
        } catch is CancellationError {
            return
        } catch {
            errorMessage = L10n.text("Could not update search history setting.")
        }
    }

    func clearAll() async {
        guard !isUpdating else { return }
        isUpdating = true
        defer { isUpdating = false }
        do {
            let confirmed = try await client.clearAll()
            _ = apply(confirmed)
            errorMessage = nil
        } catch is CancellationError {
            return
        } catch {
            errorMessage = L10n.text("Could not clear search history.")
        }
    }

    @discardableResult
    private func apply(_ state: SearchQueryHistorySettingsState) -> Bool {
        guard state.generation >= latestGeneration else { return false }
        latestGeneration = state.generation
        isPersistenceEnabled = state.isPersistenceEnabled
        totalCount = state.totalCount
        return true
    }
}
