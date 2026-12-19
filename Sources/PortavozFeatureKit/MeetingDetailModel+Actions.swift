import ApplicationKit
import Foundation
import PortavozCore

extension MeetingDetailModel {
    public struct SkillExecutionContext {
        public let proposalID: UUID
        public let proposedAt: Date
        public let preview: MeetingSkillPreview
        public let destination: String?

        public init(
            proposalID: UUID,
            proposedAt: Date,
            preview: MeetingSkillPreview,
            destination: String? = nil
        ) {
            self.proposalID = proposalID
            self.proposedAt = proposedAt
            self.preview = preview
            self.destination = destination
        }
    }

    public struct GitHubIssueExecutionContext {
        public let draft: GitHubIssueDraft
        public let proposalID: UUID
        public let proposedAt: Date

        public init(draft: GitHubIssueDraft, proposalID: UUID, proposedAt: Date) {
            self.draft = draft
            self.proposalID = proposalID
            self.proposedAt = proposedAt
        }
    }

    public struct LinearIssueExecutionContext {
        public let draft: LinearIssueDraft
        public let proposalID: UUID
        public let proposedAt: Date

        public init(draft: LinearIssueDraft, proposalID: UUID, proposedAt: Date) {
            self.draft = draft
            self.proposalID = proposalID
            self.proposedAt = proposedAt
        }
    }

    public enum CommitmentAction {
        case confirm(ConfirmMeetingCommitmentRequest)
        case review(ReviewMeetingCommitmentRequest)
    }

    public enum EditingAction {
        case renameMeeting(Meeting, title: String)
        case acceptNameSuggestion(Speaker, name: String)
        case acceptVoiceSuggestion(Speaker, name: String)
        case renameSpeaker(Speaker, name: String)
        case resolveAutomaticName(SpeakerID, ResolveAutomaticSpeakerNameAction)
        case correctTranscript(CorrectMeetingTranscriptRequest)
        case restructureTranscript(RestructureMeetingTranscriptRequest)
        case findCanonicalPeople(Speaker, source: PersonAliasSource)
        case linkCanonicalPerson(
            Speaker,
            source: PersonAliasSource,
            selection: CanonicalPersonSelection)
    }

    public enum ArtifactAction {
        case setActionItem(UUID, done: Bool)
        case commitment(CommitmentAction)
        case setSummaryClaimFeedback(SummaryClaimID, SummaryClaimFeedback?)
        case removeCompanionCard(UUID)
        case confirmDecision(ConfirmDecisionAboutTopicRequest)
        case retractDecisionTopic(DecisionTopicLinkRetraction)
        case performSkill(MeetingSkillOffer, SkillExecutionContext)
        case performGitHubIssue(GitHubIssueExecutionContext)
        case performLinearIssue(LinearIssueExecutionContext)
        case dismissSkillOffer(MeetingSkillOffer)
    }

    public enum ContentAction {
        case editing(EditingAction)
        case artifact(ArtifactAction)
    }

    public enum MaintenanceAction {
        case deleteMeeting
        case retryProcessing
    }

    public enum PreparationAction {
        case prepareDocument(MeetingDocumentFormat, MeetingDocumentOptions)
        case publishGist(MeetingDocumentOptions)
        case loadNameSuggestions
        case loadVoiceSuggestions
        case loadMetadataSuggestions
        case loadDecisionConfirmations
        case loadSkillOffers
        case prepareGitHubIssue(PrepareGitHubIssueDraftRequest)
        case prepareLinearIssue(PrepareLinearIssueDraftRequest)
    }

    public enum AudioAction {
        case loadPlayback
        case refreshCompressionPermission
        case compressAudio
        case trimTrailingSilence
        case exportAudioClip(ClosedRange<TimeInterval>, to: URL)
        case checkVoiceMemoryOffer(name: String)
        case rememberVoice(SpeakerID, consent: VoiceConsent)
    }

    public enum ReviewAction {
        case maintenance(MaintenanceAction)
        case preparation(PreparationAction)
        case audio(AudioAction)
    }

    public enum Action {
        case content(ContentAction)
        case review(ReviewAction)
        case searchableContentChanged

        public static func renameMeeting(_ meeting: Meeting, title: String) -> Self {
            .content(.editing(.renameMeeting(meeting, title: title)))
        }

        public static func acceptNameSuggestion(_ speaker: Speaker, name: String) -> Self {
            .content(.editing(.acceptNameSuggestion(speaker, name: name)))
        }

        public static func acceptVoiceSuggestion(_ speaker: Speaker, name: String) -> Self {
            .content(.editing(.acceptVoiceSuggestion(speaker, name: name)))
        }

        public static func renameSpeaker(_ speaker: Speaker, name: String) -> Self {
            .content(.editing(.renameSpeaker(speaker, name: name)))
        }

        public static func undoAutomaticName(_ speakerID: SpeakerID) -> Self {
            .content(.editing(.resolveAutomaticName(speakerID, .undo)))
        }

        public static func keepAutomaticName(_ speakerID: SpeakerID) -> Self {
            .content(.editing(.resolveAutomaticName(speakerID, .keep)))
        }

        public static func correctTranscript(
            _ request: CorrectMeetingTranscriptRequest
        ) -> Self {
            .content(.editing(.correctTranscript(request)))
        }

        public static func restructureTranscript(
            _ request: RestructureMeetingTranscriptRequest
        ) -> Self {
            .content(.editing(.restructureTranscript(request)))
        }

        public static func findCanonicalPeople(
            _ speaker: Speaker,
            source: PersonAliasSource
        ) -> Self {
            .content(.editing(.findCanonicalPeople(speaker, source: source)))
        }

        public static func linkCanonicalPerson(
            _ speaker: Speaker,
            source: PersonAliasSource,
            selection: CanonicalPersonSelection
        ) -> Self {
            .content(.editing(.linkCanonicalPerson(
                speaker,
                source: source,
                selection: selection)))
        }

        public static func setActionItem(_ id: UUID, done: Bool) -> Self {
            .content(.artifact(.setActionItem(id, done: done)))
        }

        public static func confirmCommitment(
            _ request: ConfirmMeetingCommitmentRequest
        ) -> Self {
            .content(.artifact(.commitment(.confirm(request))))
        }

        public static func reviewCommitment(
            _ request: ReviewMeetingCommitmentRequest
        ) -> Self {
            .content(.artifact(.commitment(.review(request))))
        }

        public static func setSummaryClaimFeedback(
            _ claimID: SummaryClaimID,
            _ feedback: SummaryClaimFeedback?
        ) -> Self {
            .content(.artifact(.setSummaryClaimFeedback(claimID, feedback)))
        }

        public static func removeCompanionCard(_ id: UUID) -> Self {
            .content(.artifact(.removeCompanionCard(id)))
        }

        public static func confirmDecision(
            _ request: ConfirmDecisionAboutTopicRequest
        ) -> Self {
            .content(.artifact(.confirmDecision(request)))
        }

        public static func retractDecisionTopic(
            _ retraction: DecisionTopicLinkRetraction
        ) -> Self {
            .content(.artifact(.retractDecisionTopic(retraction)))
        }

        public static func performSkill(
            _ offer: MeetingSkillOffer,
            proposalID: UUID,
            proposedAt: Date,
            preview: MeetingSkillPreview,
            destination: String?
        ) -> Self {
            .content(.artifact(.performSkill(
                offer,
                SkillExecutionContext(
                    proposalID: proposalID,
                    proposedAt: proposedAt,
                    preview: preview,
                    destination: destination))))
        }

        public static func dismissSkillOffer(_ offer: MeetingSkillOffer) -> Self {
            .content(.artifact(.dismissSkillOffer(offer)))
        }

        public static func performGitHubIssue(
            _ draft: GitHubIssueDraft,
            proposalID: UUID,
            proposedAt: Date
        ) -> Self {
            .content(.artifact(.performGitHubIssue(
                GitHubIssueExecutionContext(
                    draft: draft,
                    proposalID: proposalID,
                    proposedAt: proposedAt))))
        }

        public static func prepareGitHubIssue(
            _ request: PrepareGitHubIssueDraftRequest
        ) -> Self {
            .review(.preparation(.prepareGitHubIssue(request)))
        }

        public static func performLinearIssue(
            _ draft: LinearIssueDraft,
            proposalID: UUID,
            proposedAt: Date
        ) -> Self {
            .content(.artifact(.performLinearIssue(
                LinearIssueExecutionContext(
                    draft: draft,
                    proposalID: proposalID,
                    proposedAt: proposedAt))))
        }

        public static func prepareLinearIssue(
            _ request: PrepareLinearIssueDraftRequest
        ) -> Self {
            .review(.preparation(.prepareLinearIssue(request)))
        }

        public static var loadSkillOffers: Self {
            .review(.preparation(.loadSkillOffers))
        }

        public static var loadDecisionConfirmations: Self {
            .review(.preparation(.loadDecisionConfirmations))
        }

        public static var deleteMeeting: Self { .review(.maintenance(.deleteMeeting)) }
        public static var retryProcessing: Self { .review(.maintenance(.retryProcessing)) }

        public static func prepareDocument(
            _ format: MeetingDocumentFormat,
            options: MeetingDocumentOptions = MeetingDocumentOptions()
        ) -> Self {
            .review(.preparation(.prepareDocument(format, options)))
        }

        public static func publishGist(
            options: MeetingDocumentOptions = MeetingDocumentOptions()
        ) -> Self {
            .review(.preparation(.publishGist(options)))
        }

        public static var publishGist: Self {
            .review(.preparation(.publishGist(MeetingDocumentOptions())))
        }
        public static var loadNameSuggestions: Self {
            .review(.preparation(.loadNameSuggestions))
        }
        public static var loadVoiceSuggestions: Self {
            .review(.preparation(.loadVoiceSuggestions))
        }
        public static var loadMetadataSuggestions: Self {
            .review(.preparation(.loadMetadataSuggestions))
        }
        public static var loadPlayback: Self { .review(.audio(.loadPlayback)) }
        public static var refreshAudioCompressionPermission: Self { .review(.audio(.refreshCompressionPermission)) }
        public static var compressAudio: Self { .review(.audio(.compressAudio)) }
        public static var trimTrailingSilence: Self { .review(.audio(.trimTrailingSilence)) }

        public static func exportAudioClip(
            _ range: ClosedRange<TimeInterval>,
            to destination: URL
        ) -> Self {
            .review(.audio(.exportAudioClip(range, to: destination)))
        }

        public static func checkVoiceMemoryOffer(name: String) -> Self {
            .review(.audio(.checkVoiceMemoryOffer(name: name)))
        }

        public static func rememberVoice(_ speakerID: SpeakerID, consent: VoiceConsent) -> Self {
            .review(.audio(.rememberVoice(speakerID, consent: consent)))
        }
    }

    public enum Effect: Sendable {
        case nameSuggestionAccepted(Speaker)
        case voiceSuggestionAccepted(Speaker)
        case speakerRenamed(Speaker)
        case automaticNameResolved(SpeakerNameSource, undone: Bool)
        case transcriptCorrected(CorrectMeetingTranscriptResult)
        case transcriptRestructured(RestructureMeetingTranscriptResult)
        case canonicalPeopleFound(Speaker, PersonAliasSource, [Person])
        case canonicalPersonLinked(ConfirmedPersonLink)
        case commitmentConfirmed(Commitment)
        case commitmentReviewSaved
        case summaryClaimFeedbackSaved(SummaryClaimID)
        case decisionConfirmed(DecisionAboutTopicOutcome)
        case skillPerformed(MeetingSkillOffer, outputURL: URL?)
        case skillOutcomeUnknown(
            MeetingSkillOffer,
            message: String,
            outputURL: URL?)
        case gitHubIssuePrepared(GitHubIssueDraft)
        case gitHubIssuePerformed(outputURL: URL?)
        case gitHubIssueOutcomeUnknown(message: String, outputURL: URL?)
        case linearIssuePrepared(LinearIssueDraft)
        case linearIssuePerformed(outputURL: URL?)
        case linearIssueOutcomeUnknown(message: String, outputURL: URL?)
        case meetingDeleted(MeetingID)
        case documentPrepared(PreparedMeetingDocument)
        case gistPublished(URL)
        case nameSuggestionsLoaded
        case voiceMemoryOfferChecked(Bool)
        case voiceRemembered
        case voiceMemoryInsufficientAudio
        case audioCompressed(Int64)
        case audioTrimmed(TimeInterval)
        case audioClipExported(URL)
        case operationFailed(String)
    }

}
