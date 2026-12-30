import ApplicationKit
import Foundation
import PortavozCore

enum MeetingDetailSkillExecutionResult: Equatable, Sendable {
    case succeeded(outputURL: URL?)
    case retryableFailure(String)
    /// A remote mutation may have completed. Automatic and in-sheet retry are
    /// both forbidden; an optional URL is only available when the provider
    /// responded before local settlement failed.
    case outcomeUnknown(message: String, outputURL: URL?)
}

/// Narrow read/write contract for one Meeting Detail feature instance.
/// Platform capabilities stay behind `AppServices`; the model sees only
/// application requests, read projections, and typed results.
@MainActor
protocol MeetingDetailModelClient: AnyObject {
    func observeMeetingReview(
        _ meetingID: MeetingID
    ) -> AsyncStream<MeetingReviewUpdate>

    func renameMeetingDetailMeeting(_ meeting: Meeting) async throws
    func renameMeetingDetailSpeaker(_ speaker: Speaker) async throws
    func applyMeetingDetailSpeakerRenameToSummary(
        meetingID: MeetingID, from oldName: String, to newName: String
    ) async throws -> Int?
    func correctMeetingDetailTranscript(
        _ request: CorrectMeetingTranscriptRequest
    ) async throws -> CorrectMeetingTranscriptResult
    func restructureMeetingDetailTranscript(
        _ request: RestructureMeetingTranscriptRequest
    ) async throws -> RestructureMeetingTranscriptResult
    func findMeetingDetailPeople(matchingAlias alias: String) async throws -> [Person]
    func linkMeetingDetailSpeaker(
        _ request: LinkObservedSpeakerRequest
    ) async throws -> ConfirmedPersonLink
    func setMeetingDetailActionItem(_ id: UUID, done: Bool) async throws
    func confirmMeetingDetailCommitment(
        _ request: ConfirmMeetingCommitmentRequest
    ) async throws -> Commitment
    func reviewMeetingDetailCommitment(
        _ request: ReviewMeetingCommitmentRequest
    ) async throws
    func setMeetingDetailSummaryClaimFeedback(
        _ feedback: SummaryClaimFeedback?,
        for claimID: SummaryClaimID,
        meetingID: MeetingID
    ) async throws
    func confirmMeetingDetailDecision(
        _ request: ConfirmDecisionAboutTopicRequest
    ) async throws -> DecisionAboutTopicOutcome
    func retractMeetingDetailDecisionTopic(
        _ retraction: DecisionTopicLinkRetraction
    ) async throws
    func meetingDetailDecisionConfirmations(
        for observationIDs: [SummaryDecisionID]
    ) async throws -> [DecisionObservationConfirmationState]
    func meetingDetailLinkableTopics() async throws -> [LinkableTopic]
    func meetingDetailSkillOffers(
        meetingID: MeetingID,
        hasSummary: Bool
    ) async throws -> [MeetingSkillOffer]
    func meetingDetailSkillReceipts(
        meetingID: MeetingID
    ) async throws -> [MeetingSkillReceipt]
    func meetingDetailSkillPreview(
        _ offer: MeetingSkillOffer,
        destination: String?
    ) async throws -> MeetingSkillPreview
    func performMeetingDetailSkill(
        _ offer: MeetingSkillOffer,
        proposalID: UUID,
        proposedAt: Date,
        preview: MeetingSkillPreview,
        destination: String?
    ) async throws -> MeetingDetailSkillExecutionResult
    func prepareMeetingDetailGitHubIssueDraft(
        _ request: PrepareGitHubIssueDraftRequest
    ) async throws -> GitHubIssueDraft
    func performMeetingDetailGitHubIssue(
        _ draft: GitHubIssueDraft,
        proposalID: UUID,
        proposedAt: Date
    ) async throws -> MeetingDetailSkillExecutionResult
    func prepareMeetingDetailLinearIssueDraft(
        _ request: PrepareLinearIssueDraftRequest
    ) async throws -> LinearIssueDraft
    func performMeetingDetailLinearIssue(
        _ draft: LinearIssueDraft,
        proposalID: UUID,
        proposedAt: Date
    ) async throws -> MeetingDetailSkillExecutionResult
    func hasLinearToken() async -> Bool
    func saveLinearToken(_ token: String) async throws
    func dismissMeetingDetailSkillOffer(_ offer: MeetingSkillOffer) async throws
    func deleteMeetingDetailCompanionCard(_ id: UUID) async throws
    func deleteMeetingDetail(_ id: MeetingID) async throws
    func retryMeetingDetailProcessing(_ meetingID: MeetingID) async throws
    func prepareMeetingDetailDocument(
        _ meetingID: MeetingID,
        format: MeetingDocumentFormat,
        options: MeetingDocumentOptions
    ) async throws -> PreparedMeetingDocument
    func publishMeetingDetailGist(
        _ meetingID: MeetingID,
        options: MeetingDocumentOptions
    ) async throws -> URL
    func meetingDetailNameSuggestions(
        _ meetingID: MeetingID
    ) async throws -> [MeetingNameSuggestion]
    func meetingDetailVoiceSuggestions(
        _ meetingID: MeetingID
    ) async throws -> [MeetingVoiceSuggestion]
    func meetingDetailDeterministicNameSuggestions(
        _ meetingID: MeetingID
    ) async throws -> [MeetingNameSuggestion]
    func meetingDetailSpeakerNameProposals(
        _ meetingID: MeetingID
    ) async throws -> [SpeakerNameProposal]
    func resolveMeetingDetailAutomaticSpeakerName(
        _ request: ResolveAutomaticSpeakerNameRequest
    ) async throws -> SpeakerRenameSummaryOutcome
    func declineMeetingDetailSpeakerNameProposal(
        meetingID: MeetingID,
        speakerID: SpeakerID
    ) async throws
    func removeMeetingDetailSpeakerNameProposal(
        meetingID: MeetingID,
        speakerID: SpeakerID
    ) async throws
    func meetingDetailVoiceMergeSuggestions(
        _ meetingID: MeetingID
    ) async throws -> [MeetingVoiceMergeSuggestion]
    func mergeMeetingDetailVoices(_ request: MergeMeetingVoicesRequest) async throws -> Int
    func meetingDetailCalendarLink(_ meetingID: MeetingID, near date: Date) async throws -> MeetingDetailCalendarLink
    /// nil when the calendar may not be read.
    func meetingDetailCalendarEvents(near date: Date, linkedID: String?) async -> [UpcomingEvent]?
    func linkMeetingDetailCalendarEvent(_ eventID: String?, to meetingID: MeetingID) async throws
    func meetingDetailMetadataSuggestions(
        _ request: SuggestMeetingReviewMetadataRequest
    ) async throws -> MeetingReviewMetadataSuggestions
    func prepareMeetingDetailPlayback(
        _ request: PrepareMeetingPlaybackRequest
    ) async throws -> PreparedMeetingPlayback?
    func meetingDetailPlaybackPosition(_ meetingID: MeetingID) async throws -> MeetingPlaybackPosition?
    func saveMeetingDetailPlaybackPosition(_ position: MeetingPlaybackPosition) async throws
    func canCompressMeetingDetailAudio(relativeAudioDirectory: String) async throws -> Bool
    /// Throws `MeetingAudioPlaybackLeaseError.removalInProgress` while the audio is being removed.
    func acquireMeetingAudioPlaybackLease(
        relativeAudioDirectory: String
    ) throws -> OwnedMeetingAudioLease?
    func compressMeetingDetailAudio(
        _ request: CompressMeetingAudioRequest
    ) async throws -> MeetingAudioCompressionResult
    func trimMeetingDetailAudioTail(
        _ request: TrimMeetingAudioTailRequest
    ) async throws -> TimeInterval
    func exportMeetingDetailAudioClip(
        _ request: ExportMeetingAudioClipRequest
    ) async throws
    func canRememberMeetingDetailVoice(named name: String) async -> Bool
    func rememberMeetingDetailVoice(
        meetingID: MeetingID,
        speakerID: SpeakerID,
        consent: VoiceConsent
    ) async throws -> ManageMeetingVoiceMemoryResult
    func requestMeetingDetailSearchReindex()
    func requestMeetingDetailMemoryGraphReindex()
    func meetingDetailMergeCandidate(_ meetingID: MeetingID) async throws -> MeetingMergeCandidate?
    func meetingDetailMergePeers(_ meetingID: MeetingID) async throws -> [MeetingMergeCandidateInput]
    func dismissMeetingDetailMergeSuggestion(firstID: MeetingID, secondID: MeetingID) async throws
    func meetingDetailMergePreflight(
        firstID: MeetingID,
        secondID: MeetingID
    ) async throws -> MeetingMergePreflightSummary
    func mergeMeetings(firstID: MeetingID, secondID: MeetingID) async throws -> MeetingMergeResult
}

extension MeetingDetailModelClient {
    func meetingDetailVoiceMergeSuggestions(
        _ meetingID: MeetingID
    ) async throws -> [MeetingVoiceMergeSuggestion] { [] }

    func mergeMeetingDetailVoices(_ request: MergeMeetingVoicesRequest) async throws -> Int { 0 }

    func meetingDetailCalendarLink(
        _ meetingID: MeetingID, near date: Date
    ) async throws -> MeetingDetailCalendarLink {
        MeetingDetailCalendarLink()
    }

    func meetingDetailCalendarEvents(near date: Date, linkedID: String?) async -> [UpcomingEvent]? { nil }

    func linkMeetingDetailCalendarEvent(_ eventID: String?, to meetingID: MeetingID) async throws {}

    func acquireMeetingAudioPlaybackLease(
        relativeAudioDirectory: String
    ) -> OwnedMeetingAudioLease? { nil }

    func prepareMeetingDetailLinearIssueDraft(
        _ request: PrepareLinearIssueDraftRequest
    ) async throws -> LinearIssueDraft {
        throw LinearIssueSkillError.citationsUnavailable
    }

    func performMeetingDetailLinearIssue(
        _ draft: LinearIssueDraft,
        proposalID: UUID,
        proposedAt: Date
    ) async throws -> MeetingDetailSkillExecutionResult {
        throw LinearIssueSkillError.invalidDraft
    }

    func hasLinearToken() async -> Bool { true }

    func saveLinearToken(_ token: String) async throws {}

    func meetingDetailMergeCandidate(_ meetingID: MeetingID) async throws -> MeetingMergeCandidate? { nil }

    func meetingDetailMergePeers(_ meetingID: MeetingID) async throws -> [MeetingMergeCandidateInput] { [] }

    func dismissMeetingDetailMergeSuggestion(firstID: MeetingID, secondID: MeetingID) async throws {}

    func meetingDetailMergePreflight(
        firstID: MeetingID,
        secondID: MeetingID
    ) async throws -> MeetingMergePreflightSummary {
        throw MergeMeetingsError.unavailable("merge unavailable")
    }

    func mergeMeetings(firstID: MeetingID, secondID: MeetingID) async throws -> MeetingMergeResult {
        throw MergeMeetingsError.unavailable("merge unavailable")
    }
}

/// Synchronous, Sendable lease handle released on playback invalidation or deinit.
struct OwnedMeetingAudioLease: Sendable {
    let token: MeetingAudioLeaseToken
    let release: @Sendable () -> Void

    static func acquire(
        from registry: MeetingAudioPlaybackLeaseRegistry,
        relativeAudioDirectory: String
    ) throws -> OwnedMeetingAudioLease {
        guard let token = registry.acquire(relativeAudioDirectory: relativeAudioDirectory) else {
            throw MeetingAudioPlaybackLeaseError.removalInProgress
        }
        return OwnedMeetingAudioLease(token: token, release: { registry.release(token) })
    }
}
