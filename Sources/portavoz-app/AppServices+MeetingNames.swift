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
            candidates: calendarNameCandidates(promptsForAccess: true),
            proposer: proposer)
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
            candidates: automaticNameCandidates,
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
            isDeferred: { stage in
                SpeakerNamingWorkload.postCapture.isDeferred(stage, captureState: captureState.current)
            },
            autoNameByVoiceEnabled: { VoiceAutoNamingPreference.isEnabled() },
            excludedEntityNames: { LearnedVocabularyStore.excludedSpeakerNames() },
            onReport: SpeakerNamingLog.record)
    }

    /// Names the rename sheet offers. Never prompts for calendar access.
    func speakerNameCandidates(_ meetingID: MeetingID) async -> [SpeakerNameCandidate] {
        let temporary = usesTemporaryMeetingStore
        let gallery = voiceGallery
        let candidates = ListSpeakerNameCandidates(
            names: store,
            calendar: automaticNameCandidates,
            rememberedVoices: {
                guard !temporary else { return [] }
                return await Task.detached(priority: .utility) {
                    (try? gallery.voices().map(\.name)) ?? []
                }.value
            },
            ownerName: { @MainActor in RecordingController.companionOwnerName() })
        return (try? await candidates(meetingID)) ?? []
    }

    /// Invitees an automatic step may read: never prompts, never in disposable launches.
    var automaticNameCandidates: any MeetingNameCandidateProviding {
        calendarNameCandidates(promptsForAccess: false)
    }

    private func calendarNameCandidates(promptsForAccess: Bool) -> AppCalendarMeetingNameCandidates {
        let store = store
        let linkedEventID: @Sendable (MeetingID) async throws -> String? = {
            try await store.calendarEventID(for: $0)
        }
        if CalendarLinkUITestFixture.isEnabled {
            return AppCalendarMeetingNameCandidates(
                hasAccess: { true },
                linkedEventID: linkedEventID,
                linkedEvent: { id, date in
                    CalendarLinkUITestFixture.events(near: date).first { $0.id == id }
                },
                attendeesByEvent: {
                    MeetingNameCandidates(events: CalendarLinkUITestFixture.events(near: $0).map(\.attendees))
                })
        }
        let disposable = usesTemporaryMeetingStore
        return AppCalendarMeetingNameCandidates(
            hasAccess: {
                guard !disposable else { return false }
                return promptsForAccess
                    ? await CalendarAttendeeSource.requestAccess() : CalendarAttendeeSource.hasAccess
            },
            linkedEventID: linkedEventID)
    }

    /// Queues a meeting's summary again and wakes the worker that writes it.
    func requeueSummary(of meetingID: MeetingID) async throws -> Bool {
        let queued = try await processPostCaptureJobs.requeueSummary(for: meetingID)
        if queued { kickPostCaptureProcessing() }
        return queued
    }

    /// Only a queued summary runs a refused naming pass again.
    func hasQueuedSummary(for meetingID: MeetingID) async -> Bool {
        let jobs = (try? await store.processingJobs(for: meetingID)) ?? []
        return jobs.contains { $0.kind == .summary && [.pending, .running].contains($0.state) }
    }

    func makeMeetingSpeakerNameProposer(
        meetingID: MeetingID,
        workload: SpeakerNamingWorkload = .interactive,
        retriesLater: Bool = false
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
                    workloadClass: workload.workloadClass,
                    retriesLater: retriesLater)
            },
            gateway: dataEgressGateway,
            meetingID: meetingID)
    }
}

/// Calendar candidates for naming. Automatic passes read only an access the
/// user already granted; the explicit Suggest names action may ask for it.
/// The event a meeting is linked to answers alone; the events around its start
/// answer when there is no link or the event is gone.
struct AppCalendarMeetingNameCandidates: MeetingNameCandidateProviding {
    let hasAccess: @Sendable () async -> Bool
    let linkedEventID: @Sendable (MeetingID) async throws -> String?
    var linkedEvent: @Sendable (String, Date) -> UpcomingEvent? = {
        CalendarAttendeeSource().event(matching: $0, near: $1)
    }
    var attendeesByEvent: @Sendable (Date) async -> MeetingNameCandidates = {
        let guests = await CalendarAttendeeSource().attendeesByEvent(around: $0)
        return MeetingNameCandidates(events: guests.events, mayHaveMoreGuests: guests.mayHaveMoreGuests)
    }

    func candidates(for meetingID: MeetingID, around date: Date) async -> MeetingNameCandidates {
        guard await hasAccess() else { return MeetingNameCandidates(events: []) }
        do {
            if let id = try await linkedEventID(meetingID), let event = linkedEvent(id, date) {
                return MeetingNameCandidates(
                    events: event.attendees.isEmpty ? [] : [event.attendees],
                    mayHaveMoreGuests: event.mayHaveMoreGuests)
            }
            return await attendeesByEvent(date)
        } catch {
            // An unreadable link must not name people from another event.
            return MeetingNameCandidates(events: [])
        }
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
        return try await services.requeueSummary(of: meetingID)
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
        guard let meetingID = speakers.first?.meetingID ?? segments.first?.meetingID,
              let services
        else { return [] }
        try await services.waitForSpeakerNamingAdmission(.postCapture, kind: .languageInference)
        let proposer = await services.makeMeetingSpeakerNameProposer(
            meetingID: meetingID, workload: .postCapture,
            retriesLater: await services.hasQueuedSummary(for: meetingID))
        return try await proposer.proposeNames(
            segments: segments, speakers: speakers, attendeeCandidates: attendeeCandidates)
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
                attendeeCandidates: attendeeCandidates)
            #else
            throw SpeakerNamingSetupError.setupRequired(.appleRequiresMacOS26)
            #endif
        case .mlx(let directory):
            let namer = try await mlxNamer(directory)
            suggestions = try await namer.suggestNames(
                segments: segments,
                speakers: speakers,
                attendeeCandidates: attendeeCandidates)
        case .ollama(let model):
            do {
                suggestions = try await OllamaService.speakerNamer(
                    model: model,
                    gateway: gateway
                ).suggestNames(
                    segments: segments,
                    speakers: speakers,
                    attendeeCandidates: attendeeCandidates,
                    meetingID: meetingID)
            } catch DataEgressGatewayError.cloudModel {
                throw SpeakerNamingSetupError.setupRequired(.ollamaModelInCloud)
            }
        }
        return suggestions.map {
            MeetingNameProposal(label: $0.label, name: $0.name)
        }
    }
}
