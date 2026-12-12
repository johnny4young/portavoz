import XCTest

/// The install link lives in a scratch directory for disposable launches, so
/// these journeys never touch the user's `~/.local/bin`.
final class CommandLineToolUITests: PortavozUITestCase {
    @MainActor
    func testIntegrationsInstallsAndRemovesTheCommandLineToolLink() throws {
        let app = try XCUIApplication.portavoz(openSettings: true)
        app.launchArguments += ["-seed-command-line-tool"]
        app.launchPortavoz()
        defer { finishUITestApplication(app) }

        XCTAssertTrue(app.openSettingsCategory("settings-category-skills", revealing: "settings-cli-install"))
        let settingsWindow = app.windows.containing(
            .any, identifier: "settings-category-list"
        ).firstMatch
        let settingsForm = settingsWindow.scrollViews.element(boundBy: 1)
        let install = app.buttons["settings-cli-install"]
        XCTAssertTrue(
            install.revealVertically(
                in: settingsForm,
                maximumStep: max(settingsForm.frame.height, 240)),
            "the command-line tool section must scroll into view in Automations")
        XCTAssertTrue(app.buttons["settings-cli-copy-claude"].exists)
        XCTAssertTrue(app.buttons["settings-cli-copy-json"].exists)
        install.click()
        let confirm = app.buttons["settings-cli-install-confirm"]
        XCTAssertTrue(confirm.waitForExistenceFast(timeout: 5))
        confirm.click()

        let remove = app.buttons["settings-cli-remove"]
        XCTAssertTrue(remove.waitForExistenceFast(timeout: 5))
        XCTAssertTrue(
            remove.revealVertically(
                in: settingsForm,
                maximumStep: max(settingsForm.frame.height, 240)))
        XCTAssertTrue(app.buttons["settings-cli-copy-path"].exists)
        attachScreenshot(of: app, named: "settings-command-line-tool")
        remove.click()
        XCTAssertTrue(app.buttons["settings-cli-install"].waitForExistenceFast(timeout: 5))
        XCTAssertFalse(app.control(withIdentifier: "settings-cli-error").exists)
    }

    @MainActor
    func testABuildWithoutTheToolSaysSo() throws {
        let app = try XCUIApplication.portavoz(openSettings: true)
        app.launchPortavoz()
        defer { finishUITestApplication(app) }

        XCTAssertTrue(app.openSettingsCategory("settings-category-skills", revealing: "settings-cli-unavailable"))
        XCTAssertFalse(app.buttons["settings-cli-install"].exists)
    }

    @MainActor
    func testLiveRecordingMCPWindowOptInDefaultsOffAndPersists() throws {
        let root = try UITestStorage.makeDirectory()
        let database = root.appendingPathComponent("library.sqlite")
        let app = try XCUIApplication.portavoz(openSettings: true)
        app.launchArguments += ["-seed-command-line-tool"]
        app.launchEnvironment["PORTAVOZ_UI_TEST_DATABASE_PATH"] = database.path
        app.launchPortavoz()
        defer { finishUITestApplication(app) }

        XCTAssertTrue(
            app.openSettingsCategory("settings-category-skills", revealing: "settings-mcp-live-window-toggle"))
        let settingsWindow = app.windows.containing(
            .any, identifier: "settings-category-list"
        ).firstMatch
        let settingsForm = settingsWindow.scrollViews.element(boundBy: 1)
        let toggle = app.control(withIdentifier: "settings-mcp-live-window-toggle")
        let help = app.control(withIdentifier: "settings-mcp-live-window-help")
        XCTAssertTrue(
            help.revealVertically(in: settingsForm, maximumStep: max(settingsForm.frame.height, 240)),
            "the live MCP window toggle and explanation must scroll into view in Automations")
        XCTAssertTrue(toggle.exists)
        XCTAssertEqual(toggle.value as? Int, 0, "MCP live recording read must default to OFF")

        toggle.click()
        XCTAssertTrue(
            waitForUITestCondition(timeout: 5) { (toggle.value as? Int) == 1 },
            "toggling live MCP window ON must persist its checked state")
        attachScreenshot(of: app, named: "pr-settings-mcp-live-window")

        // Relaunch against the exact same disposable SQLite database to prove durability.
        app.terminate()
        app.launchArguments.append("-portavoz-open-settings")
        app.launchPortavoz()
        XCTAssertTrue(
            app.openSettingsCategory("settings-category-skills", revealing: "settings-mcp-live-window-toggle"))
        let relaunchedWindow = app.windows.containing(
            .any, identifier: "settings-category-list"
        ).firstMatch
        let relaunchedForm = relaunchedWindow.scrollViews.element(boundBy: 1)
        let relaunchedToggle = app.control(withIdentifier: "settings-mcp-live-window-toggle")
        XCTAssertTrue(
            relaunchedToggle.revealVertically(
                in: relaunchedForm, maximumStep: max(relaunchedForm.frame.height, 240)))
        XCTAssertTrue(
            waitForUITestCondition(timeout: 5) { (relaunchedToggle.value as? Int) == 1 },
            "MCP live window opt-in must persist across relaunch")
        XCTAssertFalse(app.control(withIdentifier: "settings-mcp-live-window-error").exists)
    }
}
