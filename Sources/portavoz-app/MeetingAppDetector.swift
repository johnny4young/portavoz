import AppKit
import AudioCaptureKit
import Foundation
import os
import PortavozCore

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

    /// Browsers that Start leaves out until one of their processes reaches Core
    /// Audio: a per-app tap of an app with none fails, and global capture works.
    private static let tappedOnceRegistered: Set<String> = [
        "company.thebrowser.dia", "com.vivaldi.Vivaldi", "com.operasoftware.Opera", "ai.perplexity.comet"
    ]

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

    /// Chooses what the per-app tap captures from one Core Audio snapshot.
    /// Meeting-first apps and browsers are tapped while they run; a
    /// messaging-first app only while any of its processes uses the
    /// microphone, so its notifications and voice notes stay out of "Them".
    /// Idle helpers of selected apps join at start so a call joined seconds
    /// later is not missed. An `admitted` chat app stays in while it still plays,
    /// as a muted call does.
    static func tapSelection(
        running apps: [App],
        audioProcesses: [ActiveAudioProcess],
        admitted: Set<String> = []
    ) -> TapSelection {
        var registered = Set<String>()
        var inCall = Set<String>()
        for process in audioProcesses {
            guard let canonical = canonicalBundleID(for: process.bundleID) else { continue }
            registered.insert(canonical)
            if process.isRunningInput || (process.isRunningOutput && admitted.contains(canonical)) {
                inCall.insert(canonical)
            }
        }
        var tapped: [App] = []
        var skipped: [App] = []
        for app in apps {
            guard let canonical = catalogBundleID(for: app.bundleID),
                  let kind = kind(of: canonical),
                  registered.contains(canonical) || !tappedOnceRegistered.contains(canonical)
            else { continue }
            if kind != .messagingFirst || inCall.contains(canonical) {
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

    /// `selection` after a later Core Audio snapshot. Its apps stay in, and the
    /// apps in `calls` join. An app that merely opens never disturbs a live tap.
    static func updated(
        _ selection: TapSelection,
        with audioProcesses: [ActiveAudioProcess],
        calls: Set<String>
    ) -> TapSelection {
        let owned = audioProcesses.compactMap { process in
            canonicalBundleID(for: process.bundleID).map { (process: process, owner: $0) }
        }
        let joined = calls.subtracting(selection.tappedBundleIDs)
        let tapped = selection.tappedBundleIDs.union(joined)
        let names = { (ids: Set<String>) in Set(ids.compactMap { catalog[$0]?.name }) }
        return TapSelection(
            processIDs: owned.filter { tapped.contains($0.owner) }.map(\.process.pid).sorted(),
            appNames: selection.appNames
                + names(joined).subtracting(names(selection.tappedBundleIDs)).sorted(),
            excludedProcessIDs: selection.excludedProcessIDs,
            tappedBundleIDs: tapped)
    }

    /// The apps whose audio looks like a call in this snapshot. A meeting app
    /// records or plays, since a muted one may only play. A browser or chat app
    /// does both, because a voice note or a voice search only records.
    static func appsInCall(in audioProcesses: [ActiveAudioProcess]) -> Set<String> {
        let owners = { (processes: [ActiveAudioProcess]) in
            Set(processes.compactMap { canonicalBundleID(for: $0.bundleID) })
        }
        let recording = owners(audioProcesses.filter(\.isRunningInput))
        let playing = owners(audioProcesses.filter(\.isRunningOutput))
        return recording.union(playing).filter {
            kind(of: $0) == .meetingFirst || (recording.contains($0) && playing.contains($0))
        }
    }

    /// The selection of an active per-app tap, which grows as call apps join.
    final class LiveTapSelection: Sendable {
        /// Under one 3 s poll, so a call counts from the second poll that sees it
        /// but not from two process-list changes in a row.
        static let callConfirmation: Duration = .seconds(2)

        private let state: OSAllocatedUnfairLock<(
            selection: TapSelection,
            callSince: [String: ContinuousClock.Instant],
            handler: (@Sendable ([String]) -> Void)?
        )>

        init(_ selection: TapSelection) {
            state = OSAllocatedUnfairLock(initialState: (selection, [:], nil))
        }

        var tappedBundleIDs: Set<String> { state.withLock(\.selection.tappedBundleIDs) }

        /// Reports the app names now and whenever one joins. Runs under the
        /// lock to keep reports in order, so it must not call back into this object.
        func setHandler(_ handler: @escaping @Sendable ([String]) -> Void) {
            state.withLock {
                $0.handler = handler
                handler($0.selection.appNames)
            }
        }

        /// Admits the call apps in the snapshot; returns every process to tap.
        func update(
            with audioProcesses: [ActiveAudioProcess],
            now: ContinuousClock.Instant = .now
        ) -> [pid_t] {
            let active = MeetingAppDetector.appsInCall(in: audioProcesses)
            return state.withLock {
                let known = $0.callSince
                $0.callSince = Dictionary(uniqueKeysWithValues: active.map { ($0, known[$0] ?? now) })
                let calls = $0.callSince.filter { now - $0.value >= Self.callConfirmation }
                let previousNames = $0.selection.appNames
                $0.selection = MeetingAppDetector.updated(
                    $0.selection, with: audioProcesses, calls: Set(calls.keys))
                if $0.selection.appNames != previousNames { $0.handler?($0.selection.appNames) }
                return $0.selection.processIDs
            }
        }
    }

    /// The selection for the apps running right now.
    static func currentTapSelection(admitted: Set<String> = []) async -> TapSelection {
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
        return tapSelection(running: apps, audioProcesses: audioProcesses, admitted: admitted)
    }

    /// What a global tap leaves out: chat apps outside a call, and Portavoz.
    static func globalExclusions(for selection: TapSelection) -> [pid_t] {
        selection.excludedProcessIDs + [ProcessInfo.processInfo.processIdentifier]
    }

    /// The system tap for a selection: per-app when anything qualifies, with
    /// later processes and call apps joining it; otherwise global without the
    /// chat apps that were left out, and no live selection.
    static func tapSource(
        for selection: TapSelection
    ) -> (source: ProcessTapSource, live: LiveTapSelection?) {
        guard !selection.processIDs.isEmpty else {
            return (ProcessTapSource(globalExcludingProcessIDs: globalExclusions(for: selection)), nil)
        }
        let selfPID = ProcessInfo.processInfo.processIdentifier
        let live = LiveTapSelection(selection)
        let source = ProcessTapSource(processIDs: selection.processIDs) {
            live.update(with: AudioProcessCatalog.activeAudioProcesses(
                excluding: selfPID,
                matchingBundleIDs: bundleIDs,
                includingIdle: true))
        }
        return (source, live)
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
