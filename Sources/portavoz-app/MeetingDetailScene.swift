import ApplicationKit
import Foundation
import PortavozCore
import SwiftUI
import TranscriptionKit
import PortavozFeatureKit

/// Route-scoped composition for one Meeting Detail window destination.
///
/// This is the only Meeting Detail presentation type allowed to know the app
/// composition root. The child view receives a route-owned model, immutable
/// presentation values, and explicit meeting-scoped actions.
@MainActor
struct MeetingDetailScene: View {
    let services: AppServices
    let meetingID: MeetingID
    @Binding var route: Route?
    let navigation: DetailNavigation

    @Environment(\.locale) private var locale
    @Environment(\.openSettings) private var openSettings
    @Environment(\.timeZone) private var timeZone
    @State private var model: MeetingDetailModel
    @State private var flow = MeetingDetailFlowState()
    @AppStorage("mirrorAfterMeeting") private var mirrorAfterMeeting = false

    init(
        services: AppServices,
        meetingID: MeetingID,
        route: Binding<Route?>,
        navigation: DetailNavigation
    ) {
        self.services = services
        self.meetingID = meetingID
        _route = route
        self.navigation = navigation
        _model = State(initialValue: services.makeMeetingDetailModel(meetingID))
    }

    var body: some View {
        MeetingDetailView(
            meetingID: meetingID,
            model: model,
            flow: flow,
            presentation: MeetingDetailPresentation(
                locale: locale,
                timeZone: timeZone),
            sceneValues: sceneValues,
            sceneActions: sceneActions,
            navigation: navigation)
    }

    private var sceneValues: MeetingDetailSceneValues {
        MeetingDetailSceneValues(
            refinePhase: services.refines.phase(for: meetingID),
            pendingSeek: services.pendingMeetingSeek,
            justRecorded: services.justRecorded,
            mirrorAfterMeeting: mirrorAfterMeeting,
            summaryEngine: services.summaryEngine,
            ollamaModel: services.ollamaModel,
            appleSummaryAvailable: services.appleSummaryAvailable,
            mlxDownloaded: services.mlxDownloaded,
            performanceProfile: services.meetingDetailPerformanceProfile)
    }

    private var sceneActions: MeetingDetailSceneActions {
        MeetingDetailSceneActions(
            openSettings: { category in
                services.pendingSettingsCategory = category
                openSettings()
            },
            exportBundle: { includeAudio in
                try await services.exportMeetingBundleArchive(
                    meetingID: meetingID,
                    includeAudio: includeAudio)
            },
            regenerateSummary: { request in
                await services.regenerateSummary.execute(request)
            },
            regenerateCompanionCards: { request in
                await services.regenerateCompanionCards.execute(request)
            },
            enhanceNotes: { request in
                await services.enhanceMeetingNotes.execute(request)
            },
            clearRefine: {
                services.refines.clear(meetingID)
            },
            cancelRefine: {
                services.refines.cancel(meetingID)
            },
            startRefine: { detail, languagePolicy in
                services.refines.start(
                    meetingID: meetingID,
                    meeting: detail.meeting,
                    speakers: detail.speakers,
                    segments: detail.segments,
                    useCase: services.refineMeeting.draft,
                    languagePolicy: languagePolicy)
            },
            applyRefine: { request in
                try await services.applyMeetingDetailRefine(request)
            },
            averageMyShare: {
                await services.averageMyShare(excluding: meetingID)
            },
            acknowledgePendingSeek: { requestID in
                guard services.pendingMeetingSeek?.id == requestID else { return }
                services.pendingMeetingSeek = nil
            },
            clearJustRecorded: {
                services.justRecorded = nil
            },
            closeDetail: {
                route = nil
            },
            openRoute: { route = $0 },
            stepHistory: { navigation.step($0, route: &route) },
            showInsights: {
                route = .insights
            },
            disableMirrorAfterMeeting: {
                mirrorAfterMeeting = false
            },
            translateTranscript: { core, language in
                Task { await services.translateMeetingTranscript(core, into: language) }
            },
            cancelTranscriptTranslation: {
                Task { await services.cancelMeetingTranscriptTranslation(meetingID) }
            },
            speakerNameCandidates: {
                await services.speakerNameCandidates(meetingID)
            },
            setExcludeFromSpotlight: { excluded in
                try await services.setMeetingExcludedFromSpotlight(excluded, meetingID: meetingID)
            },
            checkProChoice: { feature in
                services.proEntitlement.checkChoice(of: feature, host: .mainWindow)
            },
            checkProAccess: { feature in
                services.proEntitlement.checkAccess(to: feature, meetingID: meetingID)
            },
            admitsProQuietly: { feature in
                services.proEntitlement.admitsFeatureLeftOn(feature, meetingID: meetingID)
            })
    }
}

/// Observable process values projected by the scene for one selected meeting.
/// This stays data-only; mutations travel through `MeetingDetailSceneActions`.
struct MeetingDetailSceneValues {
    let refinePhase: RefineService.Phase?
    let pendingSeek: MeetingSeekRequest?
    let justRecorded: MeetingID?
    let mirrorAfterMeeting: Bool
    let summaryEngine: SummaryEngine
    let ollamaModel: String?
    let appleSummaryAvailable: Bool
    let mlxDownloaded: Bool
    let performanceProfile: MeetingDetailPerformanceProfile
}

/// Explicit route-level capabilities used to compose Meeting Detail sections.
/// Child sections receive only the relevant closure from this boundary.
struct MeetingDetailSceneActions {
    let openSettings: @MainActor (SettingsCategory) -> Void
    let exportBundle: @MainActor (Bool) async throws -> ExportMeetingBundleArchiveOutcome
    let regenerateSummary:
        @MainActor (RegenerateSummaryRequest) async -> SummaryRegenerationResult
    let regenerateCompanionCards:
        @MainActor (RegenerateCompanionCardsRequest) async -> RegenerateCompanionCardsResult
    let enhanceNotes:
        @MainActor (EnhanceMeetingNotesRequest) async -> EnhanceMeetingNotesResult
    let clearRefine: @MainActor () -> Void
    let cancelRefine: @MainActor () -> Void
    let startRefine:
        @MainActor (MeetingReviewReadModel, TranscriptLanguagePolicy?) -> Void
    let applyRefine:
        @MainActor (ApplyRefinedMeetingRequest) async throws -> ApplyRefinedMeetingResult
    let averageMyShare: @MainActor () async -> Double?
    let acknowledgePendingSeek: @MainActor (UUID) -> Void
    let clearJustRecorded: @MainActor () -> Void
    let closeDetail: @MainActor () -> Void
    let openRoute: @MainActor (Route) -> Void
    let stepHistory: @MainActor (DetailNavigationHistory.Direction) -> Void
    let showInsights: @MainActor () -> Void
    let disableMirrorAfterMeeting: @MainActor () -> Void
    let translateTranscript: @MainActor (MeetingReviewCore, String) -> Void
    let cancelTranscriptTranslation: @MainActor () -> Void
    let speakerNameCandidates: @MainActor () async -> [SpeakerNameCandidate]
    let setExcludeFromSpotlight: @MainActor (Bool) async throws -> Void
    let checkProChoice: @MainActor (ProFeature) -> Bool
    let checkProAccess: @MainActor (ProFeature) -> Bool
    let admitsProQuietly: @MainActor (ProFeature) -> Bool
}
