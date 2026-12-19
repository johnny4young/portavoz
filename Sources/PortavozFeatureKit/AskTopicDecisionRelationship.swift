import ApplicationKit
import Foundation
import PortavozCore

public struct AskMemoryDecisionConflict: Identifiable, Equatable {
    public let id: DecisionEventID
    public let successorDecisionID: DecisionID
    public let replacedDecisionID: DecisionID
    public let successorStatement: String
    public let replacedStatement: String
    public let occurredAt: Date
    public let citations: [AskCitation]
    public let primaryCitation: AskCitation
}

public enum AskTopicDecisionRelationshipPage {
    public static func prepare(
        _ page: MeetingMemoryGraphFactPage,
        maximumCount: Int
    ) -> ([AskMemoryDecisionConflict], AskMemoryDisclosure)? {
        guard page.facts.count <= maximumCount,
              let synthesis = AskGraphFactSynthesisPage(page: page)
        else { return nil }
        let changes = synthesis.facts.compactMap(prepareChange)
        guard changes.count == synthesis.facts.count else { return nil }
        return (
            changes,
            AskMemoryDisclosure(
                hasMore: synthesis.hasMore,
                omittedStaleCount: synthesis.omittedStaleCount,
                omittedUnavailableCount: synthesis.omittedUnavailableCount))
    }

    private static func prepareChange(
        _ evidence: AskGraphFactSynthesisEvidence
    ) -> AskMemoryDecisionConflict? {
        let fact = evidence.fact
        guard case .decisionRelationship(let eventID) = fact.id,
              fact.kind == .decisionSupersededDecision,
              case .decision(let successorID) = fact.subject,
              case .decision(let replacedID) = fact.object,
              successorID != replacedID,
              fact.status == .confirmed,
              !fact.subjectText.trimmingCharacters(
                  in: .whitespacesAndNewlines).isEmpty,
              !fact.objectText.trimmingCharacters(
                  in: .whitespacesAndNewlines).isEmpty,
              evidence.sourceSegments.count >= 2,
              let primary = evidence.sourceSegments.first(where: {
                  $0.segmentID == fact.primaryEvidenceSegmentID
              })
        else { return nil }
        return AskMemoryDecisionConflict(
            id: eventID,
            successorDecisionID: successorID,
            replacedDecisionID: replacedID,
            successorStatement: fact.subjectText,
            replacedStatement: fact.objectText,
            occurredAt: fact.occurredAt,
            citations: evidence.sourceSegments,
            primaryCitation: primary)
    }
}
