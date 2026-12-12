import Foundation

/// External issue trackers that Portavoz can export action items to and, on
/// explicit user request, check for open/closed status.
public enum ExportedIssueProvider: String, Codable, CaseIterable, Sendable, Equatable {
    case github
    case linear
}

/// Last-known remote status for an issue Portavoz previously exported.
/// Remote status never overwrites local confirmed commitment truth silently.
public enum ExportedIssueRemoteState: String, Codable, CaseIterable, Sendable, Equatable {
    case open
    case closed
    case completed
    case canceled
    case unknown

    public var isRemotelyClosed: Bool {
        switch self {
        case .closed, .completed, .canceled:
            true
        case .open, .unknown:
            false
        }
    }
}

/// Durable local link between an exported meeting action item (and, when
/// confirmed, its commitment) and the external GitHub or Linear issue URL.
public struct ExportedIssueLink: Codable, Equatable, Sendable, Identifiable {
    public let id: ExportedIssueLinkID
    public let meetingID: MeetingID
    public let actionItemID: UUID
    public let commitmentID: CommitmentID?
    public let provider: ExportedIssueProvider
    /// Canonical human-readable identifier (repository#number for GitHub, or team-number key for Linear).
    public let externalRef: String
    public let issueURL: URL
    public let remoteState: ExportedIssueRemoteState
    /// Nil until the user explicitly requests a status check.
    public let remoteStateCheckedAt: Date?
    public let exportedAt: Date
    public let updatedAt: Date

    public init(
        id: ExportedIssueLinkID = ExportedIssueLinkID(),
        meetingID: MeetingID,
        actionItemID: UUID,
        commitmentID: CommitmentID? = nil,
        provider: ExportedIssueProvider,
        externalRef: String,
        issueURL: URL,
        remoteState: ExportedIssueRemoteState = .open,
        remoteStateCheckedAt: Date? = nil,
        exportedAt: Date,
        updatedAt: Date? = nil
    ) {
        self.id = id
        self.meetingID = meetingID
        self.actionItemID = actionItemID
        self.commitmentID = commitmentID
        self.provider = provider
        self.externalRef = externalRef
        self.issueURL = issueURL
        self.remoteState = remoteState
        self.remoteStateCheckedAt = remoteStateCheckedAt
        self.exportedAt = exportedAt
        self.updatedAt = updatedAt ?? exportedAt
    }

    /// Compact reference for badges: `#<number>` for GitHub, or the team key for Linear.
    public var shortRef: String {
        switch provider {
        case .github:
            if let hash = externalRef.lastIndex(of: "#") {
                return String(externalRef[hash...])
            }
            return externalRef
        case .linear:
            return externalRef
        }
    }

    /// Strictly validated GitHub coordinates extracted from `issueURL`.
    public var gitHubCoordinates: (repository: GitHubRepository, number: UInt64)? {
        guard provider == .github else { return nil }
        return Self.parseGitHubIssueURL(issueURL)
    }

    /// Strictly validated Linear issue identifier extracted from `issueURL` or
    /// `externalRef` (ASCII team prefix, hyphen, and positive integer).
    public var linearIdentifier: String? {
        guard provider == .linear else { return nil }
        if let fromURL = Self.parseLinearIssueURL(issueURL) {
            return fromURL
        }
        return Self.validatedLinearIdentifier(externalRef)
    }

    /// Derives the canonical `externalRef` from a validated exported issue URL.
    public static func canonicalExternalRef(
        provider: ExportedIssueProvider,
        issueURL: URL
    ) -> String? {
        switch provider {
        case .github:
            guard let coords = parseGitHubIssueURL(issueURL) else { return nil }
            return "\(coords.repository.rawValue)#\(coords.number)"
        case .linear:
            return parseLinearIssueURL(issueURL)
        }
    }

    public static func parseGitHubIssueURL(
        _ url: URL
    ) -> (repository: GitHubRepository, number: UInt64)? {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.scheme?.lowercased() == "https",
              components.host?.lowercased() == "github.com",
              components.port == nil,
              components.user == nil,
              components.password == nil,
              components.query == nil,
              components.fragment == nil
        else { return nil }
        let segments = components.path.split(separator: "/", omittingEmptySubsequences: false)
        guard segments.count == 5,
              segments[0].isEmpty,
              segments[3] == "issues",
              let number = UInt64(segments[4]),
              number > 0,
              let repository = GitHubRepository("\(segments[1])/\(segments[2])")
        else { return nil }
        return (repository, number)
    }

    public static func parseLinearIssueURL(_ url: URL) -> String? {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.scheme?.lowercased() == "https",
              components.host?.lowercased() == "linear.app",
              components.port == nil,
              components.user == nil,
              components.password == nil,
              components.query == nil,
              components.fragment == nil
        else { return nil }
        let segments = components.path.split(separator: "/", omittingEmptySubsequences: false)
        guard segments.count >= 4,
              segments[0].isEmpty,
              !segments[1].isEmpty,
              segments[1] != ".",
              segments[1] != "..",
              segments[2] == "issue",
              !segments.contains("."),
              !segments.contains("..")
        else { return nil }
        return validatedLinearIdentifier(String(segments[3]))
    }

    private static func validatedLinearIdentifier(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 3, trimmed.count <= 48 else { return nil }
        let parts = trimmed.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 2,
              !parts[0].isEmpty,
              !parts[1].isEmpty,
              parts[0].unicodeScalars.allSatisfy({
                  $0.isASCII && CharacterSet.alphanumerics.contains($0)
              }),
              parts[1].unicodeScalars.allSatisfy({
                  $0.isASCII && CharacterSet.decimalDigits.contains($0)
              }),
              UInt64(parts[1]).map({ $0 > 0 }) == true
        else { return nil }
        return trimmed
    }
}

/// One exported commitment surfaced in a Pre-Meeting Brief for an upcoming
/// meeting with recurring participants or related prior meetings.
public struct ExportedMeetingFollowUp: Codable, Equatable, Sendable, Identifiable {
    public var id: CommitmentID { commitmentID }

    public let commitmentID: CommitmentID
    public let title: String
    public let isDoneLocally: Bool
    public let dueAt: Date?
    public let isOverdue: Bool
    public let ownerName: String?
    public let sourceMeetingID: MeetingID
    public let sourceMeetingTitle: String
    /// Earliest live transcript timestamp (seconds) supporting this commitment.
    public let evidenceTimestamp: TimeInterval?
    public let provider: ExportedIssueProvider
    public let externalRef: String
    public let issueURL: URL
    public let remoteState: ExportedIssueRemoteState
    public let remoteStateCheckedAt: Date?

    public init(
        commitmentID: CommitmentID,
        title: String,
        isDoneLocally: Bool,
        dueAt: Date?,
        isOverdue: Bool,
        ownerName: String?,
        sourceMeetingID: MeetingID,
        sourceMeetingTitle: String,
        evidenceTimestamp: TimeInterval?,
        provider: ExportedIssueProvider,
        externalRef: String,
        issueURL: URL,
        remoteState: ExportedIssueRemoteState,
        remoteStateCheckedAt: Date?
    ) {
        self.commitmentID = commitmentID
        self.title = title
        self.isDoneLocally = isDoneLocally
        self.dueAt = dueAt
        self.isOverdue = isOverdue
        self.ownerName = ownerName
        self.sourceMeetingID = sourceMeetingID
        self.sourceMeetingTitle = sourceMeetingTitle
        self.evidenceTimestamp = evidenceTimestamp
        self.provider = provider
        self.externalRef = externalRef
        self.issueURL = issueURL
        self.remoteState = remoteState
        self.remoteStateCheckedAt = remoteStateCheckedAt
    }

    public var shortRef: String {
        switch provider {
        case .github:
            if let hash = externalRef.lastIndex(of: "#") {
                return String(externalRef[hash...])
            }
            return externalRef
        case .linear:
            return externalRef
        }
    }
}
