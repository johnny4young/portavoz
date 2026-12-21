import ApplicationKit
import PortavozCore

/// Decides when a meeting's voice suggestions need the voiceprint pass again
/// and which chips may still show. Speakers can appear after the first load
/// (diarization, Refine), so each new unnamed speaker earns one evaluation.
public struct MeetingDetailVoiceSuggestionGate {
    private var evaluated: Set<String> = []
    private var dismissed: Set<String> = []

    /// True when an unnamed speaker has not been evaluated yet; marks them evaluated.
    public mutating func begin(speakers: [Speaker]) -> Bool {
        let pending = Self.unnamedLabels(speakers).subtracting(evaluated)
        evaluated.formUnion(pending)
        return !pending.isEmpty
    }

    public mutating func dismiss(_ speakerLabel: String) {
        dismissed.insert(speakerLabel)
    }

    /// Drops chips for speakers that now have a name, left the cast, or were dismissed.
    public func visible(
        _ suggestions: [MeetingVoiceSuggestion],
        speakers: [Speaker]
    ) -> [MeetingVoiceSuggestion] {
        let unnamed = Self.unnamedLabels(speakers)
        return suggestions.filter {
            unnamed.contains($0.speakerLabel) && !dismissed.contains($0.speakerLabel)
        }
    }

    private static func unnamedLabels(_ speakers: [Speaker]) -> Set<String> {
        Set(speakers.filter { !$0.isMe && $0.displayName == nil }.map(\.label))
    }
}

/// Voice chips for one open meeting. Matches are offered, never applied:
/// naming without a tap happens once, after capture.
public struct MeetingDetailVoiceSuggestions {
    public private(set) var offered: [MeetingVoiceSuggestion] = []
    private var gate = MeetingDetailVoiceSuggestionGate()

    public mutating func begin(speakers: [Speaker]) -> Bool {
        gate.begin(speakers: speakers)
    }

    public mutating func receive(_ loaded: [MeetingVoiceSuggestion], speakers: [Speaker]) {
        offered = gate.visible(loaded, speakers: speakers)
    }

    public mutating func accepted(_ speakerLabel: String) {
        offered.removeAll { $0.speakerLabel == speakerLabel }
    }

    public mutating func dismiss(_ speakerLabel: String) {
        gate.dismiss(speakerLabel)
        offered.removeAll { $0.speakerLabel == speakerLabel }
    }

    public mutating func follow(speakers: [Speaker]) {
        offered = gate.visible(offered, speakers: speakers)
    }
}

/// Stored name proposals for one open meeting and what the user dismissed.
public struct MeetingDetailNameProposals {
    public private(set) var stored: [SpeakerNameProposal] = []
    private var dismissed: Set<String> = []
    private var ranDeterministicPass = false

    public mutating func receive(_ proposals: [SpeakerNameProposal]) {
        stored = proposals
    }

    public func stored(for speakerID: SpeakerID, name: String? = nil) -> SpeakerNameProposal? {
        stored.first { proposal in
            proposal.speakerID == speakerID && name.map {
                PersonAliasNormalizer.normalize($0) == PersonAliasNormalizer.normalize(proposal.name)
            } ?? true
        }
    }

    public mutating func dismiss(_ label: String) {
        dismissed.insert(label)
    }

    public mutating func remove(speakerID: SpeakerID) {
        stored.removeAll { $0.speakerID == speakerID }
    }

    public func isDismissed(_ label: String) -> Bool {
        dismissed.contains(label)
    }

    /// True once per open meeting, when unnamed voices have no stored proposal:
    /// a meeting processed before naming ran after capture.
    public mutating func beginDeterministicPass(stored: [SpeakerNameProposal], speakers: [Speaker]) -> Bool {
        guard !ranDeterministicPass else { return false }
        let unnamed = Set(speakers.filter { !$0.isMe && $0.displayName == nil }.map(\.id))
        guard !unnamed.isEmpty, !stored.contains(where: { unnamed.contains($0.speakerID) }) else { return false }
        ranDeterministicPass = true
        return true
    }

    public static func following(_ applied: [SpeakerNameProposal], speakers: [Speaker]) -> [SpeakerNameProposal] {
        SpeakerNameProposalPolicy.applied(applied, speakers: speakers)
    }
}
