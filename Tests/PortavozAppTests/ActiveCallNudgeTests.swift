import ApplicationKit
import AudioCaptureKit
import DiarizationKit
import Foundation
import os
import PortavozCore
import XCTest

@testable import portavoz_app
@testable import PortavozTestSupport

final class ActiveCallNudgeTests: XCTestCase {
    func testMergesBrowserHelperProcessesAndPrioritizesNativeCallApps() {
        let processes = [
            ActiveAudioProcess(
                pid: 101,
                bundleID: "com.google.Chrome.helper",
                isRunningInput: true,
                isRunningOutput: false),
            ActiveAudioProcess(
                pid: 102,
                bundleID: "com.google.Chrome.helper.renderer",
                isRunningInput: false,
                isRunningOutput: true),
            ActiveAudioProcess(
                pid: 202,
                bundleID: "us.zoom.xos.helper",
                isRunningInput: true,
                isRunningOutput: true),
            ActiveAudioProcess(
                pid: 303,
                bundleID: "com.spotify.client",
                isRunningInput: false,
                isRunningOutput: true),
        ]

        let signals = MeetingAppDetector.activeCallSignals(
            from: processes,
            runningNames: ["com.google.chrome": "Google Chrome"])

        XCTAssertEqual(signals.count, 2)
        XCTAssertEqual(signals[0].bundleID, "us.zoom.xos")
        XCTAssertEqual(signals[0].appName, "Zoom")
        XCTAssertTrue(signals[0].isNativeCallApp)
        XCTAssertTrue(signals[0].isUsingMicrophone)

        XCTAssertEqual(signals[1].bundleID, "com.google.Chrome")
        XCTAssertEqual(signals[1].appName, "Google Chrome")
        XCTAssertFalse(signals[1].isNativeCallApp)
        XCTAssertTrue(signals[1].isUsingMicrophone)
        XCTAssertTrue(signals[1].isPlayingAudio)
    }

    func testCanonicalBundleIDRejectsPrefixSpoofing() {
        XCTAssertEqual(
            MeetingAppDetector.canonicalBundleID(for: "com.brave.Browser.helper"),
            "com.brave.Browser")
        XCTAssertEqual(
            MeetingAppDetector.canonicalBundleID(for: "app.tuple.app-helper"),
            "app.tuple.app")
        XCTAssertEqual(
            MeetingAppDetector.canonicalBundleID(for: "com.loom.desktop_helper.renderer"),
            "com.loom.desktop")
        XCTAssertNil(
            MeetingAppDetector.canonicalBundleID(for: "com.brave.BrowserEvil"))
        XCTAssertNil(
            MeetingAppDetector.canonicalBundleID(for: "app.tuple.app-helperspoof"))
    }

    func testDetectsExpandedNativeCallAppsWithFallbackNames() {
        let processes = [
            ActiveAudioProcess(
                pid: 401,
                bundleID: "net.whatsapp.WhatsApp",
                isRunningInput: true,
                isRunningOutput: true),
            ActiveAudioProcess(
                pid: 402,
                bundleID: "org.whispersystems.signal-desktop-helper",
                isRunningInput: true,
                isRunningOutput: true),
            ActiveAudioProcess(
                pid: 403,
                bundleID: "app.tuple.app.helper",
                isRunningInput: true,
                isRunningOutput: true),
            ActiveAudioProcess(
                pid: 404,
                bundleID: "com.ringcentral.glip_helper",
                isRunningInput: true,
                isRunningOutput: false),
        ]

        let signals = MeetingAppDetector.activeCallSignals(from: processes, runningNames: [:])
        XCTAssertEqual(signals.map(\.appName), ["RingCentral", "Signal", "Tuple", "WhatsApp"])
        XCTAssertTrue(signals.allSatisfy(\.isNativeCallApp))
    }

    func testCatalogIsTheSingleSourceForIDsNamesAndKinds() {
        XCTAssertEqual(MeetingAppDetector.bundleIDs, Set(MeetingAppDetector.catalog.keys))
        XCTAssertTrue(MeetingAppDetector.nativeCallBundleIDs.isSubset(of: MeetingAppDetector.bundleIDs))
        for (bundleID, entry) in MeetingAppDetector.catalog {
            XCTAssertFalse(entry.name.trimmingCharacters(in: .whitespaces).isEmpty, bundleID)
            XCTAssertEqual(MeetingAppDetector.catalogBundleID(for: bundleID.uppercased()), bundleID)
            XCTAssertEqual(
                MeetingAppDetector.nativeCallBundleIDs.contains(bundleID), entry.kind != .browser)
        }
        for retired in ["com.skype.skype", "co.around.Around", "com.amazon.Amazon-Chime"] {
            XCTAssertNil(MeetingAppDetector.catalogBundleID(for: retired), retired)
        }
        XCTAssertEqual(MeetingAppDetector.kind(of: "com.tdesktop.Telegram"), .messagingFirst)
        XCTAssertEqual(
            MeetingAppDetector.canonicalBundleID(for: "com.tdesktop.Telegram.helper"),
            "com.tdesktop.Telegram")
    }

    func testCatalogRecognizesDiaVivaldiOperaAndCometBrowsers() {
        let browsers: [(id: String, name: String, helpers: [String], spoof: String)] = [
            (
                "company.thebrowser.dia",
                "Dia",
                ["company.thebrowser.dia.helper", "company.thebrowser.dia.helper.renderer"],
                "company.thebrowser.diaEvil"
            ),
            (
                "com.vivaldi.Vivaldi",
                "Vivaldi",
                ["com.vivaldi.Vivaldi.helper", "com.vivaldi.Vivaldi.helper.renderer"],
                "com.vivaldi.VivaldiSpoof"
            ),
            (
                "com.operasoftware.Opera",
                "Opera",
                ["com.operasoftware.Opera.helper"],
                "com.operasoftware.OperaEvil"
            ),
            (
                "ai.perplexity.comet",
                "Comet",
                ["ai.perplexity.comet.helper", "ai.perplexity.comet.helper.renderer"],
                "ai.perplexity.comet-helperspoof"
            )
        ]

        for (index, browser) in browsers.enumerated() {
            XCTAssertEqual(MeetingAppDetector.kind(of: browser.id), .browser, browser.id)
            XCTAssertFalse(MeetingAppDetector.nativeCallBundleIDs.contains(browser.id), browser.id)
            XCTAssertEqual(MeetingAppDetector.catalog[browser.id]?.name, browser.name, browser.id)
            for helper in browser.helpers {
                XCTAssertEqual(MeetingAppDetector.canonicalBundleID(for: helper), browser.id, helper)
                XCTAssertNotEqual(
                    MeetingAppDetector.canonicalBundleID(for: helper),
                    "company.thebrowser.Browser",
                    "\(helper) must not collide with Arc")
            }
            XCTAssertNil(MeetingAppDetector.canonicalBundleID(for: browser.spoof), browser.spoof)

            let basePID = pid_t(700 + index * 10)
            let selection = MeetingAppDetector.tapSelection(
                running: [MeetingAppDetector.App(pid: basePID, name: browser.name, bundleID: browser.id)],
                audioProcesses: [
                    ActiveAudioProcess(
                        pid: basePID + 1, bundleID: browser.helpers[0],
                        isRunningInput: false, isRunningOutput: false)
                ])
            XCTAssertEqual(selection.processIDs, [basePID, basePID + 1], browser.id)
            XCTAssertEqual(selection.appNames, [browser.name], browser.id)
            XCTAssertEqual(selection.tappedBundleIDs, [browser.id], browser.id)

            let signals = MeetingAppDetector.activeCallSignals(
                from: [
                    ActiveAudioProcess(
                        pid: basePID + 1, bundleID: browser.helpers[0],
                        isRunningInput: true, isRunningOutput: true)
                ],
                runningNames: [:])
            XCTAssertEqual(signals.map(\.bundleID), [browser.id], browser.id)
            XCTAssertEqual(signals.map(\.appName), [browser.name], browser.id)
            XCTAssertEqual(signals.map(\.isNativeCallApp), [false], browser.id)
        }
    }

    func testMidRecordingTapUpdateAdmitsLateMeetingFirstAppsAndActiveHelpers() {
        let exactIdle = MeetingAppDetector.midRecordingTapUpdate(
            currentTappedBundleIDs: ["com.google.Chrome"],
            currentAppNames: ["Google Chrome"],
            audioProcesses: [
                ActiveAudioProcess(
                    pid: 101, bundleID: "com.google.Chrome.helper",
                    isRunningInput: false, isRunningOutput: true),
                ActiveAudioProcess(
                    pid: 201, bundleID: "us.zoom.xos",
                    isRunningInput: false, isRunningOutput: false),
                ActiveAudioProcess(
                    pid: 202, bundleID: "us.zoom.xos.helper",
                    isRunningInput: false, isRunningOutput: false)
            ])
        XCTAssertEqual(exactIdle.processIDs, [101, 201, 202])
        XCTAssertEqual(exactIdle.tappedBundleIDs, ["com.google.Chrome", "us.zoom.xos"])
        XCTAssertEqual(exactIdle.appNames, ["Google Chrome", "Zoom"])

        let idleHelperOnly = MeetingAppDetector.midRecordingTapUpdate(
            currentTappedBundleIDs: ["com.google.Chrome"],
            currentAppNames: ["Google Chrome"],
            audioProcesses: [
                ActiveAudioProcess(
                    pid: 101, bundleID: "com.google.Chrome.helper",
                    isRunningInput: false, isRunningOutput: true),
                ActiveAudioProcess(
                    pid: 301, bundleID: "us.zoom.xos.helper",
                    isRunningInput: false, isRunningOutput: false)
            ])
        XCTAssertEqual(idleHelperOnly.processIDs, [101])
        XCTAssertEqual(idleHelperOnly.tappedBundleIDs, ["com.google.Chrome"])
        XCTAssertEqual(idleHelperOnly.appNames, ["Google Chrome"])

        let activeHelperOnly = MeetingAppDetector.midRecordingTapUpdate(
            currentTappedBundleIDs: ["com.google.Chrome"],
            currentAppNames: ["Google Chrome"],
            audioProcesses: [
                ActiveAudioProcess(
                    pid: 101, bundleID: "com.google.Chrome.helper",
                    isRunningInput: false, isRunningOutput: true),
                ActiveAudioProcess(
                    pid: 301, bundleID: "us.zoom.xos.helper",
                    isRunningInput: false, isRunningOutput: true)
            ])
        XCTAssertEqual(activeHelperOnly.processIDs, [101, 301])
        XCTAssertEqual(activeHelperOnly.tappedBundleIDs, ["com.google.Chrome", "us.zoom.xos"])
        XCTAssertEqual(activeHelperOnly.appNames, ["Google Chrome", "Zoom"])
    }

    func testMidRecordingTapUpdateAdmitsLateBrowsersAndMessagingOnlyOnMicAndStaysSticky() {
        let lateApps: [(id: String, name: String, helper: String, renderer: String)] = [
            ("company.thebrowser.dia", "Dia", "company.thebrowser.dia.helper", "company.thebrowser.dia.helper.renderer"),
            ("com.vivaldi.Vivaldi", "Vivaldi", "com.vivaldi.Vivaldi.helper", "com.vivaldi.Vivaldi.helper.renderer"),
            ("com.operasoftware.Opera", "Opera", "com.operasoftware.Opera.helper", "com.operasoftware.Opera"),
            ("ai.perplexity.comet", "Comet", "ai.perplexity.comet.helper", "ai.perplexity.comet.helper.renderer"),
            ("net.whatsapp.WhatsApp", "WhatsApp", "net.whatsapp.WhatsApp.helper", "net.whatsapp.WhatsApp")
        ]

        for app in lateApps {
            // Output-only or idle late browser/chat app stays excluded; Start-time Chrome
            // still admits its own newly spawned idle helpers; Spotify stays ignored.
            let outputOnly = MeetingAppDetector.midRecordingTapUpdate(
                currentTappedBundleIDs: ["com.google.Chrome"],
                currentAppNames: ["Google Chrome"],
                audioProcesses: [
                    ActiveAudioProcess(
                        pid: 101, bundleID: "com.google.Chrome.helper",
                        isRunningInput: false, isRunningOutput: false),
                    ActiveAudioProcess(
                        pid: 201, bundleID: app.helper,
                        isRunningInput: false, isRunningOutput: true),
                    ActiveAudioProcess(
                        pid: 202, bundleID: app.renderer,
                        isRunningInput: false, isRunningOutput: false),
                    ActiveAudioProcess(
                        pid: 999, bundleID: "com.spotify.client",
                        isRunningInput: false, isRunningOutput: true)
                ])
            XCTAssertEqual(outputOnly.processIDs, [101], app.id)
            XCTAssertEqual(outputOnly.tappedBundleIDs, ["com.google.Chrome"], app.id)
            XCTAssertEqual(outputOnly.appNames, ["Google Chrome"], app.id)

            // Once any helper uses the microphone, all of that app's helpers join.
            let joined = MeetingAppDetector.midRecordingTapUpdate(
                currentTappedBundleIDs: outputOnly.tappedBundleIDs,
                currentAppNames: outputOnly.appNames,
                audioProcesses: [
                    ActiveAudioProcess(
                        pid: 101, bundleID: "com.google.Chrome.helper",
                        isRunningInput: false, isRunningOutput: false),
                    ActiveAudioProcess(
                        pid: 201, bundleID: app.helper,
                        isRunningInput: true, isRunningOutput: false),
                    ActiveAudioProcess(
                        pid: 202, bundleID: app.renderer,
                        isRunningInput: false, isRunningOutput: true),
                    ActiveAudioProcess(
                        pid: 203, bundleID: app.id,
                        isRunningInput: false, isRunningOutput: false),
                    ActiveAudioProcess(
                        pid: 999, bundleID: "com.spotify.client",
                        isRunningInput: true, isRunningOutput: true)
                ])
            XCTAssertEqual(joined.processIDs, [101, 201, 202, 203], app.id)
            XCTAssertEqual(joined.tappedBundleIDs, ["com.google.Chrome", app.id], app.id)
            XCTAssertEqual(joined.appNames, ["Google Chrome", app.name], app.id)

            // Muting the microphone later keeps the app and its helpers sticky.
            let mutedLater = MeetingAppDetector.midRecordingTapUpdate(
                currentTappedBundleIDs: joined.tappedBundleIDs,
                currentAppNames: joined.appNames,
                audioProcesses: [
                    ActiveAudioProcess(
                        pid: 101, bundleID: "com.google.Chrome.helper",
                        isRunningInput: false, isRunningOutput: false),
                    ActiveAudioProcess(
                        pid: 202, bundleID: app.renderer,
                        isRunningInput: false, isRunningOutput: true),
                    ActiveAudioProcess(
                        pid: 204, bundleID: app.helper,
                        isRunningInput: false, isRunningOutput: false)
                ])
            XCTAssertEqual(mutedLater.processIDs, [101, 202, 204], app.id)
            XCTAssertEqual(mutedLater.tappedBundleIDs, ["com.google.Chrome", app.id], app.id)
            XCTAssertEqual(mutedLater.appNames, ["Google Chrome", app.name], app.id)
        }
    }

    func testMidRecordingTapUpdateNormalizesCaseDeduplicatesSiblingsAndPreservesEmptySnapshot() {
        let deduped = MeetingAppDetector.midRecordingTapUpdate(
            currentTappedBundleIDs: ["COM.MICROSOFT.TEAMS"],
            currentAppNames: ["Microsoft Teams (work or school)"],
            audioProcesses: [
                ActiveAudioProcess(
                    pid: 10, bundleID: "com.microsoft.teams2",
                    isRunningInput: false, isRunningOutput: false),
                ActiveAudioProcess(
                    pid: 20, bundleID: "US.ZOOM.XOS",
                    isRunningInput: false, isRunningOutput: false),
                ActiveAudioProcess(
                    pid: 30, bundleID: "AI.PERPLEXITY.COMET.HELPER",
                    isRunningInput: true, isRunningOutput: false)
            ])
        XCTAssertEqual(deduped.processIDs, [10, 20, 30])
        XCTAssertEqual(
            deduped.tappedBundleIDs,
            ["com.microsoft.teams", "com.microsoft.teams2", "us.zoom.xos", "ai.perplexity.comet"])
        XCTAssertEqual(
            deduped.appNames,
            ["Microsoft Teams (work or school)", "Comet", "Zoom"],
            "sibling Teams bundle must not duplicate name; new apps append sorted by name")

        let empty = MeetingAppDetector.midRecordingTapUpdate(
            currentTappedBundleIDs: deduped.tappedBundleIDs,
            currentAppNames: deduped.appNames,
            audioProcesses: [])
        XCTAssertEqual(empty.processIDs, [])
        XCTAssertEqual(empty.tappedBundleIDs, deduped.tappedBundleIDs)
        XCTAssertEqual(empty.appNames, deduped.appNames)
    }

    func testTapSelectionPreservingKeepsAdmittedMutedChatAppOutOfGlobalExclusions() {
        let apps = [
            MeetingAppDetector.App(pid: 20, name: "WhatsApp", bundleID: "net.whatsapp.WhatsApp"),
            MeetingAppDetector.App(pid: 30, name: "Signal", bundleID: "org.whispersystems.signal-desktop")
        ]
        let muted = [
            ActiveAudioProcess(
                pid: 21, bundleID: "net.whatsapp.WhatsApp.helper",
                isRunningInput: false, isRunningOutput: true),
            ActiveAudioProcess(
                pid: 31, bundleID: "org.whispersystems.signal-desktop-helper",
                isRunningInput: false, isRunningOutput: false)
        ]

        let selection = MeetingAppDetector.tapSelection(
            running: apps,
            audioProcesses: muted,
            preserving: ["NET.WHATSAPP.WHATSAPP"])
        XCTAssertEqual(selection.processIDs, [20, 21])
        XCTAssertEqual(selection.excludedProcessIDs, [30, 31])
    }

    func testLiveTapTrackerDeduplicatesReplaysStopsAndSnapshotsWithoutDeadlock() {
        let selection = MeetingAppDetector.TapSelection(
            processIDs: [10],
            appNames: ["Google Chrome"],
            excludedProcessIDs: [],
            tappedBundleIDs: ["com.google.Chrome"])
        let tracker = MeetingAppDetector.LiveTapTracker(selection: selection)

        let delivered = OSAllocatedUnfairLock<[[String]]>(initialState: [])
        // Queue setHandler and an immediate update before delivery drains to verify dedup.
        tracker.setHandler { names in
            delivered.withLock { $0.append(names) }
        }
        let firstPIDs = tracker.update(with: [
            ActiveAudioProcess(
                pid: 10, bundleID: "com.google.Chrome.helper",
                isRunningInput: false, isRunningOutput: true),
            ActiveAudioProcess(
                pid: 20, bundleID: "us.zoom.xos",
                isRunningInput: false, isRunningOutput: false)
        ])
        XCTAssertEqual(firstPIDs, [10, 20])
        XCTAssertEqual(tracker.snapshotTappedBundleIDs(), ["com.google.Chrome", "us.zoom.xos"])
        tracker.flushForTesting()

        let firstBatch = delivered.withLock { $0 }
        XCTAssertEqual(firstBatch.last, ["Google Chrome", "Zoom"])
        XCTAssertEqual(
            firstBatch,
            firstBatch.reduce(into: [[String]]()) { acc, item in
                if acc.last != item { acc.append(item) }
            },
            "must never deliver duplicate consecutive payloads")

        // Repeated snapshot with no new apps must not emit again.
        let countBeforeRepeat = delivered.withLock(\.count)
        _ = tracker.update(with: [
            ActiveAudioProcess(
                pid: 10, bundleID: "com.google.Chrome.helper",
                isRunningInput: false, isRunningOutput: true),
            ActiveAudioProcess(
                pid: 20, bundleID: "us.zoom.xos",
                isRunningInput: false, isRunningOutput: false)
        ])
        tracker.flushForTesting()
        XCTAssertEqual(delivered.withLock(\.count), countBeforeRepeat)

        // Replaying via setHandler must not deadlock when handler calls stop() synchronously.
        let replayed = OSAllocatedUnfairLock<[[String]]>(initialState: [])
        tracker.setHandler { names in
            replayed.withLock { $0.append(names) }
            tracker.stop()
        }
        tracker.flushForTesting()
        XCTAssertEqual(replayed.withLock { $0 }, [["Google Chrome", "Zoom"]])

        // After stop(), update() still returns discovered PIDs without emitting to handler.
        let postStopPIDs = tracker.update(with: [
            ActiveAudioProcess(
                pid: 10, bundleID: "com.google.Chrome.helper",
                isRunningInput: false, isRunningOutput: true),
            ActiveAudioProcess(
                pid: 30, bundleID: "company.thebrowser.dia.helper",
                isRunningInput: true, isRunningOutput: true)
        ])
        tracker.flushForTesting()
        XCTAssertEqual(postStopPIDs, [10, 30])
        XCTAssertEqual(replayed.withLock { $0 }, [["Google Chrome", "Zoom"]])
    }

    func testTapSelectionLeavesMessagingAppsOutUntilTheyUseTheMicrophone() {
        let apps = [
            MeetingAppDetector.App(pid: 10, name: "zoom.us", bundleID: "us.zoom.xos"),
            MeetingAppDetector.App(pid: 20, name: "WhatsApp", bundleID: "net.whatsapp.WhatsApp"),
            MeetingAppDetector.App(pid: 30, name: "Loom", bundleID: "com.loom.desktop"),
            MeetingAppDetector.App(pid: 40, name: "Google Chrome", bundleID: "com.google.Chrome"),
            MeetingAppDetector.App(pid: 50, name: "Telegram", bundleID: "COM.TDESKTOP.TELEGRAM")
        ]
        let idle = [
            // A notification sound, a Loom playback and a browser tab: output only.
            ActiveAudioProcess(
                pid: 21, bundleID: "net.whatsapp.WhatsApp.helper",
                isRunningInput: false, isRunningOutput: true),
            ActiveAudioProcess(
                pid: 31, bundleID: "com.loom.desktop_helper",
                isRunningInput: false, isRunningOutput: true),
            ActiveAudioProcess(
                pid: 41, bundleID: "com.google.Chrome.helper.renderer",
                isRunningInput: false, isRunningOutput: true),
            ActiveAudioProcess(
                pid: 99, bundleID: "com.spotify.client",
                isRunningInput: false, isRunningOutput: true)
        ]

        let quiet = MeetingAppDetector.tapSelection(running: apps, audioProcesses: idle)
        XCTAssertEqual(quiet.processIDs, [10, 40, 41])
        XCTAssertEqual(quiet.appNames, ["zoom.us", "Google Chrome"])

        let calls = idle + [
            ActiveAudioProcess(
                pid: 22, bundleID: "net.whatsapp.WhatsApp-helper",
                isRunningInput: true, isRunningOutput: false),
            ActiveAudioProcess(
                pid: 50, bundleID: "com.tdesktop.Telegram",
                isRunningInput: true, isRunningOutput: true)
        ]
        let inCall = MeetingAppDetector.tapSelection(running: apps, audioProcesses: calls)
        XCTAssertEqual(inCall.processIDs, [10, 20, 21, 22, 40, 41, 50])
        XCTAssertEqual(inCall.appNames, ["zoom.us", "WhatsApp", "Google Chrome", "Telegram"])
        XCTAssertEqual(quiet.excludedProcessIDs, [20, 21, 30, 31, 50])
        XCTAssertEqual(
            inCall.excludedProcessIDs, [30, 31],
            "switching to global capture must keep a chat app that is in a call")
    }

    func testTapSelectionIncludesIdleHelpers() {
        let apps = [
            MeetingAppDetector.App(pid: 10, name: "zoom.us", bundleID: "us.zoom.xos"),
            MeetingAppDetector.App(pid: 60, name: "Safari", bundleID: "com.apple.Safari")
        ]
        let idle = [
            ActiveAudioProcess(
                pid: 11, bundleID: "us.zoom.xos.helper",
                isRunningInput: false, isRunningOutput: false),
            ActiveAudioProcess(
                pid: 61, bundleID: "com.apple.Safari",
                isRunningInput: false, isRunningOutput: false)
        ]

        let selection = MeetingAppDetector.tapSelection(running: apps, audioProcesses: idle)
        XCTAssertEqual(selection.processIDs, [10, 11, 60, 61])
        XCTAssertEqual(selection.tappedBundleIDs, ["us.zoom.xos", "com.apple.Safari"])
    }

    func testGlobalCaptureAlwaysLeavesPortavozOut() {
        let selection = MeetingAppDetector.TapSelection(
            processIDs: [10], appNames: ["zoom.us"], excludedProcessIDs: [20], tappedBundleIDs: [])
        XCTAssertEqual(
            MeetingAppDetector.globalExclusions(for: selection),
            [20, ProcessInfo.processInfo.processIdentifier])
    }

    func testGlobalFallbackStillExcludesChatAppsThatAreNotInACall() {
        let apps = [
            MeetingAppDetector.App(pid: 20, name: "WhatsApp", bundleID: "net.whatsapp.WhatsApp"),
            MeetingAppDetector.App(pid: 30, name: "Signal", bundleID: "org.whispersystems.signal-desktop")
        ]
        let snapshot = [
            ActiveAudioProcess(
                pid: 31, bundleID: "org.whispersystems.signal-desktop-helper",
                isRunningInput: false, isRunningOutput: false),
            ActiveAudioProcess(
                pid: 21, bundleID: "net.whatsapp.WhatsApp.helper",
                isRunningInput: false, isRunningOutput: true),
            ActiveAudioProcess(
                pid: 99, bundleID: "com.spotify.client",
                isRunningInput: false, isRunningOutput: true)
        ]

        let selection = MeetingAppDetector.tapSelection(running: apps, audioProcesses: snapshot)
        XCTAssertTrue(selection.processIDs.isEmpty)
        XCTAssertTrue(selection.appNames.isEmpty)
        XCTAssertEqual(selection.excludedProcessIDs, [20, 21, 30, 31])
    }

    func testMessagingAppsStillRaiseTheActiveCallNudge() {
        let signals = MeetingAppDetector.activeCallSignals(
            from: [ActiveAudioProcess(
                pid: 22, bundleID: "net.whatsapp.WhatsApp",
                isRunningInput: true, isRunningOutput: true)],
            runningNames: [:])
        XCTAssertEqual(signals.map(\.appName), ["WhatsApp"])
        XCTAssertTrue(signals.allSatisfy(\.isNativeCallApp))
    }

    func testPreferencesDefaultEnabledAndHonorOptOut() {
        let defaults = makeIsolatedDefaults().defaults

        XCTAssertTrue(ActiveCallNudgePreferences.isEnabled(in: defaults))
        defaults.set(false, forKey: ActiveCallNudgePreferences.enabledKey)
        XCTAssertFalse(ActiveCallNudgePreferences.isEnabled(in: defaults))
    }

    func testCalendarMatcherFindsOngoingOrImminentEventAndRejectsDistantOnes() {
        let now = Date(timeIntervalSince1970: 1_790_000_000)
        let ongoing = UpcomingEvent(
            id: "ongoing",
            title: "Architecture Review",
            startDate: now.addingTimeInterval(-15 * 60),
            attendees: ["Ana"],
            endDate: now.addingTimeInterval(45 * 60))
        let later = UpcomingEvent(
            id: "later",
            title: "Afternoon Sync",
            startDate: now.addingTimeInterval(30 * 60),
            attendees: ["Luis"],
            endDate: now.addingTimeInterval(60 * 60))
        let past = UpcomingEvent(
            id: "past",
            title: "Morning Standup",
            startDate: now.addingTimeInterval(-90 * 60),
            attendees: ["Marta"],
            endDate: now.addingTimeInterval(-60 * 60))

        let allDay = UpcomingEvent(
            id: "all-day",
            title: "Out of Office",
            startDate: now.addingTimeInterval(-4 * 3_600),
            attendees: [],
            endDate: now.addingTimeInterval(20 * 3_600))

        XCTAssertEqual(
            ActiveCallCalendarMatcher.matchingEvent(in: [past, later, allDay, ongoing], at: now)?.id,
            "ongoing")
        XCTAssertNil(ActiveCallCalendarMatcher.matchingEvent(in: [past, later, allDay], at: now))

        let imminent = UpcomingEvent(
            id: "imminent",
            title: "Design Sync",
            startDate: now.addingTimeInterval(4 * 60),
            attendees: [],
            endDate: now.addingTimeInterval(34 * 60))
        let tooFar = UpcomingEvent(
            id: "too-far",
            title: "Later Sync",
            startDate: now.addingTimeInterval(8 * 60),
            attendees: [],
            endDate: now.addingTimeInterval(38 * 60))
        let endedNow = UpcomingEvent(
            id: "ended-now",
            title: "Finished Standup",
            startDate: now.addingTimeInterval(-30 * 60),
            attendees: [],
            endDate: now)
        XCTAssertEqual(
            ActiveCallCalendarMatcher.matchingEvent(in: [ongoing, imminent], at: now)?.id,
            "ongoing",
            "prefers an event currently in progress over an upcoming one")
        XCTAssertEqual(
            ActiveCallCalendarMatcher.matchingEvent(in: [past, later, tooFar, imminent], at: now)?.id,
            "imminent")
        XCTAssertNil(
            ActiveCallCalendarMatcher.matchingEvent(in: [past, later, tooFar, endedNow], at: now),
            "rejects events more than 5 min away and meetings that already ended")
    }

    func testCalendarMatcherNamesTheNextMeetingNearABackToBackBoundary() {
        let handoff = Date(timeIntervalSince1970: 1_790_000_000)
        let first = UpcomingEvent(
            id: "first",
            title: "Design Review",
            startDate: handoff.addingTimeInterval(-30 * 60),
            attendees: ["Ana"],
            endDate: handoff)
        let second = UpcomingEvent(
            id: "second",
            title: "Customer Call",
            startDate: handoff,
            attendees: ["Luis"],
            endDate: handoff.addingTimeInterval(30 * 60))
        let grace = CalendarEventMatchPolicy.activeCallNudge.handoffGrace

        XCTAssertEqual(
            ActiveCallCalendarMatcher.matchingEvent(
                in: [first, second], at: handoff.addingTimeInterval(-3 * 60))?.title,
            "Customer Call")
        XCTAssertEqual(
            ActiveCallCalendarMatcher.matchingEvent(
                in: [second, first], at: handoff.addingTimeInterval(-grace - 60))?.title,
            "Design Review")
    }

    func testCalendarMatcherSkipsAMeetingTheUserDeclined() {
        let now = Date(timeIntervalSince1970: 1_790_000_000)
        let declined = UpcomingEvent(
            id: "declined",
            title: "Optional All-Hands",
            startDate: now.addingTimeInterval(-5 * 60),
            attendees: [],
            endDate: now.addingTimeInterval(55 * 60),
            isDeclinedByUser: true)
        let accepted = UpcomingEvent(
            id: "accepted",
            title: "Customer Call",
            startDate: now.addingTimeInterval(-20 * 60),
            attendees: [],
            endDate: now.addingTimeInterval(40 * 60))

        XCTAssertEqual(
            ActiveCallCalendarMatcher.matchingEvent(in: [declined, accepted], at: now)?.title,
            "Customer Call")
        XCTAssertNil(ActiveCallCalendarMatcher.matchingEvent(in: [declined], at: now))
    }

    func testLiveNoteMarkerParsesTaggedNotesCleanly() {
        let decision = LiveNoteMarker.parse("[Decision] Use WAL mode")
        XCTAssertEqual(decision?.marker, .decision)
        XCTAssertEqual(decision?.body, "Use WAL mode")

        let multiline = LiveNoteMarker.parse("[Decision]\nUse WAL mode")
        XCTAssertEqual(multiline?.marker, .decision)
        XCTAssertEqual(multiline?.body, "Use WAL mode")

        let action = LiveNoteMarker.parse("[Action] Send RFC tomorrow")
        XCTAssertEqual(action?.marker, .action)
        XCTAssertEqual(action?.body, "Send RFC tomorrow")

        let bare = LiveNoteMarker.parse("[Question]")
        XCTAssertEqual(bare?.marker, .question)
        XCTAssertEqual(bare?.body, "")

        XCTAssertNil(LiveNoteMarker.parse("Plain meeting note"))
    }
}

@MainActor
final class ActiveCallNudgeControllerTests: XCTestCase {
    private let origin = Date(timeIntervalSince1970: 1_790_000_000)
    private let zoom = ActiveCallSignal(
        bundleID: "us.zoom.xos",
        appName: "Zoom",
        isUsingMicrophone: true,
        isPlayingAudio: true,
        isNativeCallApp: true)

    private func at(_ seconds: TimeInterval) -> Date { origin.addingTimeInterval(seconds) }

    private func confirmedNudge(_ controller: ActiveCallNudgeController) {
        XCTAssertNil(controller.poll(enabled: true, isRecording: false, canOffer: true, at: at(0)))
        XCTAssertNotNil(controller.poll(enabled: true, isRecording: false, canOffer: true, at: at(4)))
    }

    func testRecordedCallStaysSilentAfterALongRecordingStops() async {
        let controller = ActiveCallNudgeController(signalSource: { [zoom] in [zoom] })
        confirmedNudge(controller)
        controller.accept(at: at(5))

        for second in stride(from: 8.0, through: 120, by: 3) {
            XCTAssertNil(controller.poll(enabled: true, isRecording: true, canOffer: true, at: at(second)))
        }
        XCTAssertNil(controller.poll(enabled: true, isRecording: false, canOffer: true, at: at(123)))
        XCTAssertNil(
            controller.poll(enabled: true, isRecording: false, canOffer: true, at: at(129)),
            "the call that was just recorded must not nudge again when recording stops")
    }

    func testIgnoredBannerDoesNotReappearAfterAutoDismiss() async {
        let controller = ActiveCallNudgeController(signalSource: { [zoom] in [zoom] })
        confirmedNudge(controller)
        controller.dismiss(at: at(124))

        XCTAssertNil(controller.poll(enabled: true, isRecording: false, canOffer: true, at: at(127)))
    }

    func testReenablingRequiresAFreshConfirmationWindow() async {
        let controller = ActiveCallNudgeController(signalSource: { [zoom] in [zoom] })
        XCTAssertNil(controller.poll(enabled: true, isRecording: false, canOffer: true, at: at(0)))
        XCTAssertNil(controller.poll(enabled: false, isRecording: false, canOffer: true, at: at(2)))

        XCTAssertNil(controller.poll(enabled: true, isRecording: false, canOffer: true, at: at(60)))
        XCTAssertNotNil(controller.poll(enabled: true, isRecording: false, canOffer: true, at: at(64)))
    }
    func testCancelledAutoDismissOfAHiddenBannerDoesNotSilenceTheCall() async {
        let controller = ActiveCallNudgeController(
            signalSource: { [zoom] in [zoom] },
            autoDismissDelay: { try await Task.sleep(for: .seconds(3600)) })
        confirmedNudge(controller)
        // The banner is hidden (calendar banner up, or Record cannot start):
        // its panel is gone and the timer is cancelled.
        let timer = controller.armAutoDismiss(for: NSObject())
        timer.cancel()
        await timer.value

        XCTAssertNotNil(
            controller.poll(enabled: true, isRecording: false, canOffer: true, at: at(7)),
            "hiding the banner must not dismiss the call")
    }

    func testNudgeStaysHiddenWhileRecordCannotStartAndReturnsAfterward() async {
        let controller = ActiveCallNudgeController(signalSource: { [zoom] in [zoom] })
        XCTAssertNil(controller.poll(enabled: true, isRecording: false, canOffer: false, at: at(0)))
        XCTAssertNil(controller.poll(enabled: true, isRecording: false, canOffer: false, at: at(4)))
        XCTAssertNil(controller.poll(enabled: true, isRecording: false, canOffer: false, at: at(60)))

        XCTAssertEqual(
            controller.poll(enabled: true, isRecording: false, canOffer: true, at: at(63))?.bundleID,
            "us.zoom.xos")
    }
}

@MainActor
final class RecordingTappedAppsModelTests: XCTestCase {
    private final class StubStartRecordingSession: StartRecordingSession, @unchecked Sendable {
        private let handlerLock = OSAllocatedUnfairLock<(@Sendable ([String]) -> Void)?>(initialState: nil)

        func stop() async -> StopRecordingCapture {
            StopRecordingCapture(publishedFiles: [:])
        }

        func voiceprint() async -> Voiceprint? { nil }
        func cancelVoiceprintRead() async {}
        func setMicrophoneMuted(_ value: Bool) {}
        func setMicrophoneNameHandler(_ handler: @escaping @Sendable (String?) -> Void) {}

        func setTappedMeetingAppsHandler(_ handler: @escaping @Sendable ([String]) -> Void) {
            handlerLock.withLock { $0 = handler }
        }

        func emit(_ names: [String]) {
            handlerLock.withLock { $0 }?(names)
        }
    }

    private func drainMainQueue() async {
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async {
                continuation.resume()
            }
        }
    }

    func testUpdatesLiveFromSessionAndFencesClearStopAndNewApply() async {
        let model = RecordingTappedAppsModel()
        let firstSession = StubStartRecordingSession()

        model.apply(["Google Chrome"], session: firstSession)
        XCTAssertEqual(model.apps, ["Google Chrome"])

        firstSession.emit(["Google Chrome", "Zoom"])
        await drainMainQueue()
        XCTAssertEqual(model.apps, ["Google Chrome", "Zoom"])

        // Clear (switch-to-global) drops apps and ignores late callbacks from firstSession.
        model.clear()
        XCTAssertEqual(model.apps, [])
        firstSession.emit(["Google Chrome", "Zoom", "Dia"])
        await drainMainQueue()
        XCTAssertEqual(model.apps, [])

        // New recording apply replaces generation; old session callbacks stay fenced.
        let secondSession = StubStartRecordingSession()
        model.apply(["Safari"], session: secondSession)
        firstSession.emit(["Stale"])
        secondSession.emit(["Safari", "Comet"])
        await drainMainQueue()
        XCTAssertEqual(model.apps, ["Safari", "Comet"])

        // stopFollowing (recording stop) preserves final list and ignores subsequent callbacks.
        model.stopFollowing()
        secondSession.emit(["Safari", "Comet", "Opera"])
        await drainMainQueue()
        XCTAssertEqual(model.apps, ["Safari", "Comet"])
    }
}
