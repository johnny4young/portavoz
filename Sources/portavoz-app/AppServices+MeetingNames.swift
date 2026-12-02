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
        let descriptor = selectedMLXDescriptor
        let proposer = AppMeetingSpeakerNameProposer(
            engine: summaryEngine,
            ollamaModel: ollamaModel,
            mlxDirectory: { [modelLifecycle] in
                await modelLifecycle.installation(for: descriptor)?.directory
            },
            mlxNamer: { [weak self] directory in
                guard let self else {
                    throw AppSpeakerNamingError.setupRequired(SummarySetupIssue.mlxModelNotDownloaded.message)
                }
                return self.makeMLXSpeakerNamer(modelDirectory: directory)
            },
            gateway: dataEgressGateway,
            meetingID: meetingID)
        // Same owner identity the Apuntador uses: mentions of that name are
        // people addressing the owner, never another speaker's identity.
        return try await SuggestMeetingSpeakerNames(
            library: .local(store: store),
            candidates: AppCalendarMeetingNameCandidates(),
            proposer: proposer)
            .execute(.init(
                meetingID: meetingID,
                ownerName: RecordingController.companionOwnerName()))
    }
}

private enum AppSpeakerNamingError: LocalizedError {
    case setupRequired(String)

    var errorDescription: String? {
        switch self {
        case .setupRequired(let message): message
        }
    }
}

private struct AppCalendarMeetingNameCandidates: MeetingNameCandidateProviding {
    func names(around date: Date) async -> [String] {
        await CalendarAttendeeSource().attendees(around: date)
    }
}

private struct AppMeetingSpeakerNameProposer: MeetingSpeakerNameProposing {
    let engine: SummaryEngine
    let ollamaModel: String?
    let mlxDirectory: @Sendable () async -> URL?
    let mlxNamer: @MainActor @Sendable (_ directory: URL) throws -> MLXSpeakerNamer
    let gateway: any DataEgressGateway
    let meetingID: MeetingID

    func proposeNames(
        segments: [TranscriptSegment],
        speakers: [Speaker],
        attendeeCandidates: [String]
    ) async throws -> [MeetingNameProposal] {
        let suggestions: [NameSuggestion]
        switch engine {
        case .appleOnDevice:
            suggestions = try await SpeakerNamer().suggestNames(
                segments: segments,
                speakers: speakers,
                attendeeCandidates: attendeeCandidates)
        case .mlx:
            guard let directory = await mlxDirectory() else {
                throw AppSpeakerNamingError.setupRequired(
                    SummarySetupIssue.mlxModelNotDownloaded.message)
            }
            let namer = try await mlxNamer(directory)
            suggestions = try await namer.suggestNames(
                segments: segments,
                speakers: speakers,
                attendeeCandidates: attendeeCandidates)
        case .ollama:
            guard let model = ollamaModel, !model.isEmpty else {
                throw AppSpeakerNamingError.setupRequired(
                    SummarySetupIssue.ollamaModelNotSelected.message)
            }
            suggestions = try await OllamaService.speakerNamer(
                model: model,
                gateway: gateway
            ).suggestNames(
                segments: segments,
                speakers: speakers,
                attendeeCandidates: attendeeCandidates,
                meetingID: meetingID)
        }
        return suggestions.map {
            MeetingNameProposal(label: $0.label, name: $0.name)
        }
    }
}
