import ApplicationKit
import Foundation
import IntegrationsKit
import IntelligenceKit
import ModelStoreKit
import PortavozCore

extension AppServices {
    func meetingDetailNameSuggestions(
        _ meetingID: MeetingID
    ) async throws -> [MeetingNameSuggestion] {
        let arguments = ProcessInfo.processInfo.arguments
        if arguments.contains("-use-temp-store"),
            arguments.contains("-seed-ai-suggestions") {
            return [
                MeetingNameSuggestion(
                    label: arguments.contains("-seed-showcase") ? "S3" : "S1",
                    name: arguments.contains("-seed-showcase") ? "Nora" : "Ana",
                    evidence: .transcript(
                        arguments.contains("-seed-showcase")
                            ? PublicShowcaseFixture.speakerEvidence
                            : "My name is Ana"))
            ]
        }
        let proposer = makeMeetingSpeakerNameProposer(meetingID: meetingID)
        // Same owner identity the Apuntador uses: mentions of that name are
        // people addressing the owner, never another speaker's identity.
        let suggestions = try await SuggestMeetingSpeakerNames(
            library: .local(store: store),
            candidates: makeCalendarNameCandidates(promptsForAccess: true),
            proposer: proposer,
            knownNames: store,
            rememberedVoiceNames: makeRememberedVoiceNameReader())
            .execute(.init(
                meetingID: meetingID,
                ownerName: RecordingController.companionOwnerName(),
                excludedEntityNames: LearnedVocabularyStore.excludedSpeakerNames()))
        let declined = (try? await store.declinedSpeakerNames(for: meetingID)) ?? []
        return suggestions.filter { !SpeakerNameProposalPolicy.isDeclined($0.name, in: declined) }
    }

    /// The no-model calendar 1:1 rule only, for a meeting opened without
    /// stored suggestions. Never prompts for calendar access.
    func meetingDetailDeterministicNameSuggestions(
        _ meetingID: MeetingID
    ) async throws -> [MeetingNameSuggestion] {
        guard !usesTemporaryMeetingStore || CalendarLinkUITestFixture.isEnabled else { return [] }
        let suggestions = try await SuggestMeetingSpeakerNames(
            library: .local(store: store),
            candidates: makeCalendarNameCandidates(promptsForAccess: false),
            proposer: NoModelSpeakerNameProposer())
            .execute(.init(
                meetingID: meetingID,
                ownerName: RecordingController.companionOwnerName(),
                allowsModel: false,
                excludedEntityNames: LearnedVocabularyStore.excludedSpeakerNames()))
        let declined = (try? await store.declinedSpeakerNames(for: meetingID)) ?? []
        return suggestions.filter { !SpeakerNameProposalPolicy.isDeclined($0.name, in: declined) }
    }

    /// The post-capture pass that names speakers before the summary. Disposable
    /// launches never reach a calendar or a model.
    var postCaptureSpeakerNaming: NameSpeakersBeforeSummary {
        let temporary = usesTemporaryMeetingStore
        let captureState = resourceCaptureState
        return NameSpeakersBeforeSummary(
            library: .local(store: store),
            voices: AppPostCaptureVoiceMatching(memory: meetingVoiceMemory(for: .postCapture)),
            candidates: automaticNameCandidates,
            proposer: temporary ? nil : AppDeferredSpeakerNameProposer(services: self),
            proposals: store,
            ownerName: { @MainActor in RecordingController.companionOwnerName() },
            knownNames: store,
            rememberedVoiceNames: makeRememberedVoiceNameReader(),
            isDeferred: { stage in
                SpeakerNamingWorkload.postCapture.isDeferred(stage, captureState: captureState.current)
            },
            autoNameByVoiceEnabled: { VoiceAutoNamingPreference.isEnabled() },
            excludedEntityNames: { LearnedVocabularyStore.excludedSpeakerNames() },
            onReport: SpeakerNamingLog.record)
    }

    /// Names the rename sheet offers. Never prompts for calendar access.
    func speakerNameCandidates(_ meetingID: MeetingID) async -> [SpeakerNameCandidate] {
        let candidates = ListSpeakerNameCandidates(
            names: store,
            calendar: automaticNameCandidates,
            rememberedVoices: makeRememberedVoiceNameReader(),
            ownerName: { @MainActor in RecordingController.companionOwnerName() })
        return (try? await candidates(meetingID)) ?? []
    }

    /// Invitees an automatic step may read: never prompts, never in disposable launches
    /// unless the explicit `-seed-calendar-link` UI test fixture is active.
    var automaticNameCandidates: any MeetingNameCandidateProviding {
        makeCalendarNameCandidates(
            promptsForAccess: false,
            disabled: usesTemporaryMeetingStore && !CalendarLinkUITestFixture.isEnabled)
    }

    private func makeCalendarNameCandidates(
        promptsForAccess: Bool,
        disabled: Bool = false
    ) -> AppCalendarMeetingNameCandidates {
        let store = store
        return AppCalendarMeetingNameCandidates(
            promptsForAccess: promptsForAccess,
            disabled: disabled,
            useFixture: CalendarLinkUITestFixture.isEnabled,
            calendarEventID: { meetingID in
                try await store.calendarEventID(for: meetingID)
            })
    }

    private func makeRememberedVoiceNameReader() -> @Sendable () async -> [String] {
        let temporary = usesTemporaryMeetingStore
        let gallery = voiceGallery
        return {
            guard !temporary else { return [] }
            return await Task.detached(priority: .utility) {
                (try? gallery.voices().map(\.name)) ?? []
            }.value
        }
    }

    /// Queues a meeting's summary again and wakes the worker that writes it.
    func requeueSummaryAfterRename(_ meetingID: MeetingID) async throws -> Bool {
        let queued = try await processPostCaptureJobs.requeueSummary(for: meetingID)
        if queued { kickPostCaptureProcessing() }
        return queued
    }

    func makeMeetingSpeakerNameProposer(
        meetingID: MeetingID,
        workload: SpeakerNamingWorkload = .interactive
    ) -> any MeetingSpeakerNameProposing {
        AppMeetingSpeakerNameProposer(
            workload: workload,
            engine: summaryEngine,
            ollamaModel: ollamaModel,
            probe: .live(mlxDirectory: { [weak self] in
                await self?.installedMLXSummaryModel()?.directory
            }),
            mlxNamer: { [weak self] directory in
                guard let self else {
                    throw SpeakerNamingSetupError.setupRequired(.mlxModelNotDownloaded)
                }
                return self.makeMLXSpeakerNamer(
                    modelDirectory: directory,
                    priority: workload.priority,
                    workloadClass: workload.workloadClass)
            },
            gateway: dataEgressGateway,
            meetingID: meetingID)
    }
}

/// Calendar candidates for naming. Automatic passes read only an access the
/// user already granted; the explicit Suggest names action may ask for it.
/// When a meeting has an explicitly linked calendar event, that event takes
/// exclusive priority over time-window matching (breaking overlapping ties).
struct AppCalendarMeetingNameCandidates: MeetingNameCandidateProviding {
    var promptsForAccess: Bool
    var disabled = false
    var useFixture = false
    var calendarEventID: @Sendable (MeetingID) async throws -> String? = { _ in nil }
    var requestAccess: @Sendable () async -> Bool = { await CalendarAttendeeSource.requestAccess() }
    var hasAccess: @Sendable () -> Bool = { CalendarAttendeeSource.hasAccess }
    var resolveLinkedEvent: @Sendable (String, Date) -> UpcomingEvent? = { id, date in
        CalendarAttendeeSource().event(matching: id, around: date)
    }
    var lookupByTime: @Sendable (Date) async -> [[String]] = { date in
        await CalendarAttendeeSource().attendeesByEvent(around: date)
    }

    func candidates(around date: Date) async -> MeetingNameCandidates {
        guard !disabled else { return MeetingNameCandidates(events: []) }
        if useFixture {
            return MeetingNameCandidates(
                events: CalendarLinkUITestFixture.nearbyEvents(around: date)
                    .map(\.attendees)
                    .filter { !$0.isEmpty })
        }
        guard await ensureCalendarAccess() else { return MeetingNameCandidates(events: []) }
        return MeetingNameCandidates(events: await lookupByTime(date))
    }

    func candidates(for meetingID: MeetingID, around date: Date) async -> MeetingNameCandidates {
        guard !disabled, !Task.isCancelled else { return MeetingNameCandidates(events: []) }
        if useFixture {
            let linkedID: String?
            do {
                linkedID = try await calendarEventID(meetingID)
            } catch {
                return MeetingNameCandidates(events: [])
            }
            guard !Task.isCancelled else { return MeetingNameCandidates(events: []) }
            if let linkedID,
               let event = CalendarLinkUITestFixture.event(matching: linkedID, around: date) {
                return MeetingNameCandidates(events: event.attendees.isEmpty ? [] : [event.attendees])
            }
            return await candidates(around: date)
        }
        // Prompt for calendar access (when allowed) BEFORE resolving the linked
        // event so a first-run "Suggest names" click honors the linked event.
        guard await ensureCalendarAccess(), !Task.isCancelled else {
            return MeetingNameCandidates(events: [])
        }
        let linkedID: String?
        do {
            linkedID = try await calendarEventID(meetingID)
        } catch {
            return MeetingNameCandidates(events: [])
        }
        guard !Task.isCancelled else { return MeetingNameCandidates(events: []) }
        if let linkedID,
           let event = resolveLinkedEvent(linkedID, date) {
            return MeetingNameCandidates(events: event.attendees.isEmpty ? [] : [event.attendees])
        }
        return MeetingNameCandidates(events: await lookupByTime(date))
    }

    private func ensureCalendarAccess() async -> Bool {
        promptsForAccess ? await requestAccess() : hasAccess()
    }
}

private struct NoModelSpeakerNameProposer: MeetingSpeakerNameProposing {
    func proposeNames(
        segments: [TranscriptSegment],
        speakers: [Speaker],
        attendeeCandidates: [String]
    ) async throws -> [MeetingNameProposal] { [] }
}

struct AppSummaryRegeneration: SummaryRegenerationQueueing {
    weak var services: AppServices?

    func requeueSummary(for meetingID: MeetingID) async throws -> Bool {
        guard let services else { return false }
        return try await services.requeueSummaryAfterRename(meetingID)
    }
}

/// Resolves the engine when the pass runs, so a model chosen after launch is
/// used, at background priority once no capture is running.
private struct AppDeferredSpeakerNameProposer: MeetingSpeakerNameProposing {
    weak var services: AppServices?

    func proposeNames(
        segments: [TranscriptSegment],
        speakers: [Speaker],
        attendeeCandidates: [String]
    ) async throws -> [MeetingNameProposal] {
        try await proposeNames(
            segments: segments,
            speakers: speakers,
            attendeeCandidates: attendeeCandidates,
            knownNameHints: [])
    }

    func proposeNames(
        segments: [TranscriptSegment],
        speakers: [Speaker],
        attendeeCandidates: [String],
        knownNameHints: [String]
    ) async throws -> [MeetingNameProposal] {
        guard let meetingID = speakers.first?.meetingID ?? segments.first?.meetingID,
              let services
        else { return [] }
        try await services.waitForSpeakerNamingAdmission(.postCapture, kind: .languageInference)
        let proposer = await services.makeMeetingSpeakerNameProposer(meetingID: meetingID, workload: .postCapture)
        return try await proposer.proposeNames(
            segments: segments,
            speakers: speakers,
            attendeeCandidates: attendeeCandidates,
            knownNameHints: knownNameHints)
    }
}

/// Logs the matches that cleared the automatic bar, distances only (D76).
private struct AppPostCaptureVoiceMatching: MeetingVoiceMatching {
    let memory: ManageMeetingVoiceMemory

    func voiceMatches(for meetingID: MeetingID) async throws -> [MeetingVoiceSuggestion] {
        let matches = try await memory.voiceMatches(for: meetingID)
        VoiceSuggestionLog.autoAssigned(matches.filter(\.isAutoAssignable))
        return matches
    }
}

private struct AppMeetingSpeakerNameProposer: MeetingSpeakerNameProposing {
    let workload: SpeakerNamingWorkload
    let engine: SummaryEngine
    let ollamaModel: String?
    let probe: SpeakerNamingEngineProbe
    let mlxNamer: @MainActor @Sendable (_ directory: URL) throws -> MLXSpeakerNamer
    let gateway: any DataEgressGateway
    let meetingID: MeetingID

    func proposeNames(
        segments: [TranscriptSegment],
        speakers: [Speaker],
        attendeeCandidates: [String]
    ) async throws -> [MeetingNameProposal] {
        try await proposeNames(
            segments: segments,
            speakers: speakers,
            attendeeCandidates: attendeeCandidates,
            knownNameHints: [])
    }

    func proposeNames(
        segments: [TranscriptSegment],
        speakers: [Speaker],
        attendeeCandidates: [String],
        knownNameHints: [String]
    ) async throws -> [MeetingNameProposal] {
        let suggestions: [NameSuggestion]
        switch try await SpeakerNamingRouter.route(engine: engine, ollamaModel: ollamaModel, probe: probe) {
        case .appleOnDevice:
            #if canImport(FoundationModels)
            guard #available(macOS 26.0, *) else {
                throw SpeakerNamingSetupError.setupRequired(.appleRequiresMacOS26)
            }
            suggestions = try await SpeakerNamer(priority: workload.priority).suggestNames(
                segments: segments,
                speakers: speakers,
                attendeeCandidates: attendeeCandidates,
                knownNameHints: knownNameHints)
            #else
            throw SpeakerNamingSetupError.setupRequired(.appleRequiresMacOS26)
            #endif
        case .mlx(let directory):
            let namer = try await mlxNamer(directory)
            suggestions = try await namer.suggestNames(
                segments: segments,
                speakers: speakers,
                attendeeCandidates: attendeeCandidates,
                knownNameHints: knownNameHints)
        case .ollama(let model):
            suggestions = try await OllamaService.speakerNamer(
                model: model,
                gateway: gateway
            ).suggestNames(
                segments: segments,
                speakers: speakers,
                attendeeCandidates: attendeeCandidates,
                knownNameHints: knownNameHints,
                meetingID: meetingID)
        }
        return suggestions.map {
            MeetingNameProposal(label: $0.label, name: $0.name)
        }
    }
}
