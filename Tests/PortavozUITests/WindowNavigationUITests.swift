import XCTest

/// Window-level navigation: back and forward from every section, and arrow
/// keys inside the button-built segmented controls.
final class WindowNavigationUITests: PortavozUITestCase {
    @MainActor
    func testBackAndForwardWalkEverySection() throws {
        let app = try launchSeededLibrary()
        defer { finishUITestApplication(app) }

        let today = app.staticTexts["home-title"]
        let insights = app.control(withIdentifier: "insights-title")
        let radar = app.control(withIdentifier: "commitment-radar-title")
        XCTAssertTrue(today.waitForExistenceFast(timeout: 10))
        typeKey("3", modifierFlags: .command, in: app)
        XCTAssertTrue(insights.waitForExistenceFast(timeout: 10))
        // A single step already enables Back, then Forward.
        typeKey("[", modifierFlags: .command, in: app)
        XCTAssertTrue(today.waitForExistenceFast(timeout: 10), "back after one navigation")
        typeKey("]", modifierFlags: .command, in: app)
        XCTAssertTrue(insights.waitForExistenceFast(timeout: 10), "forward after one step back")
        typeKey("4", modifierFlags: .command, in: app)
        XCTAssertTrue(radar.waitForExistenceFast(timeout: 10))

        let view = app.menuBars.menuBarItems["View"]
        view.click()
        let back = app.menuBars.menuItems["Back"]
        let forward = app.menuBars.menuItems["Forward"]
        XCTAssertTrue(back.waitForExistenceFast(timeout: 5), "the View menu offers Back")
        XCTAssertTrue(back.isEnabled)
        XCTAssertFalse(forward.isEnabled, "nothing lies ahead of the newest destination")
        attachScreenshot(of: app, named: "pr-window-navigation-menu")
        typeKey(.escape, modifierFlags: [], in: app)

        typeKey("[", modifierFlags: .command, in: app)
        XCTAssertTrue(insights.waitForExistenceFast(timeout: 10), "back leaves Radar for Insights")
        typeKey("[", modifierFlags: .command, in: app)
        XCTAssertTrue(today.waitForExistenceFast(timeout: 10), "back reaches Today")
        typeKey("]", modifierFlags: .command, in: app)
        XCTAssertTrue(insights.waitForExistenceFast(timeout: 10), "forward returns to Insights")
        typeKey("]", modifierFlags: .command, in: app)
        XCTAssertTrue(radar.waitForExistenceFast(timeout: 10), "forward returns to Radar")
    }

    @MainActor
    func testArrowKeysMoveTheSegmentedSelection() throws {
        // The runner turns on Keyboard Navigation, which AppKit reads only from the global domain.
        // The scope is not pinned by a launch argument: that would shadow every write.
        let app = try launchSeededLibrary()
        defer { finishUITestApplication(app) }

        typeKey("3", modifierFlags: .command, in: app)
        let week = app.control(withIdentifier: "insights-scope-week")
        let month = app.control(withIdentifier: "insights-scope-month")
        let year = app.control(withIdentifier: "insights-scope-year")
        XCTAssertTrue(week.waitForStableFrame(timeout: 10))
        week.click()
        XCTAssertTrue(waitForUITestCondition(timeout: 5) { week.isSelected })

        // A click does not move the keyboard, so Tab walks to the row. XCUITest cannot
        // read SwiftUI focus; the first Right that selects Month is the row holding it.
        var reachedMonth = false
        for _ in 0..<16 where !reachedMonth {
            typeKey(.tab, modifierFlags: [], in: app)
            typeKey(.rightArrow, modifierFlags: [], in: app)
            reachedMonth = waitForUITestCondition(timeout: 0.4) { month.isSelected }
        }
        XCTAssertTrue(reachedMonth, "right moves to the next segment")
        typeKey(.rightArrow, modifierFlags: [], in: app)
        XCTAssertTrue(waitForUITestCondition(timeout: 5) { year.isSelected })
        attachScreenshot(of: app, named: "pr-segmented-arrow-keys")
        typeKey(.rightArrow, modifierFlags: [], in: app)
        XCTAssertTrue(year.isSelected, "the last segment stays selected")
        typeKey(.leftArrow, modifierFlags: [], in: app)
        XCTAssertTrue(waitForUITestCondition(timeout: 5) { month.isSelected }, "left moves back")
    }

    private func launchSeededLibrary() throws -> XCUIApplication {
        let app = try XCUIApplication.portavoz(seedDemo: true)
        app.launchPortavoz()
        XCTAssertTrue(app.waitForSeededLibraryToSettle())
        XCTAssertTrue(app.prepareForInteraction())
        return app
    }
}
