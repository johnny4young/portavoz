import XCTest

/// Naming a voice from the Voices table and playing its turns from the strip.
final class MeetingSpeakerNamingUITests: PortavozUITestCase {
    @MainActor
    func testClickingAVoiceNamesItFromKnownNamesAndCatchesATypo() throws {
        let app = try launchOnSeededMeeting("-seed-unnamed-speaker", "-seed-known-speaker-names")
        defer { finishUITestApplication(app) }

        let speaker = app.control(withIdentifier: "cast-speaker-S1")
        XCTAssertTrue(speaker.waitForHittable(timeout: 10))
        speaker.click()
        let field = app.textFields["speaker-name-field"]
        XCTAssertTrue(field.waitForExistenceFast(timeout: 5), "clicking a voice opens its name sheet")
        let known = app.control(withIdentifier: "speaker-name-candidate-0")
        XCTAssertTrue(known.waitForExistenceFast(timeout: 5), "names from earlier meetings are offered")
        XCTAssertTrue(waitForUITestCondition(timeout: 5) { renderedText(of: known).contains("Alejandro Gonzalez") })
        attachScreenshot(of: app, named: "pr-speaker-rename-known-names")

        let listen = app.buttons["speaker-rename-listen"]
        XCTAssertTrue(listen.waitForHittable(timeout: 5), "a meeting with audio can play the voice from the sheet")
        listen.click()
        let play = app.control(withIdentifier: "player-play-pause")
        XCTAssertTrue(waitForUITestCondition(timeout: 10) { play.label == "Pause" }, "Listen plays their next turn")
        app.buttons["speaker-rename-cancel"].click()
        XCTAssertTrue(field.waitForDisappearance(timeout: 5), "Cancel closes the sheet without naming the voice")
        XCTAssertFalse(speaker.label.contains("Alejandro"))
        speaker.click()
        XCTAssertTrue(field.waitForExistenceFast(timeout: 5))
        XCTAssertTrue(known.waitForExistenceFast(timeout: 5))

        typeText("Alejandro Gonzales", in: app, modalAnchor: "speaker-rename-save")
        let didYouMean = app.control(withIdentifier: "speaker-name-did-you-mean")
        XCTAssertTrue(didYouMean.waitForExistenceFast(timeout: 5), "a typo of a known name offers the known spelling")
        attachScreenshot(of: app, named: "pr-speaker-rename-did-you-mean")
        didYouMean.click()

        XCTAssertTrue(field.waitForDisappearance(timeout: 5))
        XCTAssertTrue(waitForUITestCondition(timeout: 10) { speaker.label.contains("Alejandro Gonzalez") })
    }

    @MainActor
    func testVoiceStripPlaysTheTurnYouClick() throws {
        let app = try launchOnSeededMeeting()
        defer { finishUITestApplication(app) }

        let strip = app.control(withIdentifier: "voice-turns-S1")
        XCTAssertTrue(strip.waitForHittable(timeout: 10))
        strip.click()
        XCTAssertFalse(
            app.textFields["speaker-name-field"].waitForExistenceFast(timeout: 2),
            "the strip plays; only the name opens the name sheet")
        let play = app.control(withIdentifier: "player-play-pause")
        let currentTime = app.control(withIdentifier: "player-current-time")
        XCTAssertTrue(
            waitForUITestCondition(timeout: 10) {
                play.label == "Pause" || (currentTime.value as? String).map { $0 != "0:00" } == true
            },
            "clicking a turn starts playback there")
    }

    @MainActor
    func testCalendarLinkPickerLinksChangesUnlinksAndRefreshesCandidates() throws {
        let app = try launchOnSeededMeeting("-seed-unnamed-speaker", "-seed-calendar-link")
        defer { finishUITestApplication(app) }

        let link = app.control(withIdentifier: "detail-calendar-link")
        let event = { (index: Int) in app.control(withIdentifier: "detail-calendar-event-\(index)") }
        let suggestion = app.control(withIdentifier: "detail-name-suggestion-S1")
        XCTAssertTrue(link.waitForExistenceFast(timeout: 10))
        attachScreenshot(of: app, named: "pr-calendar-link-unlinked")
        let unlinkedLabel = renderedText(of: link)
        XCTAssertFalse(suggestion.exists, "overlapping events cannot say who joined")

        link.click()
        XCTAssertTrue(event(0).waitForExistenceFast(timeout: 5))
        XCTAssertTrue(
            waitForUITestCondition(timeout: 5) { event(1).exists && event(1).isHittable },
            "every nearby event fits without scrolling")
        XCTAssertFalse(app.control(withIdentifier: "detail-calendar-unlink").exists)
        attachScreenshot(of: app, named: "pr-calendar-link-picker")
        event(0).click()
        XCTAssertTrue(waitForUITestCondition(timeout: 10) {
            renderedText(of: link).contains("Design sync with Elena")
        })
        XCTAssertTrue(suggestion.waitForExistenceFast(timeout: 5), "the linked one-to-one names its guest")
        attachScreenshot(of: app, named: "pr-calendar-link-linked")

        // The name sheet lists the linked event's guest first.
        let speaker = app.control(withIdentifier: "cast-speaker-S1")
        XCTAssertTrue(speaker.waitForHittable(timeout: 5))
        speaker.click()
        let firstCandidate = app.control(withIdentifier: "speaker-name-candidate-0")
        XCTAssertTrue(firstCandidate.waitForExistenceFast(timeout: 5))
        XCTAssertTrue(renderedText(of: firstCandidate).contains("Elena Vargas"))
        app.buttons["speaker-rename-cancel"].click()
        XCTAssertTrue(app.textFields["speaker-name-field"].waitForDisappearance(timeout: 5))

        link.click()
        XCTAssertTrue(event(1).waitForExistenceFast(timeout: 5))
        event(1).click()
        XCTAssertTrue(waitForUITestCondition(timeout: 5) {
            renderedText(of: link).contains("Architecture review")
        })
        XCTAssertTrue(suggestion.waitForDisappearance(timeout: 5), "the old event's guest is no longer offered")

        link.click()
        let unlink = app.control(withIdentifier: "detail-calendar-unlink")
        XCTAssertTrue(unlink.waitForExistenceFast(timeout: 5))
        unlink.click()
        XCTAssertTrue(waitForUITestCondition(timeout: 5) { renderedText(of: link) == unlinkedLabel })
    }

    @MainActor
    private func launchOnSeededMeeting(_ arguments: String...) throws -> XCUIApplication {
        let app = try XCUIApplication.portavoz(seedDemo: true)
        app.launchArguments += arguments
        if let audio = ProcessInfo.processInfo.environment["PORTAVOZ_TEST_AUDIO_ROOT"] {
            app.launchEnvironment["PORTAVOZ_AUDIO_ROOT"] = audio
        }
        app.launchPortavoz()
        XCTAssertTrue(app.waitForSeededLibraryToSettle())
        let meeting = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH 'library-meeting-'"))
            .firstMatch
        XCTAssertTrue(app.prepareForInteraction())
        XCTAssertTrue(meeting.waitForStableFrame(timeout: 10))
        meeting.click()
        return app
    }
}
