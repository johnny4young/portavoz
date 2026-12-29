import XCTest

/// Reviewing a proposed Refine result before it replaces the transcript.
final class MeetingRefineReviewUITests: PortavozUITestCase {
    @MainActor
    func testReturnDoesNotApplyARefineDraftTheSheetWarnsAgainst() throws {
        let app = try XCUIApplication.portavoz(seedDemo: true)
        app.launchArguments.append("-seed-refine-draft")
        app.launchPortavoz()
        defer { finishUITestApplication(app) }
        XCTAssertTrue(app.waitForSeededLibraryToSettle())
        let meeting = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH 'library-meeting-'"))
            .firstMatch
        XCTAssertTrue(app.prepareForInteraction())
        XCTAssertTrue(meeting.waitForStableFrame(timeout: 10))
        meeting.click()

        let apply = app.control(withIdentifier: "refine-review-apply")
        XCTAssertTrue(apply.waitForHittable(timeout: 10))
        XCTAssertTrue(apply.isEnabled, "a doubtful draft stays applicable by an explicit click")
        attachScreenshot(of: app, named: "pr-refine-review-lossy")
        typeKey(.return, modifierFlags: [], in: app, modalAnchor: "refine-review-apply")

        XCTAssertFalse(
            apply.waitForDisappearance(timeout: 3),
            "Return must not replace the transcript with a probably failed pass")
    }
}
