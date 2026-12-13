import ApplicationKit
import Foundation
import IntegrationsKit
import PortavozCore
import StorageKit

extension AppServices {
    /// Persists the local exported-issue link strictly AFTER remote issue
    /// creation succeeded and returned a validated URL.
    func recordExportedIssueLinkAfterPublish(
        meetingID: MeetingID,
        actionItemID: UUID,
        provider: ExportedIssueProvider,
        issueURL: URL,
        exportedAt: Date = Date()
    ) async {
        guard let externalRef = ExportedIssueLink.canonicalExternalRef(
            provider: provider,
            issueURL: issueURL)
        else { return }
        let link = ExportedIssueLink(
            meetingID: meetingID,
            actionItemID: actionItemID,
            provider: provider,
            externalRef: externalRef,
            issueURL: issueURL,
            remoteState: .open,
            remoteStateCheckedAt: nil,
            exportedAt: exportedAt)
        _ = try? await store.recordExportedIssueLink(link)
    }

    func makeExportedIssueStatusFetcher() -> any ExportedIssueRemoteStatusFetching {
        guard !usesTemporaryMeetingStore else {
            return AppDisposableExportedIssueStatusFetcher(store: store)
        }
        return AppExportedIssueStatusFetcher(
            secrets: secrets,
            gateway: URLSessionDataEgressGateway(
                session: AppGitHubIssueNetworkPolicy.makeSession(),
                receiptRecorder: store))
    }
}

/// Production on-demand status fetcher. Reads Keychain credentials only when
/// explicitly invoked, routes every call through `DataEgressGateway` (so the
/// local privacy/activity ledger records every check before transport), and
/// never sends meeting text, transcripts, or secrets in request payloads.
struct AppExportedIssueStatusFetcher: ExportedIssueRemoteStatusFetching {
    private let secrets: ManageSecrets
    private let gateway: any DataEgressGateway

    init(
        secrets: ManageSecrets,
        gateway: any DataEgressGateway
    ) {
        self.secrets = secrets
        self.gateway = gateway
    }

    func fetchRemoteStatus(
        for link: ExportedIssueLink
    ) async throws -> ExportedIssueStatusFetchOutcome {
        switch link.provider {
        case .github:
            guard let token = try? await secrets.value(for: .gitHubToken),
                  !token.isEmpty
            else { return .missingToken(.github) }
            return try await classify {
                try await GitHubIssueStatusChecker(token: token, gateway: gateway)
                    .fetchState(for: link)
            } provider: { .github }
        case .linear:
            guard let token = try? await secrets.value(for: .linearToken),
                  !token.isEmpty
            else { return .missingToken(.linear) }
            return try await classify {
                try await LinearIssueStatusChecker(token: token, gateway: gateway)
                    .fetchState(for: link)
            } provider: { .linear }
        }
    }

    private func classify(
        _ operation: () async throws -> ExportedIssueRemoteState,
        provider: () -> ExportedIssueProvider
    ) async throws -> ExportedIssueStatusFetchOutcome {
        do {
            return .checked(try await operation())
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as IssueStatusCheckError {
            return map(error, provider: provider())
        } catch {
            return .networkFailed
        }
    }

    private func map(
        _ error: IssueStatusCheckError,
        provider: ExportedIssueProvider
    ) -> ExportedIssueStatusFetchOutcome {
        switch error {
        case .authenticationFailed:
            .unauthorized(provider)
        case .notFound:
            .notFound
        case .rateLimited(let retryAfter):
            .rateLimited(provider, retryAfterSeconds: retryAfter)
        case .malformedResponse, .invalidReference, .graphQLError:
            .invalidResponse
        case .requestFailed:
            .networkFailed
        }
    }
}

/// Deterministic no-network status fetcher for disposable `-use-temp-store`
/// sessions. Still exercises request construction, metadata validation, and
/// `dataEgressEvent` receipt recording without touching Keychain or network.
private struct AppDisposableExportedIssueStatusFetcher: ExportedIssueRemoteStatusFetching {
    let store: MeetingStore

    func fetchRemoteStatus(
        for link: ExportedIssueLink
    ) async throws -> ExportedIssueStatusFetchOutcome {
        let gateway = AppDisposableIssueStatusEgressGateway(
            store: store,
            provider: link.provider,
            linearIdentifier: link.linearIdentifier)
        do {
            let state: ExportedIssueRemoteState
            switch link.provider {
            case .github:
                state = try await GitHubIssueStatusChecker(
                    token: "disposable-uitest-token",
                    gateway: gateway
                ).fetchState(for: link)
            case .linear:
                state = try await LinearIssueStatusChecker(
                    token: "disposable-uitest-linear-token",
                    gateway: gateway
                ).fetchState(for: link)
            }
            return .checked(state)
        } catch {
            return .invalidResponse
        }
    }
}

private struct AppDisposableIssueStatusEgressGateway: DataEgressGateway {
    let store: MeetingStore
    let provider: ExportedIssueProvider
    let linearIdentifier: String?

    func perform(
        _ networkRequest: URLRequest,
        metadata: DataEgressRequest
    ) async throws -> DataEgressResponse {
        try URLSessionDataEgressGateway.validate(networkRequest, metadata: metadata)
        try await store.recordDataEgressEvent(DataEgressEvent(
            request: metadata,
            attemptedAt: Date()))
        switch provider {
        case .github:
            let body = Data(#"{"state":"closed","state_reason":"completed"}"#.utf8)
            return DataEgressResponse(data: body, statusCode: 200)
        case .linear:
            let identifier = linearIdentifier ?? "POR-42"
            let body = Data(
                #"{"data":{"issue":{"identifier":"\#(identifier)","state":{"name":"Done","type":"completed"}}}}"#.utf8)
            return DataEgressResponse(data: body, statusCode: 200)
        }
    }
}
