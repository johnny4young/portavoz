import ApplicationKit
import Foundation
import PortavozCore

/// Naming state of one open meeting: name and voice chips, the proposals
/// stored after capture, and the names applied then that still offer Undo.
struct MeetingDetailSpeakerNames {
    var suggestions: [MeetingNameSuggestion] = []
    var isSuggesting = false
    var voice = MeetingDetailVoiceSuggestions()
    var proposals = MeetingDetailNameProposals()
    private(set) var rejected = MeetingDetailRejectedNames()
    var automatic: [SpeakerNameProposal] = []
    /// Speakers whose Undo or Keep is being saved; their controls wait.
    var resolving: Set<SpeakerID> = []

    /// Undo and Keep wait while the summary is still being written, where an
    /// Undo could not reach the text it is about to show.
    static func offersUndo(_ lifecycle: MeetingLifecycleState?) -> Bool {
        guard let lifecycle else { return false }
        return lifecycle != .processing && lifecycle != .captured
    }

    /// The no-model calendar rule waits for a cast that processing has settled.
    static func offersCalendarNames(_ lifecycle: MeetingLifecycleState?) -> Bool {
        lifecycle == .ready || lifecycle == .needsAttention
    }

    mutating func receiveStored(_ stored: [SpeakerNameProposal], speakers: [Speaker], offersUndo: Bool) {
        proposals.receive(stored)
        automatic = offersUndo ? SpeakerNameProposalPolicy.applied(stored, speakers: speakers) : []
        merge(SpeakerNameProposalPolicy.suggested(stored, speakers: speakers).map(\.nameSuggestion), speakers: speakers)
    }

    /// Adds chips for unnamed voices that have none, except names already refused.
    mutating func merge(_ incoming: [MeetingNameSuggestion], speakers: [Speaker]) {
        let unnamed = Set(speakers.filter { !$0.isMe && $0.displayName == nil }.map(\.label))
        for suggestion in incoming where unnamed.contains(suggestion.label)
            && !rejected.contains(suggestion.name, for: suggestion.label)
            && !suggestions.contains(where: { $0.label == suggestion.label }) {
            suggestions.append(suggestion)
        }
        reconcileSources()
    }

    /// Transcript-backed chips do not depend on the calendar and stay.
    mutating func dropCalendarSuggestions() {
        suggestions.removeAll(where: \.isFromCalendar)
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

    /// Returns what the store must decline: the live speaker's row for that name,
    /// never a re-diarized one's, or the invitee of a calendar chip, which has no
    /// row but which a later naming pass could apply.
    mutating func dismissSuggestion(label: String, speakers: [Speaker]) -> SpeakerNameProposal? {
        guard let suggestion = suggestions.first(where: { $0.label == label }) else { return nil }
        suggestions.removeAll { $0.label == label }
        rejected.reject(suggestion.name, for: label)
        guard let speaker = speakers.first(where: { $0.label == label && !$0.isMe }) else { return nil }
        if let stored = proposals.stored(for: speaker.id, name: suggestion.name) { return stored }
        guard suggestion.isFromCalendar else { return nil }
        return SpeakerNameProposal(
            meetingID: speaker.meetingID, speakerID: speaker.id, speakerLabel: label, name: suggestion.name,
            source: .calendar, evidence: suggestion.name, state: .suggested, createdAt: Date())
    }

    /// Returns what the store must decline, or a later naming pass applies the match.
    mutating func dismissVoice(label: String, speakers: [Speaker]) -> SpeakerNameProposal? {
        guard let match = voice.offered.first(where: { $0.speakerLabel == label }) else { return nil }
        voice.remove(label)
        rejected.reject(match.name, for: label)
        return speakers.first { $0.label == label && !$0.isMe }.map {
            SpeakerNameProposal(
                meetingID: $0.meetingID, speakerID: $0.id, speakerLabel: label, name: match.name,
                source: .voice, evidence: nil, state: .suggested, createdAt: Date())
        }
    }

    /// Retires the Undo; an undone name is not offered again while the meeting is open.
    mutating func resolve(_ applied: SpeakerNameProposal, undone: Bool) {
        automatic.removeAll { $0.speakerID == applied.speakerID }
        if undone { rejected.reject(applied.name, for: applied.speakerLabel) }
    }

    /// Clears pending chips and stored proposal tracking after an explicit rename.
    mutating func speakerNamed(_ speaker: Speaker) {
        automatic.removeAll { $0.speakerID == speaker.id }
        suggestions.removeAll { $0.label == speaker.label }
        voice.remove(speaker.label)
        proposals.remove(speakerID: speaker.id)
    }

    mutating func follow(speakers: [Speaker], offersUndo: Bool) {
        voice.follow(speakers: speakers)
        automatic = offersUndo ? MeetingDetailNameProposals.following(automatic, speakers: speakers) : []
        let unnamed = Set(speakers.filter { !$0.isMe && $0.displayName == nil }.map(\.label))
        let taken = Set(speakers.compactMap { $0.displayName.flatMap(PersonAliasNormalizer.normalize) })
        suggestions.removeAll { suggestion in
            !unnamed.contains(suggestion.label)
                || PersonAliasNormalizer.normalize(suggestion.name).map(taken.contains) == true
        }
    }

    static func resolveFailureMessage(
        _ error: any Error,
        action: ResolveAutomaticSpeakerNameAction
    ) -> String {
        switch error as? ResolveAutomaticSpeakerNameError {
        case .speakerChanged:
            return L10n.text("This speaker was renamed since. Rename it again to change it.")
        case .nothingToUndo:
            return L10n.text("This name was already kept or undone.")
        case .meetingNotFound:
            return L10n.text("This meeting was deleted. Nothing was renamed.")
        case nil:
            if action == .keep { return L10n.text("Could not keep this name.") }
            return L10n.text("Could not undo this name.")
        }
    }
}

private extension MeetingNameSuggestion {
    var isFromCalendar: Bool {
        if case .calendarCandidate = evidence { true } else { false }
    }
}
