import Foundation

/// Where a proposed speaker name came from.
public enum SpeakerNameSource: String, Codable, CaseIterable, Sendable {
    /// A remembered voice cleared the automatic-naming bar.
    case voice
    /// The one matched calendar event left exactly one invitee for one voice.
    case calendar
    /// A model proposal verified against a transcript line.
    case transcript
}

/// What became of a proposed speaker name.
public enum SpeakerNameProposalState: String, Codable, CaseIterable, Sendable {
    /// Applied without a tap and still undoable.
    case applied
    /// Waiting for one tap.
    case suggested
    /// Undone or dismissed; never applied or offered again for that speaker.
    case declined
}

/// A name proposed for one meeting speaker. Only deterministic evidence
/// (voice, calendar) is ever `applied`; a transcript proposal stays `suggested`.
public struct SpeakerNameProposal: Equatable, Sendable {
    public let meetingID: MeetingID
    public let speakerID: SpeakerID
    /// The label the speaker carried when the name was proposed; a relabeled
    /// speaker no longer matches it.
    public let speakerLabel: String
    public let name: String
    public let source: SpeakerNameSource
    /// The transcript line or calendar candidate the name was verified against.
    public let evidence: String?
    public let state: SpeakerNameProposalState
    public let createdAt: Date

    public init(
        meetingID: MeetingID,
        speakerID: SpeakerID,
        speakerLabel: String,
        name: String,
        source: SpeakerNameSource,
        evidence: String? = nil,
        state: SpeakerNameProposalState,
        createdAt: Date
    ) {
        self.meetingID = meetingID
        self.speakerID = speakerID
        self.speakerLabel = speakerLabel
        self.name = name
        self.source = source
        self.evidence = evidence
        self.state = state
        self.createdAt = createdAt
    }

    public func with(state: SpeakerNameProposalState) -> Self {
        Self(
            meetingID: meetingID, speakerID: speakerID, speakerLabel: speakerLabel, name: name,
            source: source, evidence: evidence, state: state, createdAt: createdAt)
    }
}
