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

    func testCatalogRecognizesChromiumBrowsersAndTheirHelpers() {
        let browsers = [
            "company.thebrowser.dia": "Dia", "com.vivaldi.Vivaldi": "Vivaldi",
            "com.operasoftware.Opera": "Opera", "ai.perplexity.comet": "Comet"
        ]
        for (bundleID, name) in browsers {
            XCTAssertEqual(MeetingAppDetector.kind(of: bundleID), .browser, bundleID)
            XCTAssertEqual(MeetingAppDetector.catalog[bundleID]?.name, name)
            XCTAssertEqual(MeetingAppDetector.canonicalBundleID(for: bundleID + ".helper"), bundleID)
        }
    }

    func testASilentNewlyRecognizedBrowserKeepsGlobalCaptureAtStart() {
        for bundleID in [
            "company.thebrowser.dia", "com.vivaldi.Vivaldi", "com.operasoftware.Opera", "ai.perplexity.comet"
        ] {
            let app = MeetingAppDetector.App(pid: 10, name: "Browser", bundleID: bundleID)
            let silent = MeetingAppDetector.tapSelection(running: [app], audioProcesses: [])
            XCTAssertEqual(silent.processIDs, [], "a per-app tap of \(bundleID) could not start")
            XCTAssertEqual(silent.excludedProcessIDs, [], bundleID)

            let registered = MeetingAppDetector.tapSelection(
                running: [app], audioProcesses: [Self.process(11, bundleID + ".helper")])
            XCTAssertEqual(registered.processIDs, [10, 11], bundleID)
        }
    }

    func testAnAppJoinsAfterStartOnlyWhenTwoPollsHearACall() {
        let zoom = "us.zoom.xos", chat = "net.whatsapp.WhatsApp", browser = "com.vivaldi.Vivaldi"
        typealias Poll = (second: Int, input: Bool, output: Bool)
        let cases: [(name: String, app: String, polls: [Poll], joins: Bool)] = [
            ("Zoom call", zoom, [(0, true, true), (3, true, true)], true),
            ("muted Zoom call", zoom, [(0, false, true), (3, false, true)], true),
            ("Zoom opened", zoom, [(0, false, false), (3, false, false)], false),
            ("Zoom notification", zoom, [(0, false, true), (3, false, false)], false),
            ("chat call", chat, [(0, true, true), (3, true, true)], true),
            ("voice note, then playback", chat, [(0, true, false), (3, true, false), (6, false, true)], false),
            ("chat call seen once", chat, [(0, true, true), (3, false, true), (6, true, true)], false),
            ("two process-list changes", chat, [(0, true, true), (0, true, true)], false),
            ("browser call", browser, [(0, true, true), (3, true, true)], true),
            ("browser video", browser, [(0, false, true), (3, false, true)], false),
            ("unrecognized app", "com.spotify.client", [(0, true, true), (3, true, true)], false)
        ]
        for (name, app, polls, joins) in cases {
            let live = MeetingAppDetector.LiveTapSelection(Self.tapping("com.apple.Safari", named: "Safari"))
            let start = ContinuousClock.now
            var processIDs: [pid_t] = []
            for poll in polls {
                processIDs = live.update(with: [
                    Self.process(61, "com.apple.Safari"),
                    // The microphone and the speaker can belong to different processes of one app.
                    Self.process(70, app, input: poll.input),
                    Self.process(71, app + ".helper", output: poll.output)
                ], now: start + .seconds(poll.second))
            }
            XCTAssertEqual(processIDs, joins ? [61, 70, 71] : [61], name)
        }
    }

    func testAJoinedAppStaysWithItsHelpersAndIsNamedOnce() {
        let start = Self.tapping("com.microsoft.teams", named: "Microsoft Teams (work)")
        let joined = MeetingAppDetector.updated(start, with: [
            Self.process(10, "com.microsoft.teams2"),
            Self.process(20, "us.zoom.xos"),
            Self.process(30, "ai.perplexity.comet.helper")
        ], calls: ["com.microsoft.teams2", "us.zoom.xos", "ai.perplexity.comet"])
        XCTAssertEqual(joined.appNames, ["Microsoft Teams (work)", "Comet", "Zoom"])

        let muted = MeetingAppDetector.updated(joined, with: [
            Self.process(31, "ai.perplexity.comet.helper.renderer", output: true)
        ], calls: [])
        XCTAssertEqual(muted.processIDs, [31])
        XCTAssertEqual(muted.tappedBundleIDs, joined.tappedBundleIDs)
        XCTAssertEqual(muted.appNames, joined.appNames)
    }

    func testLiveTapSelectionReportsTheAppsNowAndOnceForEachJoin() {
        let live = MeetingAppDetector.LiveTapSelection(Self.tapping("com.apple.Safari", named: "Safari"))
        let reports = OSAllocatedUnfairLock<[[String]]>(initialState: [])
        live.setHandler { names in reports.withLock { $0.append(names) } }

        let snapshot = [Self.process(61, "com.apple.Safari"), Self.process(70, "us.zoom.xos", output: true)]
        let start = ContinuousClock.now
        for second in [0, 3, 6] { _ = live.update(with: snapshot, now: start + .seconds(second)) }

        XCTAssertEqual(reports.withLock { $0 }, [["Safari"], ["Safari", "Zoom"]])
        XCTAssertEqual(live.tappedBundleIDs, ["com.apple.Safari", "us.zoom.xos"])
    }

    func testGlobalCaptureKeepsAnAdmittedChatAppOnlyWhileItsCallPlays() {
        let whatsApp = "net.whatsapp.WhatsApp"
        let apps = [
            MeetingAppDetector.App(pid: 20, name: "WhatsApp", bundleID: whatsApp),
            MeetingAppDetector.App(pid: 30, name: "Signal", bundleID: "org.whispersystems.signal-desktop")
        ]
        let mutedCall = MeetingAppDetector.tapSelection(
            running: apps, audioProcesses: [Self.process(21, whatsApp + ".helper", output: true)],
            admitted: [whatsApp])
        XCTAssertEqual(mutedCall.excludedProcessIDs, [30])

        let endedCall = MeetingAppDetector.tapSelection(
            running: apps, audioProcesses: [Self.process(21, whatsApp + ".helper")], admitted: [whatsApp])
        XCTAssertEqual(endedCall.excludedProcessIDs, [20, 21, 30])
    }

    private static func tapping(_ bundleID: String, named name: String) -> MeetingAppDetector.TapSelection {
        MeetingAppDetector.TapSelection(
            processIDs: [60], appNames: [name], excludedProcessIDs: [], tappedBundleIDs: [bundleID])
    }

    private static func process(
        _ pid: pid_t, _ bundleID: String, input: Bool = false, output: Bool = false
    ) -> ActiveAudioProcess {
        ActiveAudioProcess(pid: pid, bundleID: bundleID, isRunningInput: input, isRunningOutput: output)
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
    private actor StubSession: StartRecordingSession {
        private let handler = OSAllocatedUnfairLock<(@Sendable ([String]) -> Void)?>(initialState: nil)

        func stop() async -> StopRecordingCapture { StopRecordingCapture(publishedFiles: [:]) }
        func voiceprint() async -> Voiceprint? { nil }
        func cancelVoiceprintRead() async {}
        nonisolated func setMicrophoneMuted(_ value: Bool) {}
        nonisolated func setTappedMeetingAppsHandler(_ handler: @escaping @Sendable ([String]) -> Void) {
            self.handler.withLock { $0 = handler }
        }
        nonisolated func report(_ names: [String]) { handler.withLock { $0 }?(names) }
    }

    func testAJoinedAppIsShownUntilTheCaptureIsReplaced() async {
        let model = RecordingTappedAppsModel()
        let session = StubSession()
        model.apply(["Safari"], session: session)
        session.report(["Safari", "Zoom"])
        await drainMainQueue()
        XCTAssertEqual(model.apps, ["Safari", "Zoom"])

        // Switching to global capture, or the next recording, ignores a late report.
        model.apply([])
        session.report(["Safari", "Zoom", "Dia"])
        await drainMainQueue()
        XCTAssertEqual(model.apps, [])
    }

    private func drainMainQueue() async {
        await withCheckedContinuation { done in DispatchQueue.main.async { done.resume() } }
    }
}
