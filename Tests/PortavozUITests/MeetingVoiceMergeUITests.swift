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

        // A short voice folds back into "Others · n" once restored.
        let others = app.control(withIdentifier: "cast-others")
        XCTAssertTrue(others.waitForExistenceFast(timeout: 10), "the restored voice is back in the cast")
        others.click()
        XCTAssertTrue(fragment.waitForExistenceFast(timeout: 10), "separating restores the original voice")
        XCTAssertFalse(merge.exists, "a merge the person already acted on is not offered again this visit")
    }
}
