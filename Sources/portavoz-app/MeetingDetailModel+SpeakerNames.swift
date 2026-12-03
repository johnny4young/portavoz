import ApplicationKit
import Foundation
import PortavozCore

extension MeetingDetailModel {
    func dismissVoiceSuggestion(speakerLabel: String) {
        mutateSpeakerNames { $0.voice.dismiss(speakerLabel) }
    }

    func acceptNameSuggestion(_ original: Speaker, name: String) async -> Effect {
        var speaker = original
        speaker.displayName = name
        do {
            try await client.renameMeetingDetailSpeaker(speaker)
        } catch {
            let message = L10n.text("Could not apply this name suggestion.")
            recordLastActionError(message)
            return .operationFailed(message)
        }
        recordLastActionError(nil)
        mutateSpeakerNames { $0.suggestions.removeAll { $0.label == original.label } }
        await forgetStoredProposal(for: original)
        await carrySpeakerRenameIntoSummary(from: original, to: speaker)
        client.requestMeetingDetailSearchReindex()
        return .nameSuggestionAccepted(speaker)
    }

    func acceptVoiceSuggestion(_ original: Speaker, name: String) async -> Effect {
        var speaker = original
        speaker.displayName = name
        do {
            try await client.renameMeetingDetailSpeaker(speaker)
        } catch {
            let message = L10n.text("Could not apply this voice suggestion.")
            recordLastActionError(message)
            return .operationFailed(message)
        }
        recordLastActionError(nil)
        mutateSpeakerNames { $0.voice.accepted(original.label) }
        await carrySpeakerRenameIntoSummary(from: original, to: speaker)
        client.requestMeetingDetailSearchReindex()
        return .voiceSuggestionAccepted(speaker)
    }

    func loadNameSuggestions() async -> Effect? {
        guard mutateSpeakerNames({ names in
            guard !names.isSuggesting else { return false }
            names.isSuggesting = true
            return true
        }) else { return nil }
        defer { mutateSpeakerNames { $0.isSuggesting = false } }
        do {
            let loaded = try await client.meetingDetailNameSuggestions(meetingID)
            mutateSpeakerNames { names in
                names.suggestions = loaded
                names.reconcileSources()
            }
            guard !state.nameSuggestions.isEmpty || !state.voiceSuggestions.isEmpty else {
                return .operationFailed(L10n.text(
                    "No verified name suggestions were found — you can rename the pills manually."))
            }
            recordLastActionError(nil)
            return .nameSuggestionsLoaded
        } catch {
            return .operationFailed(error.localizedDescription)
        }
    }

    func loadVoiceSuggestions() async {
        await loadSpeakerNameProposals()
        if let speakers = state.readModel?.speakers,
           mutateSpeakerNames({ $0.voice.begin(speakers: speakers) }) {
            // Speakers just marked evaluated must finish even when a newer revision cancels the caller.
            await Task { await evaluateVoiceSuggestions() }.value
        }
        await loadVoiceMergeSuggestions()
    }

    func dismissNameSuggestion(label: String) async {
        let speakers = state.readModel?.speakers ?? []
        guard let stored = mutateSpeakerNames({ $0.dismissSuggestion(label: label, speakers: speakers) }) else {
            return
        }
        do {
            try await client.declineMeetingDetailSpeakerNameProposal(
                meetingID: meetingID, speakerID: stored.speakerID)
        } catch {
            recordLastActionError(L10n.text("Could not dismiss this suggestion."))
        }
    }

    func resolveAutomaticName(
        _ speakerID: SpeakerID,
        action: ResolveAutomaticSpeakerNameAction
    ) async -> Effect? {
        guard let applied = state.automaticNames.first(where: { $0.speakerID == speakerID }),
              mutateSpeakerNames({ $0.resolving.insert(speakerID).inserted })
        else { return nil }
        defer { mutateSpeakerNames { _ = $0.resolving.remove(speakerID) } }
        let outcome: SpeakerRenameSummaryOutcome
        do {
            outcome = try await client.resolveMeetingDetailAutomaticSpeakerName(
                ResolveAutomaticSpeakerNameRequest(meetingID: meetingID, speakerID: speakerID, action: action))
        } catch {
            mutateSpeakerNames { $0.resolve(applied, undone: false) }
            let message = MeetingDetailSpeakerNames.resolveFailureMessage(error)
            recordLastActionError(message)
            return .operationFailed(message)
        }
        mutateSpeakerNames { $0.resolve(applied, undone: action == .undo) }
        guard action == .undo else {
            recordLastActionError(nil)
            return nil
        }
        recordLastActionError(outcome == .failed
            ? L10n.text("The label is back, but the summary still shows the old name.")
            : nil)
        client.requestMeetingDetailSearchReindex()
        return nil
    }
}

private extension MeetingDetailModel {
    /// Voice matches on an open meeting are offers only: a meeting opened
    /// later is never renamed by surprise.
    func evaluateVoiceSuggestions() async {
        let loaded = (try? await client.meetingDetailVoiceSuggestions(meetingID)) ?? []
        let speakers = state.readModel?.speakers ?? []
        mutateSpeakerNames { names in
            names.voice.receive(loaded, speakers: speakers)
            names.reconcileSources()
        }
    }

    /// Stored names and suggestions show without a tap. A ready meeting with
    /// none for its unnamed voices gets the no-model calendar rule once, as a chip.
    func loadSpeakerNameProposals() async {
        guard let detail = state.readModel else { return }
        let stored: [SpeakerNameProposal]
        do {
            stored = try await client.meetingDetailSpeakerNameProposals(meetingID)
        } catch {
            // Presentation only: the chips stay as they were until a later read succeeds.
            return
        }
        mutateSpeakerNames {
            $0.receiveStored(
                stored, speakers: detail.speakers,
                offersUndo: MeetingDetailSpeakerNames.offersUndo(detail.meeting.lifecycleState))
        }
        guard detail.meeting.lifecycleState == .ready,
              mutateSpeakerNames({ $0.proposals.beginDeterministicPass(stored: stored, speakers: detail.speakers) })
        else { return }
        let found = (try? await client.meetingDetailDeterministicNameSuggestions(meetingID)) ?? []
        mutateSpeakerNames { $0.merge(found, speakers: detail.speakers) }
    }

    /// The speaker now carries a name, so its stored proposal is settled.
    func forgetStoredProposal(for speaker: Speaker) async {
        guard state.speakerNames.proposals.stored(for: speaker.id) != nil else { return }
        // A leftover row is harmless: a named speaker no longer shows a suggestion.
        try? await client.removeMeetingDetailSpeakerNameProposal(meetingID: meetingID, speakerID: speaker.id)
    }
}
