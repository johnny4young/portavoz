import XCTest

/// A disposable launch where Ana's short replies were split into their own
/// voice; every voiceprint is a fixture, so no model or audio is touched.
final class MeetingVoiceMergeUITests: PortavozUITestCase {
    @MainActor
    func testASplitVoiceIsOfferedToMergeAndCanBeSeparatedAgain() throws {
        let app = try XCUIApplication.portavoz(seedDemo: true)
        app.launchArguments += ["-seed-voice-fragment"]
        app.launchPortavoz()
        defer { finishUITestApplication(app) }
        XCTAssertTrue(app.waitForSeededLibraryToSettle())
        let meeting = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH 'library-meeting-'"))
            .firstMatch
        XCTAssertTrue(app.prepareForInteraction())
        XCTAssertTrue(meeting.waitForStableFrame(timeout: 10))
        meeting.click()

        let fragment = app.control(withIdentifier: "cast-speaker-S2")
        let merge = app.control(withIdentifier: "detail-voice-merge-S2")
        XCTAssertTrue(merge.waitForExistenceFast(timeout: 20), "a voice matching Ana offers to merge")
        XCTAssertTrue(app.control(withIdentifier: "detail-voice-merge-dismiss-S2").exists)
        attachScreenshot(of: app, named: "pr-voice-merge-suggestion")
        merge.click()

        XCTAssertTrue(fragment.waitForDisappearance(timeout: 10), "merged lines leave the split voice's row")
        let ana = app.control(withIdentifier: "cast-speaker-S1")
        XCTAssertTrue(ana.waitForExistenceFast(timeout: 5))
        ana.rightClick()
        let separate = app.menuItems["cast-speaker-separate-S2"]
        XCTAssertTrue(separate.waitForExistenceFast(timeout: 5), "the voice it absorbed can be separated again")
        separate.click()

        // The restored voice may fold into "Others · n" when its share is small.
        let others = app.control(withIdentifier: "cast-others")
        if !fragment.waitForExistenceFast(timeout: 10), others.exists {
            others.click()
        }
        XCTAssertTrue(fragment.waitForExistenceFast(timeout: 10), "separating restores the original voice")
        XCTAssertFalse(merge.exists, "a merge the person already acted on is not offered again this visit")
    }

    @MainActor
    func testAnAutoMergedVoiceShowsSeparateChipAndRestoresIt() throws {
        let app = try XCUIApplication.portavoz(seedDemo: true)
        app.launchArguments += ["-seed-auto-merged-voice"]
        app.launchPortavoz()
        defer { finishUITestApplication(app) }
        XCTAssertTrue(app.waitForSeededLibraryToSettle())
        let meeting = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH 'library-meeting-'"))
            .firstMatch
        XCTAssertTrue(app.prepareForInteraction())
        XCTAssertTrue(meeting.waitForStableFrame(timeout: 10))
        meeting.click()

        let chip = app.control(withIdentifier: "detail-voice-auto-merge-separate-S1")
        XCTAssertTrue(chip.waitForExistenceFast(timeout: 20), "an auto-merged voice surfaces one-click Separate")
        XCTAssertFalse(
            app.control(withIdentifier: "detail-suggest-names").exists, "a folded voice has no name to suggest")
        attachScreenshot(of: app, named: "pr-auto-merged-voice-chip")

        let answers = app.buttons["detail-rail-tab-apuntador"]
        XCTAssertTrue(answers.waitForHittable(timeout: 5))
        answers.click()
        XCTAssertTrue(app.control(withIdentifier: "apuntador-card-6").waitForExistenceFast(timeout: 5))
        XCTAssertFalse(app.buttons["detail-apuntador-refresh"].exists, "the app's own merge outdates no answer")
        app.buttons["detail-rail-tab-people"].click()
        XCTAssertTrue(chip.waitForStableFrame(timeout: 5))
        chip.click()

        XCTAssertTrue(chip.waitForDisappearance(timeout: 10), "separating clears the auto-merged provenance chip")
        let fragment = app.control(withIdentifier: "cast-speaker-S2")
        let others = app.control(withIdentifier: "cast-others")
        if !fragment.waitForExistenceFast(timeout: 10), others.exists {
            others.click()
        }
        XCTAssertTrue(fragment.waitForExistenceFast(timeout: 10), "separating restores the folded voice")
    }
}
