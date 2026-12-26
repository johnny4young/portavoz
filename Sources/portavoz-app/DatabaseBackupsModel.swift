import ApplicationKit
import Foundation
import Observation
import PortavozCore

/// Narrow port for inspecting and deleting automatic pre-migration database backups.
protocol DatabaseBackupsClient: Sendable {
    func loadSummary() async -> PreMigrationBackupSummary
    func deleteBackups() async -> PreMigrationBackupDeletionResult
}

private struct LiveDatabaseBackupsClient: DatabaseBackupsClient {
    let manager: ManagePreMigrationBackups

    func loadSummary() async -> PreMigrationBackupSummary {
        await manager.summary()
    }

    func deleteBackups() async -> PreMigrationBackupDeletionResult {
        await manager.deleteAll()
    }
}

/// Process-scoped Settings owner for automatic pre-migration database backups.
@MainActor
@Observable
final class DatabaseBackupsModel {
    private(set) var summary: PreMigrationBackupSummary = .empty
    private(set) var hasLoadedOnce = false
    private(set) var isLoading = false
    private(set) var isDeleting = false
    private(set) var statusMessage: String?
    private(set) var statusIsError = false
    var confirmingDelete = false

    @ObservationIgnored private let client: any DatabaseBackupsClient
    @ObservationIgnored private var refreshTask: Task<Void, Never>?
    @ObservationIgnored private var refreshToken: UInt64 = 0
    @ObservationIgnored private var needsAnotherRefresh = false
    @ObservationIgnored private var mutationRevision = 0
    @ObservationIgnored private var purgeFailureRevision = 0

    init(client: any DatabaseBackupsClient) {
        self.client = client
    }

    convenience init(manager: ManagePreMigrationBackups) {
        self.init(client: LiveDatabaseBackupsClient(manager: manager))
    }

    deinit {
        refreshTask?.cancel()
    }

    /// Starts a summary load when idle, or coalesces into one trailing reload.
    func requestRefresh() {
        if isDeleting || refreshTask != nil {
            needsAnotherRefresh = true
            return
        }
        refreshToken &+= 1
        let token = refreshToken
        isLoading = true
        refreshTask = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.runRefreshLoop(token: token)
        }
    }

    /// Surfaces a background trash-expiry backup-removal failure and refreshes the summary.
    func recordPurgeFailure() {
        purgeFailureRevision += 1
        statusIsError = true
        statusMessage = L10n.text(
            "Older database backups could not be removed after permanent deletion. Try deleting them below.")
        requestRefresh()
    }

    func deleteBackups() async {
        guard !isDeleting else { return }
        confirmingDelete = false
        isDeleting = true
        refreshToken &+= 1
        refreshTask?.cancel()
        refreshTask = nil
        isLoading = false
        needsAnotherRefresh = false
        mutationRevision += 1
        let startingPurgeFailureRevision = purgeFailureRevision
        defer { isDeleting = false }

        let result = await client.deleteBackups()
        let reloaded = await client.loadSummary()
        mutationRevision += 1
        summary = reloaded
        hasLoadedOnce = true
        if purgeFailureRevision == startingPurgeFailureRevision {
            if result.succeeded {
                statusIsError = false
                statusMessage = L10n.text("Database backups removed.")
            } else {
                statusIsError = true
                statusMessage = L10n.text("Some database backups could not be removed.")
            }
        }
        isDeleting = false
        if needsAnotherRefresh {
            requestRefresh()
        }
    }

    /// Awaits any currently running coalesced refresh (used by tests).
    func waitForPendingRefresh() async {
        while let task = refreshTask {
            await task.value
        }
    }

    private func runRefreshLoop(token: UInt64) async {
        guard refreshToken == token, !Task.isCancelled else { return }
        isLoading = true
        defer {
            if refreshToken == token {
                isLoading = false
                refreshTask = nil
            }
        }
        while !Task.isCancelled, refreshToken == token {
            needsAnotherRefresh = false
            let startRevision = mutationRevision
            let startPurgeFailureRevision = purgeFailureRevision
            let loaded = await client.loadSummary()
            guard !Task.isCancelled, refreshToken == token else { return }
            if startRevision == mutationRevision {
                summary = loaded
                hasLoadedOnce = true
                if statusIsError, loaded.isEmpty, startPurgeFailureRevision == purgeFailureRevision {
                    statusMessage = nil
                    statusIsError = false
                }
            }
            if !needsAnotherRefresh {
                break
            }
        }
    }
}
