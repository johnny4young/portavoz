import ApplicationKit
import Foundation
import IntegrationsKit
import PortavozCore
import StorageKit
import PortavozFeatureKit

/// Review-first Linear issue composition mirroring `AppServices+GitHubIssueSkill`.
/// The exact draft is rebuilt at confirmation before credentials, claims,
/// receipts, or transport.
extension AppServices {
    func prepareMeetingDetailLinearIssueDraft(
        _ request: PrepareLinearIssueDraftRequest
    ) async throws -> LinearIssueDraft {
        try await PrepareLinearIssueDraft(
            library: QueryMeetingLibrary.local(store: store)
        ).execute(request)
    }

    func performMeetingDetailLinearIssue(
        _ approvedDraft: LinearIssueDraft,
        proposalID requestedProposalID: UUID,
        proposedAt: Date
    ) async throws -> MeetingDetailSkillExecutionResult {
        let currentDraft = try await prepareMeetingDetailLinearIssueDraft(
            PrepareLinearIssueDraftRequest(
                meetingID: approvedDraft.meetingID,
                actionItemID: approvedDraft.actionItemID,
                teamID: approvedDraft.teamID.rawValue))
        guard currentDraft == approvedDraft else {
            return .retryableFailure(L10n.text(
                "This issue draft changed. Review it again before publishing."))
        }
        let key = LinearIssueCreateSkill.idempotencyKey(for: currentDraft)
        if let settled = try await existingLinearIssueResult(key: key) {
            return settled
        }
        let proposalID = try await skillProposalID(
            requested: requestedProposalID,
            idempotencyKey: key)
        return try await executeLinearIssueSkill(
            currentDraft,
            proposalID: proposalID,
            proposedAt: proposedAt,
            idempotencyKey: key)
    }

    func hasLinearToken() async -> Bool {
        if usesTemporaryMeetingStore { return true }
        return (try? await secrets.contains(.linearToken)) ?? false
    }

    func saveLinearToken(_ token: String) async throws {
        let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw AppMeetingDocumentError.missingLinearToken
        }
        guard !usesTemporaryMeetingStore else { return }
        try await secrets.set(trimmed, for: .linearToken)
    }

    private func executeLinearIssueSkill(
        _ currentDraft: LinearIssueDraft,
        proposalID: UUID,
        proposedAt: Date,
        idempotencyKey: String
    ) async throws -> MeetingDetailSkillExecutionResult {
        let proposal = LinearIssueCreateSkill.proposal(
            id: proposalID,
            draft: currentDraft,
            proposedAt: proposedAt)
        let publisher = linearIssueSkillPublisher(
            proposalID: proposalID,
            draft: currentDraft)
        try await publisher.prepare()
        let outcome: SkillExecutionOutcome
        do {
            outcome = try await ExecuteSkill(
                claims: store,
                policy: store,
                effects: [
                    LinearIssueCreateSkill.id: LinearIssueCreateEffect(
                        draft: currentDraft,
                        publisher: publisher)
                ]
            ).execute(ExecuteSkillRequest(
                proposal: proposal,
                isConfirmedByUser: true,
                egressIsPermitted: true,
                offerKey: LinearIssueCreateSkill.offerKey(
                    meetingID: currentDraft.meetingID,
                    actionItemID: currentDraft.actionItemID),
                idempotencyKey: idempotencyKey))
        } catch {
            guard await publisher.remoteAttemptStarted() else { throw error }
            return linearIssueOutcomeUnknown(
                outputURL: await publisher.outputURL())
        }
        let outputURL = await publisher.outputURL()
        if await publisher.authenticationWasRejected() {
            return .retryableFailure(L10n.text(
                "Linear rejected the API key. Enter a valid key and try again."))
        }
        return await linearIssueResult(
            outcome: outcome,
            draft: currentDraft,
            outputURL: outputURL)
    }

    private func linearIssueResult(
        outcome: SkillExecutionOutcome,
        draft: LinearIssueDraft,
        outputURL: URL?
    ) async -> MeetingDetailSkillExecutionResult {
        switch outcome {
        case .performed:
            if let outputURL {
                await recordExportedIssueLinkAfterPublish(
                    meetingID: draft.meetingID,
                    actionItemID: draft.actionItemID,
                    provider: .linear,
                    issueURL: outputURL)
            }
            return .succeeded(outputURL: outputURL)
        case .alreadySettled(.succeeded):
            return .succeeded(outputURL: outputURL)
        case .failed(.recoverable):
            return .retryableFailure(L10n.text(
                "Linear rejected this request. Check the team ID and API key, then try again."))
        case .failed(.external), .alreadySettled(.executing),
             .alreadySettled(.failed):
            return linearIssueOutcomeUnknown(outputURL: outputURL)
        case .refused(.allSkillsPaused):
            return .retryableFailure(L10n.text("Actions are paused in Settings."))
        case .refused(.skillDisabled):
            return .retryableFailure(L10n.text(
                "This action is disabled in Settings."))
        case .alreadySettled, .refused, .rejected, .failed:
            return .retryableFailure(L10n.text(
                "This issue could not be created. Nothing left Portavoz."))
        }
    }

    private func existingLinearIssueResult(
        key: String
    ) async throws -> MeetingDetailSkillExecutionResult? {
        guard let record = try await store.skillExecution(idempotencyKey: key) else {
            return nil
        }
        switch record.state {
        case .succeeded:
            return .succeeded(outputURL: nil)
        case .executing:
            return linearIssueOutcomeUnknown(outputURL: nil)
        case .failed:
            if record.failureCategory == .recoverable {
                return nil
            }
            return linearIssueOutcomeUnknown(outputURL: nil)
        case .proposed, .previewed, .confirmed, .dismissed:
            return nil
        }
    }

    private func linearIssueOutcomeUnknown(
        outputURL: URL?
    ) -> MeetingDetailSkillExecutionResult {
        .outcomeUnknown(
            message: L10n.text(
                "Linear may have created this issue. Check the team before trying again."),
            outputURL: outputURL)
    }

    private func linearIssueSkillPublisher(
        proposalID: UUID,
        draft: LinearIssueDraft
    ) -> AppLinearIssueSkillPublisher {
        let eventID = DataEgressEventID(rawValue: proposalID)
        guard usesTemporaryMeetingStore else {
            return AppLinearIssueSkillPublisher(
                teamID: draft.teamID,
                secrets: secrets,
                gateway: URLSessionDataEgressGateway(
                    session: AppGitHubIssueNetworkPolicy.makeSession(),
                    receiptRecorder: store,
                    makeEventID: { eventID }))
        }
        return AppLinearIssueSkillPublisher(
            teamID: draft.teamID,
            disposableToken: "disposable-uitest-linear-token",
            gateway: AppDisposableLinearIssueEgressGateway(
                store: store,
                eventID: eventID,
                approvedDraft: draft))
    }
}

actor AppLinearIssueSkillPublisher: LinearIssuePublishing,
    AppMeetingSkillOutputReading {
    private let teamID: LinearTeamID
    private let secrets: ManageSecrets?
    private let disposableToken: String?
    private let gateway: any DataEgressGateway
    private var exporter: LinearExporter?
    private var didStartRemoteAttempt = false
    private var rejectedAuth = false
    private var resultURL: URL?

    init(
        teamID: LinearTeamID,
        secrets: ManageSecrets,
        gateway: any DataEgressGateway
    ) {
        self.teamID = teamID
        self.secrets = secrets
        disposableToken = nil
        self.gateway = gateway
    }

    init(
        teamID: LinearTeamID,
        disposableToken: String,
        gateway: any DataEgressGateway
    ) {
        self.teamID = teamID
        secrets = nil
        self.disposableToken = disposableToken
        self.gateway = gateway
    }

    func prepare() async throws {
        guard exporter == nil else { return }
        let token: String
        if let disposableToken {
            token = disposableToken
        } else {
            guard let stored = try await secrets?.value(for: .linearToken),
                  !stored.isEmpty
            else { throw AppMeetingDocumentError.missingLinearToken }
            token = stored
        }
        exporter = LinearExporter(
            teamID: teamID.rawValue,
            token: token,
            gateway: gateway)
    }

    func publish(_ draft: LinearIssueDraft) async throws -> URL {
        guard draft.teamID == teamID, let exporter else {
            throw LinearIssueSkillError.invalidDraft
        }
        didStartRemoteAttempt = true
        do {
            let url = try await exporter.publish(
                title: draft.title,
                description: draft.description,
                meetingID: draft.meetingID)
            resultURL = url
            return url
        } catch IssueExporterError.requestFailed(let status, _)
            where status == 401 || status == 403 {
            rejectedAuth = true
            try? await secrets?.delete(.linearToken)
            throw LinearIssueSkillError.authenticationRejected
        } catch IssueExporterError.graphQLError {
            throw LinearIssueSkillError.requestRejected
        } catch IssueExporterError.requestFailed(let status, _)
            where (400..<500).contains(status) && status != 408 && status != 429 {
            throw LinearIssueSkillError.requestRejected
        } catch {
            throw LinearIssueSkillError.outcomeUnknown
        }
    }

    func remoteAttemptStarted() async -> Bool { didStartRemoteAttempt }
    func authenticationWasRejected() async -> Bool { rejectedAuth }
    func outputURL() async -> URL? { resultURL }
}

private struct AppDisposableLinearIssueEgressGateway: DataEgressGateway {
    let store: MeetingStore
    let eventID: DataEgressEventID
    let approvedDraft: LinearIssueDraft

    func perform(
        _ networkRequest: URLRequest,
        metadata: DataEgressRequest
    ) async throws -> DataEgressResponse {
        guard let url = networkRequest.url,
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.scheme == "https",
              components.host == LinearIssueDraft.destinationHost,
              components.port == nil,
              components.user == nil,
              components.password == nil,
              components.path == "/graphql",
              components.query == nil,
              components.fragment == nil,
              networkRequest.httpMethod == "POST",
              let authHeader = networkRequest.value(forHTTPHeaderField: "Authorization"),
              !authHeader.isEmpty,
              let body = networkRequest.httpBody,
              let json = try JSONSerialization.jsonObject(with: body) as? [String: Any],
              let query = json["query"] as? String, !query.isEmpty,
              let variables = json["variables"] as? [String: Any],
              let input = variables["input"] as? [String: String],
              input == [
                "teamId": approvedDraft.teamID.rawValue,
                "title": approvedDraft.title,
                "description": approvedDraft.description
              ],
              metadata.destination.url == url,
              metadata.operation == .createLinearIssue,
              metadata.dataClassification == .meetingActionItem,
              metadata.consentSource == .explicitLinearIssuePublish,
              metadata.meetingID == approvedDraft.meetingID,
              metadata.providerDisclosure.providerID == LinearIssueDraft.destinationHost
        else { throw LinearIssueSkillError.invalidDraft }
        try await store.recordDataEgressEvent(DataEgressEvent(
            id: eventID,
            request: metadata,
            attemptedAt: Date()))
        let payloadData = Data(
            #"{"data":{"issueCreate":{"success":true,"issue":{"url":"https://linear.app/portavoz/issue/POR-42"}}}}"#.utf8)
        return DataEgressResponse(data: payloadData, statusCode: 200)
    }
}
