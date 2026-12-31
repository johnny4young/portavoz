import AppKit
import CloudKit
import Foundation
import IntegrationsKit
import Observation
import PortavozCore
import StorageKit

@MainActor
protocol MeetingSyncModelClient: AnyObject {
    func resumeIfConsented() async -> CloudMeetingSyncStatus
    func enable() async -> CloudMeetingSyncStatus
    func accountDidChange() async -> CloudMeetingSyncStatus
    func synchronizeNow() async -> CloudMeetingSyncStatus
    func retryNow() async -> CloudMeetingSyncStatus
    func includeExistingLibrary() async -> CloudMeetingSyncStatus
    func pause() async -> CloudMeetingSyncStatus
    func removeThisDevice() async -> CloudMeetingSyncStatus
    func currentStatus() async -> CloudMeetingSyncStatus
    func exposure() async -> MeetingSyncExposure
    func observeJournal() async -> AsyncThrowingStream<MeetingSyncJournalStatus, Error>
    func observeAccountChanges() -> AsyncStream<Void>
    func setRemoteNotificationsEnabled(_ enabled: Bool)
}

/// Process-scoped presentation owner for opt-in sync. It converts local
/// journal/account/push signals into serialized manual lifecycle cycles; no
/// SwiftUI view owns a long-lived observer or CloudKit object.
@MainActor
@Observable
final class MeetingSyncModel {
    enum Action {
        case enable
        case synchronize
        case retry
        case includeExistingLibrary
        case pause
        case removeThisDevice
    }

    private(set) var status = CloudMeetingSyncStatus.localOnly
    private(set) var isBusy = false

    private let client: any MeetingSyncModelClient
    private let journalDebounce: Duration
    private let journalRestartDelay: Duration
    private let journalRestartSleep: @MainActor @Sendable (Duration) async -> Void
    private let telemetry: ResourceWorkloadTelemetry
    private var didStart = false
    private var hasLoadedState = false
    private var remoteNotificationsEnabled = false
    private var synchronizationRequested = false
    private var accountRefreshRequested = false
    private var queuedActions: [Action] = []
    private var journalRestartAttempts = 0
    /// Bumped whenever the journal slot changes hands, so a task that lost
    /// the slot (Pause, then Enable, while it awaited) cannot overwrite it.
    @ObservationIgnored private var journalGeneration = 0
    @ObservationIgnored private var journalTask: Task<Void, Never>?
    @ObservationIgnored private var accountTask: Task<Void, Never>?
    @ObservationIgnored private var debounceTask: Task<Void, Never>?
    @ObservationIgnored private var retryTask: Task<Void, Never>?
    @ObservationIgnored private var continuationTask: Task<Void, Never>?
    /// Cross-Mac sync is Pro: enabling it and each day it runs spend the day's taste slot.
    @ObservationIgnored weak var proAccess: (any ProAccessGate)?

    init(
        client: any MeetingSyncModelClient,
        journalDebounce: Duration = .milliseconds(750),
        journalRestartDelay: Duration = .seconds(1),
        journalRestartSleep: @escaping @MainActor @Sendable (Duration) async -> Void = {
            try? await Task.sleep(for: $0)
        },
        telemetry: ResourceWorkloadTelemetry = .disabled
    ) {
        self.client = client
        self.journalDebounce = journalDebounce
        self.journalRestartDelay = journalRestartDelay
        self.journalRestartSleep = journalRestartSleep
        self.telemetry = telemetry
    }

    /// Asked of the transport each time: `status` may be older than its last change.
    func exposure() async -> MeetingSyncExposure {
        await client.exposure()
    }

    func start() async {
        guard !didStart else { return }
        didStart = true
        await perform(workloadClass: .maintenance) {
            await self.client.resumeIfConsented()
        }
        hasLoadedState = true
    }

    /// Pauses sync when the plan no longer covers it, including sync left on before Pro existed.
    func enforcePro() async {
        // Sync's own state is known only once it has started.
        guard hasLoadedState, let proAccess else { return }
        // A background check never spends taste; it only pauses sync (D708, D712).
        if proAccess.earlyUserGrantEndIsPending(for: .iCloudSync) {
            if status.isEnabled { await send(.pause) }
            // Settled only once sync is known to be paused, so a queued or failed pause is retried.
            if !status.isEnabled { proAccess.settleEarlyUserGrantEnd(for: .iCloudSync) }
            return
        }
        guard status.isEnabled, !proAccess.allowsFeatureLeftOn(.crossMacSync) else { return }
        await send(.pause)
    }

    /// Actions sent before `start()` wait for it, so resuming never races a user action.
    func send(_ action: Action) async {
        guard didStart, !isBusy else {
            queuedActions.append(action)
            return
        }
        await performAction(action)
    }

    private func performAction(_ action: Action) async {
        switch action {
        case .enable:
            guard proAccess?.checkChoice(of: .crossMacSync) ?? true else {
                await drainRequestedWork()
                return
            }
            await perform(workloadClass: .userInitiated) {
                let enabled = await self.client.enable()
                guard enabled.isEnabled else { return enabled }
                guard self.proAccess?.checkAccess(to: .crossMacSync, meetingID: nil) ?? true else {
                    return await self.client.pause()
                }
                self.proAccess?.settleEarlyUserGrantEnd(for: .iCloudSync)
                return enabled
            }
        case .synchronize:
            // A queued Sync can become inapplicable after an earlier queued
            // Pause. Treat that as a completed no-op and keep draining; one
            // stale action must never strand later explicit FIFO work.
            guard status.isEnabled else {
                await drainRequestedWork()
                return
            }
            await requestSynchronization(workloadClass: .userInitiated)
        case .retry:
            await perform(workloadClass: .userInitiated) {
                await self.client.retryNow()
            }
        case .includeExistingLibrary:
            await perform(workloadClass: .userInitiated) {
                await self.client.includeExistingLibrary()
            }
        case .pause:
            await perform(workloadClass: .userInitiated) {
                await self.client.pause()
            }
        case .removeThisDevice:
            await perform(workloadClass: .userInitiated) {
                await self.client.removeThisDevice()
            }
        }
    }

    /// CloudKit pushes are content-free wakeups. CKSyncEngine fetches the
    /// authenticated records; the payload dictionary is deliberately ignored.
    func remoteChangeReceived() {
        Task { @MainActor [weak self] in
            await self?.requestSynchronization()
        }
    }

    /// Protected capture completion is a content-free maintenance wake. An
    /// already-consented pending seed or recovery batch resumes here.
    func maintenanceMayResume() {
        guard status.isEnabled,
              status.initialSeedState == .requested || status.hasPendingRecovery
        else { return }
        Task { @MainActor [weak self] in
            await self?.requestSynchronization()
        }
    }
}

private extension MeetingSyncModel {
    func perform(
        workloadClass: ResourceWorkloadClass,
        _ operation: @escaping @MainActor () async -> CloudMeetingSyncStatus
    ) async {
        precondition(!isBusy, "MeetingSyncModel operations must be serialized")
        let span = telemetry.begin(ResourceWorkloadDescriptor(
            workloadClass: workloadClass,
            kind: .librarySync,
            operation: .execute))
        isBusy = true
        status = await operation()
        isBusy = false
        telemetry.finish(span, outcome: .completed)
        reconcileObservers()
        await drainRequestedWork()
    }

    func requestSynchronization(
        workloadClass: ResourceWorkloadClass = .maintenance
    ) async {
        guard status.isEnabled else { return }
        if isBusy {
            synchronizationRequested = true
            return
        }
        await perform(workloadClass: workloadClass) {
            await self.client.synchronizeNow()
        }
    }

    func requestAccountRefresh() async {
        guard status.isEnabled else { return }
        if isBusy {
            accountRefreshRequested = true
            return
        }
        await perform(workloadClass: .maintenance) {
            await self.client.accountDidChange()
        }
    }

    func drainRequestedWork() async {
        if !queuedActions.isEmpty {
            let action = queuedActions.removeFirst()
            await performAction(action)
            return
        }
        if accountRefreshRequested {
            accountRefreshRequested = false
            guard status.isEnabled else {
                synchronizationRequested = false
                return
            }
            await perform(workloadClass: .maintenance) {
                await self.client.accountDidChange()
            }
            return
        }
        if synchronizationRequested, status.isEnabled {
            synchronizationRequested = false
            await perform(workloadClass: .maintenance) {
                await self.client.synchronizeNow()
            }
        } else {
            synchronizationRequested = false
        }
    }

    func reconcileObservers() {
        guard status.isEnabled else {
            stopObservers()
            return
        }
        if !remoteNotificationsEnabled {
            client.setRemoteNotificationsEnabled(true)
            remoteNotificationsEnabled = true
        }
        startJournalObserverIfNeeded()
        startAccountObserverIfNeeded()
        scheduleRetryWake()
        scheduleRecoveryContinuationIfNeeded()
    }

    func startJournalObserverIfNeeded() {
        guard journalTask == nil else { return }
        journalGeneration += 1
        let generation = journalGeneration
        journalTask = Task { @MainActor [weak self, client] in
            let stream = await client.observeJournal()
            var isInitialSnapshot = true
            do {
                for try await _ in stream {
                    guard !Task.isCancelled, let self else { return }
                    if isInitialSnapshot {
                        isInitialSnapshot = false
                        continue
                    }
                    self.journalRestartAttempts = 0
                    self.debounceTask?.cancel()
                    self.debounceTask = Task { @MainActor [weak self] in
                        guard let self else { return }
                        try? await Task.sleep(for: self.journalDebounce)
                        guard !Task.isCancelled else { return }
                        await self.requestSynchronization()
                    }
                }
                guard !Task.isCancelled, let self, self.journalGeneration == generation else { return }
                guard self.status.isEnabled else {
                    self.journalTask = nil
                    self.reconcileObservers()
                    return
                }
                self.restartJournalObserverAfterBackoff(replacing: generation)
            } catch {
                guard !Task.isCancelled, let self else { return }
                let status = await client.currentStatus()
                guard !Task.isCancelled, self.journalGeneration == generation else { return }
                self.status = status
                guard status.isEnabled else {
                    self.journalTask = nil
                    self.reconcileObservers()
                    return
                }
                self.restartJournalObserverAfterBackoff(replacing: generation)
            }
        }
    }

    /// An ended or failing journal stream is reopened, but never at once: a
    /// stream that ends immediately would otherwise spin the main actor.
    /// The wait occupies the observer slot, so `stopObservers` cancels it.
    func restartJournalObserverAfterBackoff(replacing generation: Int) {
        guard journalGeneration == generation else { return }
        journalRestartAttempts += 1
        let exponent = min(journalRestartAttempts - 1, 6)
        let delay = journalRestartDelay * (1 << exponent)
        journalGeneration += 1
        let backoffGeneration = journalGeneration
        journalTask = Task { @MainActor [weak self, journalRestartSleep] in
            await journalRestartSleep(delay)
            guard !Task.isCancelled, let self, self.journalGeneration == backoffGeneration else { return }
            self.journalTask = nil
            self.reconcileObservers()
        }
    }

    func startAccountObserverIfNeeded() {
        guard accountTask == nil else { return }
        accountTask = Task { @MainActor [weak self, client] in
            for await _ in client.observeAccountChanges() {
                guard !Task.isCancelled, let self else { return }
                await self.requestAccountRefresh()
            }
        }
    }

    func scheduleRetryWake() {
        retryTask?.cancel()
        retryTask = nil
        guard let retryAt = status.nextRetryAt else { return }
        let delay = max(0, retryAt.timeIntervalSinceNow)
        retryTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled, let self else { return }
            await self.requestSynchronization()
        }
    }

    func scheduleRecoveryContinuationIfNeeded() {
        continuationTask?.cancel()
        continuationTask = nil
        guard status.isEnabled, status.canContinueRecovery else { return }
        continuationTask = Task { @MainActor [weak self] in
            guard !Task.isCancelled, let self else { return }
            await self.requestSynchronization()
        }
    }

    func stopObservers() {
        journalTask?.cancel()
        journalGeneration += 1
        accountTask?.cancel()
        debounceTask?.cancel()
        retryTask?.cancel()
        continuationTask?.cancel()
        journalTask = nil
        accountTask = nil
        debounceTask = nil
        retryTask = nil
        continuationTask = nil
        journalRestartAttempts = 0
        synchronizationRequested = false
        accountRefreshRequested = false
        if remoteNotificationsEnabled {
            client.setRemoteNotificationsEnabled(false)
            remoteNotificationsEnabled = false
        }
    }
}

extension CloudMeetingSyncStatus {
    static var localOnly: CloudMeetingSyncStatus {
        CloudMeetingSyncStatus(
            phase: .localOnly,
            accountStatus: .unknown,
            isEnabled: false,
            initialSeedState: .blocked,
            progress: CloudMeetingSyncProgress(
                pendingLocalChanges: 0,
                queuedTransfers: 0,
                retryingTransfers: 0,
                failedTransfers: 0),
            nextRetryAt: nil,
            failure: nil)
    }

    static func failed(_ failure: CloudMeetingSyncLifecycleFailure) -> CloudMeetingSyncStatus {
        CloudMeetingSyncStatus(
            phase: .failed,
            accountStatus: .unknown,
            isEnabled: false,
            initialSeedState: .blocked,
            progress: CloudMeetingSyncProgress(
                pendingLocalChanges: 0,
                queuedTransfers: 0,
                retryingTransfers: 0,
                failedTransfers: 0),
            nextRetryAt: nil,
            failure: failure)
    }
}

/// App adapter over the platform-neutral lifecycle. A corrupt transport root
/// degrades only sync; Remove this device clears it and reconstructs the
/// lifecycle without touching MeetingStore.
@MainActor
final class LifecycleMeetingSyncClient: MeetingSyncModelClient {
    private let transportRoot: URL
    private let lifecycleFactory: @MainActor () throws -> CloudMeetingSyncLifecycle
    private var lifecycle: CloudMeetingSyncLifecycle?
    private var isRemoving = false

    init(
        transportRoot: URL,
        lifecycleFactory: @escaping @MainActor () throws -> CloudMeetingSyncLifecycle
    ) {
        self.transportRoot = transportRoot
        self.lifecycleFactory = lifecycleFactory
        lifecycle = try? lifecycleFactory()
    }

    func resumeIfConsented() async -> CloudMeetingSyncStatus {
        guard let lifecycle else { return .failed(.transportStateUnavailable) }
        return await lifecycle.resumeIfConsented()
    }

    func enable() async -> CloudMeetingSyncStatus {
        guard let lifecycle else { return .failed(.transportStateUnavailable) }
        return await lifecycle.enable()
    }

    func accountDidChange() async -> CloudMeetingSyncStatus {
        guard let lifecycle else { return .failed(.transportStateUnavailable) }
        return await lifecycle.accountDidChange()
    }

    func synchronizeNow() async -> CloudMeetingSyncStatus {
        guard let lifecycle else { return .failed(.transportStateUnavailable) }
        return await lifecycle.synchronizeNow()
    }

    func retryNow() async -> CloudMeetingSyncStatus {
        guard let lifecycle else { return .failed(.transportStateUnavailable) }
        return await lifecycle.retryNow()
    }

    func includeExistingLibrary() async -> CloudMeetingSyncStatus {
        guard let lifecycle else { return .failed(.transportStateUnavailable) }
        return await lifecycle.includeExistingLibrary()
    }

    func pause() async -> CloudMeetingSyncStatus {
        guard let lifecycle else { return .failed(.transportStateUnavailable) }
        return await lifecycle.pause()
    }

    func removeThisDevice() async -> CloudMeetingSyncStatus {
        if let lifecycle {
            return await lifecycle.removeThisDevice()
        }
        guard !isRemoving else { return .failed(.transportStateUnavailable) }
        isRemoving = true
        defer { isRemoving = false }
        do {
            let root = transportRoot
            await Task.detached(priority: .utility) {
                try? FileManager.default.removeItem(at: root)
            }.value
            if let existing = lifecycle {
                return await existing.currentStatus()
            }
            lifecycle = try lifecycleFactory()
            return await lifecycle?.currentStatus() ?? .failed(.transportStateUnavailable)
        } catch {
            return .failed(.transportStateUnavailable)
        }
    }

    func currentStatus() async -> CloudMeetingSyncStatus {
        guard let lifecycle else { return .failed(.transportStateUnavailable) }
        return await lifecycle.currentStatus()
    }

    func exposure() async -> MeetingSyncExposure {
        // Unreadable transport state proves nothing about what was sent.
        guard let lifecycle, !isRemoving else { return .everyMeeting }
        return await lifecycle.exposure()
    }

    func observeJournal() async -> AsyncThrowingStream<MeetingSyncJournalStatus, Error> {
        guard let lifecycle else {
            return AsyncThrowingStream { $0.finish() }
        }
        return await lifecycle.journalUpdates()
    }

    func observeAccountChanges() -> AsyncStream<Void> {
        AsyncStream { continuation in
            let task = Task { @MainActor in
                for await _ in NotificationCenter.default.notifications(
                    named: .CKAccountChanged) {
                    guard !Task.isCancelled else { return }
                    continuation.yield()
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    func setRemoteNotificationsEnabled(_ enabled: Bool) {
        if enabled {
            NSApplication.shared.registerForRemoteNotifications()
        } else {
            NSApplication.shared.unregisterForRemoteNotifications()
        }
    }
}

/// The XCUITest composition is explicit and deterministic: no signed
/// entitlement probe, CKContainer, iCloud account, APNs registration, or disk
/// transport is involved while Settings behavior remains fully testable.
@MainActor
final class UITestMeetingSyncClient: MeetingSyncModelClient {
    private var status: CloudMeetingSyncStatus
    private var journalContinuations: [AsyncThrowingStream<MeetingSyncJournalStatus, Error>.Continuation] = []

    init(arguments: [String] = ProcessInfo.processInfo.arguments) {
        if arguments.contains("-uitest-sync-unsupported-format") {
            status = CloudMeetingSyncStatus(
                phase: .failed,
                accountStatus: .available,
                isEnabled: true,
                initialSeedState: .complete,
                progress: CloudMeetingSyncProgress(
                    pendingLocalChanges: 0,
                    queuedTransfers: 0,
                    retryingTransfers: 0,
                    failedTransfers: 0,
                    unsupportedFormatCount: 1),
                nextRetryAt: nil,
                failure: nil)
        } else if arguments.contains("-uitest-sync-failed-recovery") {
            status = CloudMeetingSyncStatus(
                phase: .failed,
                accountStatus: .available,
                isEnabled: true,
                initialSeedState: .complete,
                progress: CloudMeetingSyncProgress(
                    pendingLocalChanges: 0,
                    queuedTransfers: 0,
                    retryingTransfers: 0,
                    failedTransfers: 0,
                    failedRecoveryCount: 1),
                nextRetryAt: nil,
                failure: nil)
        } else {
            status = .localOnly
        }
    }

    func resumeIfConsented() async -> CloudMeetingSyncStatus { status }

    func enable() async -> CloudMeetingSyncStatus {
        status = readyStatus(seed: .notRequested)
        return status
    }

    func accountDidChange() async -> CloudMeetingSyncStatus { status }
    func synchronizeNow() async -> CloudMeetingSyncStatus { status }
    func retryNow() async -> CloudMeetingSyncStatus { status }

    func includeExistingLibrary() async -> CloudMeetingSyncStatus {
        status = readyStatus(seed: .complete)
        return status
    }

    func pause() async -> CloudMeetingSyncStatus {
        status = .localOnly
        finishJournals()
        return status
    }

    func removeThisDevice() async -> CloudMeetingSyncStatus {
        status = .localOnly
        finishJournals()
        return status
    }

    func currentStatus() async -> CloudMeetingSyncStatus { status }
    func exposure() async -> MeetingSyncExposure { status.isEnabled ? .everyMeeting : .meetings([]) }

    /// Stays open like the real journal so the model never sees an ended stream.
    func observeJournal() async -> AsyncThrowingStream<MeetingSyncJournalStatus, Error> {
        let (stream, continuation) = AsyncThrowingStream<MeetingSyncJournalStatus, Error>.makeStream()
        journalContinuations.append(continuation)
        return stream
    }

    private func finishJournals() {
        journalContinuations.forEach { $0.finish() }
        journalContinuations.removeAll()
    }

    func observeAccountChanges() -> AsyncStream<Void> {
        AsyncStream { $0.finish() }
    }

    func setRemoteNotificationsEnabled(_ enabled: Bool) {
        _ = enabled
    }

    private func readyStatus(seed: CloudSyncInitialSeedState) -> CloudMeetingSyncStatus {
        CloudMeetingSyncStatus(
            phase: .synchronized,
            accountStatus: .available,
            isEnabled: true,
            initialSeedState: seed,
            progress: CloudMeetingSyncProgress(
                pendingLocalChanges: 0,
                queuedTransfers: 0,
                retryingTransfers: 0,
                failedTransfers: 0),
            nextRetryAt: nil,
            failure: nil)
    }
}
