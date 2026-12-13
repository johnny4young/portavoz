import XCTest

final class ModelsOnThisMacUITests: PortavozUITestCase {
    @MainActor
    func testTheDataPaneListsAModelAnotherAppAlsoUses() throws {
        let app = try XCUIApplication.portavoz(openSettings: true)
        app.launchArguments.append("-seed-shared-model")
        app.launchPortavoz()
        defer { finishUITestApplication(app) }

        XCTAssertTrue(app.openSettingsCategory("settings-category-data", revealing: "settings-export-preferences"))
        let predicate = NSPredicate(
            format: "identifier BEGINSWITH 'settings-installed-model-shared-fixture' AND identifier ENDSWITH '-detail'")
        let row = app.descendants(matching: .any).matching(predicate).firstMatch

        XCTAssertTrue(row.waitForExistenceFast(timeout: 10), "the seeded model is listed")
        let expected = UITestLocale.environmentLocale == "es" ? "También usado por Secreteo" : "Also used by Secreteo"
        XCTAssertTrue(waitForUITestCondition(timeout: 5) { renderedText(of: row).contains(expected) })
        let form = app.windows.containing(.any, identifier: "settings-export-preferences").firstMatch
            .scrollViews.element(boundBy: 1)
        XCTAssertTrue(row.revealVertically(in: form, maxScrolls: 24, maximumStep: 240))
        attachScreenshot(of: app, named: "pr-models-on-this-mac")

        let creditSource = app.descendants(matching: .any).matching(NSPredicate(
            format: "identifier BEGINSWITH 'settings-model-credit-' AND identifier ENDSWITH '-source'")).firstMatch
        XCTAssertTrue(creditSource.waitForExistenceFast(timeout: 5), "each model credit links its source")

        // The bundled display typeface is credited at the end of the same pane.
        let typeface = app.control(withIdentifier: "settings-typeface-credit")
        XCTAssertTrue(typeface.waitForExistenceFast(timeout: 5))
        XCTAssertTrue(typeface.revealVertically(in: form, maxScrolls: 24, maximumStep: 240))
        XCTAssertEqual(renderedText(of: typeface), "Fraunces")
        XCTAssertTrue(renderedText(of: app.control(withIdentifier: "settings-typeface-credit-license"))
            .contains("SIL Open Font License 1.1"))
        XCTAssertTrue(app.control(withIdentifier: "settings-third-party-notices").exists)
        attachScreenshot(of: app, named: "pr-typeface-credit")
    }
}
