import XCTest

final class SettingsTransferUITests: PortavozUITestCase {
    @MainActor
    func testPortablePreferencesReviewCancelApplyAndLiveLanguage() throws {
        let directory = try UITestStorage.makeDirectory()
        let input = directory.appendingPathComponent("input.json")
        let output = directory.appendingPathComponent("output.json")
        let target = UITestLocale.environmentLocale == "es" ? "en" : "es"
        try writeSettings(["interfaceLanguage": target, "vocabulary": "Cóndor, Don’t, C++"], to: input)
        let app = try application(input: input, output: output)
        app.launchPortavoz()
        defer { finishUITestApplication(app) }
        XCTAssertTrue(app.openSettingsCategory("settings-category-data", revealing: "settings-export-preferences"))

        let dataCategory = app.buttons["settings-category-data"]
        XCTAssertEqual(dataCategory.label, target == "es" ? "Data & privacy" : "Datos y privacidad")
        let export = app.buttons["settings-export-preferences"]
        XCTAssertTrue(export.exists)
        export.click()
        XCTAssertTrue(waitForUITestCondition(timeout: 5) { FileManager.default.fileExists(atPath: output.path) })
        let before = try settings(at: output)
        XCTAssertEqual(before["vocabulary"] as? String, "Existing")
        XCTAssertEqual(Set(before.keys), ["interfaceLanguage", "recognitionLanguage", "summaryLanguage",
            "menuBarVisible", "titleTemplate", "vocabulary", "glossary"])
        let importButton = app.buttons["settings-import-preferences"]
        XCTAssertTrue(importButton.isEnabled)
        importButton.click()
        let review = app.staticTexts["settings-preferences-review"]
        XCTAssertTrue(review.waitForExistenceFast(timeout: 5))
        XCTAssertEqual(renderedText(of: app.staticTexts["settings-preferences-change-interfaceLanguage"]), target)
        XCTAssertEqual(renderedText(of: app.staticTexts["settings-preferences-change-vocabulary"]),
                       "Existing, Cóndor, Don’t, C++")
        let cancel = app.buttons["settings-preferences-cancel"]
        XCTAssertTrue(cancel.exists)
        XCTAssertTrue(app.buttons["settings-preferences-apply"].exists)
        cancel.click()
        XCTAssertTrue(review.waitForDisappearance(timeout: 5))
        try FileManager.default.removeItem(at: output)
        export.click()
        XCTAssertTrue(waitForUITestCondition(timeout: 5) { FileManager.default.fileExists(atPath: output.path) })
        XCTAssertEqual(try settings(at: output) as NSDictionary, before as NSDictionary, "cancel must not mutate")

        importButton.click()
        XCTAssertTrue(review.waitForExistenceFast(timeout: 5))
        app.buttons["settings-preferences-apply"].click()
        XCTAssertTrue(review.waitForDisappearance(timeout: 5))
        XCTAssertTrue(app.staticTexts["settings-preferences-status"].waitForExistenceFast(timeout: 5))
        // The sidebar is already mounted. Reading a fresh export alone cannot
        // prove that existing @AppStorage observers received the actual import.
        let translatedCategory = target == "es" ? "Datos y privacidad" : "Data & privacy"
        XCTAssertTrue(waitForUITestCondition(timeout: 5) { dataCategory.label == translatedCategory })
        XCTAssertTrue(dataCategory.isSelected, "language changes must preserve the current pane")
        let intelligenceTitle = target == "es" ? "Inteligencia" : "Intelligence"
        XCTAssertTrue(waitForUITestCondition(timeout: 5) {
            app.buttons["settings-category-intelligence"].label == intelligenceTitle
        }, "the mounted Intelligence category must also follow the imported language")
        try FileManager.default.removeItem(at: output)
        export.click()
        XCTAssertTrue(waitForUITestCondition(timeout: 5) { FileManager.default.fileExists(atPath: output.path) })
        let after = try settings(at: output)
        XCTAssertEqual(after["interfaceLanguage"] as? String, target)
        XCTAssertEqual(after["vocabulary"] as? String, "Existing, Cóndor, Don’t, C++")
        XCTAssertTrue((after["glossary"] as? String)?.contains("Cóndor") == true, "imported terms join the glossary")
        for key in before.keys where !["interfaceLanguage", "vocabulary", "glossary"].contains(key) {
            XCTAssertEqual(after[key] as? NSObject, before[key] as? NSObject, key)
        }
        attachScreenshot(of: app, named: "settings-preferences-imported")

        XCTAssertTrue(app.openSettingsCategory(
            "settings-category-audio", revealing: "settings-vocabulary-remove-Cóndor"),
            "each imported vocabulary term must expose its own remove control")
        XCTAssertTrue(app.textFields["settings-vocabulary-field"].exists)
        XCTAssertTrue(app.buttons["settings-vocabulary-add"].exists)
    }

    @MainActor
    func testUnsupportedPreferencesRemainRecoverableWithoutMutation() throws {
        let directory = try UITestStorage.makeDirectory()
        let input = directory.appendingPathComponent("input.json")
        let output = directory.appendingPathComponent("output.json")
        try writeSettings(["globalDictationEnabled": true, "vocabulary": "must-not-apply"], to: input)
        let app = try application(input: input, output: output)
        app.launchPortavoz()
        defer { finishUITestApplication(app) }
        XCTAssertTrue(app.openSettingsCategory("settings-category-data", revealing: "settings-import-preferences"))
        let importButton = app.buttons["settings-import-preferences"]
        importButton.click()
        XCTAssertTrue(app.staticTexts["settings-preferences-status"].waitForExistenceFast(timeout: 5))
        XCTAssertFalse(app.buttons["settings-preferences-apply"].exists)
        app.buttons["settings-export-preferences"].click()
        XCTAssertTrue(waitForUITestCondition(timeout: 5) { FileManager.default.fileExists(atPath: output.path) })
        XCTAssertEqual(try settings(at: output)["vocabulary"] as? String, "Existing")
        XCTAssertNil(try settings(at: output)["globalDictationEnabled"])

        // A 1.x export still imports; its dictation keys change nothing.
        try writeSettings(["replacements": "[]", "removeFillers": true, "vocabulary": ""], to: input)
        importButton.click()
        let unchanged = UITestLocale.environmentLocale == "es"
            ? "No hay ajustes por cambiar. Tus preferencias actuales no han cambiado."
            : "No settings to change. Your current preferences are unchanged."
        XCTAssertTrue(waitForUITestCondition(timeout: 5) {
            renderedText(of: app.staticTexts["settings-preferences-status"]) == unchanged
        })
        XCTAssertFalse(app.buttons["settings-preferences-apply"].exists)

        try writeSettings(["vocabulary": "Recovered"], to: input)
        XCTAssertTrue(importButton.isEnabled)
        importButton.click()
        let review = app.staticTexts["settings-preferences-review"]
        XCTAssertTrue(review.waitForExistenceFast(timeout: 5))
        XCTAssertEqual(renderedText(of: app.staticTexts["settings-preferences-change-vocabulary"]), "Existing, Recovered")
        typeKey(.escape, modifierFlags: [], in: app, modalAnchor: "settings-preferences-review")
        XCTAssertTrue(review.waitForDisappearance(timeout: 5))
        try FileManager.default.removeItem(at: output)
        app.buttons["settings-export-preferences"].click()
        XCTAssertTrue(waitForUITestCondition(timeout: 5) { FileManager.default.fileExists(atPath: output.path) })
        XCTAssertEqual(try settings(at: output)["vocabulary"] as? String, "Existing")
        XCTAssertNil(try settings(at: output)["replacements"])
    }

    @MainActor
    private func application(input: URL, output: URL) throws -> XCUIApplication {
        let app = try XCUIApplication.portavoz(openSettings: true)
        app.launchArguments += [
            "-seed-settings-transfer", "-customVocabulary", "Existing", "-typedGlossaryEntries", "",
        ]
        app.launchEnvironment["PORTAVOZ_UI_TEST_SETTINGS_IMPORT"] = input.path
        app.launchEnvironment["PORTAVOZ_UI_TEST_SETTINGS_EXPORT"] = output.path
        return app
    }

    private func writeSettings(_ settings: [String: Any], to url: URL) throws {
        try JSONSerialization.data(withJSONObject: ["format": "portavoz-settings", "version": 1, "settings": settings])
            .write(to: url, options: .atomic)
    }

    private func settings(at url: URL) throws -> [String: Any] {
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        return try XCTUnwrap(object["settings"] as? [String: Any])
    }
}
