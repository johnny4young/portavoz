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

    func testAnAppThatOpensAfterStartJoinsOnlyWhenItCanBeTheCall() {
        let start = Self.tapping("com.apple.Safari", named: "Safari")
        let cases: [(late: ActiveAudioProcess, calls: Set<String>, joins: String?)] = [
            (Self.process(70, "us.zoom.xos"), [], "Zoom"),
            (Self.process(70, "us.zoom.xos.helper", output: true), [], "Zoom"),
            (Self.process(70, "us.zoom.xos.helper"), [], nil),
            (Self.process(70, "com.vivaldi.Vivaldi.helper", input: true), [], nil),
            (Self.process(70, "com.vivaldi.Vivaldi.helper"), ["com.vivaldi.Vivaldi"], "Vivaldi"),
            (Self.process(70, "net.whatsapp.WhatsApp", output: true), [], nil),
            (Self.process(70, "net.whatsapp.WhatsApp"), ["net.whatsapp.WhatsApp"], "WhatsApp"),
            (Self.process(70, "com.spotify.client", input: true, output: true), [], nil)
        ]
        for (late, calls, joins) in cases {
            let updated = MeetingAppDetector.updated(
                start, with: [Self.process(61, "com.apple.Safari"), late], calls: calls)
            XCTAssertEqual(updated.processIDs, joins == nil ? [61] : [61, 70], "\(late)")
            XCTAssertEqual(updated.appNames, ["Safari"] + [joins].compactMap { $0 }, "\(late)")
        }
    }

    func testAChatAppJoinsOnlyAfterRecordingAndPlayingForTwoPolls() {
        let whatsApp = "net.whatsapp.WhatsApp"
        let call = [Self.process(70, whatsApp, input: true), Self.process(71, whatsApp + ".helper", output: true)]
        let voiceNote = [Self.process(70, whatsApp, input: true), Self.process(71, whatsApp + ".helper")]
        let sound = [Self.process(70, whatsApp, output: true)]
        // Each snapshot with its second, and whether WhatsApp has joined at the end.
        let cases: [(name: String, polls: [(Int, [ActiveAudioProcess])], joins: Bool)] = [
            ("call", [(0, call), (3, call)], true),
            ("voice note, then playback", [(0, voiceNote), (3, voiceNote), (6, sound), (9, sound)], false),
            ("one poll", [(0, call), (3, sound), (6, call)], false),
            ("two process-list changes", [(0, call), (0, call)], false)
        ]
        for (name, polls, joins) in cases {
            let live = MeetingAppDetector.LiveTapSelection(Self.tapping("us.zoom.xos", named: "Zoom"))
            let start = ContinuousClock.now
            for (second, processes) in polls {
                _ = live.update(with: processes, now: start + .seconds(second))
            }
            XCTAssertEqual(live.tappedBundleIDs.contains(whatsApp), joins, name)
        }
    }

    func testAJoinedAppStaysWithItsHelpersAndIsNamedOnce() {
        let start = Self.tapping("com.microsoft.teams", named: "Microsoft Teams (work)")
        let joined = MeetingAppDetector.updated(start, with: [
            Self.process(10, "com.microsoft.teams2"),
            Self.process(20, "us.zoom.xos"),
            Self.process(30, "ai.perplexity.comet.helper")
        ], calls: ["ai.perplexity.comet"])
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

        let snapshot = [Self.process(61, "com.apple.Safari"), Self.process(70, "us.zoom.xos")]
        XCTAssertEqual(live.update(with: snapshot), [61, 70])
        XCTAssertEqual(live.update(with: snapshot), [61, 70])

        XCTAssertEqual(reports.withLock { $0 }, [["Safari"], ["Safari", "Zoom"]])
        XCTAssertEqual(live.tappedBundleIDs, ["com.apple.Safari", "us.zoom.xos"])
    }

    func testGlobalCaptureKeepsAChatAppAdmittedBeforeItMuted() {
        let selection = MeetingAppDetector.tapSelection(
            running: [
                MeetingAppDetector.App(pid: 20, name: "WhatsApp", bundleID: "net.whatsapp.WhatsApp"),
                MeetingAppDetector.App(pid: 30, name: "Signal", bundleID: "org.whispersystems.signal-desktop")
            ],
            audioProcesses: [Self.process(21, "net.whatsapp.WhatsApp.helper", output: true)],
            admitted: ["net.whatsapp.WhatsApp"])
        XCTAssertEqual(selection.excludedProcessIDs, [30])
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
