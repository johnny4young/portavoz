import XCTest

/// Verifies opt-in learned vocabulary corrections from transcript edits and
/// their management under Settings › Audio › Vocabulary.
final class LearnedVocabularyUITests: PortavozUITestCase {
    @MainActor
    func testTranscriptCorrectionCanRememberLearnedVocabulary() throws {
        let app = try XCUIApplication.portavoz(seedDemo: true)
        app.launchArguments.append("-seed-misheard-term")
        // Volatile launch values: the learned rule never reaches the host's saved defaults.
        app.launchEnvironment["PORTAVOZ_UI_TEST_DEFAULTS"] =
            #"{"learnedVocabularyCorrections":"","customVocabulary":""}"#
        app.launchPortavoz()
        defer { finishUITestApplication(app) }
        XCTAssertTrue(app.waitForSeededLibraryToSettle())

        let meeting = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH 'library-meeting-'"))
            .firstMatch
        XCTAssertTrue(app.prepareForInteraction())
        XCTAssertTrue(meeting.waitForStableFrame(timeout: 10))
        meeting.click()
        XCTAssertTrue(app.revealMeetingDetailSection(.transcript))

        let correct = app.buttons[
            "transcript-correct-B5B00000-0000-4000-8000-000000000002"]
        XCTAssertTrue(correct.waitForExistenceFast(timeout: 10))
        let transcriptScroll = app.control(withIdentifier: "detail-page-scroll")
        XCTAssertTrue(correct.revealVertically(in: transcriptScroll, maxScrolls: 4))
        correct.click()

        let textEditor = app.textViews["transcript-correction-text"]
        XCTAssertTrue(textEditor.waitForExistenceFast(timeout: 5))
        textEditor.click()
        typeKey("a", modifierFlags: .command, in: app, modalAnchor: "transcript-correction-text")
        let correction = "El rollout de Portavoz queda para el viernes."
        typeText(correction, in: app, modalAnchor: "transcript-correction-text")
        XCTAssertTrue(textEditor.waitForValue(correction, timeout: 5))

        let rememberToggle = app.checkBoxes["transcript-correction-remember-vocab"]
        XCTAssertTrue(
            rememberToggle.waitForExistenceFast(timeout: 5),
            "a single-word transcript correction must offer opt-in vocabulary learning")
        XCTAssertEqual(rememberToggle.value as? Int, 0, "opt-in checkbox must start unchecked")
        rememberToggle.click()
        attachScreenshot(of: app, named: "pr-transcript-correction-remember-vocab")
        app.buttons["transcript-correction-save"].click()

        XCTAssertTrue(app.openSettingsWindow())
        XCTAssertTrue(
            app.openSettingsCategory(
                "settings-category-audio",
                revealing: "settings-learned-correction-porta voz"),
            "saved learned correction must appear under Settings > Audio > Vocabulary")
        let removeButton = app.buttons["settings-learned-correction-remove-porta voz"]
        XCTAssertTrue(removeButton.waitForExistenceFast(timeout: 5))
        removeButton.click()
        XCTAssertTrue(
            app.control(withIdentifier: "settings-learned-correction-porta voz")
                .waitForDisappearance(timeout: 5),
            "removing a learned correction must take effect immediately")
    }
}
