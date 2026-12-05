import Foundation
import PortavozCore
import StorageKit

public protocol ExportedIssueLinkRepository: Sendable {
    func exportedIssueLinks(
        forCommitmentIDs commitmentIDs: [CommitmentID]
    ) async throws -> [CommitmentID: [ExportedIssueLink]]

    @discardableResult
    func updateExportedIssueRemoteState(
        id: ExportedIssueLinkID,
        remoteState: ExportedIssueRemoteState,
        checkedAt: Date
    ) async throws -> ExportedIssueLink?
}

extension MeetingStore: ExportedIssueLinkRepository {}

/// Result of checking one exported issue against its remote tracker.
public enum ExportedIssueStatusFetchOutcome: Equatable, Sendable {
    case checked(ExportedIssueRemoteState)
    case missingToken(ExportedIssueProvider)
    case unauthorized(ExportedIssueProvider)
    case notFound
    case rateLimited(ExportedIssueProvider, retryAfterSeconds: Int?)
    case networkFailed
    case invalidResponse
}

/// Outbound adapter port for checking issue status. Implementations must route
/// through `DataEgressGateway` so every remote request is receipted before
/// transport, and must never upload meeting text, transcripts, or secrets.
public protocol ExportedIssueRemoteStatusFetching: Sendable {
    func fetchRemoteStatus(
        for link: ExportedIssueLink
    ) async throws -> ExportedIssueStatusFetchOutcome
}

/// Pure local read of cached exported issue links for visible commitments.
/// Never touches the network or credentials.
public struct LoadCommitmentExportedIssues: ApplicationUseCase {
    private let repository: any ExportedIssueLinkRepository

    public init(repository: any ExportedIssueLinkRepository) {
        self.repository = repository
    }

    public func execute(
        _ commitmentIDs: [CommitmentID]
    ) async throws -> [CommitmentID: [ExportedIssueLink]] {
        guard !commitmentIDs.isEmpty else { return [:] }
        return try await repository.exportedIssueLinks(forCommitmentIDs: commitmentIDs)
    }
}

public struct RefreshExportedIssueStatusesRequest: Equatable, Sendable {
    public let commitmentIDs: [CommitmentID]

    public init(commitmentIDs: [CommitmentID]) {
        self.commitmentIDs = commitmentIDs
    }
}

public enum RefreshExportedIssueStatusProblem: Equatable, Sendable, Hashable {
    case missingToken(ExportedIssueProvider)
    case unauthorized(ExportedIssueProvider)
    case rateLimited(ExportedIssueProvider, retryAfterSeconds: Int?)
    case notFound(provider: ExportedIssueProvider, externalRef: String)
    case networkFailed(ExportedIssueProvider)
    case invalidResponse(provider: ExportedIssueProvider, externalRef: String)
}

public struct RefreshExportedIssueStatusesResult: Equatable, Sendable {
    public let checkedCount: Int
    public let remotelyClosedCount: Int
    public let updatedLinks: [CommitmentID: [ExportedIssueLink]]
    public let problems: [RefreshExportedIssueStatusProblem]
    public let checkedAt: Date

    public init(
        checkedCount: Int,
        remotelyClosedCount: Int,
        updatedLinks: [CommitmentID: [ExportedIssueLink]],
        problems: [RefreshExportedIssueStatusProblem],
        checkedAt: Date
    ) {
        self.checkedCount = checkedCount
        self.remotelyClosedCount = remotelyClosedCount
        self.updatedLinks = updatedLinks
        self.problems = problems
        self.checkedAt = checkedAt
    }
}

/// Explicitly user-triggered, on-demand refresh of remote GitHub/Linear issue
/// states for previously exported commitments. Never auto-polls and never
/// overwrites local confirmed commitment status.
public struct RefreshExportedIssueStatuses: ApplicationUseCase {
    private let repository: any ExportedIssueLinkRepository
    private let fetcher: any ExportedIssueRemoteStatusFetching
    private let now: @Sendable () -> Date

    public init(
        repository: any ExportedIssueLinkRepository,
        fetcher: any ExportedIssueRemoteStatusFetching,
        now: @escaping @Sendable () -> Date = Date.init
    ) {
        self.repository = repository
        self.fetcher = fetcher
        self.now = now
    }

    public func execute(
        _ request: RefreshExportedIssueStatusesRequest
    ) async throws -> RefreshExportedIssueStatusesResult {
        let timestamp = now()
        guard !request.commitmentIDs.isEmpty else {
            return emptyResult(at: timestamp)
        }
        let initialLinks = try await repository.exportedIssueLinks(
            forCommitmentIDs: request.commitmentIDs)
        let uniqueLinks = Self.deduplicatedLinks(from: initialLinks)
        guard !uniqueLinks.isEmpty else {
            return emptyResult(at: timestamp)
        }

        var state = RefreshBatchState()
        for link in uniqueLinks {
            try Task.checkCancellation()
            guard !state.blockedProviders.contains(link.provider) else { continue }
            let outcome = try await fetcher.fetchRemoteStatus(for: link)
            try await apply(outcome, for: link, at: timestamp, state: &state)
        }

        let refreshedMap = initialLinks.mapValues { links in
            links.map { state.updatedByID[$0.id] ?? $0 }
        }
        return RefreshExportedIssueStatusesResult(
            checkedCount: state.checkedCount,
            remotelyClosedCount: state.remotelyClosedCount,
            updatedLinks: refreshedMap,
            problems: state.problems,
            checkedAt: timestamp)
    }

    private struct RefreshBatchState {
        var checkedCount = 0
        var remotelyClosedCount = 0
        var problems: [RefreshExportedIssueStatusProblem] = []
        var seenProblems: Set<RefreshExportedIssueStatusProblem> = []
        var blockedProviders: Set<ExportedIssueProvider> = []
        var updatedByID: [ExportedIssueLinkID: ExportedIssueLink] = [:]

        mutating func record(_ problem: RefreshExportedIssueStatusProblem) {
            if seenProblems.insert(problem).inserted {
                problems.append(problem)
            }
        }
    }

    private func emptyResult(at timestamp: Date) -> RefreshExportedIssueStatusesResult {
        RefreshExportedIssueStatusesResult(
            checkedCount: 0,
            remotelyClosedCount: 0,
            updatedLinks: [:],
            problems: [],
            checkedAt: timestamp)
    }

    private func apply(
        _ outcome: ExportedIssueStatusFetchOutcome,
        for link: ExportedIssueLink,
        at timestamp: Date,
        state: inout RefreshBatchState
    ) async throws {
        switch outcome {
        case .checked(let remoteState):
            let persisted = try await repository.updateExportedIssueRemoteState(
                id: link.id,
                remoteState: remoteState,
                checkedAt: timestamp)
            state.updatedByID[link.id] = persisted ?? link
            state.checkedCount += 1
            if remoteState.isRemotelyClosed {
                state.remotelyClosedCount += 1
            }
        case .missingToken(let provider):
            state.blockedProviders.insert(provider)
            state.record(.missingToken(provider))
        case .unauthorized(let provider):
            state.blockedProviders.insert(provider)
            state.record(.unauthorized(provider))
        case .rateLimited(let provider, let retryAfter):
            state.blockedProviders.insert(provider)
            state.record(.rateLimited(provider, retryAfterSeconds: retryAfter))
        case .notFound:
            state.record(.notFound(provider: link.provider, externalRef: link.externalRef))
        case .networkFailed:
            state.record(.networkFailed(link.provider))
        case .invalidResponse:
            state.record(.invalidResponse(provider: link.provider, externalRef: link.externalRef))
        }
    }

    private static func deduplicatedLinks(
        from map: [CommitmentID: [ExportedIssueLink]]
    ) -> [ExportedIssueLink] {
        var seen: Set<ExportedIssueLinkID> = []
        var ordered: [ExportedIssueLink] = []
        for commitmentID in map.keys.sorted(by: { $0.rawValue.uuidString < $1.rawValue.uuidString }) {
            for link in map[commitmentID] ?? [] where seen.insert(link.id).inserted {
                ordered.append(link)
            }
        }
        return ordered
    }
}
