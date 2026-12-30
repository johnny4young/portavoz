import ApplicationKit
import Foundation
import PortavozCore

extension MeetingDetailModel {
    func dismissVoiceSuggestion(speakerLabel: String) async {
        let speakers = state.readModel?.speakers ?? []
        await decline(mutateSpeakerNames { $0.dismissVoice(label: speakerLabel, speakers: speakers) })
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
        mutateSpeakerNames { $0.speakerNamed(original) }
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
        mutateSpeakerNames { $0.speakerNamed(original) }
        await forgetStoredProposal(for: original)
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
        let linkEdits = state.calendarLink.edits
        do {
            let loaded = try await client.meetingDetailNameSuggestions(meetingID)
            mutateSpeakerNames { names in
                names.suggestions = loaded.filter { !names.rejected.contains($0.name, for: $0.label) }
                names.reconcileSources()
            }
            if state.calendarLink.edits != linkEdits { await replaceCalendarNameSuggestions() }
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

    /// Drops the chips the previous calendar link gave before asking the new one.
    func replaceCalendarNameSuggestions() async {
        mutateSpeakerNames { $0.dropCalendarSuggestions() }
        await offerCalendarName()
    }

    /// A merge may have adopted the other part's calendar link and changed the
    /// stored suggestions, so nothing read before it counts.
    func reloadCalendarNamesAfterMerge() async {
        mutateCalendarLink { $0.dropEarlierReads() }
        await loadCalendarLink()
        mutateSpeakerNames { $0.dropCalendarSuggestions() }
        await loadSpeakerNameProposals()
        await offerCalendarName()
    }

    /// `undone` just lost its name, which the open projection may still show.
    private func offerCalendarName(undone: SpeakerID? = nil) async {
        guard MeetingDetailSpeakerNames.offersCalendarNames(state.readModel?.meeting.lifecycleState) else {
            mutateSpeakerNames { $0.proposals.oweDeterministicPass() }
            return
        }
        guard let found = try? await readWithCurrentCalendarLink({
                  try await client.meetingDetailDeterministicNameSuggestions(meetingID)
              }),
              var speakers = state.readModel?.speakers
        else { return }
        if let index = speakers.firstIndex(where: { $0.id == undone }) { speakers[index].displayName = nil }
        mutateSpeakerNames { $0.merge(found, speakers: speakers) }
    }

    /// Reads again when the calendar link changed meanwhile, so what an old
    /// link gave never shows.
    private func readWithCurrentCalendarLink<Value: Sendable>(
        _ read: @MainActor () async throws -> Value
    ) async throws -> Value {
        while true {
            let edits = state.calendarLink.edits
            let value = try await read()
            if state.calendarLink.edits == edits { return value }
        }
    }

    func dismissNameSuggestion(label: String) async {
        let speakers = state.readModel?.speakers ?? []
        await decline(mutateSpeakerNames { $0.dismissSuggestion(label: label, speakers: speakers) })
    }

    private func decline(_ rejected: SpeakerNameProposal?) async {
        guard let rejected else { return }
        do {
            try await client.declineMeetingDetailSpeakerNameProposal(rejected)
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
            if error is ResolveAutomaticSpeakerNameError {
                mutateSpeakerNames { $0.resolve(applied, undone: false) }
            }
            let message = MeetingDetailSpeakerNames.resolveFailureMessage(error, action: action)
            recordLastActionError(message)
            return .operationFailed(message)
        }
        mutateSpeakerNames { $0.resolve(applied, undone: action == .undo) }
        guard action == .undo else {
            recordLastActionError(nil)
            return .automaticNameResolved(applied.source, undone: false)
        }
        recordLastActionError(outcome == .failed
            ? L10n.text("The label is back, but the summary still shows the old name.")
            : nil)
        client.requestMeetingDetailSearchReindex()
        if applied.source == .calendar { await offerCalendarName(undone: speakerID) }
        return .automaticNameResolved(applied.source, undone: true)
    }

    /// The speaker now carries a name, so any stored proposal row is settled.
    func forgetStoredProposal(for speaker: Speaker) async {
        try? await client.removeMeetingDetailSpeakerNameProposal(meetingID: meetingID, speakerID: speaker.id)
    }
}

private extension MeetingDetailModel {
    /// Voice matches on an open meeting are offers only: a meeting opened
    /// later is never renamed by surprise.
    func evaluateVoiceSuggestions() async {
        let loaded = (try? await client.meetingDetailVoiceSuggestions(meetingID)) ?? []
        let speakers = state.readModel?.speakers ?? []
        mutateSpeakerNames { names in
            names.voice.receive(loaded, speakers: speakers, rejected: names.rejected)
            names.reconcileSources()
        }
    }

    /// Stored names and suggestions show without a tap. A settled meeting with
    /// none for its unnamed voices gets the no-model calendar rule once, as a chip.
    func loadSpeakerNameProposals() async {
        guard let detail = state.readModel else { return }
        let stored: [SpeakerNameProposal]
        do {
            stored = try await readWithCurrentCalendarLink {
                try await client.meetingDetailSpeakerNameProposals(meetingID)
            }
        } catch {
            // Presentation only: the chips stay as they were until a later read succeeds.
            return
        }
        mutateSpeakerNames {
            $0.receiveStored(
                stored, speakers: detail.speakers,
                offersUndo: MeetingDetailSpeakerNames.offersUndo(detail.meeting.lifecycleState))
        }
        guard MeetingDetailSpeakerNames.offersCalendarNames(detail.meeting.lifecycleState),
              mutateSpeakerNames({ $0.proposals.beginDeterministicPass(stored: stored, speakers: detail.speakers) })
        else { return }
        // Runs to completion once claimed, matching evaluateVoiceSuggestions().
        await Task {
            let linkEdits = state.calendarLink.edits
            let found = (try? await client.meetingDetailDeterministicNameSuggestions(meetingID)) ?? []
            // Linking an event meanwhile already asked again.
            guard state.calendarLink.edits == linkEdits else { return }
            let currentSpeakers = state.readModel?.speakers ?? detail.speakers
            mutateSpeakerNames { $0.merge(found, speakers: currentSpeakers) }
        }.value
    }
}
