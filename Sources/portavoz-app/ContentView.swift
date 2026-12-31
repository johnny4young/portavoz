import AppKit
import CoreSpotlight
import PortavozCore
import SwiftUI

enum Route: Hashable {
    case library
    /// nil = blank recording; an event links the recording to the calendar
    /// meeting it came from (real title instead of the timestamp template).
    case recording(UpcomingEvent?)
    /// Reveals an existing typed recording failure without starting capture.
    case recordingRecovery
    case meeting(MeetingID)
    case ask
    case insights
    case commitments(CommitmentRadarRouteFocus?)
}

extension Route {
    var isCommitmentRadar: Bool {
        guard case .commitments = self else { return false }
        return true
    }
}

enum CommitmentRadarRouteFocus: Hashable {
    case person(PersonID)
    case commitment(CommitmentID)
}

struct ContentView: View {
    let services: AppServices
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings
    @Environment(\.pvSurfaceAppearance) private var surfaceAppearance
    @State private var route: Route?
    @State private var columnVisibility = NavigationSplitViewVisibility.automatic
    @State private var searchFocusRequested = false
    @State private var navigation: DetailNavigation
    @State private var libraryModel: LibraryModel
    @State private var insightsModel: InsightsModel
    @State private var askModel: AskModel
    @State private var commitmentRadarModel: CommitmentRadarModel
    @State private var reminderDraftModel: ReminderDraftModel
    @State private var firstRunHostID = UUID()

    init(services: AppServices) {
        self.services = services
        let libraryModel = services.makeLibraryModel()
        _libraryModel = State(initialValue: libraryModel)
        // A deleted meeting drops out of back and forward, and a recording route
        // returns only to a live session: on an idle one it would start capture.
        _navigation = State(initialValue: DetailNavigation { route in
            switch route {
            case .recording:
                return services.recording.canReturnToLiveSession
            case .meeting(let id):
                guard libraryModel.state.meetingsRead else { return true }
                return libraryModel.state.meetings.contains { $0.id == id }
            default:
                return true
            }
        })
        _insightsModel = State(initialValue: services.makeInsightsModel())
        _askModel = State(initialValue: services.makeAskModel())
        _commitmentRadarModel = State(
            initialValue: services.makeCommitmentRadarModel())
        _reminderDraftModel = State(
            initialValue: services.makeReminderDraftModel())
    }

    /// `startedAt` is stale while preparing and stops meaning anything after Stop.
    private var liveRecordingStartedAt: Date? {
        services.recording.phase == .recording ? services.recording.startedAt : nil
    }

    var body: some View {
        NavigationSplitView(columnVisibility: $columnVisibility) {
            LibraryView(
                model: libraryModel,
                imports: services.audioImports,
                route: $route,
                searchFocusRequested: $searchFocusRequested,
                recordingActive: services.recording.canReturnToLiveSession,
                recordingStartedAt: liveRecordingStartedAt,
                onReturnToRecording: {
                    route = .recording(nil)
                },
                onOpenSearchHit: { hit in openMeeting(hit.meetingID, at: hit.startTime) },
                onOpenMeeting: openMeeting,
                onOpenActivity: {
                    services.pendingSettingsCategory = .data
                    openSettings()
                })
                .navigationSplitViewColumnWidth(min: 200, ideal: 232, max: 360)
                .background { PVDesign.paperSunk.ignoresSafeArea() }
        } detail: {
            Group {
                switch route {
                case .recording(let event):
                    RecordingView(
                        route: $route,
                        event: event,
                        startsAutomatically: true)
                case .recordingRecovery:
                    RecordingView(
                        route: $route,
                        event: nil,
                        startsAutomatically: false)
                case .meeting(let id):
                    MeetingDetailScene(
                        services: services,
                        meetingID: id,
                        route: $route,
                        navigation: navigation)
                        .id(id)  // Reset route-owned state when switching meetings.
                case .ask:
                    AskView(
                        model: askModel,
                        onOpenCitation: { citation in
                            services.requestMeetingSeek(for: citation)
                            route = .meeting(citation.meetingID)
                        },
                        onOpenNoteCitation: { citation in
                            openMeeting(citation.meetingID, at: citation.timestamp)
                        },
                        onOpenCommitments: { ids in
                            route = .commitments(ids.count == 1 ? ids.first.map { .commitment($0) } : nil)
                        })
                case .insights:
                    InsightsView(model: insightsModel, route: $route)
                case .commitments(let focus):
                    CommitmentRadarView(
                        model: commitmentRadarModel,
                        reminders: services.commitmentReminders,
                        reminderDrafts: reminderDraftModel,
                        focus: focus,
                        suggestionsToReview: libraryModel.state.suggestionsToReview,
                        onClearFocus: { route = .commitments(nil) },
                        onOpenCommitment: { route = .commitments(.commitment($0)) },
                        onOpenMeeting: openMeeting)
                case .library, nil:
                    HomeView(
                        model: libraryModel,
                        route: $route,
                        recordingActive: services.recording.canReturnToLiveSession,
                        onRecord: { route = .recording(nil) },
                        onAsk: { question in
                            if let question {
                                askModel.updateDraft(question)
                                askModel.submit()
                            }
                            route = .ask
                        },
                        onOpenAutomations: {
                            services.pendingSettingsCategory = .skills
                            openSettings()
                        },
                        onOpenMeeting: openMeeting)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background { PVDesign.paper.ignoresSafeArea() }
        }
        .pvWindowToolbarSurface(PVDesign.paper)
        .focusedSceneValue(\.libraryCommands, LibraryCommandActions(
            navigate: { route = $0 },
            canStep: { navigation.canStep($0, from: route) },
            step: { navigation.step($0, route: &route) },
            focusSearch: {
                columnVisibility = .all
                searchFocusRequested = true
            }))
        .toolbar {
            ToolbarItem(placement: .automatic) {
                BackgroundWorkIndicator(
                    model: services.backgroundWork,
                    openCenter: {
                        services.pendingSettingsCategory = .data
                        openSettings()
                    })
            }
            .pvSharedBackgroundHidden(surfaceAppearance.usesSolidSurfaces)
        }
        .task {
            // The value-scoped main WindowGroup reuses its primary window
            // instead of creating a duplicate when a citation brings it back.
            services.palette.openMainWindow = {
                openWindow(id: "main", value: MainWindowIdentity.primary)
                NSApp.activate(ignoringOtherApps: true)
            }
            services.palette.onOpenCitation = { citation in
                services.requestMeetingSeek(for: citation)
                services.pendingRoute = .meeting(citation.meetingID)
            }
        }
        .task {
            await services.seedDemoIfRequested()
            await services.routeAutomationEntityIfRequested()
        }
        .task { await services.seedScaleBenchmarkIfRequested() }
        .task { await services.purgeExpiredTrash() }
        .task { await observeRecordingRootEvents() }
        .onChange(of: services.trashDriveStatusRevision) {
            Task { _ = await libraryModel.send(.refreshTrashDriveStatus) }
        }
        .task { await services.seedShowcaseIfRequested() }
        .onOpenURL { url in
            // M16: portavoz://record — Shortcuts/automation tools can start
            // a recording (the user still sees it; nothing records hidden).
            if url.host() == "record" {
                route = .recording(nil)
            }
        }
        .task {
            // Cold start: a Spotlight hit can set pendingRoute BEFORE this
            // view mounts, and onChange never fires for the initial value.
            if let pending = services.pendingRoute {
                route = pending
                services.pendingRoute = nil
            }
        }
        .onContinueUserActivity(CSSearchableItemActionType) { activity in
            // A Spotlight hit: its unique identifier is the meeting UUID.
            guard
                let raw = activity.userInfo?[CSSearchableItemActivityIdentifier] as? String,
                let uuid = UUID(uuidString: raw)
            else { return }
            route = .meeting(MeetingID(rawValue: uuid))
        }
        .task {
            // T4 startup bench (hidden launch arg): measures to first frame,
            // so it must live in the view; it exits the process when done.
            BenchMode.reportStartupIfRequested()
        }
        .onAppear { services.firstRun.register(hostID: firstRunHostID) }
        .task { await services.firstRun.resolve(in: firstRunHostID) }
        .onDisappear { services.firstRun.unregister(hostID: firstRunHostID) }
        .sheet(isPresented: Binding(
            get: {
                LaunchSheetOrder.showsOnboarding(
                    requested: services.firstRun.isPresented(in: firstRunHostID),
                    earlyUserNoticeOnScreen: services.proEntitlement.earlyUserNoticeIsOnScreen)
            },
            set: { services.firstRun.setPresented($0, in: firstRunHostID) }
        )) {
            OnboardingView(onFinish: services.firstRun.finish)
                .portavozLocalized()
                .portavozSurfaceAppearance()
                .environment(services)
                .tint(PVDesign.controlTint)
                .presentationBackground(PVDesign.paper)
        }
        .onAppear { services.legacyDictation.register(hostID: firstRunHostID) }
        .task { await services.legacyDictation.claimNotice(in: firstRunHostID) }
        .onDisappear { services.legacyDictation.unregister(hostID: firstRunHostID) }
        .sheet(isPresented: Binding(
            get: {
                LaunchSheetOrder.showsLaunchNotice(
                    requested: legacyNoticeShowing,
                    onboardingRequested: services.firstRun.isPresented(in: firstRunHostID),
                    earlyUserNoticeOnScreen: services.proEntitlement.earlyUserNoticeIsOnScreen)
            },
            set: { if !$0 { services.legacyDictation.dismissNotice() } }
        )) {
            DictationMovedNoticeSheet(
                model: services.legacyDictation, dismiss: services.legacyDictation.dismissNotice)
                .onAppear { services.legacyDictation.noticeDidAppear() }
                .portavozLocalized()
                .portavozSurfaceAppearance()
                .tint(PVDesign.controlTint)
                .presentationBackground(PVDesign.paper)
        }
        .proEarlyUserNotice(
            model: services.proEntitlement, hostID: firstRunHostID,
            deferred: services.firstRun.isPresented(in: firstRunHostID)
                || legacyNoticeShowing)
        .proPaywallSheet(model: services.proEntitlement, host: .mainWindow)
        .onChange(of: route) { old, new in navigation.record(from: old, to: new) }
        .onChange(of: services.pendingRoute) { _, pending in
            if let pending {
                route = pending
                services.pendingRoute = nil
            }
        }
    }

    /// Observes mount, unmount, and foreground activation only while the main
    /// window is mounted, keeping AppServices unit tests isolated.
    private func observeRecordingRootEvents() async {
        let workspaceCenter = NSWorkspace.shared.notificationCenter
        let appCenter = NotificationCenter.default
        services.pendingAudioRemovalCoordinator.beginObserving()
        let handle: @Sendable () -> Void = { [weak services] in
            Task { @MainActor in
                services?.pendingAudioRemovalCoordinator.trigger()
            }
        }
        let tokens = [
            workspaceCenter.addObserver(
                forName: NSWorkspace.didMountNotification, object: nil, queue: .main
            ) { _ in handle() },
            workspaceCenter.addObserver(
                forName: NSWorkspace.didUnmountNotification, object: nil, queue: .main
            ) { _ in handle() },
            appCenter.addObserver(
                forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
            ) { _ in handle() }
        ]
        defer {
            workspaceCenter.removeObserver(tokens[0])
            workspaceCenter.removeObserver(tokens[1])
            appCenter.removeObserver(tokens[2])
            services.pendingAudioRemovalCoordinator.endObserving()
        }
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(3_600))
        }
    }

    private var legacyNoticeShowing: Bool { services.legacyDictation.presentsNotice(in: firstRunHostID) }

    /// Opens a meeting, at a moment when one is given.
    private func openMeeting(_ meetingID: MeetingID, at timestamp: TimeInterval?) {
        if let timestamp {
            services.requestMeetingSeek(meetingID: meetingID, timestamp: timestamp)
        }
        route = .meeting(meetingID)
    }
}
