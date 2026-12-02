import AudioCaptureKit
import Foundation
import PortavozCore
import XCTest

@testable import portavoz_app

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

    func testPreferencesDefaultEnabledAndHonorOptOut() {
        let suiteName = "ActiveCallNudgeTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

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
