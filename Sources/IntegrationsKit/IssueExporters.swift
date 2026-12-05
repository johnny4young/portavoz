import Foundation
import PortavozCore

/// Action items → dev trackers (M8). Publishing sends meeting content
/// OFF the device, so every entry point is an explicit, labeled action
/// (D8); callers inject tokens from the platform secret adapter.
public enum IssueExporterError: Error, LocalizedError {
    case invalidRepository
    case authenticationFailed
    case graphQLError(String)
    case requestFailed(status: Int, body: String)
    case malformedResponse

    public var errorDescription: String? {
        switch self {
        case .invalidRepository:
            return "invalid GitHub repository; use owner/name"
        case .authenticationFailed:
            return "the tracker rejected the API key"
        case .graphQLError(let message):
            return "the tracker rejected the request: \(message)"
        case .requestFailed(let status, let body):
            return "the tracker responded \(status): \(body)"
        case .malformedResponse:
            return "tracker response did not include a valid issue URL"
        }
    }
}

// MARK: - GitHub Issues

public struct GitHubIssuesExporter: Sendable {
    private let repository: String
    private let token: String
    private let gateway: any DataEgressGateway

    /// - Parameter repository: `owner/name`.
    public init(
        repository: String,
        token: String,
        gateway: any DataEgressGateway
    ) {
        self.repository = repository
        self.token = token
        self.gateway = gateway
    }

    /// Creates one issue per action item; returns its URL.
    public func publish(
        _ item: ActionItem,
        meetingID: MeetingID,
        meetingTitle: String,
        ownerName: String? = nil
    ) async throws -> URL {
        try await publish(
            title: item.text,
            body: Self.body(
                item: item,
                meetingTitle: meetingTitle,
                ownerName: ownerName),
            meetingID: meetingID)
    }

    /// Publishes the exact title and body the caller already presented. The
    /// exporter never reconstructs reviewed material after confirmation.
    public func publish(
        title: String,
        body: String,
        meetingID: MeetingID
    ) async throws -> URL {
        guard let canonicalRepository = GitHubRepository(repository) else {
            throw IssueExporterError.invalidRepository
        }
        let request = try Self.request(
            title: title,
            body: body,
            repository: canonicalRepository.rawValue,
            token: token)
        guard let destination = request.url else {
            throw IssueExporterError.invalidRepository
        }
        let response = try await gateway.perform(
            request,
            metadata: DataEgressRequest(
                operation: .createGitHubIssue,
                destination: DataEgressDestination(url: destination),
                dataClassification: .meetingActionItem,
                meetingID: meetingID,
                consentSource: .explicitGitHubIssuePublish,
                providerDisclosure: DataEgressProviderDisclosure(
                    providerID: "api.github.com")))
        guard response.statusCode == 201 else {
            throw IssueExporterError.requestFailed(
                status: response.statusCode,
                body: String(data: response.data.prefix(200), encoding: .utf8) ?? "")
        }
        return try Self.parseResponse(
            response.data,
            expectedRepository: canonicalRepository)
    }

    static func request(
        item: ActionItem, meetingTitle: String, ownerName: String?,
        repository: String, token: String
    ) throws -> URLRequest {
        try request(
            title: item.text,
            body: Self.body(
                item: item,
                meetingTitle: meetingTitle,
                ownerName: ownerName),
            repository: repository,
            token: token)
    }

    static func request(
        title: String,
        body: String,
        repository: String,
        token: String
    ) throws -> URLRequest {
        guard let repository = GitHubRepository(repository) else {
            throw IssueExporterError.invalidRepository
        }
        var components = URLComponents()
        components.scheme = "https"
        components.host = "api.github.com"
        components.path = "/repos/\(repository.owner)/\(repository.name)/issues"
        guard let endpoint = components.url else {
            throw IssueExporterError.invalidRepository
        }
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "title": title,
            "body": body
        ])
        return request
    }

    static func parseResponse(
        _ data: Data,
        expectedRepository: GitHubRepository? = nil
    ) throws -> URL {
        struct IssueResponse: Decodable { let html_url: String }
        guard
            let parsed = try? JSONDecoder().decode(IssueResponse.self, from: data),
            let url = URL(string: parsed.html_url),
            let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
            components.scheme == "https",
            components.host == "github.com",
            components.port == nil,
            components.user == nil,
            components.password == nil,
            components.query == nil,
            components.fragment == nil,
            url.pathComponents.count == 5,
            url.pathComponents[3] == "issues",
            UInt64(url.pathComponents[4]).map({ $0 > 0 }) == true
        else { throw IssueExporterError.malformedResponse }
        // GitHub resolves owner/name case-insensitively and answers with its
        // canonical casing, so an exact match would hide a created issue.
        if let expectedRepository {
            guard url.pathComponents[1].caseInsensitiveCompare(expectedRepository.owner) == .orderedSame,
                  url.pathComponents[2].caseInsensitiveCompare(expectedRepository.name) == .orderedSame
            else { throw IssueExporterError.malformedResponse }
        }
        return url
    }

    static func body(item: ActionItem, meetingTitle: String, ownerName: String?) -> String {
        var lines = ["Meeting action item **\(meetingTitle)**."]
        if let ownerName {
            lines.append("Agreed owner: \(ownerName).")
        }
        lines.append("_Created by Portavoz._")
        return lines.joined(separator: "\n\n")
    }
}

// MARK: - Linear

public struct LinearExporter: Sendable {
    private let teamID: String
    private let token: String
    private let gateway: any DataEgressGateway

    public init(
        teamID: String,
        token: String,
        gateway: any DataEgressGateway
    ) {
        self.teamID = teamID
        self.token = token
        self.gateway = gateway
    }

    public func publish(
        _ item: ActionItem,
        meetingID: MeetingID,
        meetingTitle: String,
        ownerName: String? = nil
    ) async throws -> URL {
        try await publish(
            title: item.text,
            description: GitHubIssuesExporter.body(
                item: item, meetingTitle: meetingTitle, ownerName: ownerName),
            meetingID: meetingID)
    }

    /// Publishes the exact title and description the caller already presented.
    /// The exporter never reconstructs reviewed material after confirmation.
    public func publish(
        title: String,
        description: String,
        meetingID: MeetingID
    ) async throws -> URL {
        let request = try Self.request(
            title: title, description: description,
            teamID: teamID, token: token)
        guard let destination = request.url else {
            throw IssueExporterError.malformedResponse
        }
        let response = try await gateway.perform(
            request,
            metadata: DataEgressRequest(
                operation: .createLinearIssue,
                destination: DataEgressDestination(url: destination),
                dataClassification: .meetingActionItem,
                meetingID: meetingID,
                consentSource: .explicitLinearIssuePublish,
                providerDisclosure: DataEgressProviderDisclosure(
                    providerID: "api.linear.app")))
        guard (200..<300).contains(response.statusCode) else {
            throw IssueExporterError.requestFailed(
                status: response.statusCode,
                body: String(data: response.data.prefix(200), encoding: .utf8) ?? "")
        }
        return try Self.parseResponse(response.data)
    }

    static func request(
        item: ActionItem, meetingTitle: String, ownerName: String?,
        teamID: String, token: String
    ) throws -> URLRequest {
        try request(
            title: item.text,
            description: GitHubIssuesExporter.body(
                item: item, meetingTitle: meetingTitle, ownerName: ownerName),
            teamID: teamID,
            token: token)
    }

    static func request(
        title: String,
        description: String,
        teamID: String,
        token: String
    ) throws -> URLRequest {
        var request = URLRequest(url: URL(string: "https://api.linear.app/graphql")!)
        request.httpMethod = "POST"
        // Linear personal API keys go bare in Authorization (no Bearer).
        request.setValue(token, forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "query": """
                mutation IssueCreate($input: IssueCreateInput!) {
                  issueCreate(input: $input) { success issue { url } }
                }
                """,
            "variables": [
                "input": [
                    "teamId": teamID,
                    "title": title,
                    "description": description
                ]
            ]
        ])
        return request
    }

    // Flat Decodable DTOs for the GraphQL response (nesting <= 1).
    private struct GraphQLResponse: Decodable {
        let data: DataBox?
        let errors: [GraphQLErrorEntry]?
    }
    private struct GraphQLErrorEntry: Decodable {
        let message: String
    }
    private struct DataBox: Decodable {
        let issueCreate: IssueCreate?
    }
    private struct IssueCreate: Decodable {
        let success: Bool
        let issue: Issue?
    }
    private struct Issue: Decodable { let url: String }

    static func parseResponse(_ data: Data) throws -> URL {
        guard let parsed = try? JSONDecoder().decode(GraphQLResponse.self, from: data) else {
            throw IssueExporterError.malformedResponse
        }
        if let firstError = parsed.errors?.first?.message, !firstError.isEmpty {
            throw IssueExporterError.graphQLError(firstError)
        }
        guard
            let issueCreate = parsed.data?.issueCreate,
            issueCreate.success,
            let raw = issueCreate.issue?.url,
            let url = URL(string: raw),
            let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
            components.scheme == "https",
            components.host == "linear.app",
            components.port == nil,
            components.user == nil,
            components.password == nil,
            components.query == nil,
            components.fragment == nil,
            url.pathComponents.count >= 4,
            url.pathComponents[2] == "issue",
            !url.pathComponents.contains("."),
            !url.pathComponents.contains("..")
        else { throw IssueExporterError.malformedResponse }
        return url
    }
}
