import ApplicationKit
import Foundation
import PortavozCore

extension AppServices {
    /// What naming after capture leaves on the demo meeting's `S1`:
    /// `-seed-speaker-name-suggestion` stores a suggestion for an unnamed `S1`, and
    /// `-seed-auto-named-speaker` names it by voice with its Undo, carried into the summary.
    func seedSpeakerNameProposalsIfRequested(meetingID: MeetingID) async {
        let fixture = SpeakerNameProposalFixture.self
        let arguments = ProcessInfo.processInfo.arguments
        guard usesTemporaryMeetingStore,
              arguments.contains(fixture.suggestionArgument) || arguments.contains(fixture.autoNamedArgument),
              let detail = try? await QueryMeetingLibrary.local(store: store).detail(meetingID),
              var speaker = detail.speakers.first(where: { $0.label == "S1" })
        else { return }
        if arguments.contains(fixture.suggestionArgument), speaker.displayName == nil {
            try? await store.replaceSpeakerNameSuggestions([SpeakerNameProposal(
                meetingID: meetingID, speakerID: speaker.id, speakerLabel: speaker.label,
                name: fixture.suggestedName, source: .transcript, evidence: fixture.suggestedEvidence,
                state: .suggested, createdAt: Self.fixtureAgendaStart)], for: meetingID)
        }
        guard arguments.contains(fixture.autoNamedArgument) else { return }
        speaker.displayName = nil
        try? await store.save([speaker])
        guard (try? await RenameMeetingSpeaker.local(store: store).execute(.init(
            meetingID: meetingID, speakerID: speaker.id, expectedLabel: speaker.label,
            expectedDisplayName: nil, newName: fixture.autoName, ownerName: nil))) != nil
        else { return }
        try? await store.saveAutomaticSpeakerName(SpeakerNameProposal(
            meetingID: meetingID, speakerID: speaker.id, speakerLabel: speaker.label,
            name: fixture.autoName, source: .voice, state: .applied, createdAt: Self.fixtureAgendaStart))
        _ = try? await ApplySpeakerRenameToSummary(store: store)
            .execute(meetingID: meetingID, from: "El equipo", to: fixture.autoName)
    }
}

/// Disposable naming fixtures for Meeting Detail and Today.
enum SpeakerNameProposalFixture {
    static let suggestionArgument = "-seed-speaker-name-suggestion"
    static let autoNamedArgument = "-seed-auto-named-speaker"
    static let suggestedName = "Nadia"
    static let suggestedEvidence = "Gracias, Nadia."
    static let autoName = "Marta"
}
