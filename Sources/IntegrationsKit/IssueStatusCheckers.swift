import Foundation
import PortavozCore

/// Typed failures from an explicit on-demand GitHub or Linear issue status check.
public enum IssueStatusCheckError: Error, Equatable, Sendable {
    case invalidReference
    case authenticationFailed(status: Int)
    case notFound
    case rateLimited(retryAfterSeconds: Int?)
    case requestFailed(status: Int)
    case graphQLError(String)
    case malformedResponse
}

// MARK: - GitHub Issue Status

/// Reads only the remote state (`open`/`closed`/`canceled`) of one GitHub issue
/// previously exported by Portavoz. Sends a body-free GET request through
/// `DataEgressGateway` so the check is receipted before transport.
public struct GitHubIssueStatusChecker: Sendable {
    private let token: String
    private let gateway: any DataEgressGateway

    public init(
        token: String,
        gateway: any DataEgressGateway
    ) {
        self.token = token
        self.gateway = gateway
    }

    public func fetchState(
        for link: ExportedIssueLink
    ) async throws -> ExportedIssueRemoteState {
        let request = try Self.request(for: link, token: token)
        guard let destination = request.url else {
            throw IssueStatusCheckError.invalidReference
        }
        let response = try await gateway.perform(
            request,
            metadata: DataEgressRequest(
                operation: .checkGitHubIssueStatus,
                destination: DataEgressDestination(url: destination),
                dataClassification: .exportedIssueReference,
                meetingID: link.meetingID,
                consentSource: .explicitIssueStatusCheck,
                providerDisclosure: DataEgressProviderDisclosure(
                    providerID: "api.github.com")))
        return try Self.parseResponse(response)
    }

    static func request(
        for link: ExportedIssueLink,
        token: String
    ) throws -> URLRequest {
        guard let coords = link.gitHubCoordinates else {
            throw IssueStatusCheckError.invalidReference
        }
        var components = URLComponents()
        components.scheme = "https"
        components.host = "api.github.com"
        components.path = "/repos/\(coords.repository.owner)/\(coords.repository.name)/issues/\(coords.number)"
        guard let url = components.url else {
            throw IssueStatusCheckError.invalidReference
        }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
        return request
    }

    static func parseResponse(
        _ response: DataEgressResponse
    ) throws -> ExportedIssueRemoteState {
        switch response.statusCode {
        case 200:
            return try parsePayload(response.data)
        case 401:
            throw IssueStatusCheckError.authenticationFailed(status: 401)
        case 403:
            let retryAfter = retryAfterSeconds(from: response.headers)
            if response.headers["x-ratelimit-remaining"] == "0" || retryAfter != nil {
                throw IssueStatusCheckError.rateLimited(retryAfterSeconds: retryAfter)
            }
            throw IssueStatusCheckError.authenticationFailed(status: 403)
        case 404, 410:
            throw IssueStatusCheckError.notFound
        case 429:
            throw IssueStatusCheckError.rateLimited(
                retryAfterSeconds: retryAfterSeconds(from: response.headers))
        default:
            throw IssueStatusCheckError.requestFailed(status: response.statusCode)
        }
    }

    static func parsePayload(_ data: Data) throws -> ExportedIssueRemoteState {
        struct IssueStatePayload: Decodable {
            let state: String?
            // swiftlint:disable:next identifier_name
            let state_reason: String?
        }
        guard let payload = try? JSONDecoder().decode(IssueStatePayload.self, from: data),
              let rawState = payload.state?.trimmingCharacters(in: .whitespacesAndNewlines),
              !rawState.isEmpty
        else { throw IssueStatusCheckError.malformedResponse }

        switch rawState.lowercased() {
        case "open":
            return .open
        case "closed":
            if payload.state_reason?.lowercased() == "not_planned" {
                return .canceled
            }
            return .closed
        default:
            return .unknown
        }
    }

    private static func retryAfterSeconds(from headers: [String: String]) -> Int? {
        if let raw = headers["retry-after"], let seconds = Int(raw), seconds >= 0 {
            return seconds
        }
        return nil
    }
}

// MARK: - Linear Issue Status

/// Reads only the remote workflow state (`open`/`completed`/`canceled`/`unknown`)
/// of one Linear issue previously exported by Portavoz. Sends ONLY the issue
/// identifier in a GraphQL query through `DataEgressGateway`.
public struct LinearIssueStatusChecker: Sendable {
    private let token: String
    private let gateway: any DataEgressGateway

    public init(
        token: String,
        gateway: any DataEgressGateway
    ) {
        self.token = token
        self.gateway = gateway
    }

    public func fetchState(
        for link: ExportedIssueLink
    ) async throws -> ExportedIssueRemoteState {
        let request = try Self.request(for: link, token: token)
        guard let destination = request.url else {
            throw IssueStatusCheckError.invalidReference
        }
        let response = try await gateway.perform(
            request,
            metadata: DataEgressRequest(
                operation: .checkLinearIssueStatus,
                destination: DataEgressDestination(url: destination),
                dataClassification: .exportedIssueReference,
                meetingID: link.meetingID,
                consentSource: .explicitIssueStatusCheck,
                providerDisclosure: DataEgressProviderDisclosure(
                    providerID: "api.linear.app")))
        return try Self.parseResponse(response)
    }

    static func request(
        for link: ExportedIssueLink,
        token: String
    ) throws -> URLRequest {
        guard let identifier = link.linearIdentifier else {
            throw IssueStatusCheckError.invalidReference
        }
        var request = URLRequest(url: URL(string: "https://api.linear.app/graphql")!)
        request.httpMethod = "POST"
        request.setValue(token, forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "query": """
                query IssueState($id: String!) {
                  issue(id: $id) { identifier state { name type } }
                }
                """,
            "variables": [
                "id": identifier
            ]
        ])
        return request
    }

    static func parseResponse(
        _ response: DataEgressResponse
    ) throws -> ExportedIssueRemoteState {
        switch response.statusCode {
        case 200..<300:
            return try parsePayload(response.data)
        case 400:
            if let parsed = try? JSONDecoder().decode(GraphQLResponse.self, from: response.data),
               let firstError = parsed.errors?.first {
                throw classifyGraphQLError(firstError)
            }
            throw IssueStatusCheckError.requestFailed(status: 400)
        case 401, 403:
            throw IssueStatusCheckError.authenticationFailed(status: response.statusCode)
        case 429:
            let retry = response.headers["retry-after"].flatMap(Int.init).flatMap { $0 >= 0 ? $0 : nil }
            throw IssueStatusCheckError.rateLimited(retryAfterSeconds: retry)
        default:
            throw IssueStatusCheckError.requestFailed(status: response.statusCode)
        }
    }

    private struct GraphQLResponse: Decodable {
        let data: DataBox?
        let errors: [GraphQLErrorEntry]?
    }
    private struct GraphQLErrorEntry: Decodable {
        let message: String?
        let extensions: GraphQLErrorExtensions?
    }
    private struct GraphQLErrorExtensions: Decodable {
        let code: String?
    }
    private struct DataBox: Decodable {
        let issue: IssueNode?
    }
    private struct IssueNode: Decodable {
        let state: IssueStateNode?
    }
    private struct IssueStateNode: Decodable {
        let type: String?
    }

    static func parsePayload(_ data: Data) throws -> ExportedIssueRemoteState {
        guard let parsed = try? JSONDecoder().decode(GraphQLResponse.self, from: data) else {
            throw IssueStatusCheckError.malformedResponse
        }
        if let firstError = parsed.errors?.first {
            throw classifyGraphQLError(firstError)
        }
        guard let dataBox = parsed.data else {
            throw IssueStatusCheckError.malformedResponse
        }
        guard let issue = dataBox.issue else {
            throw IssueStatusCheckError.notFound
        }
        guard let rawType = issue.state?.type?.trimmingCharacters(in: .whitespacesAndNewlines),
              !rawType.isEmpty
        else { throw IssueStatusCheckError.malformedResponse }

        switch rawType.lowercased() {
        case "completed":
            return .completed
        case "canceled", "cancelled":
            return .canceled
        case "backlog", "unstarted", "started", "triage":
            return .open
        default:
            return .unknown
        }
    }

    private static func classifyGraphQLError(
        _ entry: GraphQLErrorEntry
    ) -> IssueStatusCheckError {
        let code = entry.extensions?.code?.uppercased() ?? ""
        let message = entry.message?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let lowered = message.lowercased()
        if code == "AUTHENTICATION_ERROR" || lowered.contains("authentication") {
            return .authenticationFailed(status: 401)
        }
        if code == "RATELIMITED" || lowered.contains("rate limit") {
            return .rateLimited(retryAfterSeconds: nil)
        }
        if code == "NOT_FOUND" || lowered.contains("entity not found") || lowered.contains("not found") {
            return .notFound
        }
        return .graphQLError(message.isEmpty ? "Unknown Linear error" : message)
    }
}
