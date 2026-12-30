import ApplicationKit
import PortavozCore

/// Names the user refused for each speaker label of an open meeting, whichever
/// source offered them. Another name for the same speaker can still show.
struct MeetingDetailRejectedNames {
    private var keys: [String: Set<String>] = [:]

    mutating func reject(_ name: String, for label: String) {
        guard let key = PersonAliasNormalizer.normalize(name) else { return }
        keys[label, default: []].insert(key)
    }

    func contains(_ name: String, for label: String) -> Bool {
        PersonAliasNormalizer.normalize(name).map { keys[label]?.contains($0) == true } == true
    }
}

/// Decides when a meeting's voice suggestions need the voiceprint pass again
/// and which chips may still show. Speakers can appear after the first load
/// (diarization, Refine), so each new unnamed speaker earns one evaluation.
struct MeetingDetailVoiceSuggestionGate {
    private var evaluated: Set<String> = []

    /// True when an unnamed speaker has not been evaluated yet; marks them evaluated.
    mutating func begin(speakers: [Speaker]) -> Bool {
        let pending = Self.unnamedLabels(speakers).subtracting(evaluated)
        evaluated.formUnion(pending)
        return !pending.isEmpty
    }

    /// Drops chips for speakers that now have a name or left the cast.
    func visible(
        _ suggestions: [MeetingVoiceSuggestion],
        speakers: [Speaker]
    ) -> [MeetingVoiceSuggestion] {
        let unnamed = Self.unnamedLabels(speakers)
        return suggestions.filter { unnamed.contains($0.speakerLabel) }
    }

    private static func unnamedLabels(_ speakers: [Speaker]) -> Set<String> {
        Set(speakers.filter { !$0.isMe && $0.displayName == nil }.map(\.label))
    }
}

/// Voice chips for one open meeting. Matches are offered, never applied:
/// naming without a tap happens once, after capture.
struct MeetingDetailVoiceSuggestions {
    private(set) var offered: [MeetingVoiceSuggestion] = []
    private var gate = MeetingDetailVoiceSuggestionGate()

    mutating func begin(speakers: [Speaker]) -> Bool {
        gate.begin(speakers: speakers)
    }

    mutating func receive(
        _ loaded: [MeetingVoiceSuggestion], speakers: [Speaker], rejected: MeetingDetailRejectedNames
    ) {
        offered = gate.visible(loaded, speakers: speakers)
            .filter { !rejected.contains($0.name, for: $0.speakerLabel) }
    }

    /// The chip was accepted or dismissed.
    mutating func remove(_ speakerLabel: String) {
        offered.removeAll { $0.speakerLabel == speakerLabel }
    }

    mutating func follow(speakers: [Speaker]) {
        offered = gate.visible(offered, speakers: speakers)
    }
}

/// Stored name proposals for one open meeting.
struct MeetingDetailNameProposals {
    private(set) var stored: [SpeakerNameProposal] = []
    private var ranDeterministicPass = false

    mutating func receive(_ proposals: [SpeakerNameProposal]) {
        stored = proposals
    }

    func stored(for speakerID: SpeakerID, name: String? = nil) -> SpeakerNameProposal? {
        stored.first { proposal in
            proposal.speakerID == speakerID && name.map {
                PersonAliasNormalizer.normalize($0) == PersonAliasNormalizer.normalize(proposal.name)
            } ?? true
        }
    }

    mutating func remove(speakerID: SpeakerID) {
        stored.removeAll { $0.speakerID == speakerID }
    }

    /// True once per open meeting, when unnamed voices have no stored proposal:
    /// a meeting processed before naming ran after capture.
    mutating func beginDeterministicPass(stored: [SpeakerNameProposal], speakers: [Speaker]) -> Bool {
        guard !ranDeterministicPass else { return false }
        let unnamed = Set(speakers.filter { !$0.isMe && $0.displayName == nil }.map(\.id))
        guard !unnamed.isEmpty, !stored.contains(where: { unnamed.contains($0.speakerID) }) else { return false }
        ranDeterministicPass = true
        return true
    }

    /// The names were dropped while the cast could still change.
    mutating func oweDeterministicPass() { ranDeterministicPass = false }

    static func following(_ applied: [SpeakerNameProposal], speakers: [Speaker]) -> [SpeakerNameProposal] {
        SpeakerNameProposalPolicy.applied(applied, speakers: speakers)
    }
}
