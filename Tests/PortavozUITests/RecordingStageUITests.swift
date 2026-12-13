import AppKit
import XCTest

/// The live recording stage: the clock beside the meeting, Stop, the live
/// Voices table led by whoever is speaking now, the strip and the assist panel.
final class RecordingStageUITests: PortavozUITestCase {
    @MainActor
    func testLiveVoicesLeadWithTheCurrentSpeakerAndFoldTheRest() throws {
        let app = try launchStage(["-seed-wide-window", "-seed-dark-appearance"])
        defer { finishUITestApplication(app) }

        let clock = app.control(withIdentifier: "recording-elapsed-time")
        XCTAssertTrue(clock.waitForExistenceFast(timeout: 10))
        XCTAssertTrue(renderedText(of: clock).hasPrefix("12:"), "the clock reads the call's elapsed time: \(renderedText(of: clock))")
        XCTAssertLessThan(clock.frame.height, 64, "the compact editorial header keeps the clock slim")
        XCTAssertTrue(app.buttons["recording-assist-tab-summary"].exists, "the Summary tab is first-class")
        XCTAssertTrue(app.buttons["recording-marker-decision"].exists, "quick Decision marker is visible")
        XCTAssertTrue(app.buttons["recording-marker-action"].exists, "quick Action marker is visible")
        XCTAssertTrue(app.buttons["recording-marker-question"].exists, "quick Question marker is visible")
        let enableCTA = app.buttons["recording-apuntador-enable-cta"]
        XCTAssertTrue(enableCTA.exists, "turning on Apuntador is a one-click CTA in its empty state")
        let returnToRecording = app.buttons["library-return-to-recording"]
        XCTAssertTrue(returnToRecording.label.contains("12:"), "the sidebar shows the elapsed time: \(returnToRecording.label)")
        // A 1024 pt display has room for the shared row, and so three rows, only without the sidebar.
        app.setSidebar(visible: false)

        let you = waitForYourOpenTurn(in: app)
        let latest = app.control(withIdentifier: "recording-voice-S1")
        let earlier = app.control(withIdentifier: "recording-voice-S2")
        XCTAssertTrue(latest.waitForExistenceFast(timeout: 5) && earlier.exists)
        XCTAssertLessThan(you.frame.minY, latest.frame.minY)
        XCTAssertLessThan(latest.frame.minY, earlier.frame.minY, "the most recent voice comes first")
        XCTAssertTrue(latest.label.hasPrefix("S1, ") && latest.label.contains("s ago"), latest.label)

        let detail = app.control(withIdentifier: "recording-stage-detail")
        XCTAssertTrue(renderedText(of: detail).contains("12 voices so far"), renderedText(of: detail))
        let others = app.buttons["recording-voices-others"]
        XCTAssertTrue(others.exists)
        // A short display folds more rows; every voice is still a row or in the fold.
        let shown = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH 'recording-voice-'"))
            .count
        XCTAssertEqual(others.label, "Others · \(12 - shown)")
        XCTAssertFalse(app.control(withIdentifier: "recording-voice-S6").exists)
        attachScreenshot(of: app, named: "pr-recording-stage")
        others.click()
        XCTAssertTrue(app.control(withIdentifier: "recording-voice-S6").waitForExistenceFast(timeout: 3))
        others.click()
        XCTAssertTrue(app.control(withIdentifier: "recording-voice-S6").waitForDisappearance(timeout: 3))
        XCTAssertTrue(app.control(withIdentifier: "recording-talk-balance").exists)
        XCTAssertTrue(app.control(withIdentifier: "recording-mute-mic").exists)
        // The footer names the input, call-safe capture and what auto-detect heard.
        let input = app.control(withIdentifier: "recording-footer-input")
        let callSafe = app.control(withIdentifier: "recording-footer-call-safe")
        let language = app.control(withIdentifier: "recording-footer-language")
        XCTAssertEqual(renderedText(of: input), "MacBook Pro Microphone")
        XCTAssertEqual(renderedText(of: callSafe), "call-safe capture on")
        XCTAssertTrue(
            waitForUITestCondition(timeout: 5) { renderedText(of: language) == "English, auto" },
            renderedText(of: language))
        XCTAssertLessThan(input.frame.maxX, callSafe.frame.minX)
        XCTAssertLessThan(callSafe.frame.maxX, language.frame.minX)
    }

    @MainActor
    func testTheStripMarksNowAndYourNoteWithThePanelBesideTheVoices() throws {
        let app = try launchStage(["-seed-narrow-window", "-seed-dark-appearance"])
        defer { finishUITestApplication(app) }

        // Start a note stacked, then cross to the shared row: the field keeps its focus and text.
        let field = app.control(withIdentifier: "recording-note-field")
        XCTAssertTrue(field.waitForHittable(timeout: 10))
        XCTAssertGreaterThanOrEqual(
            app.control(withIdentifier: "recording-assist-panel").frame.minY,
            app.control(withIdentifier: "recording-live-transcript").frame.maxY,
            "the narrowest window stacks the panel under the captions")
        field.click()
        typeText("Ask about ", in: app)
        // Without the sidebar the narrowest window has room for the shared row.
        app.setSidebar(visible: false)
        let you = app.control(withIdentifier: "recording-voice-you")
        XCTAssertTrue(you.waitForExistenceFast(timeout: 10))
        let panel = app.control(withIdentifier: "recording-assist-panel")
        XCTAssertTrue(panel.exists)
        XCTAssertGreaterThan(panel.frame.minX, you.frame.maxX, "the assist panel sits beside the voices")
        XCTAssertFalse(
            app.control(withIdentifier: "recording-assist-divider").exists, "nothing to split beside the voices")
        let apuntador = app.buttons["recording-assist-tab-companion"]
        XCTAssertTrue(apuntador.isSelected, "Apuntador opens first")
        // At its narrowest the panel still holds its tabs and the Apuntador chip.
        XCTAssertGreaterThanOrEqual(apuntador.frame.minX, panel.frame.minX)
        XCTAssertLessThanOrEqual(
            app.control(withIdentifier: "recording-apuntador-state").frame.maxX, panel.frame.maxX)

        let strip = app.control(withIdentifier: "recording-strip")
        let now = app.control(withIdentifier: "recording-strip-now")
        XCTAssertTrue(strip.exists && now.exists)
        XCTAssertGreaterThan(strip.frame.minY, panel.frame.minY)
        let transcript = app.control(withIdentifier: "recording-live-transcript")
        XCTAssertGreaterThanOrEqual(transcript.frame.minY, strip.frame.maxY, "the captions run under the strip")

        typeText("the dashboards", in: app)
        XCTAssertEqual(
            field.value as? String, "Ask about the dashboards",
            "resizing past the threshold moves the panel instead of rebuilding it")
        typeKey(.return, modifierFlags: [], in: app)
        let tick = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH 'recording-strip-tick-'"))
            .firstMatch
        XCTAssertTrue(tick.waitForExistenceFast(timeout: 5), "a note lands on the strip")
        XCTAssertNotNil(
            tick.label.range(of: #"^your note · 1\d:\d\d$"#, options: .regularExpression),
            "the note lands at the call's clock, past twelve minutes: \(tick.label)")
        XCTAssertLessThanOrEqual(tick.frame.maxX, now.frame.minX, "the label flips left of the now edge")
        XCTAssertTrue(app.buttons["recording-assist-tab-notes"].label.hasPrefix("Notes · 1"))
        attachScreenshot(of: app, named: "pr-recording-stage-strip")
    }

    @MainActor
    func testTheStageKeepsStopAndTheTitleApartAtTheMinimumWidth() throws {
        let app = try launchStage(["-seed-narrow-window", "-seed-dark-appearance"])
        defer { finishUITestApplication(app) }

        XCTAssertTrue(app.control(withIdentifier: "recording-voice-you").waitForExistenceFast(timeout: 10))
        let stop = app.buttons["recording-stop"]
        let title = app.control(withIdentifier: "recording-stage-title")
        let clock = app.control(withIdentifier: "recording-elapsed-time")
        XCTAssertTrue(stop.isHittable)
        XCTAssertFalse(title.frame.intersects(stop.frame), "the title must not run under Stop")
        XCTAssertFalse(clock.frame.intersects(title.frame))
        XCTAssertGreaterThan(clock.frame.width, clock.frame.height, "the clock stays on one line")
        XCTAssertTrue(app.buttons["recording-catch-up"].isHittable)
        let transcript = app.control(withIdentifier: "recording-live-transcript")
        let panel = app.control(withIdentifier: "recording-assist-panel")
        XCTAssertTrue(app.control(withIdentifier: "recording-strip").exists)
        XCTAssertGreaterThanOrEqual(
            panel.frame.minY, transcript.frame.maxY, "narrow, the panel goes under the captions")
        let talkBalance = app.control(withIdentifier: "recording-talk-balance")
        XCTAssertLessThanOrEqual(
            panel.frame.maxY, talkBalance.frame.minY, "a short window keeps the panel above the footer")
        // Narrow, call-safe capture gives way first; what stays never runs into the talk balance.
        XCTAssertFalse(app.control(withIdentifier: "recording-footer-call-safe").exists)
        let input = app.control(withIdentifier: "recording-footer-input")
        XCTAssertTrue(input.exists)
        XCTAssertGreaterThan(input.frame.minX, talkBalance.frame.maxX)
        XCTAssertEqual(renderedText(of: input), "MacBook Pro Microphone", "the name is never truncated")
        attachScreenshot(of: app, named: "pr-recording-stage-min")
    }

    @MainActor
    func testTheStageReadsInLightAtTheStandardWidth() throws {
        let app = try launchStage(["-AppleInterfaceStyle", "Light"])
        defer { finishUITestApplication(app) }

        XCTAssertTrue(app.control(withIdentifier: "recording-voice-you").waitForExistenceFast(timeout: 10))
        XCTAssertTrue(app.buttons["recording-stop"].isHittable)
        attachScreenshot(of: app, named: "pr-recording-stage-mid")
    }

    @MainActor
    func testTheFloatingPanelNamesWhoIsSpeakingBesideItsStrip() throws {
        let app = try launchStage(["-seed-dark-appearance"])
        defer { finishUITestApplication(app) }

        // Stacked on a short window the table shows only who leads, so you appear once your turn opens.
        _ = waitForYourOpenTurn(in: app)
        attachScreenshot(of: app, named: "pr-recording-stage-stacked")
        app.recordingMoreItem("recording-hud").click()
        let hud = app.control(withIdentifier: "recording-hud-panel")
        XCTAssertTrue(hud.waitForExistenceFast(timeout: 5))
        let speaker = app.control(withIdentifier: "recording-hud-speaker")
        XCTAssertTrue(speaker.waitForExistenceFast(timeout: 5))
        attachElementScreenshot(of: hud, named: "pr-recording-hud")
        XCTAssertTrue(speaker.label.hasPrefix("You speaking"), speaker.label)
        XCTAssertTrue(app.control(withIdentifier: "recording-hud-strip").exists)
        XCTAssertTrue(app.buttons["recording-hud-stop"].exists)
        XCTAssertTrue(app.buttons["recording-hud-expand"].exists)

        // The clock and speaker row drags the panel; its buttons keep their clicks.
        let handle = app.control(withIdentifier: "recording-hud-drag-handle")
        XCTAssertTrue(handle.exists, "the clock row is the panel's drag handle")
        let parked = hud.frame
        let grip = handle.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.5))
        grip.click(forDuration: 0.2, thenDragTo: grip.withOffset(CGVector(dx: -160, dy: 120)))
        XCTAssertTrue(
            waitForUITestCondition(timeout: 5) { abs(hud.frame.minX - parked.minX) > 80 },
            "dragging the clock row must move the panel: \(parked) -> \(hud.frame)")
        let moved = hud.frame

        let note = app.buttons["recording-hud-note"]
        XCTAssertTrue(note.exists)
        note.click()
        let field = hud.descendants(matching: .any)["recording-note-field"]
        XCTAssertTrue(field.waitForExistenceFast(timeout: 3), "the pencil opens the note field in the panel")
        attachElementScreenshot(of: hud, named: "pr-recording-hud-note")
        app.buttons["recording-hud-expand"].click()
        XCTAssertTrue(hud.waitForDisappearance(timeout: 5))

        // Reopened, the panel comes back where it was left, not top-right.
        app.recordingMoreItem("recording-hud").click()
        XCTAssertTrue(hud.waitForExistenceFast(timeout: 5))
        XCTAssertEqual(hud.frame.minX, moved.minX, accuracy: 2, "the panel remembers its spot")
        XCTAssertEqual(hud.frame.minY, moved.minY, accuracy: 2, "the panel remembers its spot")
        app.buttons["recording-hud-expand"].click()
        XCTAssertTrue(hud.waitForDisappearance(timeout: 5))
    }

    @MainActor
    func testCopyTimelineSoFarCopiesMarkersAndTurnsWithoutInterruptingCapture() throws {
        let app = try launchStage(["-seed-dark-appearance"])
        defer { finishUITestApplication(app) }

        _ = waitForYourOpenTurn(in: app)

        let field = app.control(withIdentifier: "recording-note-field")
        XCTAssertTrue(field.waitForHittable(timeout: 8))
        app.buttons["recording-marker-decision"].click()
        field.click()
        typeText("Ship live timeline copy", in: app)
        typeKey(.return, modifierFlags: [], in: app)
        XCTAssertTrue(
            waitForUITestCondition(timeout: 5) {
                app.buttons["recording-assist-tab-notes"].label.hasPrefix("Notes · 1")
            },
            "the anchored decision marker must commit before copying the timeline")

        NSPasteboard.general.clearContents()
        let copyButton = app.recordingMoreItem("recording-copy-timeline-so-far")
        XCTAssertTrue(copyButton.waitForHittable(timeout: 5))
        copyButton.click()

        XCTAssertTrue(
            waitForUITestCondition(timeout: 5) { copyButton.label == "Timeline copied" },
            "copying the live timeline must show brief confirmation: \(copyButton.label)")
        attachScreenshot(of: app, named: "pr-recording-copy-timeline")

        let copied = NSPasteboard.general.string(forType: .string) ?? ""
        XCTAssertTrue(
            copied.contains("[Decision] Ship live timeline copy"),
            "copied timeline must include anchored markers: \(copied)")
        XCTAssertNotNil(
            copied.range(of: #"- \d{2}:\d{2} · "#, options: .regularExpression),
            "copied timeline must include HH:mm wall-clock timestamps: \(copied)")
        XCTAssertTrue(app.buttons["recording-stop"].exists, "capture must stay active after copying")

        // Verify the floating mini panel also exposes the compact live timeline copy action.
        app.recordingMoreItem("recording-hud").click()
        let hud = app.control(withIdentifier: "recording-hud-panel")
        XCTAssertTrue(hud.waitForExistenceFast(timeout: 5))
        NSPasteboard.general.clearContents()
        let hudCopy = app.buttons["recording-hud-copy-timeline"]
        XCTAssertTrue(hudCopy.waitForHittable(timeout: 5))
        hudCopy.click()
        XCTAssertTrue(
            waitForUITestCondition(timeout: 5) {
                (NSPasteboard.general.string(forType: .string) ?? "").contains("[Decision] Ship live timeline copy")
            },
            "the floating mini panel must also copy the live timeline")
        app.buttons["recording-hud-expand"].click()
        XCTAssertTrue(hud.waitForDisappearance(timeout: 5))
        XCTAssertTrue(app.buttons["recording-stop"].isHittable, "capture must remain stoppable after HUD copy")
    }

    /// The scripted call ends on your open turn; a slow host streams its rows for several seconds.
    @MainActor
    private func waitForYourOpenTurn(in app: XCUIApplication) -> XCUIElement {
        // One query for identifier and label: a row the lead-only table replaces is never read alone.
        let speaking = app.descendants(matching: .any).matching(NSPredicate(
            format: "identifier == 'recording-voice-you' AND label BEGINSWITH 'You, speaking now'")).firstMatch
        XCTAssertTrue(speaking.waitForExistenceFast(timeout: 30), "you lead while your turn is open")
        return app.control(withIdentifier: "recording-voice-you")
    }

    @MainActor
    private func launchStage(_ arguments: [String]) throws -> XCUIApplication {
        let app = try XCUIApplication.portavoz(seedDemo: true, simulateNoAppleIntelligence: true)
        app.launchArguments += ["-simulate-live-voices"] + arguments
        // Pin language and Apuntador state so prior tests' persistent defaults do not leak in.
        app.launchEnvironment["PORTAVOZ_UI_TEST_DEFAULTS"] =
            #"{"transcriptionLanguage":"auto","companionEnabled":false}"#
        app.launchPortavoz()
        XCTAssertTrue(app.waitForSeededLibraryToSettle())
        app.buttons["library-new-recording-button"].click()
        XCTAssertTrue(app.buttons["recording-stop"].waitForExistenceFast(timeout: 10))
        return app
    }
}
