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

    @MainActor
    func testSettingsTypedGlossaryKindAndAliases() throws {
        let app = try XCUIApplication.portavoz(seedDemo: true)
        app.launchEnvironment["PORTAVOZ_UI_TEST_DEFAULTS"] =
            #"{"learnedVocabularyCorrections":"","customVocabulary":"Daniela","typedGlossaryEntries":""}"#
        app.launchPortavoz()
        defer { finishUITestApplication(app) }
        XCTAssertTrue(app.waitForSeededLibraryToSettle())

        XCTAssertTrue(app.openSettingsWindow())
        XCTAssertTrue(
            app.openSettingsCategory("settings-category-audio", revealing: "settings-vocabulary-field"))
        // A term from the old flat list has no kind until the user picks one.
        let legacyPicker = app.popUpButtons["settings-vocabulary-kind-Daniela"]
        XCTAssertTrue(legacyPicker.waitForExistenceFast(timeout: 5))
        XCTAssertNotEqual(legacyPicker.value as? String, "Term")
        legacyPicker.click()
        let termOption = app.menuItems["Term"]
        XCTAssertTrue(termOption.waitForExistenceFast(timeout: 5))
        termOption.click()
        XCTAssertTrue(waitForUITestCondition(timeout: 5) { legacyPicker.value as? String == "Term" })

        let field = app.textFields["settings-vocabulary-field"]
        XCTAssertTrue(field.waitForExistenceFast(timeout: 5))
        field.click()
        typeText("Cognosos, FastAPI", in: app)
        app.buttons["settings-vocabulary-add"].click()
        XCTAssertTrue(app.buttons["settings-vocabulary-remove-FastAPI"].waitForExistenceFast(timeout: 5))
        XCTAssertFalse(app.buttons["settings-vocabulary-remove-Cognosos, FastAPI"].exists)

        let kindPicker = app.popUpButtons["settings-vocabulary-kind-Cognosos"]
        XCTAssertTrue(kindPicker.waitForExistenceFast(timeout: 5))
        kindPicker.click()
        let organizationOption = app.menuItems["Organization"]
        XCTAssertTrue(organizationOption.waitForExistenceFast(timeout: 5))
        organizationOption.click()

        let editButton = app.buttons["settings-vocabulary-edit-Cognosos"]
        XCTAssertTrue(editButton.waitForExistenceFast(timeout: 5))
        editButton.click()
        let aliasesField = app.textFields["settings-vocabulary-aliases-field"]
        XCTAssertTrue(aliasesField.waitForExistenceFast(timeout: 5))
        aliasesField.click()
        typeText("Cognosos", in: app)
        app.buttons["settings-vocabulary-edit-save"].click()
        XCTAssertTrue(app.descendants(matching: .any)["settings-vocabulary-alias-error"].waitForExistenceFast(timeout: 5))
        aliasesField.click()
        typeKey("a", modifierFlags: .command, in: app)
        typeText("Cognos", in: app)
        app.buttons["settings-vocabulary-edit-save"].click()
        XCTAssertTrue(app.buttons["settings-vocabulary-remove-Cognosos"].waitForExistenceFast(timeout: 5))
        XCTAssertEqual(kindPicker.value as? String, "Organization")
        XCTAssertTrue(app.staticTexts["Cognos"].waitForExistenceFast(timeout: 5))
        attachScreenshot(of: app, named: "pr-settings-typed-glossary")
    }
}
