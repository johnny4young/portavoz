import ApplicationKit
import PortavozCore

extension MeetingDetailCoordinator {
    /// What the margin's People tab still asks you to confirm.
    var peopleValues: MeetingDetailPeopleValues {
        MeetingDetailPeopleValues(
            nameSuggestions: model.state.nameSuggestions,
            unplacedAutomaticNames: model.state.transcriptPresentationState.unplacedAutomaticNames,
            resolvingAutomaticNames: model.state.resolvingAutomaticNames,
            personOffer: flow.personOffer.flatMap { offer in
                offer.speaker.displayName.map {
                    MeetingDetailRememberOffer(speakerID: offer.speaker.id, name: $0, isBusy: flow.isFindingPerson)
                }
            },
            voiceOffer: flow.rememberedVoiceOffer.flatMap { offer in
                offer.displayName.map {
                    MeetingDetailRememberOffer(speakerID: offer.id, name: $0, isBusy: flow.isRememberingVoice)
                }
            })
    }

    func peopleActions(_ detail: MeetingReviewReadModel) -> MeetingDetailPeopleActions {
        MeetingDetailPeopleActions(
            acceptNameSuggestion: { acceptNameSuggestion($0, in: detail) },
            dismissNameSuggestion: dismissNameSuggestion,
            undoAutomaticName: undoAutomaticName,
            keepAutomaticName: keepAutomaticName,
            acceptPersonOffer: { flow.personOffer.map(findOrCreatePerson(for:)) },
            dismissPersonOffer: { flow.personOffer = nil },
            acceptVoiceOffer: {
                if let speaker = flow.rememberedVoiceOffer {
                    flow.presentRememberVoiceConsent(speaker)
                }
            },
            dismissVoiceOffer: { flow.rememberedVoiceOffer = nil })
    }

    func renameMeeting(_ meeting: Meeting, title: String) {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        flow.sheet = nil
        guard !title.isEmpty else { return }
        Task { await model.send(.renameMeeting(meeting, title: title)) }
    }

    func acceptSuggestedTitle(_ suggestion: String, meeting: Meeting) {
        Task { await model.send(.renameMeeting(meeting, title: suggestion)) }
    }

    func dismissSuggestedTitle() {
        model.dismissSuggestedTitle()
    }

    func suggestNames() {
        Task {
            if case .operationFailed(let message) = await model.send(.loadNameSuggestions) {
                flow.alert = .failure(message)
            }
        }
    }

    func acceptNameSuggestion(
        _ suggestion: MeetingNameSuggestion,
        in detail: MeetingReviewReadModel
    ) {
        Task { await apply(suggestion, in: detail) }
    }

    func dismissNameSuggestion(_ label: String) {
        Task { await model.dismissNameSuggestion(label: label) }
    }

    func acceptVoiceSuggestion(
        _ suggestion: MeetingVoiceSuggestion,
        in detail: MeetingReviewReadModel
    ) {
        Task { await apply(suggestion, in: detail) }
    }

    func dismissVoiceSuggestion(_ speakerLabel: String) {
        model.dismissVoiceSuggestion(speakerLabel: speakerLabel)
    }

    func mergeVoices(_ action: MergeMeetingVoicesAction) {
        Task { @MainActor in
            if case .operationFailed(let message) = await model.mergeVoices(action) {
                flow.alert = .failure(message)
            }
        }
    }

    var voiceMergeActions: MeetingVoiceMergeActions {
        MeetingVoiceMergeActions(merge: mergeVoices, dismiss: { self.model.dismissVoiceMerge(speakerLabel: $0) })
    }

    var calendarLinkValues: MeetingDetailCalendarLinkValues {
        MeetingDetailCalendarLinkValues(
            linkedEventID: model.state.calendarLink.linkedEventID,
            linkedEventTitle: model.state.calendarLink.linkedEventTitle,
            canLink: model.state.calendarLink.canLink,
            nearbyEvents: model.state.calendarLink.nearbyEvents,
            isLoading: model.state.calendarLink.isLoadingNearby,
            isUpdating: model.state.calendarLink.isUpdating,
            isPresented: flow.isCalendarPickerPresented)
    }

    var calendarLinkActions: MeetingDetailCalendarLinkActions {
        MeetingDetailCalendarLinkActions(
            setPresented: { self.flow.isCalendarPickerPresented = $0 },
            requestPicker: requestCalendarLinkPicker,
            select: selectCalendarEvent,
            unlink: unlinkCalendarEvent)
    }

    func requestCalendarLinkPicker() {
        Task { @MainActor in
            await model.loadNearbyCalendarEvents()
        }
    }

    func selectCalendarEvent(_ event: UpcomingEvent) {
        Task { @MainActor in
            if case .operationFailed(let message) = await model.updateCalendarLink(to: event) {
                flow.alert = .failure(message)
            }
        }
    }

    func unlinkCalendarEvent() {
        Task { @MainActor in
            if case .operationFailed(let message) = await model.updateCalendarLink(to: nil) {
                flow.alert = .failure(message)
            }
        }
    }

    func undoAutomaticName(_ name: SpeakerNameProposal) {
        Task {
            switch await model.send(.undoAutomaticName(name.speakerID)) {
            case .operationFailed(let message):
                flow.alert = .failure(message)
            case .automaticNameResolved(let source, let undone):
                SpeakerNamingLog.resolved(source, undone: undone)
            default:
                break
            }
        }
    }

    func keepAutomaticName(_ name: SpeakerNameProposal) {
        Task {
            switch await model.send(.keepAutomaticName(name.speakerID)) {
            case .operationFailed(let message):
                flow.alert = .failure(message)
            case .automaticNameResolved(let source, let undone):
                SpeakerNamingLog.resolved(source, undone: undone)
            default:
                break
            }
        }
    }

    func findOrCreatePerson(for offer: PersonRememberOffer) {
        Task { await findOrCreatePerson(offer) }
    }

    func rememberVoice(_ speaker: Speaker, consent: VoiceConsent) {
        flow.sheet = nil
        Task { await storeVoice(of: speaker, consent: consent) }
    }

    func linkPerson(
        _ offer: PersonRememberOffer,
        selection: CanonicalPersonSelection
    ) {
        Task { await linkPerson(offer, selection: selection) }
    }

    func renameSpeaker(_ speaker: Speaker, to name: String) {
        Task {
            let effect = await model.send(.renameSpeaker(speaker, name: name))
            if case .speakerRenamed(let renamed) = effect {
                offerToRememberPerson(renamed, source: .manualName)
                await offerToRememberVoice(renamed)
            }
        }
    }

    private func apply(
        _ suggestion: MeetingNameSuggestion,
        in detail: MeetingReviewReadModel
    ) async {
        guard let speaker = detail.speakers.first(where: { $0.label == suggestion.label }) else {
            return
        }
        let effect = await model.send(.acceptNameSuggestion(speaker, name: suggestion.name))
        switch effect {
        case .nameSuggestionAccepted(let renamed):
            let source: PersonAliasSource = switch suggestion.evidence {
            case .transcript: .transcriptSuggestion
            case .calendarCandidate: .calendarSuggestion
            }
            offerToRememberPerson(renamed, source: source)
            await offerToRememberVoice(renamed)
        case .operationFailed(let message):
            flow.alert = .failure(message)
        default:
            break
        }
    }

    private func apply(
        _ suggestion: MeetingVoiceSuggestion,
        in detail: MeetingReviewReadModel
    ) async {
        guard let speaker = detail.speakers.first(
            where: { $0.label == suggestion.speakerLabel })
        else { return }
        let effect = await model.send(.acceptVoiceSuggestion(speaker, name: suggestion.name))
        switch effect {
        case .voiceSuggestionAccepted(let renamed):
            VoiceSuggestionLog.accepted(suggestion)
            offerToRememberPerson(renamed, source: .voiceSuggestion)
        case .operationFailed(let message):
            flow.alert = .failure(message)
        default:
            break
        }
    }

    private func offerToRememberPerson(
        _ speaker: Speaker,
        source: PersonAliasSource
    ) {
        guard !speaker.isMe,
              speaker.personID == nil,
              let name = speaker.displayName,
              !name.isEmpty
        else {
            flow.personOffer = nil
            return
        }
        flow.personOffer = PersonRememberOffer(speaker: speaker, source: source)
    }

    private func findOrCreatePerson(_ offer: PersonRememberOffer) async {
        flow.isFindingPerson = true
        defer { flow.isFindingPerson = false }
        let effect = await model.send(
            .findCanonicalPeople(offer.speaker, source: offer.source))
        guard case .canonicalPeopleFound(_, _, let people) = effect else { return }
        if people.isEmpty {
            await linkPerson(offer, selection: .createDistinct)
        } else {
            flow.presentPersonChoice(offer, candidates: people)
        }
    }

    private func linkPerson(
        _ offer: PersonRememberOffer,
        selection: CanonicalPersonSelection
    ) async {
        let effect = await model.send(
            .linkCanonicalPerson(
                offer.speaker,
                source: offer.source,
                selection: selection))
        guard case .canonicalPersonLinked = effect else { return }
        flow.personOffer = nil
        flow.dialog = nil
    }

    private func offerToRememberVoice(_ speaker: Speaker) async {
        guard !speaker.isMe, let name = speaker.displayName, !name.isEmpty else {
            flow.rememberedVoiceOffer = nil
            return
        }
        let effect = await model.send(.checkVoiceMemoryOffer(name: name))
        guard case .voiceMemoryOfferChecked(true) = effect else {
            flow.rememberedVoiceOffer = nil
            return
        }
        flow.rememberedVoiceOffer = speaker
    }

    private func storeVoice(of speaker: Speaker, consent: VoiceConsent) async {
        guard speaker.displayName?.isEmpty == false else { return }
        flow.isRememberingVoice = true
        defer {
            flow.isRememberingVoice = false
            flow.rememberedVoiceOffer = nil
        }
        let effect = await model.send(.rememberVoice(speaker.id, consent: consent))
        switch effect {
        case .voiceMemoryInsufficientAudio:
            flow.alert = .failure(L10n.text(
                "Not enough clear audio from that voice to remember it (about 5 seconds are needed)."))
        case .operationFailed(let message):
            flow.alert = .failure(message)
        default:
            break
        }
    }
}
