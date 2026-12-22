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

        let linkButton = app.control(withIdentifier: "detail-calendar-link")
        XCTAssertTrue(linkButton.waitForExistenceFast(timeout: 10), "unlinked meeting offers Link event")
        attachScreenshot(of: app, named: "pr-calendar-link-unlinked")

        linkButton.click()
        let firstEvent = app.control(withIdentifier: "detail-calendar-event-0")
        XCTAssertTrue(firstEvent.waitForExistenceFast(timeout: 5), "picker lists nearby events")
        XCTAssertTrue(app.control(withIdentifier: "detail-calendar-event-1").exists)
        firstEvent.click()

        let linkedMenu = app.control(withIdentifier: "detail-calendar-menu")
        XCTAssertTrue(linkedMenu.waitForExistenceFast(timeout: 10), "linking replaces Link event with event pill")
        XCTAssertTrue(waitForUITestCondition(timeout: 5) {
            renderedText(of: linkedMenu).contains("Design sync with Elena")
        })
        attachScreenshot(of: app, named: "pr-calendar-link-linked")

        // Opening the speaker rename sheet prioritizes the linked event's attendee first.
        let speaker = app.control(withIdentifier: "cast-speaker-S1")
        XCTAssertTrue(speaker.waitForHittable(timeout: 5))
        speaker.click()
        let firstCandidate = app.control(withIdentifier: "speaker-name-candidate-0")
        XCTAssertTrue(firstCandidate.waitForExistenceFast(timeout: 5))
        XCTAssertTrue(waitForUITestCondition(timeout: 5) {
            renderedText(of: firstCandidate).contains("Elena Vargas")
        })
        app.buttons["speaker-rename-cancel"].click()
        XCTAssertTrue(app.textFields["speaker-name-field"].waitForDisappearance(timeout: 5))

        // Change linked event to the second nearby event.
        linkedMenu.click()
        let secondEvent = app.control(withIdentifier: "detail-calendar-event-1")
        XCTAssertTrue(secondEvent.waitForExistenceFast(timeout: 5))
        secondEvent.click()
        XCTAssertTrue(waitForUITestCondition(timeout: 5) {
            renderedText(of: linkedMenu).contains("Architecture review")
        })

        // Unlink restores the Link event button.
        linkedMenu.click()
        let unlink = app.control(withIdentifier: "detail-calendar-unlink")
        XCTAssertTrue(unlink.waitForExistenceFast(timeout: 5))
        unlink.click()
        XCTAssertTrue(linkButton.waitForExistenceFast(timeout: 10), "unlinking restores Link event")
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
