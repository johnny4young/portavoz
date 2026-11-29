import XCTest

/// Seeks from the docked player and the transcript row they land on.
final class MeetingPlaybackUITests: PortavozUITestCase {
    @MainActor
    func testPausedSeeksFromThePlayerRevealTheirRow() throws {
        let app = try XCUIApplication.portavoz(seedDemo: true)
        app.launchArguments.append("-seed-minimum-transcript-window")
        app.launchPortavoz()
        defer { finishUITestApplication(app) }
        XCTAssertTrue(app.waitForSeededLibraryToSettle())
        let meeting = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH 'library-meeting-'"))
            .firstMatch
        XCTAssertTrue(app.prepareForInteraction())
        XCTAssertTrue(meeting.waitForStableFrame(timeout: 10))
        meeting.click()

        let page = app.control(withIdentifier: "detail-page-scroll")
        let title = app.control(withIdentifier: "detail-title")
        let play = app.buttons["player-play-pause"]
        let currentTime = app.control(withIdentifier: "player-current-time")
        let strip = app.control(withIdentifier: "player-strip")
        let lastLine = app.transcriptLine("¿Cuándo es el rollout?")
        let line = app.transcriptLine("El rollout del modelo queda para el viernes.")
        XCTAssertTrue(play.waitForExistenceFast(timeout: 15))
        XCTAssertTrue(currentTime.waitForValue("0:00", timeout: 5))
        XCTAssertTrue(page.waitForStableFrame(timeout: 5))
        func inView(_ row: XCUIElement) -> Bool { row.exists && page.frame.contains(row.frame) }
        XCTAssertFalse(inView(line), "this journey needs the lines below the fold")
        XCTAssertFalse(inView(lastLine))

        // Listening once makes the position worth keeping, so reopening resumes it.
        play.click()
        play.click()
        XCTAssertTrue(waitForUITestCondition(timeout: 5) { play.label == "Play" })
        let skipForward = app.buttons["player-skip-forward"]
        XCTAssertTrue(skipForward.waitForHittable(timeout: 5))
        skipForward.click()
        XCTAssertTrue(
            waitForUITestCondition(timeout: 5) { inView(lastLine) },
            "skipping while paused brings the playhead's row into view")
        XCTAssertEqual(play.label, "Play", "revealing the row never starts playback")

        page.scroll(byDeltaX: 0, deltaY: 4000)  // back to the header
        XCTAssertTrue(waitForUITestCondition(timeout: 10) { !inView(line) && !inView(lastLine) })
        XCTAssertTrue(strip.waitForHittable(timeout: 5))
        strip.coordinate(withNormalizedOffset: CGVector(dx: 0.7, dy: 0.5)).click()
        XCTAssertTrue(
            waitForUITestCondition(timeout: 5) { inView(line) },
            "a paused click on the strip brings its row into view")
        XCTAssertEqual(play.label, "Play")
        let stoppedAt = try XCTUnwrap(currentTime.value as? String)
        attachScreenshot(of: app, named: "pr-meeting-paused-seek-reveals-row")

        let insights = app.control(withIdentifier: "library-insights-button")
        XCTAssertTrue(insights.waitForStableFrame(timeout: 5))
        insights.click()
        XCTAssertTrue(meeting.waitForStableFrame(timeout: 10))
        meeting.click()
        XCTAssertTrue(play.waitForExistenceFast(timeout: 15))
        XCTAssertTrue(
            currentTime.waitForValue(stoppedAt, timeout: 10),
            "reopening resumes where listening stopped")
        XCTAssertTrue(title.waitForStableFrame(timeout: 5))
        XCTAssertTrue(page.frame.contains(title.frame), "reopening at the resume point keeps the header in view")
    }
}
