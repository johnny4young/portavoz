import XCTest

/// A disposable meeting whose summary overflows the Executive Brief.
final class MeetingExecutiveBriefUITests: PortavozUITestCase {
    @MainActor
    func testEveryMoreButtonOpensWhatTheBriefLeftOut() throws {
        let app = try XCUIApplication.portavoz(seedDemo: true)
        app.launchArguments += ["-seed-long-summary"]
        app.launchPortavoz()
        defer { finishUITestApplication(app) }
        XCTAssertTrue(app.waitForSeededLibraryToSettle())
        let meeting = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH 'library-meeting-'"))
            .firstMatch
        XCTAssertTrue(app.prepareForInteraction())
        XCTAssertTrue(meeting.waitForStableFrame(timeout: 10))
        meeting.click()

        let hiddenRisk = text(containing: "The support team has not been told", in: app)
        let moreRisks = app.buttons["summary-brief-section-2-more"]
        XCTAssertTrue(moreRisks.waitForExistenceFast(timeout: 10))
        XCTAssertEqual(moreRisks.label, "+2 more")
        XCTAssertFalse(hiddenRisk.exists, "the brief stops at three bullets")
        click(moreRisks, in: app)
        XCTAssertTrue(hiddenRisk.waitForExistenceFast(timeout: 5))
        returnToBrief(in: app)

        let hiddenMetric = text(containing: "The latency target is two seconds", in: app)
        let moreSections = app.buttons["summary-brief-more-sections"]
        XCTAssertTrue(moreSections.waitForExistenceFast(timeout: 5))
        XCTAssertEqual(moreSections.label, "+2 more sections")
        XCTAssertFalse(hiddenMetric.exists, "the brief stops at three sections")
        click(moreSections, in: app)
        XCTAssertTrue(hiddenMetric.waitForExistenceFast(timeout: 5), "it opens the first section left out")
        XCTAssertTrue(app.buttons["summary-tab-5"].exists, "the last section keeps its own tab")
        returnToBrief(in: app)

        let ids = ["B5E00000-0000-4000-8000-000000000001"]
            + (1...5).map { "B5A00000-0000-4000-8000-00000000010\($0)" }
        let moreTodos = app.buttons["summary-brief-todos-more"]
        XCTAssertTrue(moreTodos.waitForExistenceFast(timeout: 5))
        XCTAssertEqual(moreTodos.label, "+2 more")
        let shownInBrief = ids.filter { app.control(withIdentifier: "summary-brief-todo-toggle-\($0)").exists }
        XCTAssertEqual(shownInBrief.count, 4, "the brief stops at four to-dos")
        click(moreTodos, in: app)
        for id in ids {
            XCTAssertTrue(app.control(withIdentifier: "action-item-\(id)").waitForExistenceFast(timeout: 5), id)
        }
    }

    @MainActor
    private func returnToBrief(in app: XCUIApplication) {
        app.buttons["detail-jump-summary"].click()
        click(app.buttons["summary-tab-0"], in: app)
    }

    @MainActor
    private func click(_ element: XCUIElement, in app: XCUIApplication) {
        let page = app.control(withIdentifier: "detail-page-scroll")
        XCTAssertTrue(element.waitForExistenceFast(timeout: 5))
        XCTAssertTrue(element.revealVertically(in: page, maxScrolls: 12, maximumStep: 400))
        element.click()
    }

    @MainActor
    private func text(containing fragment: String, in app: XCUIApplication) -> XCUIElement {
        app.staticTexts
            .matching(NSPredicate(format: "label CONTAINS %@ OR value CONTAINS %@", fragment, fragment))
            .firstMatch
    }
}
