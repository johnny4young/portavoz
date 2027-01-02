import SQLite3
import XCTest

/// The redesigned Settings (design system 2a): a category sidebar with the
/// panes behind it. These verify the navigation works and that the
/// app-only language override updates SwiftUI text live.
final class SettingsUITests: PortavozUITestCase {
    @MainActor
    func testAppleSpeechInspectionFailureOffersExplicitRetry() throws {
        let app = try XCUIApplication.portavoz(openSettings: true)
        app.launchArguments.append("-seed-apple-speech-retry-settings")
        app.launchEnvironment["PORTAVOZ_UI_TEST_DEFAULTS"] =
            #"{"transcriptionLanguage":"es","meetingLiveSpeechEngine":"appleSpeech"}"#
        app.launchPortavoz()
        defer { finishUITestApplication(app) }
        openCategory("settings-category-audio",
                     revealing: "settings-meeting-live-engine", in: app)
        let retry = app.buttons["settings-meeting-live-apple-retry"]
        XCTAssertTrue(retry.waitForExistenceFast(timeout: 5))
        XCTAssertFalse(app.buttons["settings-meeting-live-apple-prepare"].exists,
                       "a failed read must not assume that an asset download is needed")
        retry.click()
        XCTAssertTrue(app.buttons["settings-meeting-live-apple-prepare"]
            .waitForExistenceFast(timeout: 5))
        XCTAssertFalse(retry.exists)
    }

    @MainActor
    func testAppleSpeechNeedsExplicitAssetsForEachLiveWorkflow() throws {
        let app = try XCUIApplication.portavoz(openSettings: true)
        app.launchArguments.append("-seed-apple-speech-settings")
        app.launchEnvironment["PORTAVOZ_UI_TEST_DEFAULTS"] =
            #"{"transcriptionLanguage":"es","meetingLiveSpeechEngine":"appleSpeech"}"#
        app.launchPortavoz()
        defer { finishUITestApplication(app) }

        openCategory("settings-category-audio",
                     revealing: "settings-meeting-live-engine", in: app)
        let meetingStatus = app.staticTexts["settings-meeting-live-apple-status"]
        XCTAssertTrue(meetingStatus.waitForExistenceFast(timeout: 5))
        let meetingPrepare = app.buttons["settings-meeting-live-apple-prepare"]
        XCTAssertTrue(meetingPrepare.waitForExistenceFast(timeout: 5),
                      "a missing language asset is never installed without asking")
        meetingPrepare.click()
        XCTAssertTrue(meetingPrepare.waitForDisappearance(timeout: 5))
        let readyText = UITestLocale.environmentLocale == "es"
            ? "Apple Speech está listo para este idioma en este Mac."
            : "Apple Speech is ready for this language on this Mac."
        XCTAssertTrue(waitForUITestCondition(timeout: 5) {
            renderedText(of: meetingStatus) == readyText
        }, "the real Settings row must announce the localized ready status")
    }

    @MainActor
    func testIntelligencePaneExplicitlyPreparesSemanticSearch() throws {
        let app = try XCUIApplication.portavoz(
            simulateSemanticAssetsMissing: true,
            openSettings: true)
        app.launchPortavoz()
        defer { finishUITestApplication(app) }

        openCategory(
            "settings-category-intelligence",
            revealing: "settings-semantic-search-status-needs-preparation",
            in: app)

        let prepare = app.buttons["settings-semantic-search-prepare"]
        XCTAssertTrue(
            prepare.waitForExistenceFast(timeout: 5),
            "missing OS assets must stay an explicit user action")
        prepare.click()

        XCTAssertTrue(
            app.staticTexts["settings-semantic-search-status-ready"]
                .waitForExistenceFast(timeout: 10),
            "the explicit action must publish ready only after preparation")
        XCTAssertFalse(
            app.buttons["settings-semantic-search-prepare"].exists,
            "ready assets must not keep offering a redundant download action")
        openCategory(
            "settings-category-audio",
            revealing: "settings-mic-device",
            in: app)
        openCategory(
            "settings-category-intelligence",
            revealing: "settings-semantic-search-status-ready",
            in: app)
        XCTAssertFalse(
            app.buttons["settings-semantic-search-prepare"].exists,
            "reentering Settings must inspect shared readiness without reopening preparation")
        attachScreenshot(of: app, named: "pr-settings-semantic-search")
    }

    @MainActor
    func testLocalDataLedgerShowsExactCountsAndHonestNetworkPolicy() throws {
        let app = try XCUIApplication.portavoz(seedDemo: true)
        app.launchPortavoz()
        defer { finishUITestApplication(app) }

        XCTAssertTrue(app.waitForSeededLibraryToSettle())
        XCTAssertTrue(
            app.openSettingsWindow(),
            "opening Settings must finish initial search editing before sidebar scrolling")
        XCTAssertEqual(app.textFields["settings-search-field"].value as? String, "")
        openCategory(
            "settings-category-data",
            revealing: "settings-ledger-meetings",
            in: app)

        let meetings = app.control(withIdentifier: "settings-ledger-meetings")
        XCTAssertTrue(meetings.waitForExistenceFast(timeout: 10))
        XCTAssertTrue(meetings.waitForValue("1", timeout: 10))
        let ledger = try app.snapshot()
        let audio = try uiSnapshotElement("settings-ledger-audio", in: ledger)
        XCTAssertFalse((audio.value as? String)?.isEmpty ?? true)
        XCTAssertNotEqual(audio.value as? String, "…")
        let voices = try uiSnapshotElement("settings-ledger-voices", in: ledger)
        XCTAssertEqual(voices.value as? String, "0")
        let network = try uiSnapshotElement("settings-ledger-network-policy", in: ledger)
        let expectedPolicy = UITestLocale.environmentLocale == "es"
            ? "Con activación"
            : "Opt-in"
        XCTAssertEqual(network.value as? String, expectedPolicy)
        attachScreenshot(of: app, named: "local-data-ledger")
    }

    @MainActor
    func testCategoryNavigationRevealsEachPane() throws {
        let app = try XCUIApplication.portavoz(openSettings: true)
        app.launchPortavoz()
        defer { finishUITestApplication(app) }

        // The nav renders every category…
        openCategory(
            "settings-category-intelligence",
            revealing: "settings-summary-engine-picker",
            in: app)
        let lightweight = app.control(withIdentifier: "settings-model-memory-lightweight")
        XCTAssertTrue(lightweight.waitForExistenceFast(timeout: 5))
        let memoryWindow = app.windows.containing(.any, identifier: "settings-model-memory-lightweight").firstMatch
        let memoryForm = memoryWindow.scrollViews.element(boundBy: 1)
        guard lightweight.revealVertically(in: memoryForm, maximumStep: 240) else {
            XCTFail("The memory-profile control must be reachable before continuing")
            return
        }
        let wasLightweight = Self.isOn(lightweight)
        lightweight.click()
        XCTAssertEqual(Self.isOn(lightweight), !wasLightweight)
        let memoryState = try app.snapshot()
        let memoryHelpText = try uiSnapshotElement("settings-model-memory-help", type: .staticText, in: memoryState)
        let memoryCopy = (memoryHelpText.value as? String) ?? memoryHelpText.label
        XCTAssertTrue(memoryCopy.contains(UITestLocale.environmentLocale == "es"
            ? "Los modelos en uso" : "Models in use"))
        _ = try uiSnapshotElement("settings-model-memory-recommendation", type: .staticText, in: memoryState)
        let memoryHelp = app.staticTexts["settings-model-memory-help"]
        lightweight.click()
        XCTAssertEqual(Self.isOn(lightweight), wasLightweight)
        guard memoryHelp.revealVertically(in: memoryForm, maximumStep: 240) else {
            XCTFail("The memory-profile control must be reachable before continuing")
            return
        }
        attachScreenshot(of: app, named: "model-memory-profile")
        let intelligence = try app.snapshot()
        _ = try uiSnapshotElement("settings-search-field", type: .textField, in: intelligence)
        XCTAssertTrue(try uiSnapshotElement("settings-category-intelligence", type: .button, in: intelligence).isSelected)
        XCTAssertFalse(try uiSnapshotElement("settings-category-general", type: .button, in: intelligence).isSelected)
        let providerHelp = try uiSnapshotElement("settings-summary-provider-help", type: .staticText, in: intelligence)
        let providerCopy = (providerHelp.value as? String) ?? providerHelp.label
        let spanish = UITestLocale.environmentLocale == "es"
        XCTAssertTrue(providerCopy.contains(
            spanish ? "Apple requiere macOS 26 y Apple Intelligence" : "Apple requires macOS 26 and Apple Intelligence"))
        XCTAssertTrue(providerCopy.contains(spanish ? "motor local seleccionado" : "selected local engine"))
        _ = try uiSnapshotElement("settings-category-data", in: intelligence)
        _ = try uiSnapshotElement("settings-category-skills", in: intelligence)
        _ = try uiObservation(
            of: app,
            requiring: [
                "settings-summary-engine-picker", "settings-summary-language",
                "settings-summary-detail"
            ],
            timeout: 5,
            message: "Intelligence must expose summary engine, output language, and detail")
        openCategory(
            "settings-category-audio",
            revealing: "settings-whisper-turbo",
            in: app)
        let whisperDownload = app.control(withIdentifier: "settings-whisper-download-turbo")
        XCTAssertTrue(
            whisperDownload.exists,
            "a clean install must offer proactive Whisper preparation before Refine")
        let turboRow = app.buttons["settings-whisper-turbo"]
        let compactRow = app.buttons["settings-whisper-compact"]
        let cohereRow = app.buttons["settings-whisper-cohere2"]
        let cohereDownload = app.control(withIdentifier: "settings-whisper-download-cohere2")
        // Read-only: choosing a variant would write the host's real defaults.
        XCTAssertTrue(waitForUITestCondition(timeout: 5) {
            let selectedCount = [turboRow, compactRow, cohereRow].filter(\.isSelected).count
            return turboRow.exists && compactRow.exists && cohereRow.exists
                && cohereDownload.exists && selectedCount == 1
        }, "exactly one improvement model variant must expose the selected trait")
        let settingsWindow = app.windows.containing(
            .any,
            identifier: "settings-whisper-turbo"
        ).firstMatch
        XCTAssertTrue(settingsWindow.exists)
        // The first scroll view is the category sidebar; the second is the
        // grouped Form that owns the model controls.
        let settingsForm = settingsWindow.scrollViews.element(boundBy: 1)
        XCTAssertTrue(settingsForm.exists)
        func downloadIsVisible() -> Bool {
            let visibleFormFrame = settingsForm.frame.intersection(settingsWindow.frame)
            let downloadFrame = whisperDownload.frame
            return !visibleFormFrame.isEmpty
                && !downloadFrame.isEmpty
                && downloadFrame.intersects(visibleFormFrame)
        }
        // Compute the actual offscreen distance instead of spending one
        // automation round trip on every tiny wheel step. Three bounded
        // corrections retain the small hosted-runner viewport fallback.
        for _ in 0..<3 where !downloadIsVisible() {
            let visibleFormFrame = settingsForm.frame.intersection(
                settingsWindow.frame)
            let downloadFrame = whisperDownload.frame
            let deltaY: CGFloat
            if downloadFrame.maxY > visibleFormFrame.maxY {
                let distance = downloadFrame.maxY - visibleFormFrame.maxY + 24
                deltaY = -min(max(distance, 240), 900)
            } else if downloadFrame.minY < visibleFormFrame.minY {
                let distance = visibleFormFrame.minY - downloadFrame.minY + 24
                deltaY = min(max(distance, 240), 900)
            } else {
                break
            }
            settingsForm.scroll(byDeltaX: 0, deltaY: deltaY)
        }
        XCTAssertTrue(
            downloadIsVisible(),
            "the proactive Whisper action must be visible before capturing UI evidence")
        let attachment = XCTAttachment(screenshot: settingsWindow.screenshot())
        attachment.name = "whisper-background-settings"
        attachment.lifetime = .keepAlways
        add(attachment)

        // Data & privacy shows the export action.
        openCategory(
            "settings-category-data",
            revealing: "settings-export-all-button",
            in: app)
        XCTAssertTrue(
            app.buttons["settings-export-all-button"].waitForExistenceFast(timeout: 5),
            "the Data & privacy pane must show the export-all action")
        XCTAssertTrue(
            app.buttons["settings-recordings-change"].waitForExistenceFast(timeout: 5),
            "recording storage must load through the application boundary")
        attachScreenshot(of: app, named: "settings-recording-storage")
    }

    @MainActor
    func testProPaneComparesPlansAndExplainsAFailedActivation() throws {
        // Stands in for a licensed build without Polar pins, so activation fails before any request.
        let app = try XCUIApplication.portavoz(openSettings: true)
        app.launchArguments.append("-require-pro-license")
        app.launchPortavoz()
        defer { finishUITestApplication(app) }

        openCategory("settings-category-pro", revealing: "settings-pro-status", in: app)
        XCTAssertTrue(app.buttons["settings-pro-buy"].exists)
        XCTAssertFalse(app.buttons["settings-pro-activate"].isEnabled)
        attachScreenshot(of: app, named: "pr-settings-pro")

        app.buttons["settings-pro-upgrade"].click()
        XCTAssertTrue(app.buttons["paywall-buy-button"].waitForExistenceFast(timeout: 5))
        XCTAssertFalse(app.buttons["paywall-activate-button"].isEnabled)
        XCTAssertTrue(app.textFields["paywall-key-field"].exists)
        XCTAssertTrue(app.control(withIdentifier: "paywall-price").exists)
        // The struck regular price shows only while the Early Adopter offer lasts.
        let offerLasts = Date() < Date(timeIntervalSince1970: 1_805_198_400)
        XCTAssertEqual(app.control(withIdentifier: "paywall-regular-price").exists, offerLasts)
        XCTAssertEqual(
            app.buttons["paywall-dismiss-button"].label,
            UITestLocale.environmentLocale == "es" ? "Cerrar" : "Close")
        attachScreenshot(of: app, named: "pr-pro-paywall")
        typeKey(.escape, modifierFlags: [], in: app, modalAnchor: "paywall-dismiss-button")
        XCTAssertTrue(app.buttons["paywall-buy-button"].waitForDisappearance(timeout: 5))

        let key = app.textFields["settings-pro-key-field"]
        key.click()
        typeText("PORTAVOZ-TEST", in: app)
        app.buttons["settings-pro-activate"].click()
        XCTAssertTrue(app.control(withIdentifier: "settings-pro-error").waitForExistenceFast(timeout: 5))
        XCTAssertTrue(app.control(withIdentifier: "pro-license-privacy-note").exists)
        XCTAssertFalse(app.control(withIdentifier: "settings-pro-device-label").exists)
    }

    @MainActor
    func testOverdueLicenseOffersVerificationInsteadOfASecondActivation() throws {
        let app = try XCUIApplication.portavoz(openSettings: true)
        app.launchArguments += ["-require-pro-license", "-seed-overdue-license"]
        app.launchPortavoz()
        defer { finishUITestApplication(app) }

        openCategory("settings-category-pro", revealing: "settings-pro-verify", in: app)
        XCTAssertTrue(app.buttons["settings-pro-deactivate"].exists)
        app.buttons["settings-pro-upgrade"].click()

        let verify = app.buttons["paywall-verify-button"]
        XCTAssertTrue(verify.waitForExistenceFast(timeout: 5))
        XCTAssertFalse(app.textFields["paywall-key-field"].exists)
        XCTAssertFalse(app.buttons["paywall-buy-button"].exists, "a key holder verifies instead of buying again")
        verify.click()
        XCTAssertTrue(app.control(withIdentifier: "paywall-error").waitForExistenceFast(timeout: 5))
        attachScreenshot(of: app, named: "pr-pro-paywall-overdue")
    }

    @MainActor
    func testAVersionReleasedAfterTheUpdatesEndedOffersRenewal() throws {
        let app = try XCUIApplication.portavoz(openSettings: true)
        app.launchArguments += ["-require-pro-license", "-seed-renewal-license"]
        app.launchPortavoz()
        defer { finishUITestApplication(app) }

        openCategory("settings-category-pro", revealing: "settings-pro-updates-until", in: app)
        XCTAssertTrue(app.buttons["settings-pro-renew"].exists)
        XCTAssertFalse(app.buttons["settings-pro-buy"].exists)
        XCTAssertTrue(app.textFields["settings-pro-key-field"].exists, "a renewed key can be pasted here")
        attachScreenshot(of: app, named: "pr-settings-pro-renewal")

        app.buttons["settings-pro-upgrade"].click()
        XCTAssertTrue(app.control(withIdentifier: "paywall-renewal-notice").waitForExistenceFast(timeout: 5))
        XCTAssertTrue(app.textFields["paywall-key-field"].exists)
        attachScreenshot(of: app, named: "pr-pro-paywall-renewal")
    }

    @MainActor
    func testAnEarlyUserIsToldOnceThatProIsFreeUntilTheCutoff() throws {
        let app = try XCUIApplication.portavoz()
        app.launchArguments += ["-require-pro-license", "-seed-early-user"]
        app.launchPortavoz()
        defer { finishUITestApplication(app) }

        // The grant ends with the Early Adopter offer; afterwards this user is Free with the taste.
        let grantLasts = Date() < Date(timeIntervalSince1970: 1_805_198_400)
        let notice = app.staticTexts["pro-early-user-notice"]
        XCTAssertEqual(notice.waitForExistenceFast(timeout: grantLasts ? 15 : 3), grantLasts)
        if grantLasts {
            let text = notice.label.isEmpty ? notice.value as? String ?? "" : notice.label
            // The date follows the locale: "March 15, 2027" or "15 March 2027".
            XCTAssertTrue(["early users", "March", "15", "2027"].allSatisfy(text.contains), text)
            attachScreenshot(of: app, named: "pr-pro-early-user-notice")
            app.buttons["pro-early-user-notice-dismiss"].click()
            XCTAssertTrue(notice.waitForDisappearance(timeout: 5))
        }

        XCTAssertTrue(app.openSettingsWindow())

        let line = grantLasts ? "settings-pro-early-user" : "settings-pro-detail"
        XCTAssertTrue(app.openSettingsCategory("settings-category-pro", revealing: line))
        XCTAssertEqual(app.buttons["settings-pro-buy"].exists, !grantLasts, "an early user is not asked to buy yet")
        XCTAssertTrue(app.textFields["settings-pro-key-field"].exists, "a bought key can still be activated")
        if grantLasts { attachScreenshot(of: app, named: "pr-settings-pro-early-user") }
    }

    @MainActor
    func testAnEarlyUserIsToldOnceThatTheGrantEndedAndIsOfferedPro() throws {
        let app = try XCUIApplication.portavoz()
        app.launchArguments += ["-require-pro-license", "-seed-early-user-ended"]
        app.launchPortavoz()
        defer { finishUITestApplication(app) }

        let notice = app.staticTexts["pro-early-user-ended-notice"]
        XCTAssertTrue(notice.waitForExistenceFast(timeout: 15))
        let text = notice.label.isEmpty ? notice.value as? String ?? "" : notice.label
        XCTAssertTrue(["ended", "15", "2027"].allSatisfy(text.contains), text)
        attachScreenshot(of: app, named: "pr-pro-early-user-ended-notice")
        app.buttons["pro-early-user-notice-dismiss"].click()
        XCTAssertTrue(notice.waitForDisappearance(timeout: 5))

        XCTAssertTrue(app.openSettingsWindow())
        XCTAssertTrue(app.openSettingsCategory("settings-category-pro", revealing: "settings-pro-detail"))
        XCTAssertTrue(app.buttons["settings-pro-buy"].exists, "after the grant Pro is offered again")
        XCTAssertFalse(app.staticTexts["settings-pro-early-user"].exists)
    }

    @MainActor
    func testABuildWithoutLicensePinsHasEveryProFeature() throws {
        let app = try XCUIApplication.portavoz(openSettings: true)
        app.launchPortavoz()
        defer { finishUITestApplication(app) }

        openCategory("settings-category-pro", revealing: "settings-pro-status", in: app)
        let status = app.control(withIdentifier: "settings-pro-status")
        XCTAssertEqual(status.label.isEmpty ? status.value as? String : status.label, "Pro · Built from source")
        XCTAssertFalse(app.buttons["settings-pro-buy"].exists)
        XCTAssertFalse(app.textFields["settings-pro-key-field"].exists)
    }

    @MainActor
    func testGeneralPaneSwitchesAndFootnotesReadInBothAppearances() throws {
        // Seeded, never clicked: the picker would write the real preferences domain.
        for (style, surface) in [("Light", "system"), ("Dark", "solid")] {
            let app = try XCUIApplication.portavoz(openSettings: true)
            app.launchArguments += XCUIApplication.appearanceArguments(dark: style == "Dark")
            app.launchEnvironment["PORTAVOZ_UI_TEST_DEFAULTS"] = #"{"surfaceAppearance":"\#(surface)"}"#
            app.launchPortavoz()
            openCategory(
                "settings-category-general",
                revealing: "settings-language-system-toggle",
                in: app)
            let window = app.windows.containing(
                .any, identifier: "settings-language-system-toggle").firstMatch
            XCTAssertTrue(window.exists)
            XCTAssertTrue(
                app.control(withIdentifier: "settings-active-call-nudge").exists,
                "General settings must expose the passive active-call nudge toggle")
            XCTAssertTrue(app.control(withIdentifier: "settings-menu-bar").exists)
            XCTAssertTrue(app.control(withIdentifier: "settings-meeting-reminder").exists)
            for token in ["date", "time", "seq", "weekday"] {
                XCTAssertTrue(app.control(withIdentifier: "settings-title-token-\(token)").exists, token)
            }
            XCTAssertTrue(app.control(withIdentifier: "settings-title-template").exists)
            XCTAssertTrue(app.buttons["settings-title-help"].exists)
            let dateToken = app.buttons["settings-title-token-date"]
            XCTAssertFalse(dateToken.label.contains("{date}"))
            XCTAssertTrue(app.control(withIdentifier: "settings-title-reset").exists)
            let appearancePicker = app.control(withIdentifier: "settings-surface-appearance-picker")
            XCTAssertTrue(
                appearancePicker.exists,
                "General settings must expose the surface appearance picker")
            attachElementScreenshot(
                of: window, named: "pr-settings-general-\(surface)-\(style.lowercased())")
            finishUITestApplication(app)
        }
    }

    @MainActor
    func testSyncPaneKeepsOptInAndExistingLibrarySeparate() throws {
        let app = try XCUIApplication.portavoz(
            openSettings: true,
            simulateSyncUnsupportedFormat: true)
        app.launchPortavoz()
        defer { finishUITestApplication(app) }

        openCategory(
            "settings-category-data",
            revealing: "settings-spotlight-level-picker",
            in: app)
        XCTAssertTrue(
            app.control(withIdentifier: "settings-spotlight-level-picker").waitForExistenceFast(timeout: 5),
            "Data & privacy must offer the Spotlight indexing level picker")
        attachScreenshot(of: app, named: "pr-app-spotlight-privacy")

        openCategory(
            "settings-category-data",
            revealing: "settings-sync-status",
            in: app)

        XCTAssertTrue(
            app.staticTexts["settings-sync-status"].waitForExistenceFast(timeout: 5),
            "the sync pane must show truthful local-only status before opt-in")
        let enable = app.buttons["settings-sync-enable"]
        XCTAssertTrue(
            enable.waitForExistenceFast(timeout: 5),
            "a local-only library must require an explicit Enable action")
        XCTAssertFalse(app.buttons["settings-sync-seed"].exists)

        enable.click()

        XCTAssertTrue(
            app.buttons["settings-sync-now"].waitForExistenceFast(timeout: 5),
            "enablement must reveal a manual sync action")
        XCTAssertTrue(
            app.buttons["settings-sync-seed"].waitForExistenceFast(timeout: 5),
            "existing meetings must remain a separate explicit action")
        let enabledSync = try app.snapshot()
        _ = try uiSnapshotElement("settings-sync-pause", type: .button, in: enabledSync)
        _ = try uiSnapshotElement("settings-sync-remove", type: .button, in: enabledSync)
        attachScreenshot(of: app, named: "band-6c-cloud-sync")

        for (action, dialog) in [("seed", "include-existing"), ("remove", "remove-device")] {
            app.buttons["settings-sync-\(action)"].click()
            let cancel = app.buttons["settings-sync-\(dialog)-cancel"]
            XCTAssertTrue(cancel.waitForExistenceFast(timeout: 5))
            XCTAssertTrue(app.buttons["settings-sync-\(dialog)-confirm"].exists)
            cancel.click()
            XCTAssertTrue(cancel.waitForDisappearance(timeout: 5))
        }

        app.buttons["settings-sync-now"].click()
        let detail = app.staticTexts["settings-sync-status-detail"]
        XCTAssertTrue(
            waitForUITestCondition(timeout: 5) {
                [detail.label, detail.value as? String ?? ""].contains(
                    "1 synced meeting needs another version of Portavoz to open.")
            },
            "a meeting this version cannot read must be explained")
        XCTAssertFalse(
            app.buttons["settings-sync-retry"].exists,
            "trying again cannot make an unknown format readable")
        attachScreenshot(of: app, named: "pr-sync-unsupported-format")

        app.buttons["settings-sync-now"].click()
        XCTAssertTrue(
            waitForUITestCondition(timeout: 5) {
                [detail.label, detail.value as? String ?? ""].contains(
                    "iCloud data was deleted in Settings. Turn sync back on to upload new changes.")
            },
            "sync that stopped because its iCloud data was deleted must say so")
        XCTAssertTrue(enable.exists, "uploading again must require an explicit Enable action")
        attachScreenshot(of: app, named: "pr-sync-purged")
    }

    @MainActor
    func testDataPaneExportsARedactedSupportFileAndAReadableBackup() throws {
        let destination = try UITestStorage.makeDirectory().appendingPathComponent("support.json")
        let app = try XCUIApplication.portavoz(seedDemo: true, openSettings: true)
        app.launchEnvironment["PORTAVOZ_UI_TEST_DIAGNOSTICS_PATH"] = destination.path
        let directory = try UITestStorage.makeDirectory()
        app.launchEnvironment["PORTAVOZ_UI_TEST_BACKUP_FOLDER"] = directory.path
        app.launchPortavoz()
        defer { finishUITestApplication(app) }

        openCategory(
            "settings-category-data",
            revealing: "settings-export-diagnostics",
            in: app)

        let export = app.buttons["settings-export-diagnostics"]
        XCTAssertTrue(
            export.waitForExistenceFast(timeout: 5),
            "the Data & privacy pane must offer an explicit redacted support export")
        XCTAssertTrue(app.staticTexts["settings-diagnostics-host-disclosure"].exists)
        export.click()
        XCTAssertTrue(
            app.staticTexts["settings-diagnostics-status"].waitForExistenceFast(timeout: 10),
            "the export must confirm that no meeting content was included")
        XCTAssertTrue(FileManager.default.fileExists(atPath: destination.path))
        let text = try String(contentsOf: destination, encoding: .utf8)
        XCTAssertTrue(text.contains("\"formatVersion\" : 3"))
        let report = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
        let environment = try XCTUnwrap(report["environment"] as? [String: Any])
        let host = try XCTUnwrap(environment["host"] as? [String: Any])
        XCTAssertGreaterThan(try XCTUnwrap(host["physicalMemoryBytes"] as? UInt64), 0)
        XCTAssertNotNil(host["thermalState"])
        XCTAssertNotNil(host["processFootprintBytes"])
        XCTAssertNotNil(host["processCPUSeconds"])
        XCTAssertEqual((host["modelResidency"] as? [Any])?.count, 5)
        XCTAssertTrue(text.contains("\"audioAssets\""))
        XCTAssertTrue(text.contains("\"transcript\""))
        XCTAssertFalse(text.contains("relativePath"))
        XCTAssertFalse(text.contains("sha256"))
        XCTAssertFalse(text.contains("Revisemos el presupuesto de transcripción."))
        attachScreenshot(of: app, named: "band-3i-redacted-support-export")

        openCategory(
            "settings-category-data",
            revealing: "settings-export-all-button",
            in: app)

        let backup = app.buttons["settings-export-all-button"]
        XCTAssertTrue(backup.waitForExistenceFast(timeout: 5))
        backup.click()
        let status = app.staticTexts["settings-backup-status"]
        XCTAssertTrue(
            status.waitForExistenceFast(timeout: 15),
            "the backup must finish with a visible result")
        let expectedStatus = UITestLocale.environmentLocale == "es"
            ? "1 reunión exportada."
            : "1 meeting exported."
        XCTAssertTrue(
            app.staticTexts[expectedStatus].exists,
            "the completion copy must use the locale-correct singular form")

        let markdownFiles = try FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: nil)
            .filter { $0.pathExtension.lowercased() == "md" }
        XCTAssertFalse(markdownFiles.isEmpty)
        let exportedText = try markdownFiles.map {
            try String(contentsOf: $0, encoding: .utf8)
        }.joined(separator: "\n")
        XCTAssertTrue(exportedText.contains("# Test meeting"))
        XCTAssertTrue(exportedText.contains("Revisemos el presupuesto de transcripción."))
        attachScreenshot(of: app, named: "band-6c4-markdown-backup")
    }
    @MainActor
    func testIntelligencePaneCreatesACustomStructure() throws {
        // The Intelligence pane lets you author your own summary structures;
        // "Add structure" opens the editor sheet and Tab traverses out of sections.
        let app = try XCUIApplication.portavoz(openSettings: true)
        app.launchArguments += XCUIApplication.appearanceArguments(dark: false)
        app.launchArguments += ["-summaryEngine", "ollama"]
        app.launchPortavoz()
        defer { finishUITestApplication(app) }

        openCategory(
            "settings-category-intelligence",
            revealing: "settings-add-structure",
            in: app)
        XCTAssertTrue(app.control(withIdentifier: "settings-ollama-detect").waitForExistenceFast(timeout: 5))
        XCTAssertTrue(app.control(withIdentifier: "settings-apuntador-user-name").exists)

        let add = app.buttons["settings-add-structure"]
        XCTAssertTrue(
            add.waitForExistenceFast(timeout: 5),
            "the Intelligence pane must offer the custom-structure creator")
        add.click()

        let nameField = app.textFields["structure-name"]
        XCTAssertTrue(
            nameField.waitForExistenceFast(timeout: 5),
            "Add structure must open the editor sheet with a name field")
        XCTAssertTrue(app.control(withIdentifier: "structure-instructions").exists)
        XCTAssertTrue(app.control(withIdentifier: "structure-cancel").exists)
        let save = app.buttons["structure-save"]
        XCTAssertTrue(save.exists)
        XCTAssertFalse(save.isEnabled)

        nameField.click()
        typeText("Brief Check", in: app, modalAnchor: "structure-name")
        XCTAssertTrue(waitForUITestCondition(timeout: 5) { save.isEnabled })
        typeKey(.tab, modifierFlags: [], in: app, modalAnchor: "structure-name")
        typeKey(.tab, modifierFlags: .capsLock, in: app, modalAnchor: "structure-name")
        typeText("Concise bullets", in: app, modalAnchor: "structure-name")
        let instructions = app.control(withIdentifier: "structure-instructions")
        XCTAssertTrue(waitForUITestCondition(timeout: 5) {
            ((instructions.value as? String) ?? "").contains("Concise bullets")
        }, "Tab must move out of the sections editor into extra instructions")
        attachScreenshot(of: app, named: "pr-custom-structure-light")
        typeKey(.escape, modifierFlags: [], in: app, modalAnchor: "structure-name")
        XCTAssertTrue(nameField.waitForDisappearance(timeout: 5))
    }

    @MainActor
    func testAudioPaneOffersCaptureSourceControls() throws {
        // Capture control (field feedback): pick your mic and what to record
        // for the other side, independent of AirPods.
        let app = try XCUIApplication.portavoz(openSettings: true)
        app.launchPortavoz()
        defer { finishUITestApplication(app) }

        openCategory(
            "settings-category-audio",
            revealing: "settings-mic-device",
            in: app)

        XCTAssertTrue(
            app.control(withIdentifier: "settings-mic-device").waitForExistenceFast(timeout: 5),
            "the Audio pane must offer a microphone picker")
        XCTAssertTrue(
            app.control(withIdentifier: "settings-capture-mode").waitForExistenceFast(timeout: 5),
            "the Audio pane must offer a capture-source picker")
        let callSafePolicy = app.control(withIdentifier: "settings-call-safe-capture")
        XCTAssertTrue(
            callSafePolicy.waitForStableFrame(),
            "the Audio pane must expose a stable always-on call-safe capture policy")
        // Reopen the real scene: restoration must not undo the placement
        // established on first presentation, and receipt routing still owns it.
        typeKey("w", modifierFlags: .command, in: app)
        XCTAssertTrue(app.buttons["settings-category-general"].waitForDisappearance(timeout: 5))
        XCTAssertTrue(app.openSettingsWindow())
        let reopenedGeneral = app.control(withIdentifier: "settings-category-general")
        XCTAssertGreaterThanOrEqual(reopenedGeneral.frame.minX, 0)
        XCTAssertGreaterThanOrEqual(reopenedGeneral.frame.minY, 0)
        openCategory(
            "settings-category-audio",
            revealing: "settings-mic-device",
            in: app)
        XCTAssertTrue(callSafePolicy.waitForStableFrame())
        attachScreenshot(of: app, names: ["call-safe-audio-settings", "pr-audio-settings"])
    }

    @MainActor
    func testIntegrationsFlagsAPlainHTTPRemoteBYOKEndpoint() throws {
        let app = try XCUIApplication.portavoz(openSettings: true)
        app.launchEnvironment["PORTAVOZ_UI_TEST_DEFAULTS"] =
            #"{"byokEndpoint":"http://192.168.1.20:11434/v1"}"#
        app.launchPortavoz()
        defer { finishUITestApplication(app) }

        XCTAssertTrue(app.openSettingsCategory(
            "settings-category-skills", revealing: "settings-byok-endpoint"))
        let warning = app.control(withIdentifier: "settings-byok-endpoint-insecure")
        XCTAssertTrue(
            warning.waitForExistenceFast(timeout: 5),
            "a saved remote http:// endpoint must say why BYOK is off")
        for identifier in [
            "settings-byok-model",
            "settings-byok-list-models",
            "settings-byok-key",
            "settings-byok-save",
            "settings-byok-enabled"
        ] {
            XCTAssertTrue(app.control(withIdentifier: identifier).exists, identifier)
        }
        let modelField = app.control(withIdentifier: "settings-byok-model")
        XCTAssertNotEqual(modelField.placeholderValue, "gpt-4o-mini")
        XCTAssertFalse(app.control(withIdentifier: "settings-byok-list-models").isEnabled)
        for identifier in ["settings-github-token", "settings-github-save"] {
            XCTAssertTrue(app.control(withIdentifier: identifier).waitForExistenceFast(timeout: 5), identifier)
        }
        let settingsWindow = app.windows.containing(
            .any, identifier: "settings-category-list"
        ).firstMatch
        let settingsForm = settingsWindow.scrollViews.element(boundBy: 1)
        XCTAssertTrue(
            warning.revealVertically(
                in: settingsForm,
                maximumStep: max(settingsForm.frame.height, 240)),
            "the BYOK HTTPS warning must be scrolled into view before capturing UI evidence")
        attachScreenshot(of: app, named: "pr-byok-endpoint-insecure")
    }

    @MainActor
    func testIntegrationsShowsBYOKReasoningBudgetNoticeOnceAndDismisses() throws {
        let app = try XCUIApplication.portavoz(openSettings: true)
        app.launchEnvironment["PORTAVOZ_UI_TEST_DEFAULTS"] =
            #"{"byokReasoningBudgetNotice":"pending"}"#
        app.launchPortavoz()
        defer { finishUITestApplication(app) }

        XCTAssertTrue(app.openSettingsCategory(
            "settings-category-skills", revealing: "settings-byok-endpoint"))
        let notice = app.control(withIdentifier: "settings-byok-reasoning-notice")
        let dismiss = app.control(withIdentifier: "settings-byok-reasoning-notice-dismiss")
        XCTAssertTrue(
            notice.waitForExistenceFast(timeout: 5),
            "a pending BYOK reasoning-budget fallback must surface the one-time Settings notice")
        XCTAssertTrue(dismiss.exists)

        let settingsWindow = app.windows.containing(
            .any, identifier: "settings-category-list"
        ).firstMatch
        let settingsForm = settingsWindow.scrollViews.element(boundBy: 1)
        XCTAssertTrue(
            notice.revealVertically(
                in: settingsForm,
                maximumStep: max(settingsForm.frame.height, 240)),
            "the BYOK reasoning notice must be scrolled into view before capturing UI evidence")
        attachScreenshot(of: app, named: "pr-byok-reasoning-notice")

        XCTAssertTrue(
            dismiss.waitForHittable(timeout: 5),
            "the BYOK reasoning notice Dismiss button must be hittable")
        dismiss.click()
        XCTAssertTrue(
            notice.waitForDisappearance(timeout: 5),
            "dismissing the BYOK reasoning notice must hide it")
    }

    @MainActor
    func testVoicePaneOffersTheMirrorOptIn() throws {
        // The post-meeting mirror (6a-2) lives in General; local voice enrollment
        // stays in Intelligence.
        let app = try XCUIApplication.portavoz(openSettings: true)
        app.launchPortavoz()
        defer { finishUITestApplication(app) }

        openCategory(
            "settings-category-general",
            revealing: "settings-mirror-after-meeting",
            in: app)
        let mirror = app.control(withIdentifier: "settings-mirror-after-meeting")
        XCTAssertTrue(
            mirror.waitForExistenceFast(timeout: 5),
            "General must offer the post-meeting mirror opt-in")

        openCategory(
            "settings-category-intelligence",
            revealing: "settings-voice-enroll",
            in: app)
        let enroll = app.control(withIdentifier: "settings-voice-enroll")
        XCTAssertTrue(
            enroll.exists,
            "a disposable library must expose local voice enrollment")
        let settingsWindow = app.windows.containing(
            .any, identifier: "settings-category-list"
        ).firstMatch
        let settingsForm = settingsWindow.scrollViews.element(boundBy: 1)
        XCTAssertTrue(
            enroll.revealVertically(
                in: settingsForm,
                maximumStep: max(settingsForm.frame.height, 240)),
            "local voice enrollment must be visible before capturing UI evidence")
        attachScreenshot(of: app, named: "local-voice-enrollment")
    }

    @MainActor
    func testUnreadableVoiceStorageStaysVisibleAndOffersExplicitRecovery() throws {
        let app = try XCUIApplication.portavoz(openSettings: true)
        app.launchArguments.append("-simulate-voice-storage-unavailable")
        app.launchPortavoz()
        defer { finishUITestApplication(app) }

        openCategory(
            "settings-category-intelligence",
            revealing: "settings-voice-storage-error",
            in: app)
        XCTAssertTrue(app.staticTexts["settings-voice-storage-error"].exists)
        XCTAssertTrue(app.buttons["settings-voice-storage-retry"].exists)
        XCTAssertTrue(app.buttons["settings-voice-storage-reset"].exists)

        XCTAssertTrue(app.openSettingsCategory(
            "settings-category-intelligence",
            revealing: "settings-remembered-voices-error"))
        XCTAssertTrue(app.staticTexts["settings-remembered-voices-error"].exists)
        XCTAssertTrue(app.buttons["settings-remembered-voices-retry"].exists)
        XCTAssertTrue(app.buttons["settings-remembered-voices-delete-all"].exists)
        attachScreenshot(of: app, named: "voice-storage-recovery")

        app.buttons["settings-remembered-voices-delete-all"].click()
        XCTAssertTrue(
            app.staticTexts["settings-remembered-voices-error"]
                .waitForDisappearance(timeout: 5))
        openCategory(
            "settings-category-intelligence",
            revealing: "settings-voice-storage-reset",
            in: app)
        app.buttons["settings-voice-storage-reset"].click()
        XCTAssertTrue(
            app.control(withIdentifier: "settings-voice-enroll")
                .waitForExistenceFast(timeout: 5))
        finishUITestApplication(app)

        let consentApp = try XCUIApplication.portavoz(openSettings: true)
        consentApp.launchArguments.append("-simulate-remembered-voices")
        consentApp.launchPortavoz()
        defer { finishUITestApplication(consentApp) }

        openCategory(
            "settings-category-intelligence",
            revealing: "settings-remembered-voices-auto-name",
            in: consentApp)
        XCTAssertTrue(consentApp.control(withIdentifier: "settings-remembered-voices-auto-name").exists)
        XCTAssertTrue(consentApp.staticTexts["settings-remembered-voice-unconsented-Ana"].exists)
        let confirmAna = consentApp.buttons["settings-remembered-voice-confirm-Ana"]
        XCTAssertTrue(confirmAna.exists)
        XCTAssertTrue(confirmAna.label.contains("Ana"))
        let forgetAna = consentApp.buttons["settings-remembered-voice-forget-Ana"]
        XCTAssertTrue(forgetAna.exists)
        XCTAssertTrue(forgetAna.label.contains("Ana"))
        let expiringLabel = consentApp.staticTexts["settings-remembered-voice-expiring-Carlos"]
        XCTAssertTrue(expiringLabel.exists)
        let settingsWindow = consentApp.windows.containing(
            .any, identifier: "settings-category-list"
        ).firstMatch
        let settingsForm = settingsWindow.scrollViews.element(boundBy: 1)
        XCTAssertTrue(
            expiringLabel.revealVertically(
                in: settingsForm,
                maximumStep: max(settingsForm.frame.height, 240)),
            "remembered voices consent controls must be scrolled into view before capturing UI evidence")
        attachScreenshot(of: consentApp, named: "pr-consent-remembered-voices")

        consentApp.buttons["settings-remembered-voice-confirm-Ana"].click()
        let confirm = consentApp.buttons["voice-consent-confirm"]
        XCTAssertTrue(confirm.waitForExistenceFast(timeout: 5))
        XCTAssertFalse(confirm.isEnabled, "nothing is saved before the user confirms consent")
        XCTAssertTrue(consentApp.control(withIdentifier: "voice-consent-retention").exists)
        consentApp.control(withIdentifier: "voice-consent-checkbox").click()
        XCTAssertTrue(waitForUITestCondition(timeout: 5) { confirm.isEnabled })
        attachScreenshot(of: consentApp, named: "pr-consent-sheet")
        consentApp.buttons["voice-consent-cancel"].click()
        XCTAssertTrue(confirm.waitForDisappearance(timeout: 5))

        forgetAna.click()
        let forgetConfirm = consentApp.buttons["settings-remembered-voice-forget-confirm"]
        XCTAssertTrue(forgetConfirm.waitForExistenceFast(timeout: 5), "forgetting a voice asks first")
        XCTAssertTrue(consentApp.buttons["settings-remembered-voice-forget-cancel"].exists)
    }

    @MainActor
    func testLanguageToggleSwitchesVisibleTextWithoutRelaunch() throws {
        // The standalone Settings window (⌘,), not the test sheet: the sheet
        // clips the trailing-edge toggle, the real window lays it out fully.
        let app = try XCUIApplication.portavoz(
            openSettings: true,
            launchLocale: "en")
        app.launchPortavoz()
        defer { finishUITestApplication(app) }

        let systemToggle = app.control(withIdentifier: "settings-language-system-toggle")
        XCTAssertTrue(systemToggle.waitForExistenceFast(timeout: 10))
        XCTAssertTrue(app.staticTexts["Use system language"].exists)

        systemToggle.click()  // manual English by default
        let languagePicker = app.control(withIdentifier: "settings-language-picker")
        XCTAssertTrue(languagePicker.waitForExistenceFast(timeout: 5))
        languagePicker.coordinate(withNormalizedOffset: CGVector(dx: 0.75, dy: 0.5)).click()
        // The whole UI re-localizes live: the pane label AND a nav category.
        XCTAssertTrue(app.staticTexts["Usar idioma del sistema"].waitForExistenceFast(timeout: 5))
        XCTAssertEqual(app.buttons["settings-category-audio"].label, "Audio y transcripción")

        systemToggle.click()  // back to launch/system English
        XCTAssertTrue(app.staticTexts["Use system language"].waitForExistenceFast(timeout: 5))
        XCTAssertEqual(app.buttons["settings-category-audio"].label, "Audio & transcription")
    }

    @MainActor
    func testIntelligencePaneShowsFourMLXProfilesAndAllowsSelection() throws {
        let app = try XCUIApplication.portavoz(openSettings: true)
        app.launchEnvironment["PORTAVOZ_UI_TEST_DEFAULTS"] =
            #"{"summaryEngine":"mlx"}"#
        app.launchPortavoz()
        defer { finishUITestApplication(app) }

        openCategory(
            "settings-category-intelligence",
            revealing: "settings-mlx-select-compact",
            in: app)

        for suffix in ["compact", "balanced", "pro-24", "pro-max"] {
            XCTAssertTrue(
                app.buttons["settings-mlx-select-\(suffix)"].waitForExistenceFast(timeout: 5),
                "expected MLX profile selector \(suffix)")
            XCTAssertTrue(
                app.buttons["settings-mlx-download-\(suffix)"].waitForExistenceFast(timeout: 5),
                "expected download action for uninstalled MLX profile \(suffix)")
        }
        // Automation pins a 16 GB Mac: Balanced is the default with nothing
        // downloaded, and weights too large for that memory cannot download.
        XCTAssertTrue(app.buttons["settings-mlx-select-balanced"].waitForSelection(timeout: 5))
        XCTAssertFalse(
            ((app.buttons["settings-mlx-select-balanced"].value as? String) ?? "").isEmpty,
            "the selector must announce its download status to VoiceOver")
        XCTAssertTrue(app.buttons["settings-mlx-download-balanced"].isEnabled)
        for suffix in ["pro-24", "pro-max"] {
            XCTAssertFalse(app.buttons["settings-mlx-download-\(suffix)"].isEnabled, suffix)
            XCTAssertTrue(
                app.control(withIdentifier: "settings-mlx-memory-\(suffix)").waitForExistenceFast(timeout: 5),
                suffix)
        }

        app.buttons["settings-mlx-select-compact"].click()
        XCTAssertTrue(app.buttons["settings-mlx-select-compact"].waitForSelection(timeout: 5))
        XCTAssertFalse(app.buttons["settings-mlx-select-balanced"].isSelected)
        XCTAssertTrue(app.control(withIdentifier: "settings-mlx-pending-compact").waitForExistenceFast(timeout: 5))
        attachScreenshot(of: app, named: "pr-settings-mlx-tiers")
    }

    @MainActor
    func testMLXDownloadPausesResumesAndCancelsWhileTheInstalledModelStaysActive() throws {
        let app = try XCUIApplication.portavoz(simulateNoAppleIntelligence: true, openSettings: true)
        app.launchArguments.append("-enable-mlx-download-fixture")
        app.launchEnvironment["PORTAVOZ_UI_TEST_DEFAULTS"] =
            #"{"summaryEngine":"mlx","selectedMLXModelID":"qwen3.5-35b-a3b-4bit"}"#
        app.launchPortavoz()
        defer { finishUITestApplication(app) }

        openCategory(
            "settings-category-intelligence",
            revealing: "settings-mlx-select-compact",
            in: app)
        let maximum = app.buttons["settings-mlx-select-pro-max"]
        let balanced = app.buttons["settings-mlx-select-balanced"]
        XCTAssertTrue(maximum.waitForSelection(timeout: 5), "the installed model stays active")
        XCTAssertTrue(app.buttons["settings-mlx-delete-compact"].waitForExistenceFast(timeout: 5))

        // Automation pins a 16 GB Mac, so the installed Maximum asks to move.
        XCTAssertTrue(app.control(withIdentifier: "settings-mlx-migration-banner").waitForExistenceFast(timeout: 5))
        attachScreenshot(of: app, named: "pr-settings-mlx-migration")
        let switchModel = app.buttons["settings-mlx-switch-recommended"]
        switchModel.click()
        XCTAssertTrue(balanced.waitForSelection(timeout: 5))
        XCTAssertTrue(waitForUITestCondition(timeout: 5) { !switchModel.exists })
        XCTAssertTrue(app.control(withIdentifier: "settings-mlx-pending-balanced").waitForExistenceFast(timeout: 5))

        app.buttons["settings-mlx-download-balanced"].click()
        let pause = app.buttons["settings-mlx-pause-balanced"]
        XCTAssertTrue(pause.waitForExistenceFast(timeout: 5))
        XCTAssertTrue(app.buttons["settings-mlx-cancel-balanced"].exists)
        XCTAssertTrue(app.control(withIdentifier: "settings-mlx-progress-balanced").waitForExistenceFast(timeout: 5))
        XCTAssertTrue(app.buttons["settings-mlx-delete-compact"].isEnabled,
                      "other models stay deletable during a download")
        XCTAssertFalse(app.buttons["settings-mlx-download-compact"].exists)

        pause.click()
        let resume = app.buttons["settings-mlx-resume-balanced"]
        XCTAssertTrue(resume.waitForExistenceFast(timeout: 5))
        XCTAssertTrue(app.control(withIdentifier: "settings-mlx-paused-balanced").waitForExistenceFast(timeout: 5))
        attachScreenshot(of: app, named: "pr-settings-mlx-paused")

        XCTAssertTrue(waitForUITestCondition(timeout: 5) { resume.isEnabled })
        resume.click()
        XCTAssertTrue(pause.waitForExistenceFast(timeout: 5))

        app.buttons["settings-mlx-cancel-balanced"].click()
        let download = app.buttons["settings-mlx-download-balanced"]
        XCTAssertTrue(download.waitForExistenceFast(timeout: 5))
        XCTAssertTrue(maximum.waitForSelection(timeout: 5), "cancel returns to the active model")
        XCTAssertTrue(waitForUITestCondition(timeout: 5) { download.isEnabled })

        // Maximum is over the live cap; without Apple Intelligence only Compact answers live.
        let liveNote = app.control(withIdentifier: "settings-mlx-live-needs-compact")
        XCTAssertFalse(liveNote.exists)
        app.buttons["settings-mlx-delete-compact"].click()
        XCTAssertTrue(liveNote.waitForExistenceFast(timeout: 5))
        attachScreenshot(of: app, named: "pr-settings-mlx-live-note")
    }

    @MainActor
    func testDataPaneSearchHistoryToggleAndClear() throws {
        let app = try XCUIApplication.portavoz(seedDemo: true)
        app.launchPortavoz()
        defer { finishUITestApplication(app) }

        XCTAssertTrue(app.waitForSeededLibraryToSettle(timeout: 30))

        let search = app.textFields["library-search-field"]
        XCTAssertTrue(search.waitForHittable(timeout: 5))
        search.click()
        typeText("presupuesto", in: app)
        XCTAssertTrue(search.waitForValue("presupuesto", timeout: 5))
        typeKey(.return, modifierFlags: [], in: app)

        typeKey(",", modifierFlags: .command, in: app)
        openCategory(
            "settings-category-data",
            revealing: "settings-search-history-toggle",
            in: app)

        let toggle = app.control(withIdentifier: "settings-search-history-toggle")
        XCTAssertTrue(toggle.waitForEnabled(timeout: 5))
        XCTAssertTrue(Self.isOn(toggle))

        let count = app.staticTexts["settings-search-history-count"]
        // macOS exposes static text through its value, not its label.
        XCTAssertTrue(waitForUITestCondition(timeout: 5) { (count.value as? String)?.contains("1") == true })

        let clear = app.buttons["settings-search-history-clear"]
        XCTAssertTrue(clear.waitForEnabled(timeout: 5))

        toggle.click()
        let disableAndClear = app.buttons["settings-search-history-disable-and-clear"]
        let disableAndKeep = app.buttons["settings-search-history-disable-and-keep"]
        XCTAssertTrue(disableAndClear.waitForExistenceFast(timeout: 5))
        XCTAssertTrue(disableAndKeep.waitForExistenceFast(timeout: 5))
        XCTAssertTrue(app.buttons["settings-search-history-disable-cancel"].exists)
        // The PR artifact keeps the first six names in order, which the pr-data- one reaches.
        attachScreenshot(
            of: app, names: ["pr-settings-search-history-turn-off", "pr-data-search-history-turn-off"])

        disableAndKeep.click()
        XCTAssertTrue(
            waitForUITestCondition(timeout: 5) { !Self.isOn(toggle) },
            "Turn off and keep must disable persistence")
        XCTAssertTrue(
            waitForUITestCondition(timeout: 5) { (count.value as? String)?.contains("kept until cleared") == true },
            "kept saved searches must say they remain until cleared")
        XCTAssertTrue(clear.isEnabled)
        attachScreenshot(of: app, named: "pr-settings-search-history")

        clear.click()
        XCTAssertTrue(
            waitForUITestCondition(timeout: 5) { !clear.isEnabled },
            "Clear must disable once kept saved searches are erased")
        XCTAssertTrue(
            waitForUITestCondition(timeout: 5) { (count.value as? String) == "No saved searches." },
            "Clear must report No saved searches.")
        XCTAssertFalse(Self.isOn(toggle), "Clear must keep persistence turned off")

        // A search saved after leaving Settings asks again on the way back.
        toggle.click()
        XCTAssertTrue(waitForUITestCondition(timeout: 5) { Self.isOn(toggle) })
        typeKey("w", modifierFlags: .command, in: app)

        XCTAssertTrue(search.waitForHittable(timeout: 5))
        search.click()
        typeKey(.return, modifierFlags: [], in: app)

        typeKey(",", modifierFlags: .command, in: app)
        if !toggle.waitForExistenceFast(timeout: 2) {
            openCategory(
                "settings-category-data",
                revealing: "settings-search-history-toggle",
                in: app)
        }
        XCTAssertTrue(toggle.waitForEnabled(timeout: 5))
        XCTAssertTrue(waitForUITestCondition(timeout: 5) { (count.value as? String)?.contains("1") == true })

        toggle.click()
        XCTAssertTrue(disableAndClear.waitForExistenceFast(timeout: 5))
        disableAndClear.click()
        XCTAssertTrue(
            waitForUITestCondition(timeout: 5) { !Self.isOn(toggle) },
            "Turn off and clear must disable persistence")
        XCTAssertTrue(
            waitForUITestCondition(timeout: 5) { !clear.isEnabled },
            "Turn off and clear must empty saved history and disable Clear")
        XCTAssertTrue(
            waitForUITestCondition(timeout: 5) { (count.value as? String) == "No saved searches." },
            "Turn off and clear must report No saved searches.")
    }

    @MainActor
    func testSettingsSidebarKeyboardNavigationAndVoiceOverLabels() throws {
        let app = try XCUIApplication.portavoz(openSettings: true)
        app.launchArguments += XCUIApplication.appearanceArguments(dark: false)
        app.launchPortavoz()
        defer { finishUITestApplication(app) }

        let general = app.buttons["settings-category-general"]
        let audio = app.buttons["settings-category-audio"]
        XCTAssertTrue(general.waitForExistenceFast(timeout: 10))
        XCTAssertTrue(general.waitForSelection(timeout: 5))
        XCTAssertFalse(audio.isSelected)

        // Arrow keys walk categories directly once focus is on the sidebar.
        general.click()
        typeKey(.downArrow, modifierFlags: [], in: app)
        XCTAssertTrue(audio.waitForSelection(timeout: 5), "down arrow moves to Audio & transcription")
        XCTAssertFalse(general.isSelected)
        typeKey(.upArrow, modifierFlags: [], in: app)
        XCTAssertTrue(general.waitForSelection(timeout: 5), "up arrow returns to General")

        // Search filters down cleanly and offers an explicit clear control.
        let search = app.textFields["settings-search-field"]
        search.click()
        typeText("zzzz-no-match", in: app)
        XCTAssertTrue(app.staticTexts["settings-search-empty"].waitForExistenceFast(timeout: 5))
        let clear = app.buttons["settings-search-clear"]
        XCTAssertTrue(clear.waitForExistenceFast(timeout: 5))
        clear.click()
        XCTAssertTrue(general.waitForExistenceFast(timeout: 5))
        XCTAssertEqual((search.value as? String) ?? "", "")
        typeText("zzzz", in: app)
        XCTAssertTrue(clear.waitForExistenceFast(timeout: 5))
        typeKey(.escape, modifierFlags: .capsLock, in: app)
        XCTAssertTrue(clear.waitForDisappearance(timeout: 5), "Escape clears search with Caps Lock on")
        attachScreenshot(of: app, named: "pr-settings-light-accessibility")
    }

    @MainActor
    func testRecordingsPaneShowsAudioUsageAndCompressesExistingRecordings() throws {
        let app = try XCUIApplication.portavoz(seedDemo: true)
        app.launchPortavoz()
        defer { finishUITestApplication(app) }

        XCTAssertTrue(app.waitForSeededLibraryToSettle())
        XCTAssertTrue(app.openSettingsWindow())
        openCategory(
            "settings-category-data",
            revealing: "settings-recordings-audio-usage",
            in: app)

        let usage = app.control(withIdentifier: "settings-recordings-audio-usage")
        XCTAssertTrue(usage.waitForExistenceFast(timeout: 10))
        let excluded = app.control(withIdentifier: "settings-recordings-recent-excluded")
        XCTAssertTrue(excluded.waitForExistenceFast(timeout: 10))
        XCTAssertFalse(
            app.buttons["settings-recordings-compress-existing"].exists,
            "a just-recorded meeting must stay out of the one-click batch")
        let compressButton = app.buttons["settings-recordings-compress-recent"]
        XCTAssertTrue(compressButton.waitForExistenceFast(timeout: 10))
        let settingsWindow = app.windows.containing(
            .any, identifier: "settings-category-list"
        ).firstMatch
        let settingsForm = settingsWindow.scrollViews.element(boundBy: 1)
        XCTAssertTrue(
            app.buttons["settings-recordings-change"].revealVertically(
                in: settingsForm,
                maximumStep: max(settingsForm.frame.height, 240)),
            "Recordings controls must be scrolled into view before capturing UI evidence")
        attachScreenshot(of: app, named: "pr-settings-recordings-before-compress")

        compressButton.click()
        let confirm = app.buttons["settings-recordings-compress-recent-confirm"]
        let cancel = app.buttons["settings-recordings-compress-recent-cancel"]
        XCTAssertTrue(confirm.waitForExistenceFast(timeout: 5))
        attachScreenshot(of: app, named: "pr-settings-recordings-recent-confirm")
        cancel.click()
        XCTAssertTrue(confirm.waitForDisappearance(timeout: 5))
        XCTAssertTrue(excluded.exists, "cancelling must leave the recent audio untouched")

        compressButton.click()
        XCTAssertTrue(confirm.waitForExistenceFast(timeout: 5))
        confirm.click()
        let status = app.staticTexts["settings-recordings-compress-status"]
        XCTAssertTrue(status.waitForExistenceFast(timeout: 20))
        XCTAssertTrue(compressButton.waitForDisappearance(timeout: 10))
        attachScreenshot(of: app, named: "pr-settings-recordings-after-compress")
    }

    @MainActor
    func testRecordingsPaneWarnsWhenConfiguredCustomRootIsUnavailable() throws {
        let app = try XCUIApplication.portavoz(seedDemo: true)
        let audioRoot = URL(
            fileURLWithPath: try XCTUnwrap(app.launchEnvironment["PORTAVOZ_AUDIO_ROOT"]))
        try FileManager.default.createDirectory(at: audioRoot, withIntermediateDirectories: true)
        let missingRoot = audioRoot.appendingPathComponent("disconnected-external-drive").path
        try missingRoot.write(
            to: audioRoot.appendingPathComponent("recordings-root.txt"),
            atomically: true,
            encoding: .utf8)

        app.launchPortavoz()
        defer { finishUITestApplication(app) }

        XCTAssertTrue(app.waitForSeededLibraryToSettle())
        XCTAssertTrue(app.openSettingsWindow())
        openCategory(
            "settings-category-data",
            revealing: "settings-recordings-root-unavailable",
            in: app)

        let warning = app.control(withIdentifier: "settings-recordings-root-unavailable")
        XCTAssertTrue(warning.waitForExistenceFast(timeout: 10))
        let compressButton = app.buttons["settings-recordings-compress-recent"]
        XCTAssertTrue(
            compressButton.waitForExistenceFast(timeout: 10),
            "the seeded default-root meeting keeps the batch action visible")
        XCTAssertFalse(
            compressButton.isEnabled,
            "batch compression must stay disabled while configured custom root is unavailable")
        let settingsWindow = app.windows.containing(
            .any, identifier: "settings-category-list"
        ).firstMatch
        let settingsForm = settingsWindow.scrollViews.element(boundBy: 1)
        let changeButton = app.buttons["settings-recordings-change"]
        XCTAssertTrue(
            changeButton.revealVertically(
                in: settingsForm,
                maximumStep: max(settingsForm.frame.height, 240)),
            "Recordings root warning must be scrolled into view before capturing UI evidence")
        XCTAssertFalse(
            changeButton.isEnabled,
            "Change folder must stay disabled while the configured custom root is unavailable")
        let useDefault = app.buttons["settings-recordings-use-default"]
        XCTAssertTrue(
            useDefault.waitForExistenceFast(timeout: 5),
            "Use default folder must remain reachable as a recovery path while the custom root is unavailable")
        attachScreenshot(of: app, named: "pr-settings-recordings-root-unavailable")

        useDefault.click()
        let resetConfirm = app.buttons["settings-recordings-reset-confirm"]
        XCTAssertTrue(
            resetConfirm.waitForExistenceFast(timeout: 5),
            "resetting to default while the custom root is unavailable must ask for confirmation")
        let resetCancel = app.buttons["settings-recordings-reset-cancel"]
        XCTAssertTrue(resetCancel.exists)
        resetCancel.click()
        XCTAssertTrue(resetConfirm.waitForDisappearance(timeout: 5))
        XCTAssertTrue(warning.exists, "cancelling reset must leave the unavailable-root warning intact")
    }

    @MainActor
    func testRecordingsPaneConfirmsShorteningRetentionAndAppliesLengtheningImmediately() throws {
        let app = try XCUIApplication.portavoz(seedDemo: true)
        app.launchPortavoz()
        defer { finishUITestApplication(app) }

        XCTAssertTrue(app.waitForSeededLibraryToSettle())
        XCTAssertTrue(app.openSettingsWindow())
        openCategory(
            "settings-category-data",
            revealing: "settings-recordings-retention",
            in: app)

        let autoCompress = app.popUpButtons["settings-recordings-auto-compress"]
        let retention = app.popUpButtons["settings-recordings-retention"]
        XCTAssertTrue(autoCompress.waitForExistenceFast(timeout: 10))
        XCTAssertTrue(retention.waitForExistenceFast(timeout: 10))

        let settingsWindow = app.windows.containing(
            .any, identifier: "settings-category-list"
        ).firstMatch
        let settingsForm = settingsWindow.scrollViews.element(boundBy: 1)
        XCTAssertTrue(
            app.buttons["settings-recordings-change"].revealVertically(
                in: settingsForm,
                maximumStep: max(settingsForm.frame.height, 240)),
            "Recordings policy controls must be scrolled into view before interacting")
        attachScreenshot(of: app, named: "pr-settings-recordings-policies")

        // Enabling retention (Keep audio → After 30 days) must ask for confirmation.
        retention.click()
        let thirtyDays = app.menuItems["After 30 days"]
        XCTAssertTrue(thirtyDays.waitForExistenceFast(timeout: 5))
        thirtyDays.click()

        let confirm = app.buttons["settings-recordings-retention-confirm"]
        XCTAssertTrue(
            confirm.waitForExistenceFast(timeout: 5),
            "enabling audio deletion must present an explicit confirmation dialog")
        XCTAssertTrue(app.buttons["settings-recordings-retention-cancel"].exists)
        attachScreenshot(of: app, named: "pr-settings-recordings-retention-confirm")

        confirm.click()
        XCTAssertTrue(confirm.waitForDisappearance(timeout: 5))
        XCTAssertTrue(waitForUITestCondition(timeout: 5) {
            (retention.value as? String) == "After 30 days"
        })

        // Lengthening (After 30 days → After 90 days) applies directly with no confirmation.
        retention.click()
        let ninetyDays = app.menuItems["After 90 days"]
        XCTAssertTrue(ninetyDays.waitForExistenceFast(timeout: 5))
        ninetyDays.click()
        XCTAssertTrue(waitForUITestCondition(timeout: 5) {
            (retention.value as? String) == "After 90 days"
        })
        XCTAssertFalse(
            confirm.exists,
            "lengthening the retention window must not ask for confirmation")

        // Returning to Keep audio applies directly with no confirmation.
        retention.click()
        let keepAudio = app.menuItems["Keep audio"]
        XCTAssertTrue(keepAudio.waitForExistenceFast(timeout: 5))
        keepAudio.click()
        XCTAssertTrue(waitForUITestCondition(timeout: 5) {
            (retention.value as? String) == "Keep audio"
        })
        XCTAssertFalse(
            confirm.exists,
            "switching back to Keep audio must not ask for confirmation")
    }

    @MainActor
    func testRecordingsPaneAuditsAndCleansUpOldOrphanAudioFolder() throws {
        let app = try XCUIApplication.portavoz(seedDemo: true)
        app.launchArguments.append("-age-leftover-audio")
        let audioRoot = URL(
            fileURLWithPath: try XCTUnwrap(app.launchEnvironment["PORTAVOZ_AUDIO_ROOT"]))
        app.launchPortavoz()
        defer { finishUITestApplication(app) }

        // Wait for demo seeding first so prepareSeedAudio creates its own demo
        // folder instead of adopting our unreferenced orphan folder.
        XCTAssertTrue(app.waitForSeededLibraryToSettle())

        let agedOrphanDir = audioRoot.appendingPathComponent(
            "Audio/\(UUID().uuidString)", isDirectory: true)
        let freshUnreferencedDir = audioRoot.appendingPathComponent(
            "Audio/\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: agedOrphanDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: freshUnreferencedDir, withIntermediateDirectories: true)

        let agedFile = agedOrphanDir.appendingPathComponent("system.caf")
        try Data(repeating: 0x0B, count: 256_000).write(to: agedFile)

        let freshFile = freshUnreferencedDir.appendingPathComponent("system.caf")
        try Data(repeating: 0x0C, count: 64_000).write(to: freshFile)
        // The app audits two days ahead, so a recent file is dated there too.
        try FileManager.default.setAttributes(
            [.modificationDate: Date().addingTimeInterval(48 * 3_600)], ofItemAtPath: freshFile.path)

        XCTAssertTrue(app.openSettingsWindow())
        openCategory(
            "settings-category-data",
            revealing: "settings-recordings-clean-orphans",
            in: app)

        let cleanButton = app.buttons["settings-recordings-clean-orphans"]
        XCTAssertTrue(
            cleanButton.waitForExistenceFast(timeout: 10),
            "aged unreferenced audio folder must surface the orphan cleanup button")

        let settingsWindow = app.windows.containing(
            .any, identifier: "settings-category-list"
        ).firstMatch
        let settingsForm = settingsWindow.scrollViews.element(boundBy: 1)
        XCTAssertTrue(
            app.buttons["settings-recordings-change"].revealVertically(
                in: settingsForm,
                maximumStep: max(settingsForm.frame.height, 240)),
            "Recordings orphan cleanup control must be scrolled into view before capturing UI evidence")
        attachScreenshot(of: app, named: "pr-settings-recordings-orphans-before")

        cleanButton.click()
        let confirm = app.buttons["settings-recordings-clean-orphans-confirm"]
        XCTAssertTrue(
            confirm.waitForExistenceFast(timeout: 5),
            "cleaning leftover audio folders must require explicit confirmation")
        XCTAssertTrue(app.buttons["settings-recordings-clean-orphans-cancel"].exists)
        attachScreenshot(of: app, named: "pr-settings-recordings-orphans-confirm")

        confirm.click()
        let status = app.staticTexts["settings-recordings-orphans-status"]
        XCTAssertTrue(status.waitForExistenceFast(timeout: 15))
        XCTAssertTrue(cleanButton.waitForDisappearance(timeout: 10))
        attachScreenshot(of: app, named: "pr-settings-recordings-orphans-after")

        XCTAssertFalse(
            FileManager.default.fileExists(atPath: agedOrphanDir.path),
            "confirmed cleanup must move the aged orphan folder out of Audio")
        let trashed = audioRoot.appendingPathComponent(
            "scratch-trash/\(agedOrphanDir.lastPathComponent)/system.caf")
        XCTAssertTrue(
            FileManager.default.fileExists(atPath: trashed.path),
            "cleanup must keep the audio in the Trash instead of deleting it")
        XCTAssertTrue(
            FileManager.default.fileExists(atPath: freshFile.path),
            "folders modified within the 24-hour grace window must remain untouched")
    }

    @MainActor
    func testDataPaneShowsAndDeletesPreMigrationDatabaseBackups() throws {
        let storageDir = try UITestStorage.makeDirectory()
        let dbURL = storageDir.appendingPathComponent("portavoz.sqlite")
        let backupDir = storageDir.appendingPathComponent("pre-migration", isDirectory: true)
        try FileManager.default.createDirectory(at: backupDir, withIntermediateDirectories: true)

        let recentBackup = seedDatabaseBackup(in: backupDir, daysOld: 2, id: "11111111")
        let expiredBackup = seedDatabaseBackup(in: backupDir, daysOld: 20, id: "22222222")

        let app = try XCUIApplication.portavoz(openSettings: true)
        app.launchEnvironment["PORTAVOZ_UI_TEST_DATABASE_PATH"] = dbURL.path
        app.launchPortavoz()
        defer { finishUITestApplication(app) }

        openCategory(
            "settings-category-data",
            revealing: "settings-db-backups-summary",
            in: app)

        let summary = app.staticTexts["settings-db-backups-summary"]
        XCTAssertTrue(summary.waitForExistenceFast(timeout: 10))
        XCTAssertTrue(
            renderedText(of: summary).hasPrefix("1 backup · "),
            "expired backup must be pruned at launch, leaving only the 1 recent backup")
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: expiredBackup.path),
            "expired 20-day-old backup must be pruned on launch")
        XCTAssertTrue(
            FileManager.default.fileExists(atPath: recentBackup.path),
            "recent 2-day-old backup must stay on disk until deleted")
        XCTAssertTrue(app.control(withIdentifier: "settings-db-backups-row-0").waitForExistenceFast(timeout: 5))

        let deleteButton = app.buttons["settings-db-backups-delete"]
        XCTAssertTrue(deleteButton.waitForExistenceFast(timeout: 5))
        let settingsWindow = app.windows.containing(
            .any, identifier: "settings-category-list"
        ).firstMatch
        let settingsForm = settingsWindow.scrollViews.element(boundBy: 1)
        let footnote = app.staticTexts["settings-db-backups-footnote"]
        XCTAssertTrue(
            footnote.revealVertically(
                in: settingsForm,
                maximumStep: max(settingsForm.frame.height, 240)),
            "Database backups section must be scrolled fully into view before capturing UI evidence")
        attachScreenshot(of: app, named: "pr-backups-populated")

        deleteButton.click()
        let confirm = app.buttons["settings-db-backups-delete-confirm"]
        XCTAssertTrue(
            confirm.waitForExistenceFast(timeout: 5),
            "deleting pre-migration database backups must ask for confirmation")
        XCTAssertTrue(app.buttons["settings-db-backups-delete-cancel"].exists)
        attachScreenshot(of: app, named: "pr-backups-confirm")

        confirm.click()
        let empty = app.staticTexts["settings-db-backups-empty"]
        XCTAssertTrue(empty.waitForExistenceFast(timeout: 10))
        XCTAssertFalse(app.control(withIdentifier: "settings-db-backups-failure").exists)
        XCTAssertTrue(
            footnote.revealVertically(
                in: settingsForm,
                maximumStep: max(settingsForm.frame.height, 240)),
            "Database backups empty state and footnote must be visible in UI evidence")
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: recentBackup.path),
            "confirming Delete backups must remove the backup file from disk")
        attachScreenshot(of: app, named: "pr-backups-empty")

        // A copy with a meeting this library never had outlives the age limit.
        let otherBackup = seedDatabaseBackup(
            in: backupDir, daysOld: 20, id: "33333333", meetingID: UUID().uuidString)
        openCategory("settings-category-general", revealing: "settings-language-system-toggle", in: app)
        openCategory(
            "settings-category-data",
            revealing: "settings-db-backups-kept-other-meetings",
            in: app)
        XCTAssertTrue(FileManager.default.fileExists(atPath: otherBackup.path))
        XCTAssertTrue(
            footnote.revealVertically(
                in: settingsForm,
                maximumStep: max(settingsForm.frame.height, 240)))
        deleteButton.click()
        assertDeletionWarns("Some backups may have meetings that aren’t in this library. You can’t", in: app)
        app.buttons["settings-db-backups-delete-cancel"].click()
    }

    @MainActor
    func testDataPaneKeepsDatabaseBackupsWhileTheLibraryIsDamaged() throws {
        let storageDir = try UITestStorage.makeDirectory()
        let dbURL = storageDir.appendingPathComponent("portavoz.sqlite")
        let backupDir = storageDir.appendingPathComponent("pre-migration", isDirectory: true)
        try FileManager.default.createDirectory(at: backupDir, withIntermediateDirectories: true)
        // The app opens and migrates this file. Only the whole-file check reads the damaged second page.
        writeDatabase(at: dbURL, "CREATE TABLE damaged (value TEXT);")
        let file = try FileHandle(forWritingTo: dbURL)
        try file.seek(toOffset: 4_096)
        try file.write(contentsOf: Data(repeating: 0xFF, count: 512))
        try file.close()
        let backup = seedDatabaseBackup(in: backupDir, daysOld: 20, id: "11111111")

        let app = try XCUIApplication.portavoz(openSettings: true)
        app.launchEnvironment["PORTAVOZ_UI_TEST_DATABASE_PATH"] = dbURL.path
        app.launchPortavoz()
        defer { finishUITestApplication(app) }

        openCategory(
            "settings-category-data",
            revealing: "settings-db-backups-kept-damaged",
            in: app)
        XCTAssertFalse(app.control(withIdentifier: "settings-db-backups-failure").exists)
        XCTAssertTrue(FileManager.default.fileExists(atPath: backup.path))

        let settingsForm = app.windows.containing(.any, identifier: "settings-category-list")
            .firstMatch.scrollViews.element(boundBy: 1)
        XCTAssertTrue(
            app.staticTexts["settings-db-backups-footnote"].revealVertically(
                in: settingsForm,
                maximumStep: max(settingsForm.frame.height, 240)))
        attachScreenshot(of: app, named: "pr-backups-damaged")

        app.buttons["settings-db-backups-delete"].click()
        assertDeletionWarns("Your library is damaged, and one of these backups", in: app)
        app.buttons["settings-db-backups-delete-confirm"].click()
        XCTAssertTrue(app.staticTexts["settings-db-backups-empty"].waitForExistenceFast(timeout: 10))
        XCTAssertFalse(FileManager.default.fileExists(atPath: backup.path))
    }

    @MainActor
    private func assertDeletionWarns(_ warning: String, in app: XCUIApplication) {
        XCTAssertTrue(app.buttons["settings-db-backups-delete-confirm"].waitForExistenceFast(timeout: 5))
        XCTAssertTrue(
            app.staticTexts.matching(
                NSPredicate(format: "label CONTAINS %@ OR value CONTAINS %@", warning, warning)
            ).firstMatch.waitForExistenceFast(timeout: 5),
            "the confirmation must say what deleting the backups can lose")
    }

    /// Portavoz dates a backup by the UTC stamp in its name.
    private func seedDatabaseBackup(
        in folder: URL, daysOld: Double, id: String, meetingID: String? = nil
    ) -> URL {
        let stamp = ISO8601DateFormatter()
        stamp.formatOptions = [.withFullDate, .withTime, .withDashSeparatorInDate]
        let date = Date().addingTimeInterval(-daysOld * 86_400)
        let url = folder.appendingPathComponent("portavoz-v0074-\(stamp.string(from: date))-\(id).sqlite")
        writeDatabase(
            at: url,
            "CREATE TABLE meeting (id TEXT PRIMARY KEY);"
                + (meetingID.map { "INSERT INTO meeting VALUES ('\($0)');" } ?? ""))
        return url
    }

    private func writeDatabase(at url: URL, _ sql: String) {
        var database: OpaquePointer?
        defer { sqlite3_close(database) }
        XCTAssertEqual(sqlite3_open(url.path, &database), SQLITE_OK)
        XCTAssertEqual(sqlite3_exec(database, sql, nil, nil, nil), SQLITE_OK)
    }

    /// Settings lives in its own macOS window, so a category can exist while
    /// another app owns the foreground or its activation frame is still moving.
    @MainActor
    private func openCategory(
        _ identifier: String,
        revealing expectedControlIdentifier: String,
        in app: XCUIApplication
    ) {
        XCTAssertTrue(
            app.openSettingsCategory(
                identifier,
                revealing: expectedControlIdentifier),
            "the Settings category \(identifier) must reveal "
                + expectedControlIdentifier)
    }

    /// A macOS checkbox reports its state as "1"/1 through Accessibility.
    @MainActor
    private static func isOn(_ toggle: XCUIElement) -> Bool {
        (toggle.value as? Int) == 1 || (toggle.value as? String) == "1"
    }
}
