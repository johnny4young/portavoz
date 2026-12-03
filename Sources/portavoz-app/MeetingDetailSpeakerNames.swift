import ApplicationKit
import PortavozCore

/// Naming state of one open meeting: name and voice chips, the proposals
/// stored after capture, and the names applied then that still offer Undo.
struct MeetingDetailSpeakerNames {
    var suggestions: [MeetingNameSuggestion] = []
    var isSuggesting = false
    var voice = MeetingDetailVoiceSuggestions()
    var proposals = MeetingDetailNameProposals()
    var automatic: [SpeakerNameProposal] = []

    /// Undo and Keep wait for a ready meeting: while its summary is still being
    /// written, an Undo could not reach the text it is about to show.
    mutating func receiveStored(_ stored: [SpeakerNameProposal], speakers: [Speaker], isReady: Bool) {
        proposals.receive(stored)
        automatic = isReady ? SpeakerNameProposalPolicy.applied(stored, speakers: speakers) : []
        merge(SpeakerNameProposalPolicy.suggested(stored, speakers: speakers).map(\.nameSuggestion), speakers: speakers)
    }

    /// Adds chips for unnamed voices that have none and were not dismissed.
    mutating func merge(_ incoming: [MeetingNameSuggestion], speakers: [Speaker]) {
        let unnamed = Set(speakers.filter { !$0.isMe && $0.displayName == nil }.map(\.label))
        for suggestion in incoming where unnamed.contains(suggestion.label)
            && !proposals.isDismissed(suggestion.label)
            && !suggestions.contains(where: { $0.label == suggestion.label }) {
            suggestions.append(suggestion)
        }
        reconcileSources()
    }

    /// Voice evidence outranks a text proposal for the same speaker: the
    /// voiceprint match is deterministic, thresholded, and cross-meeting,
    /// while the text path crossed a language model. Two chips proposing
    /// different names for one speaker must never render together.
    mutating func reconcileSources() {
        let voiceLabels = Set(voice.offered.map(\.speakerLabel))
        guard !voiceLabels.isEmpty else { return }
        suggestions.removeAll { voiceLabels.contains($0.label) }
    }

    /// Returns the stored row behind the chip, which must be declined too.
    mutating func dismissSuggestion(label: String) -> SpeakerNameProposal? {
        suggestions.removeAll { $0.label == label }
        proposals.dismiss(label)
        return proposals.stored(forLabel: label)
    }

    /// Retires the Undo; an undone name is not offered again while the meeting is open.
    mutating func resolve(_ applied: SpeakerNameProposal, undone: Bool) {
        automatic.removeAll { $0.speakerID == applied.speakerID }
        guard undone else { return }
        voice.dismiss(applied.speakerLabel)
        proposals.dismiss(applied.speakerLabel)
    }

    mutating func follow(speakers: [Speaker], isReady: Bool) {
        voice.follow(speakers: speakers)
        automatic = isReady ? MeetingDetailNameProposals.following(automatic, speakers: speakers) : []
    }

    static func resolveFailureMessage(_ error: any Error) -> String {
        switch error as? ResolveAutomaticSpeakerNameError {
        case .speakerChanged:
            L10n.text("This speaker was renamed since. Rename it again to change it.")
        case .nothingToUndo:
            L10n.text("This name was already kept or undone.")
        case .meetingNotFound:
            L10n.text("This meeting was deleted. Nothing was renamed.")
        case nil:
            L10n.text("Could not undo this name.")
        }
    }
}
