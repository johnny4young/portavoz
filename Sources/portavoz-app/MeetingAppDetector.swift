import AppKit
import AudioCaptureKit
import Foundation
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
        "com.microsoft.edgemac": ("Microsoft Edge", .browser),
        "com.brave.Browser": ("Brave", .browser),
        "org.mozilla.firefox": ("Firefox", .browser)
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

    /// Processes and names a per-app system tap should capture. When nothing
    /// qualifies, `excludedProcessIDs` lists the chat apps left out, so the
    /// global fallback tap can still leave them out.
    struct TapSelection: Equatable {
        let processIDs: [pid_t]
        let appNames: [String]
        let excludedProcessIDs: [pid_t]
        /// Chat-app PIDs to exclude if the user switches a per-app tap to global capture mid-call.
        let fallbackExcludedProcessIDs: [pid_t]
        let tappedBundleIDs: Set<String>

        init(
            processIDs: [pid_t],
            appNames: [String],
            excludedProcessIDs: [pid_t],
            fallbackExcludedProcessIDs: [pid_t] = [],
            tappedBundleIDs: Set<String> = []
        ) {
            self.processIDs = processIDs
            self.appNames = appNames
            self.excludedProcessIDs = excludedProcessIDs
            self.fallbackExcludedProcessIDs = fallbackExcludedProcessIDs
            self.tappedBundleIDs = tappedBundleIDs
        }
    }

    /// Chooses what the per-app tap captures from one Core Audio snapshot.
    /// Meeting-first apps and browsers are tapped while they run; a
    /// messaging-first app only while any of its processes uses the
    /// microphone, so its notifications and voice notes stay out of "Them".
    /// Idle helpers of selected apps join at start so a call joined seconds
    /// later is not missed; `com.apple.WebKit.GPU` joins Safari only while in a call.
    static func tapSelection(
        running apps: [App],
        audioProcesses: [ActiveAudioProcess]
    ) -> TapSelection {
        var inCall = Set<String>()
        for process in audioProcesses where process.isRunningInput {
            if let canonical = canonicalBundleID(for: process.bundleID) {
                inCall.insert(canonical)
            }
        }
        var tapped: [App] = []
        var skipped: [App] = []
        for app in apps {
            guard let canonical = catalogBundleID(for: app.bundleID),
                  let kind = kind(of: canonical)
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
            let lowered = process.bundleID.lowercased()
            if lowered == "com.apple.webkit.gpu" || lowered.hasPrefix("com.apple.webkit.gpu.") {
                guard process.isRunningInput || process.isRunningOutput || inCall.contains(canonical) else {
                    return nil
                }
            }
            return process.pid
        }
        let skippedIDs = Set(skipped.compactMap { catalogBundleID(for: $0.bundleID) })
        let skippedHelpers = audioProcesses.compactMap { process -> pid_t? in
            guard let canonical = canonicalBundleID(for: process.bundleID),
                  skippedIDs.contains(canonical)
            else { return nil }
            return process.pid
        }
        let excludedPIDs = Array(Set(skipped.map(\.pid) + skippedHelpers)).sorted()
        let processIDs = Array(Set(tapped.map(\.pid) + helperPIDs)).sorted()
        guard processIDs.isEmpty else {
            return TapSelection(
                processIDs: processIDs,
                appNames: tapped.map(\.name),
                excludedProcessIDs: [],
                fallbackExcludedProcessIDs: excludedPIDs,
                tappedBundleIDs: tappedIDs)
        }
        return TapSelection(
            processIDs: [],
            appNames: [],
            excludedProcessIDs: excludedPIDs,
            fallbackExcludedProcessIDs: excludedPIDs,
            tappedBundleIDs: [])
    }

    /// The system tap for a selection: per-app when anything qualifies (with
    /// dynamic Core Audio discovery for helpers spawned mid-session),
    /// otherwise global without the chat apps that were left out.
    static func tapSource(for selection: TapSelection) -> ProcessTapSource {
        let selfPID = ProcessInfo.processInfo.processIdentifier
        let fallbackExcluded = Array(Set(selection.fallbackExcludedProcessIDs + [selfPID])).sorted()
        guard !selection.processIDs.isEmpty else {
            let globalExcluded = Array(Set(selection.excludedProcessIDs + [selfPID])).sorted()
            return ProcessTapSource(globalExcludingProcessIDs: globalExcluded)
        }
        let watchedBundleIDs = selection.tappedBundleIDs
        let discovery: (@Sendable () -> [pid_t])? = watchedBundleIDs.isEmpty ? nil : { @Sendable in
            let processes = AudioProcessCatalog.activeAudioProcesses(
                excluding: selfPID,
                matchingBundleIDs: watchedBundleIDs,
                includingIdle: true)
            let safariInCall = processes.contains {
                $0.isRunningInput && canonicalBundleID(for: $0.bundleID) == "com.apple.Safari"
            }
            return processes.compactMap { process -> pid_t? in
                let lowered = process.bundleID.lowercased()
                if lowered == "com.apple.webkit.gpu" || lowered.hasPrefix("com.apple.webkit.gpu.") {
                    guard process.isRunningInput || safariInCall else {
                        return nil
                    }
                }
                return process.pid
            }
        }
        return ProcessTapSource(
            processIDs: selection.processIDs,
            excludedProcessIDs: fallbackExcluded,
            processDiscovery: discovery)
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
            let loweredProcess = process.bundleID.lowercased()
            let isWebKitGPU = loweredProcess == "com.apple.webkit.gpu"
                || loweredProcess.hasPrefix("com.apple.webkit.gpu.")
            if isWebKitGPU, runningNames[canonical.lowercased()] == nil {
                continue
            }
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
