import AppKit
import XCTest

/// The meeting's title bar: back, forward and the breadcrumb over the window history.
final class MeetingChromeUITests: PortavozUITestCase {
    @MainActor
    func testMeetingToolbarWalksHistoryUnderABreadcrumb() throws {
        let app = try launchShowcaseHeroMeeting([
            "-seed-wide-window", "-AppleInterfaceStyle", "Light", "-seed-merge-peer"
        ])
        defer { finishUITestApplication(app) }

        let crumb = app.control(withIdentifier: "detail-breadcrumb-title")
        let hero = "Sprint Demo · Zephyr"
        XCTAssertTrue(waitForUITestCondition(timeout: 10) { renderedText(of: crumb) == hero })
        XCTAssertEqual(renderedText(of: app.control(withIdentifier: "detail-title")), hero, "the title drops its date")
        XCTAssertEqual(renderedText(of: app.buttons["detail-breadcrumb-origin"]), "Today")
        let back = app.buttons["detail-back"]
        let forward = app.buttons["detail-forward"]
        XCTAssertTrue(back.isEnabled)
        XCTAssertFalse(forward.isEnabled)
        let selectedRow = app.descendants(matching: .any).matching(identifier: Self.showcaseHero).firstMatch
        let background = try rowBackground(selectedRow)
        XCTAssertLessThan(
            background.saturation, 0.12, "the clicked row is the raised paper card, never the system accent fill")
        XCTAssertGreaterThan(background.brightness, 0.9, "a graphite accent fill is grey, not the white card")
        XCTAssertTrue(app.buttons["detail-jump-summary"].waitForExistenceFast(timeout: 5), "quick jump bar exposes Summary")
        XCTAssertTrue(app.buttons["detail-jump-transcript"].exists, "quick jump bar exposes Transcript")
        XCTAssertTrue(app.buttons["detail-jump-notes"].exists, "quick jump bar exposes Notes")
        let briefToggle = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH 'summary-brief-todo-toggle-'"))
            .firstMatch
        XCTAssertTrue(briefToggle.waitForExistenceFast(timeout: 5))
        let initialValue = briefToggle.value as? Int
        briefToggle.click()
        XCTAssertTrue(
            waitForUITestCondition(timeout: 5) { (briefToggle.value as? Int) != initialValue },
            "Executive Brief checkboxes toggle interactively")
        briefToggle.click()
        attachScreenshot(of: app, named: "pr-meeting-chrome")

        let notesTab = app.buttons["detail-rail-tab-marginalia"]
        app.buttons["detail-rail-tab-people"].click()
        XCTAssertTrue(waitForUITestCondition(timeout: 5) { !notesTab.isSelected })
        app.buttons["detail-jump-notes"].click()
        XCTAssertTrue(waitForUITestCondition(timeout: 5) { notesTab.isSelected }, "Notes opens its rail tab")

        let jumpSummary = app.buttons["detail-jump-summary"]
        let pinned = jumpSummary.frame
        app.buttons["detail-jump-transcript"].click()
        XCTAssertTrue(
            waitForUITestCondition(timeout: 5) {
                !briefToggle.exists || briefToggle.frame.maxY < pinned.maxY
            },
            "Transcript scrolls the summary away")
        XCTAssertTrue(jumpSummary.isHittable, "the jump bar stays pinned while the page scrolls")
        XCTAssertEqual(jumpSummary.frame.minY, pinned.minY, accuracy: 1, "the bar keeps its place")
        let title = app.control(withIdentifier: "detail-transcript-title")
        XCTAssertGreaterThanOrEqual(title.frame.minY, pinned.maxY, "a jump lands below the bar, not under it")
        attachScreenshot(of: app, named: "pr-meeting-jump-bar-pinned")
        jumpSummary.click()
        XCTAssertTrue(
            waitForUITestCondition(timeout: 5) { briefToggle.exists && briefToggle.isHittable },
            "Summary comes back from a scrolled page")

        let other = app.descendants(matching: .any).matching(NSPredicate(
            format: "identifier BEGINSWITH 'library-meeting-' AND identifier != %@", Self.showcaseHero)).firstMatch
        XCTAssertTrue(other.waitForStableFrame(timeout: 5))
        other.click()
        XCTAssertTrue(waitForUITestCondition(timeout: 10) { renderedText(of: crumb) != hero })
        let otherTitle = renderedText(of: crumb)
        XCTAssertNil(otherTitle.range(of: #"^\d{4}-\d{2}-\d{2} "#, options: .regularExpression))

        back.click()
        XCTAssertTrue(waitForUITestCondition(timeout: 10) { renderedText(of: crumb) == hero })
        XCTAssertTrue(waitForUITestCondition(timeout: 5) { forward.isEnabled })
        forward.click()
        XCTAssertTrue(waitForUITestCondition(timeout: 10) { renderedText(of: crumb) == otherTitle })
        back.click()
        XCTAssertTrue(waitForUITestCondition(timeout: 10) { renderedText(of: crumb) == hero })
        assertSuggestedMerge(in: app)
        back.click()
        XCTAssertTrue(app.staticTexts["home-title"].waitForExistenceFast(timeout: 10))
        XCTAssertFalse(crumb.exists)
    }

    @MainActor
    func testMeetingToolbarFitsTheNarrowDarkWindow() throws {
        let app = try launchShowcaseHeroMeeting(["-seed-narrow-window", "-seed-dark-appearance"])
        defer { finishUITestApplication(app) }

        let crumb = app.control(withIdentifier: "detail-breadcrumb")
        let actions = app.control(withIdentifier: "detail-actions")
        XCTAssertTrue(crumb.waitForStableFrame(timeout: 10))
        XCTAssertTrue(actions.waitForStableFrame(timeout: 5))
        XCTAssertLessThan(crumb.frame.maxX, actions.frame.minX, "the breadcrumb never runs under the actions")
        attachScreenshot(of: app, named: "pr-meeting-chrome-dark")

        let more = app.control(withIdentifier: "detail-more-menu")
        more.click()
        let exclusion = app.menuItems["detail-toggle-spotlight-exclusion"]
        XCTAssertTrue(exclusion.waitForExistenceFast(timeout: 5))
        XCTAssertEqual(exclusion.title, "Exclude from Spotlight")
        exclusion.click()
        // The menu keeps its label until the saved change reaches the page.
        let included = waitForUITestCondition(timeout: 10) {
            more.click()
            if exclusion.waitForExistenceFast(timeout: 2), exclusion.title == "Include in Spotlight" { return true }
            typeKey(.escape, modifierFlags: [], in: app)
            return false
        }
        XCTAssertTrue(included, "an excluded meeting offers to come back")
        typeKey(.escape, modifierFlags: [], in: app)
        let activity = app.openMeetingActivity()
        let disclosure = activity.descendants(matching: .any)["detail-privacy-receipt-spotlight"]
        XCTAssertTrue(disclosure.waitForValue("Spotlight and Siri do not see this meeting.", timeout: 5))
        attachScreenshot(of: app, named: "pr-receipt-spotlight")
        typeKey(.escape, modifierFlags: [], in: app)
        XCTAssertTrue(activity.waitForDisappearance(timeout: 5))
        more.click()
        let rename = app.menuItems["detail-rename"]
        XCTAssertTrue(rename.waitForExistenceFast(timeout: 5))
        XCTAssertTrue(app.menuItems["detail-action-merge"].exists, "the menu also offers the merge")
        rename.click()
        let renameField = app.control(withIdentifier: "rename-meeting-field")
        XCTAssertTrue(renameField.waitForExistenceFast(timeout: 5), "Rename opens its sheet")
        XCTAssertTrue(app.control(withIdentifier: "rename-meeting-save").exists)
        app.control(withIdentifier: "rename-meeting-cancel").click()
        XCTAssertTrue(renameField.waitForDisappearance(timeout: 5), "Cancel leaves the title as it was")

        let origin = app.buttons["detail-breadcrumb-origin"]
        XCTAssertTrue(origin.waitForStableFrame(timeout: 5))
        origin.click()
        XCTAssertTrue(app.staticTexts["home-title"].waitForExistenceFast(timeout: 10))
    }

    /// The resumed session is offered above the page; the sheet opens on it, ready to confirm.
    @MainActor
    private func assertSuggestedMerge(in app: XCUIApplication) {
        let accept = app.buttons["detail-merge-banner-confirm"]
        XCTAssertTrue(accept.waitForStableFrame(timeout: 10), "a session resumed minutes later is offered")
        attachScreenshot(of: app, named: "pr-merge-banner")
        accept.click()
        let sheet = app.control(withIdentifier: "merge-meeting-sheet")
        XCTAssertTrue(sheet.waitForExistenceFast(timeout: 5))
        let peers = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'merge-meeting-peer-'"))
        XCTAssertTrue(peers.firstMatch.waitForExistenceFast(timeout: 5))
        let confirm = app.buttons["merge-meeting-confirm"]
        XCTAssertTrue(waitForUITestCondition(timeout: 5) { confirm.isEnabled }, "the offered session is preselected")
        attachScreenshot(of: app, named: "pr-merge-sheet")
        app.buttons["merge-meeting-cancel"].click()
        XCTAssertTrue(sheet.waitForDisappearance(timeout: 5))
        app.buttons["detail-merge-banner-dismiss"].click()
        XCTAssertTrue(accept.waitForDisappearance(timeout: 5), "a dismissed suggestion goes away")
    }

    /// The brightest pixel along the top edge of the row's title, which is
    /// background between and above the glyphs; saturation is max − min channel.
    private func rowBackground(_ row: XCUIElement) throws -> (saturation: CGFloat, brightness: CGFloat) {
        let image = row.screenshot().image
        let cgImage = try XCTUnwrap(image.cgImage(forProposedRect: nil, context: nil, hints: nil))
        let bitmap = NSBitmapImageRep(cgImage: cgImage)
        let pixels = (0..<bitmap.pixelsWide).compactMap { bitmap.colorAt(x: $0, y: 1)?.usingColorSpace(.sRGB) }
        let brightest = try XCTUnwrap(pixels.max { $0.brightnessComponent < $1.brightnessComponent })
        let channels = [brightest.redComponent, brightest.greenComponent, brightest.blueComponent]
        return ((channels.max() ?? 0) - (channels.min() ?? 0), brightest.brightnessComponent)
    }

    private static let showcaseHero = "library-meeting-5E0C0A5E-0000-4000-8000-000000000001"

    private func launchShowcaseHeroMeeting(_ arguments: [String]) throws -> XCUIApplication {
        let app = try XCUIApplication.portavoz(seedShowcase: true)
        app.launchArguments += arguments
        app.launchPortavoz()
        XCTAssertTrue(app.waitForSeededLibraryToSettle())
        XCTAssertTrue(app.prepareForInteraction())
        let hero = app.descendants(matching: .any).matching(identifier: Self.showcaseHero).firstMatch
        XCTAssertTrue(hero.waitForStableFrame(timeout: 10))
        hero.click()
        return app
    }
}
