import AppKit
import CoreSpotlight
import PortavozCore
import UserNotifications

/// AppKit delegate for the plumbing SwiftUI does not deliver reliably on
/// macOS: a Spotlight hit's user activity arrives HERE (field bug: the
/// view-level `onContinueUserActivity` never fired — the system only
/// activated the app). Navigation goes through `AppServices.pendingRoute`,
/// the same channel the pre-meeting banner uses from outside the window
/// hierarchy.
final class PortavozAppDelegate:
    NSObject,
    NSApplicationDelegate,
    UNUserNotificationCenterDelegate {
    /// Wired when `AppLaunchModel` activates ready services. Cold-launch files
    /// and Spotlight activities arriving while the store opens off `@MainActor`
    /// wait in process-local slots and replay on activation.
    @MainActor static weak var services: AppServices?
    @MainActor private static var pendingOpenURLs: [URL] = []
    @MainActor private static var pendingSpotlightMeetingID: MeetingID?
    @MainActor private static var didRouteSimulatedReminder = false
    @MainActor private var stopRecordingIntentTask: Task<Void, Never>?

    func applicationWillFinishLaunching(_ notification: Notification) {
        _ = notification
        guard !runsProductionSyncQualification else { return }
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        center.setNotificationCategories([
            AppReminderNotificationMetadata.category,
            AppCallEndedNotification.category
        ])
        Task { await AppCallEndedNotification.notifier.removeOrphans() }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        _ = notification
        guard !runsProductionSyncQualification else { return }
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(startRecordingIntentRequested(_:)),
            name: PortavozAppIntentBridge.startRecordingRequested,
            object: nil)
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(stopRecordingIntentRequested(_:)),
            name: PortavozAppIntentBridge.stopRecordingRequested,
            object: nil)
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(navigationIntentRequested(_:)),
            name: PortavozAppIntentBridge.navigationRequested,
            object: nil)
        MainActor.assumeIsolated {
            #if DEBUG
            UITestOwnedExit.installIfRequested()
            #endif
            routePendingStartRecordingIntent()
            routePendingStopRecordingIntent()
            routePendingNavigationIntent()
            if Self.services != nil {
                Self.routeSimulatedReminderOnceIfRequested()
            }
        }
    }

    @MainActor
    static func didActivateServices(_ services: AppServices) {
        self.services = services
        if let meetingID = pendingSpotlightMeetingID {
            pendingSpotlightMeetingID = nil
            services.pendingRoute = .meeting(meetingID)
        }
        let queuedURLs = pendingOpenURLs
        pendingOpenURLs.removeAll()
        importBundleURLs(queuedURLs, into: services)
        routeSimulatedReminderOnceIfRequested()
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    @MainActor @objc
    private func startRecordingIntentRequested(_ notification: Notification) {
        _ = notification
        routePendingStartRecordingIntent()
    }

    @MainActor @objc
    private func stopRecordingIntentRequested(_ notification: Notification) {
        _ = notification
        routePendingStopRecordingIntent()
    }

    @MainActor @objc
    private func navigationIntentRequested(_ notification: Notification) {
        _ = notification
        routePendingNavigationIntent()
    }

    @MainActor
    private func routePendingStartRecordingIntent() {
        // Do not consume the one-shot request until its destination exists.
        // This also protects future lifecycle changes that might construct the
        // SwiftUI service graph after the AppKit delegate finishes launching.
        guard let services = Self.services else { return }
        let disposition = Self.startRecordingIntentDisposition(
            for: services.recording.phase,
            stopTaskIsRunning: stopRecordingIntentTask != nil)
        guard PortavozAppIntentBridge.consumeStartRecordingRequest(
            as: disposition
        ) else { return }

        NSApp.activate(ignoringOtherApps: true)
        switch disposition {
        case .accepted, .alreadyRecording:
            services.pendingRoute = .recording(nil)
            services.palette.openMainWindow?()
        case .alreadyStopping:
            break
        case .recoveryRequired:
            services.pendingRoute = .recordingRecovery
            services.palette.openMainWindow?()
        case .queued, .expired, .databaseUnavailable:
            break
        }
    }

    @MainActor
    private func routePendingStopRecordingIntent() {
        // Preserve a cold-launch request until the complete service graph
        // exists. Once it does, consume exactly one disposition synchronously
        // so Shortcuts/Siri receive an honest result from perform().
        guard let services = Self.services else { return }
        let disposition = Self.stopRecordingIntentDisposition(
            for: services.recording.phase,
            stopTaskIsRunning: stopRecordingIntentTask != nil)
        guard PortavozAppIntentBridge.consumeStopRecordingRequest(
            as: disposition
        ) else { return }

        NSApp.activate(ignoringOtherApps: true)
        switch disposition {
        case .accepted:
            // Keep durable finalization and any typed recovery visible even if
            // the user invoked the action while browsing another meeting.
            services.pendingRoute = .recording(nil)
            services.palette.openMainWindow?()
            stopRecordingIntentTask = Task { @MainActor [weak self] in
                await services.recording.stop(services: services)
                self?.stopRecordingIntentTask = nil
            }
        case .recordingIsPreparing, .alreadyStopping:
            services.pendingRoute = .recording(nil)
            services.palette.openMainWindow?()
        case .recoveryRequired:
            services.pendingRoute = .recordingRecovery
            services.palette.openMainWindow?()
        case .queued, .noActiveRecording:
            break
        }
    }

    @MainActor
    private func routePendingNavigationIntent() {
        guard let services = Self.services,
              let request = PortavozAppIntentBridge.consumeNavigationRequest()
        else { return }

        services.pendingRoute = Self.route(for: request)
        NSApp.activate(ignoringOtherApps: true)
        services.palette.openMainWindow?()
    }

    @MainActor
    static func route(
        for request: PortavozAppIntentBridge.NavigationRequest
    ) -> Route {
        switch request {
        case .library:
            .library
        case .commitments:
            .commitments(nil)
        case .meeting(let value):
            UUID(uuidString: value).map { .meeting(MeetingID(rawValue: $0)) }
                ?? .library
        case .person(let value):
            UUID(uuidString: value).map {
                .commitments(.person(PersonID(rawValue: $0)))
            } ?? .commitments(nil)
        case .commitment(let value):
            UUID(uuidString: value).map {
                .commitments(.commitment(CommitmentID(rawValue: $0)))
            } ?? .commitments(nil)
        }
    }

    @MainActor
    static func startRecordingIntentDisposition(
        for phase: RecordingPhase,
        stopTaskIsRunning: Bool
    ) -> PortavozAppIntentBridge.StartRecordingRequestDisposition {
        if stopTaskIsRunning { return .alreadyStopping }
        return switch phase {
        case .idle, .done:
            .accepted
        case .preparing, .recording:
            .alreadyRecording
        case .processing:
            .alreadyStopping
        case .failed:
            .recoveryRequired
        }
    }

    @MainActor
    static func stopRecordingIntentDisposition(
        for phase: RecordingPhase,
        stopTaskIsRunning: Bool
    ) -> PortavozAppIntentBridge.StopRecordingRequestDisposition {
        if stopTaskIsRunning { return .alreadyStopping }
        return switch phase {
        case .idle, .done:
            .noActiveRecording
        case .preparing:
            .recordingIsPreparing
        case .recording:
            .accepted
        case .processing:
            .alreadyStopping
        case .failed:
            .recoveryRequired
        }
    }

    /// Double-clicking a `.portavoz` file: import it as a new meeting and
    /// navigate there (same pendingRoute channel as Spotlight hits).
    func application(_ application: NSApplication, open urls: [URL]) {
        MainActor.assumeIsolated {
            let bundles = urls.filter { $0.pathExtension.lowercased() == "portavoz" }
            guard !bundles.isEmpty else { return }
            guard let services = Self.services else {
                Self.pendingOpenURLs.append(contentsOf: bundles)
                return
            }
            Self.importBundleURLs(bundles, into: services)
        }
    }

    @MainActor
    private static func importBundleURLs(_ urls: [URL], into services: AppServices) {
        for url in urls {
            Task { @MainActor in
                do {
                    services.pendingRoute = .meeting(try await services.importBundle(from: url))
                    services.openMainWindowOrActivate()
                } catch {
                    NSApp.presentError(error)
                }
            }
        }
    }

    func application(
        _ application: NSApplication,
        continue userActivity: NSUserActivity,
        restorationHandler: @escaping ([any NSUserActivityRestoring]) -> Void
    ) -> Bool {
        guard userActivity.activityType == CSSearchableItemActionType,
            let raw = userActivity.userInfo?[CSSearchableItemActivityIdentifier] as? String,
            let uuid = UUID(uuidString: raw)
        else { return false }
        MainActor.assumeIsolated {
            let target = MeetingID(rawValue: uuid)
            if let services = Self.services {
                services.pendingRoute = .meeting(target)
                services.openMainWindowOrActivate()
            } else {
                Self.pendingSpotlightMeetingID = target
            }
        }
        return true
    }

    /// CKSyncEngine's silent push contains no Portavoz payload. It only wakes
    /// the same serialized manual cycle used by journal and explicit actions.
    func application(
        _ application: NSApplication,
        didReceiveRemoteNotification userInfo: [String: Any]
    ) {
        _ = userInfo
        MainActor.assumeIsolated {
            if let handler = ProductionSyncQualificationPushBridge
                .didReceiveRemoteChange {
                handler()
                return
            }
            Self.services?.meetingSync.remoteChangeReceived()
        }
    }

    func application(
        _ application: NSApplication,
        didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data
    ) {
        _ = application
        _ = deviceToken
        MainActor.assumeIsolated {
            ProductionSyncQualificationPushBridge.didRegister?()
        }
    }

    func application(
        _ application: NSApplication,
        didFailToRegisterForRemoteNotificationsWithError error: any Error
    ) {
        _ = application
        _ = error
        MainActor.assumeIsolated {
            ProductionSyncQualificationPushBridge.didFailRegistration?()
        }
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (
            UNNotificationPresentationOptions
        ) -> Void
    ) {
        _ = center
        completionHandler([.banner, .sound])
        if let record = reminderRecord(from: notification) {
            Task { @MainActor in
                await Self.services?.commitmentReminders.recordPresentation(record)
            }
        }
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        _ = center
        if response.notification.request.content.categoryIdentifier
            == AppCallEndedNotification.categoryIdentifier {
            let reply = AppCallEndedNotification.response(for: response.actionIdentifier)
            let identifier = response.notification.request.identifier
            let sessionID = (response.notification.request.content.userInfo[AppCallEndedNotification.sessionKey]
                as? String).flatMap(UUID.init(uuidString:))
            completionHandler()
            Task { @MainActor in Self.handleCallEnded(reply, identifier: identifier, sessionID: sessionID) }
            return
        }
        guard let record = reminderRecord(from: response.notification) else {
            completionHandler()
            return
        }
        let action = AppReminderNotificationMetadata.responseAction(
            for: response.actionIdentifier)
        completionHandler()
        switch action {
        case .openRadar:
            Task { @MainActor in
                await Self.routeCommitmentReminder(record)
            }
        case .snooze:
            let handledAt = Date()
            Task { @MainActor in
                await Self.snoozeCommitmentReminder(
                    record,
                    handledAt: handledAt)
            }
        case .dismiss:
            let handledAt = Date()
            Task { @MainActor in
                await Self.dismissCommitmentReminder(
                    record,
                    handledAt: handledAt)
            }
        case .ignore:
            break
        }
    }
}

private extension PortavozAppDelegate {
    @MainActor
    static func handleCallEnded(
        _ reply: AppCallEndedNotification.Response?, identifier: String, sessionID: UUID?
    ) {
        let notifier = AppCallEndedNotification.notifier
        guard let reply, let services, let sessionID,
            notifier.accepts(identifier: identifier, sessionID: sessionID)
        else { return }
        switch reply {
        case .stop:
            Task {
                guard notifier.accepts(identifier: identifier, sessionID: sessionID) else { return }
                services.pendingRoute = .recording(nil)
                services.openMainWindowOrActivate()
                await services.recording.stop(services: services)
            }
        case .keepRecording:
            services.recording.keepRecordingAfterCallEnded()
        case .open:
            services.pendingRoute = .recording(nil)
            services.openMainWindowOrActivate()
        }
    }

    var runsProductionSyncQualification: Bool {
        ProductionSyncQualificationConfiguration.isRequested(
            arguments: ProcessInfo.processInfo.arguments)
    }

    func reminderRecord(
        from notification: UNNotification
    ) -> AppReminderNotificationRecord? {
        let request = notification.request
        guard request.content.categoryIdentifier ==
                AppReminderNotificationMetadata.categoryIdentifier
        else { return nil }
        return AppReminderNotificationMetadata.record(
            identifier: request.identifier,
            userInfo: request.content.userInfo,
            deliveredAt: notification.date)
    }

    @MainActor
    static func routeCommitmentReminder(
        _ record: AppReminderNotificationRecord
    ) async {
        await services?.commitmentReminders.recordPresentation(record)
        services?.pendingRoute = .commitments(.commitment(record.commitmentID))
        services?.openMainWindowOrActivate()
    }

    @MainActor
    static func snoozeCommitmentReminder(
        _ record: AppReminderNotificationRecord,
        handledAt: Date
    ) async {
        await services?.commitmentReminders.snooze(
            record,
            handledAt: handledAt,
            until: handledAt.addingTimeInterval(
                AppReminderNotificationMetadata.snoozeInterval))
    }

    @MainActor
    static func dismissCommitmentReminder(
        _ record: AppReminderNotificationRecord,
        handledAt: Date
    ) async {
        await services?.commitmentReminders.dismiss(
            record,
            handledAt: handledAt)
    }

    @MainActor
    static func routeSimulatedReminderOnceIfRequested() {
        guard !didRouteSimulatedReminder else { return }
        let process = ProcessInfo.processInfo
        guard process.arguments.contains("-use-temp-store"),
              process.arguments.contains("-simulate-reminder-open")
        else { return }
        didRouteSimulatedReminder = true
        let commitmentID = CommitmentID()
        let deliveredAt = Date()
        Task { @MainActor in
            await Self.routeCommitmentReminder(AppReminderNotificationRecord(
                identifier: AppReminderNotificationScheduler.identifier(
                    for: commitmentID),
                commitmentID: commitmentID,
                scheduledFor: deliveredAt,
                sourceDueAt: deliveredAt,
                deliveredAt: deliveredAt))
        }
    }
}
