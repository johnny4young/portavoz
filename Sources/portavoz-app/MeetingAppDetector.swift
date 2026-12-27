import AppKit
import AudioCaptureKit
import Foundation
import os
import PortavozCore

private struct LiveTapTrackerState {
    var tappedBundleIDs: Set<String>
    var appNames: [String]
    var stopped = false
    var handler: (@Sendable ([String]) -> Void)?
    var lastDeliveredAppNames: [String]?
}

/// Finds the running apps most likely to be hosting a meeting, so the
/// system-audio capture can tap those processes directly instead of the
/// global device output. A per-process tap reads what the app renders
/// *before* device routing — which keeps working when a Bluetooth output
/// (AirPods) is in the narrowband HFP profile that silences the global tap.
enum MeetingAppDetector {
    /// A running meeting app: its process id and display name.
    struct App {
        let pid: pid_t
        let name: String
        let bundleID: String
    }

    /// How an app's audio relates to a call, which decides when it is tapped.
    enum Kind: Equatable {
        /// A dedicated call or meeting app: its audio is the call while it runs.
        case meetingFirst
        /// A chat or media app whose sounds (notifications, voice notes,
        /// playback) are not a call: tapped only while it uses the microphone.
        case messagingFirst
        /// A browser hosting web meetings (Google Meet, Whereby, Teams Web…).
        case browser
    }

    /// Every recognized app: bundle id → display name used when the running
    /// app reports none, and its kind. The single source for every set below.
    static let catalog: [String: (name: String, kind: Kind)] = [
        "us.zoom.xos": ("Zoom", .meetingFirst),
        "com.microsoft.teams": ("Microsoft Teams", .meetingFirst),
        "com.microsoft.teams2": ("Microsoft Teams", .meetingFirst),
        "com.tinyspeck.slackmacgap": ("Slack", .meetingFirst),
        "com.hnc.Discord": ("Discord", .meetingFirst),
        "com.cisco.webexmeetingsapp": ("Webex", .meetingFirst),
        "Cisco-Systems.Spark": ("Webex", .meetingFirst),
        "com.apple.FaceTime": ("FaceTime", .meetingFirst),
        "app.tuple.app": ("Tuple", .meetingFirst),
        "com.ringcentral.glip": ("RingCentral", .meetingFirst),
        "com.ringcentral.rcapp": ("RingCentral", .meetingFirst),
        "com.dialpad.Dialpad": ("Dialpad", .meetingFirst),
        "com.logmein.goto": ("GoTo", .meetingFirst),
        "com.8x8.uc": ("8x8 Work", .meetingFirst),
        "net.whatsapp.WhatsApp": ("WhatsApp", .messagingFirst),
        "org.whispersystems.signal-desktop": ("Signal", .messagingFirst),
        "ru.keepcoder.Telegram": ("Telegram", .messagingFirst),
        "com.tdesktop.Telegram": ("Telegram", .messagingFirst),
        "com.loom.desktop": ("Loom", .messagingFirst),
        "com.electron.lark": ("Lark", .messagingFirst),
        "com.bytedance.feishu": ("Feishu", .messagingFirst),
        "com.gather.GatherV2": ("Gather", .messagingFirst),
        "com.google.Chrome": ("Google Chrome", .browser),
        "com.apple.Safari": ("Safari", .browser),
        "company.thebrowser.Browser": ("Arc", .browser),
        "company.thebrowser.dia": ("Dia", .browser),
        "com.microsoft.edgemac": ("Microsoft Edge", .browser),
        "com.brave.Browser": ("Brave", .browser),
        "org.mozilla.firefox": ("Firefox", .browser),
        "com.vivaldi.Vivaldi": ("Vivaldi", .browser),
        "com.operasoftware.Opera": ("Opera", .browser),
        "ai.perplexity.comet": ("Comet", .browser)
    ]

    /// Bundle ids of every recognized app, in their canonical casing.
    static let bundleIDs = Set(catalog.keys)

    /// Dedicated (non-browser) call apps, preferred over browsers when both are active.
    static let nativeCallBundleIDs = Set(catalog.filter { $0.value.kind != .browser }.keys)

    private static let entriesByLowercasedID = Dictionary(
        uniqueKeysWithValues: catalog.map { ($0.key.lowercased(), (id: $0.key, entry: $0.value)) })

    /// The catalog bundle id for `bundleID`, compared case-insensitively.
    static func catalogBundleID(for bundleID: String) -> String? {
        entriesByLowercasedID[bundleID.lowercased()]?.id
    }

    static func kind(of bundleID: String) -> Kind? {
        entriesByLowercasedID[bundleID.lowercased()]?.entry.kind
    }

    /// The running meeting apps, most-recently-active first so the frontmost
    /// call app is preferred.
    static func running() -> [App] {
        NSWorkspace.shared.runningApplications.compactMap { app in
            guard let bundleID = app.bundleIdentifier,
                  catalogBundleID(for: bundleID) != nil,
                  app.processIdentifier > 0
            else { return nil }
            return App(
                pid: app.processIdentifier,
                name: app.localizedName ?? "app",
                bundleID: bundleID)
        }
    }

    /// Processes and names a per-app system tap should capture.
    /// `excludedProcessIDs` lists the chat apps left out, so a global tap can
    /// leave them out too.
    struct TapSelection: Equatable {
        let processIDs: [pid_t]
        let appNames: [String]
        let excludedProcessIDs: [pid_t]
        let tappedBundleIDs: Set<String>
    }

    /// Result of evaluating a mid-recording Core Audio snapshot against the
    /// already-tapped apps.
    struct TapUpdate: Equatable, Sendable {
        let processIDs: [pid_t]
        let tappedBundleIDs: Set<String>
        let appNames: [String]
    }

    /// Chooses what the per-app tap captures from one Core Audio snapshot.
    /// Meeting-first apps and browsers are tapped while they run; a
    /// messaging-first app only while any of its processes uses the
    /// microphone (or when already admitted in `preserving`), so its
    /// notifications and voice notes stay out of "Them".
    /// Idle helpers of selected apps join at start so a call joined seconds
    /// later is not missed.
    static func tapSelection(
        running apps: [App],
        audioProcesses: [ActiveAudioProcess],
        preserving admittedBundleIDs: Set<String> = []
    ) -> TapSelection {
        var inCall = Set<String>()
        for process in audioProcesses where process.isRunningInput {
            if let canonical = canonicalBundleID(for: process.bundleID) {
                inCall.insert(canonical)
            }
        }
        let preserved = Set(admittedBundleIDs.compactMap { catalogBundleID(for: $0) })
        var tapped: [App] = []
        var skipped: [App] = []
        for app in apps {
            guard let canonical = catalogBundleID(for: app.bundleID),
                  let kind = kind(of: canonical)
            else { continue }
            if kind != .messagingFirst || inCall.contains(canonical) || preserved.contains(canonical) {
                tapped.append(app)
            } else {
                skipped.append(app)
            }
        }
        let tappedIDs = Set(tapped.compactMap { catalogBundleID(for: $0.bundleID) })
        let helperPIDs = audioProcesses.compactMap { process -> pid_t? in
            guard let canonical = canonicalBundleID(for: process.bundleID),
                  tappedIDs.contains(canonical)
            else { return nil }
            return process.pid
        }
        let skippedIDs = Set(skipped.compactMap { catalogBundleID(for: $0.bundleID) })
        let skippedHelpers = audioProcesses.compactMap { process -> pid_t? in
            guard let canonical = canonicalBundleID(for: process.bundleID),
                  skippedIDs.contains(canonical)
            else { return nil }
            return process.pid
        }
        return TapSelection(
            processIDs: Array(Set(tapped.map(\.pid) + helperPIDs)).sorted(),
            appNames: tapped.map(\.name),
            excludedProcessIDs: Array(Set(skipped.map(\.pid) + skippedHelpers)).sorted(),
            tappedBundleIDs: tappedIDs)
    }

    /// Evaluates a Core Audio snapshot after Start: already-tapped apps stay
    /// sticky; newly opened `.meetingFirst` apps join on exact catalog ID or
    /// active helper audio; late `.browser` and `.messagingFirst` apps join
    /// only once a process uses the microphone, then stay sticky with all helpers.
    static func midRecordingTapUpdate(
        currentTappedBundleIDs: Set<String>,
        currentAppNames: [String],
        audioProcesses: [ActiveAudioProcess]
    ) -> TapUpdate {
        let initialTappedIDs = Set(currentTappedBundleIDs.compactMap { catalogBundleID(for: $0) })
        var tappedIDs = initialTappedIDs
        var newlyAdmitted = Set<String>()

        for process in audioProcesses {
            guard let canonical = canonicalBundleID(for: process.bundleID),
                  let kind = kind(of: canonical)
            else { continue }
            if tappedIDs.contains(canonical) { continue }

            let qualifies: Bool
            switch kind {
            case .meetingFirst:
                qualifies = catalogBundleID(for: process.bundleID) != nil
                    || process.isRunningInput
                    || process.isRunningOutput
            case .browser, .messagingFirst:
                qualifies = process.isRunningInput
            }
            if qualifies {
                tappedIDs.insert(canonical)
                newlyAdmitted.insert(canonical)
            }
        }

        let processIDs = Array(Set(audioProcesses.compactMap { process -> pid_t? in
            guard let canonical = canonicalBundleID(for: process.bundleID),
                  tappedIDs.contains(canonical)
            else { return nil }
            return process.pid
        })).sorted()

        var existingNames = Set(currentAppNames.map { $0.lowercased() })
        for canonical in initialTappedIDs {
            if let catalogName = catalog[canonical]?.name {
                existingNames.insert(catalogName.lowercased())
            }
        }

        let sortedNew = newlyAdmitted.sorted { lhs, rhs in
            let lhsName = catalog[lhs]?.name ?? lhs
            let rhsName = catalog[rhs]?.name ?? rhs
            if lhsName != rhsName { return lhsName < rhsName }
            return lhs < rhs
        }

        var appNames = currentAppNames
        for canonical in sortedNew {
            let displayName = catalog[canonical]?.name ?? canonical
            if existingNames.insert(displayName.lowercased()).inserted {
                appNames.append(displayName)
            }
        }

        return TapUpdate(
            processIDs: processIDs,
            tappedBundleIDs: tappedIDs,
            appNames: appNames)
    }

    /// Thread-safe tracker of admitted apps for an active per-app system tap.
    /// Delivers app-name changes off the lock in FIFO order via a private queue.
    final class LiveTapTracker: Sendable {
        private let state: OSAllocatedUnfairLock<LiveTapTrackerState>
        private let deliveryQueue = DispatchQueue(label: "app.portavoz.tap-apps-delivery")

        init(selection: TapSelection) {
            let normalized = Set(selection.tappedBundleIDs.compactMap {
                MeetingAppDetector.catalogBundleID(for: $0)
            })
            state = OSAllocatedUnfairLock(initialState: LiveTapTrackerState(
                tappedBundleIDs: normalized,
                appNames: selection.appNames))
        }

        func update(with audioProcesses: [ActiveAudioProcess]) -> [pid_t] {
            let (processIDs, shouldSchedule) = state.withLock { current -> ([pid_t], Bool) in
                let update = MeetingAppDetector.midRecordingTapUpdate(
                    currentTappedBundleIDs: current.tappedBundleIDs,
                    currentAppNames: current.appNames,
                    audioProcesses: audioProcesses)
                let namesChanged = update.appNames != current.appNames
                current.tappedBundleIDs = update.tappedBundleIDs
                current.appNames = update.appNames
                return (update.processIDs, namesChanged && !current.stopped && current.handler != nil)
            }
            if shouldSchedule {
                scheduleDelivery()
            }
            return processIDs
        }

        func setHandler(_ handler: @escaping @Sendable ([String]) -> Void) {
            let shouldSchedule = state.withLock { current -> Bool in
                guard !current.stopped else { return false }
                current.handler = handler
                current.lastDeliveredAppNames = nil
                return true
            }
            if shouldSchedule {
                scheduleDelivery()
            }
        }

        func snapshotTappedBundleIDs() -> Set<String> {
            state.withLock(\.tappedBundleIDs)
        }

        func stop() {
            state.withLock { current in
                current.stopped = true
                current.handler = nil
                current.lastDeliveredAppNames = nil
            }
        }

        func flushForTesting() {
            deliveryQueue.sync {}
        }

        private func scheduleDelivery() {
            deliveryQueue.async { [weak self] in
                guard let self else { return }
                let delivery: (handler: @Sendable ([String]) -> Void, names: [String])? = state.withLock { current in
                    guard !current.stopped,
                          let handler = current.handler,
                          current.appNames != current.lastDeliveredAppNames
                    else {
                        return nil
                    }
                    current.lastDeliveredAppNames = current.appNames
                    return (handler, current.appNames)
                }
                if let delivery {
                    delivery.handler(delivery.names)
                }
            }
        }
    }

    /// The selection for the apps running right now.
    static func currentTapSelection(
        preserving admittedBundleIDs: Set<String> = []
    ) async -> TapSelection {
        let apps = running()
        let selfPID = ProcessInfo.processInfo.processIdentifier
        let allowedBundleIDs = Set(apps.map(\.bundleID))
        // Idle processes too: a silent chat helper must still be excluded from
        // a global tap before it plays a notification.
        let audioProcesses = await Task.detached {
            AudioProcessCatalog.activeAudioProcesses(
                excluding: selfPID,
                matchingBundleIDs: allowedBundleIDs,
                includingIdle: true)
        }.value
        return tapSelection(
            running: apps,
            audioProcesses: audioProcesses,
            preserving: admittedBundleIDs)
    }

    /// What a global tap leaves out: chat apps outside a call, and Portavoz.
    static func globalExclusions(for selection: TapSelection) -> [pid_t] {
        selection.excludedProcessIDs + [ProcessInfo.processInfo.processIdentifier]
    }

    /// The system tap and live app-name tracker for a selection: per-app when
    /// anything qualifies, admitting late-opening call apps mid-recording;
    /// otherwise global without the chat apps that were left out.
    static func makeTapSource(
        for selection: TapSelection
    ) -> (source: ProcessTapSource, tracker: LiveTapTracker?) {
        guard !selection.processIDs.isEmpty else {
            return (
                ProcessTapSource(globalExcludingProcessIDs: globalExclusions(for: selection)),
                nil
            )
        }
        let selfPID = ProcessInfo.processInfo.processIdentifier
        let tracker = LiveTapTracker(selection: selection)
        let source = ProcessTapSource(processIDs: selection.processIDs) {
            let processes = AudioProcessCatalog.activeAudioProcesses(
                excluding: selfPID,
                matchingBundleIDs: MeetingAppDetector.bundleIDs,
                includingIdle: true)
            return tracker.update(with: processes)
        }
        return (source, tracker)
    }

    /// The system tap for a selection without exposing the live app tracker.
    static func tapSource(for selection: TapSelection) -> ProcessTapSource {
        makeTapSource(for: selection).source
    }

    /// Passive Core Audio snapshot of meeting apps and browsers currently
    /// streaming audio, normalized to canonical parent app bundle IDs.
    static func activeCallSignals() -> [ActiveCallSignal] {
        let processes = AudioProcessCatalog.activeAudioProcesses(
            excluding: getpid(),
            matchingBundleIDs: bundleIDs)
        let runningNames = Dictionary(
            running().map { ($0.bundleID.lowercased(), $0.name) },
            uniquingKeysWith: { first, _ in first })
        return activeCallSignals(from: processes, runningNames: runningNames)
    }

    static func activeCallSignals(
        from processes: [ActiveAudioProcess],
        runningNames: [String: String]
    ) -> [ActiveCallSignal] {
        var byCanonical: [String: ActiveCallSignal] = [:]
        for process in processes {
            guard let canonical = canonicalBundleID(for: process.bundleID) else { continue }
            let appName = runningNames[canonical.lowercased()]
                ?? catalog[canonical]?.name
                ?? canonical
            let isNative = nativeCallBundleIDs.contains(canonical)
            if let existing = byCanonical[canonical] {
                byCanonical[canonical] = ActiveCallSignal(
                    bundleID: canonical,
                    appName: existing.appName,
                    isUsingMicrophone: existing.isUsingMicrophone || process.isRunningInput,
                    isPlayingAudio: existing.isPlayingAudio || process.isRunningOutput,
                    isNativeCallApp: isNative)
            } else {
                byCanonical[canonical] = ActiveCallSignal(
                    bundleID: canonical,
                    appName: appName,
                    isUsingMicrophone: process.isRunningInput,
                    isPlayingAudio: process.isRunningOutput,
                    isNativeCallApp: isNative)
            }
        }
        return byCanonical.values.sorted { lhs, rhs in
            if lhs.isNativeCallApp != rhs.isNativeCallApp {
                return lhs.isNativeCallApp
            }
            return lhs.appName < rhs.appName
        }
    }

    static func canonicalBundleID(for processBundleID: String) -> String? {
        AudioProcessCatalog.canonicalBundleID(for: processBundleID, in: bundleIDs)
    }
}
