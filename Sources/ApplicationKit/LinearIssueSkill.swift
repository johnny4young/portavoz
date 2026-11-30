import Foundation
import PortavozCore

/// Validated Linear team identifier (UUID or team ID token) entered by the user.
public struct LinearTeamID: Equatable, Hashable, Sendable {
    public let rawValue: String

    public init?(_ raw: String) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 2, trimmed.count <= 64 else { return nil }
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_"))
        guard trimmed.unicodeScalars.allSatisfy({ $0.isASCII && allowed.contains($0) }) else {
            return nil
        }
        self.rawValue = trimmed
    }
}

/// Immutable Linear issue payload approved in one review-first confirmation sheet.
/// Credentials and the returned issue URL never enter this value or durable receipts.
public struct LinearIssueDraft: Equatable, Sendable {
    public static let destinationHost = "api.linear.app"

    public let meetingID: MeetingID
    public let actionItemID: UUID
    public let teamID: LinearTeamID
    public let title: String
    public let description: String
    public let citations: [GitHubIssueCitation]

    public init(
        meetingID: MeetingID,
        actionItemID: UUID,
        teamID: LinearTeamID,
        title: String,
        description: String,
        citations: [GitHubIssueCitation]
    ) {
        self.meetingID = meetingID
        self.actionItemID = actionItemID
        self.teamID = teamID
        self.title = title
        self.description = description
        self.citations = citations
    }

    public var isValid: Bool {
        let normalizedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return !normalizedTitle.isEmpty
            && normalizedTitle == title
            && title.count <= GitHubIssueDraft.maximumTitleLength
            && !description.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && description.count <= GitHubIssueDraft.maximumBodyLength
            && !citations.isEmpty
            && citations.count <= GitHubIssueDraft.maximumCitationCount
            && citations.allSatisfy {
                $0.timestamp.isFinite
                    && $0.timestamp >= 0
                    && $0.timestamp <= GitHubIssueCitation.maximumTimestamp
                    && !$0.speaker.isEmpty
                    && !$0.excerpt.isEmpty
                    && $0.excerpt.count <= GitHubIssueDraft.maximumCitationLength
            }
    }
}

public enum LinearIssueSkillError: Error, Equatable, CategorizedFailure {
    case invalidTeamID
    case authenticationRejected
    case requestRejected
    case meetingOrSummaryNotFound
    case actionItemUnavailable
    case staleSummary
    case citationsUnavailable
    case invalidDraft
    case outcomeUnknown

    public var category: FailureCategory {
        switch self {
        case .invalidTeamID, .authenticationRejected, .requestRejected: .recoverable
        case .meetingOrSummaryNotFound, .invalidDraft: .critical
        case .actionItemUnavailable, .staleSummary, .citationsUnavailable: .degradable
        case .outcomeUnknown: .external
        }
    }
}

public enum LinearIssueCreateSkill {
    public static let id = "linear-issue-create"
    public static let version = 1

    public static let definition = SkillDefinition(
        id: id,
        version: version,
        capabilities: [.readMeetingMaterial, .sendRemote],
        inputDataClasses: [.meetingDetails, .meetingSummary, .transcript],
        subjectKind: .meeting,
        confirmationPolicy: .explicitPerProposal)

    public static func offerKey(
        meetingID: MeetingID,
        actionItemID: UUID
    ) -> String {
        "\(id):\(meetingID.rawValue.uuidString):\(actionItemID.uuidString)"
    }

    public static func idempotencyKey(for draft: LinearIssueDraft) -> String {
        "\(offerKey(meetingID: draft.meetingID, actionItemID: draft.actionItemID)):\(draft.teamID.rawValue.lowercased())"
    }

    public static func proposal(
        id: UUID,
        draft: LinearIssueDraft,
        proposedAt: Date
    ) -> SkillProposal {
        SkillProposal(
            id: id,
            definition: definition,
            subject: .meeting(draft.meetingID),
            requestedCapabilities: [.readMeetingMaterial, .sendRemote],
            requestedInputDataClasses: definition.inputDataClasses,
            arguments: [
                .meeting(draft.meetingID),
                .actionItem(draft.actionItemID),
                .text(draft.teamID.rawValue)
            ],
            proposedAt: proposedAt)
    }

    static func material(
        from arguments: [SkillArgument]
    ) throws -> (
        meetingID: MeetingID,
        actionItemID: UUID,
        teamID: LinearTeamID
    ) {
        guard arguments.allSatisfy(\.isValid) else {
            throw LinearIssueSkillError.invalidDraft
        }
        let meetings = arguments.compactMap { argument -> MeetingID? in
            guard case .meeting(let value) = argument else { return nil }
            return value
        }
        let actionItems = arguments.compactMap { argument -> UUID? in
            guard case .actionItem(let value) = argument else { return nil }
            return value
        }
        let teams = arguments.compactMap { argument -> LinearTeamID? in
            guard case .text(let value) = argument else { return nil }
            return LinearTeamID(value)
        }
        guard meetings.count == 1,
              actionItems.count == 1,
              teams.count == 1
        else { throw LinearIssueSkillError.invalidDraft }
        return (meetings[0], actionItems[0], teams[0])
    }
}

public struct PrepareLinearIssueDraftRequest: Equatable, Sendable {
    public let meetingID: MeetingID
    public let actionItemID: UUID
    public let teamID: String

    public init(
        meetingID: MeetingID,
        actionItemID: UUID,
        teamID: String
    ) {
        self.meetingID = meetingID
        self.actionItemID = actionItemID
        self.teamID = teamID
    }
}

/// Builds one bounded, correction-aware Linear issue draft using the exact same
/// citation and body rules as `PrepareGitHubIssueDraft`.
public struct PrepareLinearIssueDraft: ApplicationUseCase {
    private let library: QueryMeetingLibrary

    public init(library: QueryMeetingLibrary) {
        self.library = library
    }

    public func execute(
        _ request: PrepareLinearIssueDraftRequest
    ) async throws -> LinearIssueDraft {
        guard let teamID = LinearTeamID(request.teamID) else {
            throw LinearIssueSkillError.invalidTeamID
        }
        let material: PrepareGitHubIssueDraft.PreparedIssueMaterial
        do {
            material = try await PrepareGitHubIssueDraft(library: library).prepareMaterial(
                meetingID: request.meetingID,
                actionItemID: request.actionItemID)
        } catch GitHubIssueSkillError.meetingOrSummaryNotFound {
            throw LinearIssueSkillError.meetingOrSummaryNotFound
        } catch GitHubIssueSkillError.staleSummary {
            throw LinearIssueSkillError.staleSummary
        } catch GitHubIssueSkillError.actionItemUnavailable {
            throw LinearIssueSkillError.actionItemUnavailable
        } catch GitHubIssueSkillError.citationsUnavailable {
            throw LinearIssueSkillError.citationsUnavailable
        } catch {
            throw LinearIssueSkillError.invalidDraft
        }
        let draft = LinearIssueDraft(
            meetingID: material.meetingID,
            actionItemID: material.actionItemID,
            teamID: teamID,
            title: material.title,
            description: material.body,
            citations: material.citations)
        guard draft.isValid else { throw LinearIssueSkillError.invalidDraft }
        return draft
    }
}

public protocol LinearIssuePublishing: Sendable {
    func publish(_ draft: LinearIssueDraft) async throws -> URL
}

public struct LinearIssueCreateEffect: SkillEffectPerforming {
    private let draft: LinearIssueDraft
    private let publisher: any LinearIssuePublishing

    public init(
        draft: LinearIssueDraft,
        publisher: any LinearIssuePublishing
    ) {
        self.draft = draft
        self.publisher = publisher
    }

    public func perform(_ proposal: SkillProposal) async throws {
        let material = try LinearIssueCreateSkill.material(
            from: proposal.arguments)
        guard draft.isValid,
              material.meetingID == draft.meetingID,
              material.actionItemID == draft.actionItemID,
              material.teamID == draft.teamID
        else { throw LinearIssueSkillError.invalidDraft }
        _ = try await publisher.publish(draft)
    }
}
