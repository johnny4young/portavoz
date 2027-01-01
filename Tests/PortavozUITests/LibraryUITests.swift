import XCTest

/// UI smoke tests (M11 tooling). These launch the real app under XCUITest so
/// we verify the UI renders without driving the screen by hand. Run with
/// `make test-ui`. The app honors `-use-temp-store` so a test run never
/// touches the real library.
final class LibraryUITests: PortavozUITestCase {
    @MainActor
    func testDatabaseLaunchFailureOffersSafeRecovery() throws {
        let scratch = try UITestStorage.makeDirectory()
        let recoveryRoot = scratch.appendingPathComponent("copies", isDirectory: true)
        let databaseURL = scratch.appendingPathComponent("failed.sqlite")
        let diagnosticsURL = scratch.appendingPathComponent("launch-diagnostics.json")
        try FileManager.default.createDirectory(
            at: recoveryRoot,
            withIntermediateDirectories: true)

        do {
            let app = try XCUIApplication.portavoz()
            app.launchArguments.append("-simulate-database-open-failure")
            app.launchEnvironment["PORTAVOZ_UI_TEST_DATABASE_PATH"] = databaseURL.path
            app.launchEnvironment["PORTAVOZ_UI_TEST_DATABASE_RECOVERY_DIRECTORY"] =
                recoveryRoot.path
            app.launchEnvironment["PORTAVOZ_UI_TEST_LAUNCH_DIAGNOSTICS_PATH"] =
                diagnosticsURL.path
            app.launchPortavoz()
            defer { finishUITestApplication(app) }

        let title = app.staticTexts["launch-recovery-title"]
        XCTAssertTrue(
            title.waitForExistenceFast(timeout: 15),
            "a database-open failure must render recovery instead of terminating")
        let expectedTitle = UITestLocale.environmentLocale == "es"
            ? "No se pudo abrir tu biblioteca"
            : "Your library couldn't be opened"
        XCTAssertEqual(renderedText(of: title), expectedTitle)
        XCTAssertFalse(app.buttons["library-new-recording-button"].exists)
        XCTAssertTrue(app.control(withIdentifier: "launch-recovery-file-evidence").exists)
        XCTAssertTrue(app.buttons["launch-recovery-retry"].exists)

        let originalDatabase = try Data(contentsOf: databaseURL)
        app.buttons["launch-recovery-save-copy"].click()
        let copyStatus = app.control(withIdentifier: "launch-recovery-copy-status")
        XCTAssertTrue(copyStatus.waitForExistenceFast(timeout: 15))
        let expectedCopyStatus = UITestLocale.environmentLocale == "es"
            ? "Copia de recuperación guardada"
            : "Recovery copy saved"
        XCTAssertTrue(
            try copyStatus.waitForLabelOrValue(expectedCopyStatus, timeout: 15))
        let destinationArtifacts = try FileManager.default.contentsOfDirectory(
            at: recoveryRoot,
            includingPropertiesForKeys: nil)
        let leakedStages = destinationArtifacts.filter {
            $0.lastPathComponent.hasPrefix(".portavoz-recovery-")
        }
        XCTAssertTrue(
            leakedStages.isEmpty,
            "recovery publication must not leak a hidden stage: \(leakedStages)")
        let copies = destinationArtifacts.filter { artifact in
            guard !artifact.lastPathComponent.hasPrefix(".") else { return false }
            let values = try? artifact.resourceValues(forKeys: [.isDirectoryKey])
            return values?.isDirectory == true
        }
        XCTAssertEqual(
            copies.count,
            1,
            "one activation must publish one visible recovery directory: \(copies)")
        let recoveryCopy = try XCTUnwrap(copies.first)
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: recoveryCopy.appendingPathComponent("portavoz.sqlite").path))
        XCTAssertEqual(try Data(contentsOf: databaseURL), originalDatabase)

        app.buttons["launch-recovery-export-diagnostics"].click()
        let diagnosticsStatus = app.control(
            withIdentifier: "launch-recovery-diagnostics-status")
        XCTAssertTrue(diagnosticsStatus.waitForExistenceFast(timeout: 15))
        let expectedDiagnosticsStatus = UITestLocale.environmentLocale == "es"
            ? "Diagnósticos de inicio guardados"
            : "Launch diagnostics saved"
        XCTAssertTrue(
            try diagnosticsStatus.waitForLabelOrValue(
                expectedDiagnosticsStatus,
                timeout: 15))
        let diagnostics = try String(contentsOf: diagnosticsURL, encoding: .utf8)
        XCTAssertFalse(diagnostics.contains(databaseURL.path))
        XCTAssertFalse(diagnostics.contains(databaseURL.lastPathComponent))
        XCTAssertTrue(diagnostics.contains(#""filePresent" : true"#))

        app.buttons["launch-recovery-retry"].click()
        XCTAssertTrue(
            title.waitForExistenceFast(timeout: 15),
            "a repeated failure must return to the bounded recovery state")
        XCTAssertFalse(app.buttons["library-new-recording-button"].exists)
            try app.requireDisposableMainWindowOnZeroScreen()
            attachScreenshot(of: app, named: "database-launch-recovery")
        }

        let newerSchemaApp = try XCUIApplication.portavoz()
        newerSchemaApp.launchArguments.append("-simulate-database-newer-schema")
        newerSchemaApp.launchEnvironment["PORTAVOZ_UI_TEST_DATABASE_PATH"] =
            scratch.appendingPathComponent("newer-schema.sqlite").path
        newerSchemaApp.launchPortavoz()
        defer { finishUITestApplication(newerSchemaApp) }

        let newerTitle = newerSchemaApp.staticTexts["launch-recovery-title"]
        XCTAssertTrue(newerTitle.waitForExistenceFast(timeout: 15))
        let expectedNewerTitle = UITestLocale.environmentLocale == "es"
            ? "Actualiza Portavoz para abrir esta biblioteca"
            : "Update Portavoz to open this library"
        XCTAssertEqual(renderedText(of: newerTitle), expectedNewerTitle)
        XCTAssertTrue(newerSchemaApp.control(withIdentifier: "launch-recovery-newer-schema-notice").exists)
        attachScreenshot(of: newerSchemaApp, named: "pr-launch-recovery-newer-schema")
    }

    @MainActor
    func testUpcomingMeetingBriefShowsRelatedEvidenceAndOpenCommitment() throws {
        let app = try XCUIApplication.portavoz(seedDemo: true, seedBrief: true)
        app.launchPortavoz()
        defer { finishUITestApplication(app) }

        XCTAssertTrue(app.waitForSeededLibraryToSettle())
        // The agenda lives on Today; the sidebar lists past meetings only.
        XCTAssertFalse(app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH 'library-upcoming-'")).firstMatch.exists)
        let upcoming = app.buttons["home-upcoming-brief-ui-test-upcoming-rollout"]
        XCTAssertTrue(upcoming.waitForStableFrame(timeout: 10))
        upcoming.click()

        XCTAssertTrue(app.control(withIdentifier: "brief-title").waitForExistenceFast(timeout: 10))
        XCTAssertTrue(app.staticTexts["Presupuesto rollout"].exists)
        let related = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH 'brief-related-'"))
            .firstMatch
        XCTAssertTrue(
            related.waitForExistenceFast(timeout: 10),
            "the brief must surface the related seeded meeting")
        XCTAssertTrue(app.staticTexts["Test meeting"].exists)
        let commitment = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH 'brief-open-'"))
            .firstMatch
        XCTAssertTrue(commitment.waitForExistenceFast(timeout: 5))
        XCTAssertTrue(app.staticTexts["Prepare the rollout"].exists)
        XCTAssertTrue(app.buttons["brief-record-button"].exists)
        attachScreenshot(of: app, named: "meeting-preparation-brief")
    }

    @MainActor
    func testLibraryRendersRecordButtonAndActionChips() throws {
        let app = try XCUIApplication.portavoz()
        app.launchArguments += ["-AppleInterfaceStyle", "Light"]
        app.launchPortavoz()
        defer { finishUITestApplication(app) }

        let record = app.buttons["library-new-recording-button"]
        XCTAssertTrue(record.waitForExistenceFast(timeout: 15))
        XCTAssertTrue(app.windows.firstMatch.frame.contains(record.frame),
                      "welcome content must not inflate the split view beyond the window")
        if let locale = UITestLocale.environmentLocale {
            XCTAssertEqual(record.label, locale == "es" ? "Nueva grabación" : "New recording")
        }
        let title = app.staticTexts["home-title"]
        XCTAssertTrue(title.waitForExistenceFast(timeout: 5))
        if let locale = UITestLocale.environmentLocale {
            XCTAssertEqual(renderedText(of: title), locale == "es" ? "Hoy" : "Today")
        }
        XCTAssertTrue(app.buttons["home-record"].isHittable)
        XCTAssertTrue(app.buttons["home-ask"].isHittable)
        XCTAssertTrue(
            app.control(withIdentifier: "library-record-menu").exists,
            "Import lives behind the record button's menu, not in the navigation")
        let navigationIDs = [
            "library-home-button", "library-ask-button",
            "library-insights-button", "library-commitment-radar-button"
        ]
        for identifier in navigationIDs {
            XCTAssertTrue(app.buttons[identifier].isHittable)
        }
        let navigation = try app.snapshot()
        let frames = try navigationIDs.map {
            try uiSnapshotElement($0, type: .button, in: navigation).frame
        }
        for frame in frames {
            XCTAssertGreaterThan(frame.width, 180, "navigation must retain full-width labels")
        }
        for (previous, next) in zip(frames, frames.dropFirst()) {
            XCTAssertLessThanOrEqual(previous.maxY, next.minY,
                                     "navigation targets must not overlap")
        }
        attachScreenshot(of: app, named: "home-today-light")

        app.buttons["home-ask"].click()
        XCTAssertTrue(app.control(withIdentifier: "ask-question-field").waitForExistenceFast(timeout: 5))
        XCTAssertTrue(app.buttons["library-ask-button"].isSelected)
        XCTAssertFalse(app.buttons["library-insights-button"].isSelected)

        let shortcuts = [
            ("3", "library-insights-button"), ("4", "library-commitment-radar-button"),
            ("1", "library-home-button"), ("2", "library-ask-button")
        ]
        for (key, identifier) in shortcuts {
            typeKey(key, modifierFlags: .command, in: app)
            XCTAssertTrue(
                waitForUITestCondition(timeout: 5) { app.buttons[identifier].isSelected },
                "⌘\(key) must select \(identifier)")
        }
        let search = app.textFields["library-search-field"]
        typeKey("f", modifierFlags: .command, in: app)
        XCTAssertTrue(
            waitForUITestCondition(timeout: 5) { search.observedKeyboardFocus == true },
            "⌘F must focus the sidebar search field")

        typeKey("s", modifierFlags: [.command, .control], in: app)
        XCTAssertTrue(
            waitForUITestCondition(timeout: 5) { !search.isHittable }, "⌃⌘S must hide the sidebar")
        typeKey("3", modifierFlags: .command, in: app)
        XCTAssertTrue(
            app.control(withIdentifier: "insights-title").waitForExistenceFast(timeout: 5),
            "⌘3 must navigate while the sidebar is hidden")
        typeKey("f", modifierFlags: .command, in: app)
        XCTAssertTrue(
            waitForUITestCondition(timeout: 5) { search.observedKeyboardFocus == true },
            "⌘F must reveal the sidebar and focus its search field")
    }

    @MainActor
    func testSidebarSecondaryTextReadsInInkInBothAppearances() throws {
        let variants = [
            ("light", XCUIApplication.appearanceArguments(dark: false)),
            ("dark", XCUIApplication.appearanceArguments(dark: true)),
            ("light-min", XCUIApplication.appearanceArguments(dark: false) + ["-seed-narrow-window"])
        ]
        for (name, arguments) in variants {
            let app = try XCUIApplication.portavoz(seedDemo: true)
            app.launchArguments += arguments
            app.launchPortavoz()
            XCTAssertTrue(app.waitForSeededLibraryToSettle())
            let chip = app.buttons["library-privacy-chip"]
            XCTAssertTrue(chip.waitForExistenceFast(timeout: 10))
            XCTAssertTrue(chip.isHittable, "the privacy chip stays a reachable button")
            XCTAssertTrue(
                app.control(withIdentifier: "library-section-earlier").exists,
                "past meetings keep their native section under an ink-3 header")
            let record = app.buttons["library-new-recording-button"]
            XCTAssertTrue(record.isHittable, "New recording leads the sidebar with the mark")
            XCTAssertEqual(
                record.label, UITestLocale.environmentLocale == "es" ? "Nueva grabación" : "New recording",
                "the mark is decoration; the label stays the name")
            XCTAssertTrue(app.control(withIdentifier: "library-record-menu").exists)
            attachScreenshot(of: app, names: ["pr-library-sidebar-\(name)", "pr-system-mark-\(name)"])
            finishUITestApplication(app)
        }
    }

    @MainActor
    func testSidebarShowsThisWeekAndEarlierHeadersAtLaunch() throws {
        let variants = [
            ("standard", [String]()),
            ("min", ["-seed-narrow-window"]),
            ("wide", ["-seed-wide-window"])
        ]
        for (name, arguments) in variants {
            let app = try XCUIApplication.portavoz(seedDemo: true)
            app.launchArguments += ["-seed-today-voices", "-reset-sidebar"] + arguments
                + XCUIApplication.appearanceArguments(dark: false)
            app.launchPortavoz()
            XCTAssertTrue(app.waitForSeededLibraryToSettle())
            let thisWeek = app.control(withIdentifier: "library-section-thisweek")
            XCTAssertTrue(thisWeek.waitForExistenceFast(timeout: 10), "\(name): today's meetings sit under This week")
            XCTAssertTrue(
                app.control(withIdentifier: "library-section-earlier").exists, "\(name): older meetings sit under Earlier")

            let snapshot = try app.snapshot()
            let search = try uiSnapshotElement("library-search-field", type: .textField, in: snapshot).frame
            let header = try uiSnapshotElement("library-section-thisweek", in: snapshot).frame
            let list = app.outlines.firstMatch.frame
            XCTAssertGreaterThanOrEqual(header.minY, list.minY, "\(name): the first header is inside the list at launch")
            let air = header.minY - search.maxY
            XCTAssertGreaterThanOrEqual(air, 18, "\(name): air between search and the first section")
            XCTAssertLessThanOrEqual(air, 28, "\(name): one gap, not the system margin on top of it")
            let window = app.windows.firstMatch.frame
            let sidebar = list.maxX - window.minX
            XCTAssertLessThanOrEqual(sidebar, 250, "\(name): the sidebar keeps the board's narrow column (\(sidebar) pt)")
            attachScreenshot(of: app, named: "pr-library-sections-\(name)")
            finishUITestApplication(app)
        }
    }

    @MainActor
    func testPrivacyChipOpensTheActivityLogInYourData() throws {
        let app = try XCUIApplication.portavoz(seedDemo: true)
        app.launchPortavoz()
        defer { finishUITestApplication(app) }
        XCTAssertTrue(app.waitForSeededLibraryToSettle())

        func openActivity() {
            let chip = app.buttons["library-privacy-chip"]
            XCTAssertTrue(chip.waitForExistenceFast(timeout: 10))
            XCTAssertTrue(chip.waitForStableFrame(timeout: 10))
            chip.click()
            XCTAssertTrue(
                app.control(withIdentifier: "library-privacy-note").waitForExistenceFast(timeout: 5),
                "the chip must open its short privacy note")
            let seeActivity = app.buttons["library-privacy-activity"]
            XCTAssertTrue(seeActivity.waitForHittable(timeout: 5))
            seeActivity.click()
            XCTAssertTrue(
                app.control(withIdentifier: "settings-ledger-audio").waitForExistenceFast(timeout: 10),
                "See activity must land on Data & privacy, where the activity log lives")
            XCTAssertTrue(app.buttons["settings-category-data"].isSelected)
        }

        // A fresh Settings window.
        openActivity()
        // A window previously showing another pane. On a small display the
        // Settings window covers the main window, so bring the main window
        // forward (⌘`) before reaching for the chip; Settings stays open.
        XCTAssertTrue(app.openSettingsCategory(
            "settings-category-general", revealing: "settings-category-list"))
        XCTAssertTrue(app.buttons["settings-category-general"].isSelected)
        typeKey("`", modifierFlags: .command, in: app)
        XCTAssertTrue(
            app.buttons["library-privacy-chip"].waitForHittable(timeout: 10),
            "the main window must be in front before the chip is used again")
        openActivity()
    }

    @MainActor
    func testRecordingStartFailureOffersTypedRecovery() throws {
        let app = try XCUIApplication.portavoz(simulateRecordingStartFailure: true)
        app.launchPortavoz()
        defer { finishUITestApplication(app) }

        let record = app.buttons["library-new-recording-button"]
        XCTAssertTrue(record.waitForExistenceFast(timeout: 15))
        let isSpanish = record.label == "Nueva grabación"
        record.click()

        XCTAssertTrue(
            app.control(withIdentifier: "recording-failure").waitForExistenceFast(timeout: 10),
            "a deterministic start failure must become an actionable error state")
        let expected = isSpanish
            ? "Portavoz no pudo preparar los dispositivos de grabación. Revisa los permisos y vuelve a intentarlo."
            : "Portavoz could not prepare the recording devices. Check permissions and try again."
        XCTAssertTrue(app.staticTexts[expected].exists)
        XCTAssertTrue(app.control(withIdentifier: "recording-retry").exists)
        XCTAssertTrue(app.control(withIdentifier: "recording-back").exists)

        // ContentUnavailableView can expose SwiftUI children as `.other` even
        // when the underlying controls retain their stable identifiers.
        let reference = app.control(withIdentifier: "recording-failure-reference")
        XCTAssertTrue(reference.exists)
        let expectedReference = isSpanish
            ? "Referencia del error: recording.start.preparation.unavailable"
            : "Error reference: recording.start.preparation.unavailable"
        XCTAssertTrue(app.staticTexts[expectedReference].exists)
        attachScreenshot(of: app, named: "band-3j-typed-recording-failure")
    }

    @MainActor
    func testCaptureFailureSurvivesStopAndRelaunchWithPlayablePrefix() throws {
        let directory = try UITestStorage.makeDirectory()
        let app = try XCUIApplication.portavoz()
        app.launchEnvironment["PORTAVOZ_UI_TEST_DATABASE_PATH"] = directory.appendingPathComponent("library.sqlite").path
        app.launchEnvironment["PORTAVOZ_AUDIO_ROOT"] = directory.appendingPathComponent("audio").path
        app.launchArguments.append("-simulate-capture-prefix-failure")
        app.launchPortavoz()
        defer { finishUITestApplication(app) }
        let record = app.buttons["library-new-recording-button"]
        XCTAssertTrue(record.waitForExistenceFast(timeout: 15))
        record.click()
        XCTAssertTrue(app.control(withIdentifier: "recording-microphone-capture-failure")
            .waitForExistenceFast(timeout: 10))
        let stop = app.buttons["recording-stop"]
        XCTAssertTrue(stop.waitForExistenceFast(timeout: 5))
        stop.click()
        XCTAssertTrue(app.control(withIdentifier: "detail-capture-failure-microphone")
            .waitForExistenceFast(timeout: 15))
        app.terminate()
        app.launchArguments.removeAll { $0 == "-simulate-capture-prefix-failure" }
        app.launchPortavoz()
        let meeting = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH 'library-meeting-'"))
            .firstMatch
        XCTAssertTrue(meeting.waitForExistenceFast(timeout: 15))
        meeting.click()
        XCTAssertTrue(app.control(withIdentifier: "detail-capture-report").waitForExistenceFast(timeout: 10))
        XCTAssertTrue(app.control(withIdentifier: "detail-capture-failure-microphone").exists)
        XCTAssertFalse(app.control(withIdentifier: "detail-capture-failure-system").exists)
        XCTAssertTrue(app.control(withIdentifier: "player-play-pause").waitForExistenceFast(timeout: 10))
        XCTAssertTrue(app.control(withIdentifier: "player-play-pause").isEnabled)
        attachScreenshot(of: app, named: "capture-prefix-relaunch")
    }

    @MainActor
    func testCleanStopReachesAReadyMeetingWithItsTranscriptAndPlayer() throws {
        let directory = try UITestStorage.makeDirectory()
        let app = try XCUIApplication.portavoz()
        app.launchEnvironment["PORTAVOZ_UI_TEST_DATABASE_PATH"] = directory.appendingPathComponent("library.sqlite").path
        app.launchEnvironment["PORTAVOZ_AUDIO_ROOT"] = directory.appendingPathComponent("audio").path
        app.launchArguments.append("-simulate-clean-capture")
        app.launchPortavoz()
        defer { finishUITestApplication(app) }
        let record = app.buttons["library-new-recording-button"]
        XCTAssertTrue(record.waitForExistenceFast(timeout: 15))
        record.click()
        let caption = "La captura limpia termina lista para revisar."
        XCTAssertTrue(app.staticTexts[caption].firstMatch.waitForExistenceFast(timeout: 10))
        let stop = app.buttons["recording-stop"]
        XCTAssertTrue(stop.waitForExistenceFast(timeout: 5))
        stop.click()

        XCTAssertTrue(app.staticTexts[caption].firstMatch.waitForExistenceFast(timeout: 15))
        XCTAssertTrue(app.control(withIdentifier: "player-play-pause").waitForExistenceFast(timeout: 10))
        XCTAssertTrue(app.control(withIdentifier: "player-play-pause").isEnabled)
        XCTAssertFalse(app.control(withIdentifier: "detail-capture-report").exists)
        XCTAssertTrue(
            app.staticTexts["Durable processing finished."].waitForExistenceFast(timeout: 30),
            "a clean Stop must finish post-capture work without a recovery path")
        // The summary can render a moment before its job row reads succeeded.
        XCTAssertTrue(
            app.control(withIdentifier: "detail-processing-status").waitForDisappearance(timeout: 5),
            "a clean Stop leaves no processing card once its summary is published")
        attachScreenshot(of: app, named: "clean-stop-ready")
    }

    @MainActor
    func testRecordingWarnsWhenRemoteAudioCallbacksStop() throws {
        do {
            let app = try XCUIApplication.portavoz(simulateSystemCaptureStall: true)
            app.launchPortavoz()
            defer { finishUITestApplication(app) }

            let record = app.buttons["library-new-recording-button"]
            XCTAssertTrue(record.waitForExistenceFast(timeout: 15))
            let isSpanish = record.label == "Nueva grabación"
            record.click()

            let warning = app.control(withIdentifier: "recording-system-capture-health")
            XCTAssertTrue(
                warning.waitForExistenceFast(timeout: 10),
                "callback death must become visible while microphone capture continues")
            let stop = app.buttons["recording-stop-after-remote-outage"]
            XCTAssertTrue(
                stop.waitForExistenceFast(timeout: 5),
                "a prolonged outage must make Stop explicit without ending capture automatically")
            let expected = isSpanish
                ? "El audio remoto no está disponible desde hace dos minutos. Si la llamada terminó, detén esta grabación."
                : "Remote audio has been unavailable for two minutes. If the call ended, stop this recording."
            XCTAssertTrue(app.staticTexts[expected].exists)
            attachScreenshot(of: app, named: "recording-remote-audio-recovery")

            stop.click()
            XCTAssertTrue(
                app.control(withIdentifier: "recording-failure").waitForExistenceFast(timeout: 10),
                "Stop must leave active capture and surface the fixture's explicit no-audio outcome")
            XCTAssertFalse(stop.exists, "Stop must not remain actionable after capture closes")
            let reference = app.control(withIdentifier: "recording-failure-reference")
            XCTAssertTrue(reference.waitForExistenceFast(timeout: 3))
            let expectedFailure = isSpanish
                ? "No se capturó audio. Revisa los permisos de micrófono y grabación de audio del sistema de Portavoz."
                : "No audio was captured. Check Portavoz microphone and system audio recording permissions."
            XCTAssertTrue(app.staticTexts[expectedFailure].exists)
            let expectedReference = isSpanish
                ? "Referencia del error: recording.stop.no-audio"
                : "Error reference: recording.stop.no-audio"
            XCTAssertTrue(
                app.staticTexts[expectedReference].exists,
                "the empty fixture must use the guarded no-audio result")
            XCTAssertTrue(app.control(withIdentifier: "recording-retry").exists)
            attachScreenshot(of: app, named: "recording-remote-audio-stop-recovery")
        }

        let silenceApp = try XCUIApplication.portavoz()
        silenceApp.launchArguments.append("-simulate-per-app-silence")
        silenceApp.launchPortavoz()
        defer { finishUITestApplication(silenceApp) }

        let silenceRecord = silenceApp.buttons["library-new-recording-button"]
        XCTAssertTrue(silenceRecord.waitForExistenceFast(timeout: 15))
        silenceRecord.click()

        // The fixture's second app joins on mute, and the remote side goes silent on unmute.
        let tapNote = silenceApp.control(withIdentifier: "recording-app-tap")
        XCTAssertTrue(tapNote.waitForExistenceFast(timeout: 10))
        silenceApp.buttons["recording-app-tap-dismiss"].click()
        XCTAssertTrue(tapNote.waitForDisappearance(timeout: 3))
        let mute = silenceApp.buttons["recording-mute-mic"]
        XCTAssertTrue(mute.waitForHittable(timeout: 5))
        mute.click()
        XCTAssertTrue(
            tapNote.waitForExistenceFast(timeout: 5),
            "an app that joins must show the dismissed note again")
        XCTAssertTrue(renderedText(of: tapNote).contains("Zoom, Vivaldi"), renderedText(of: tapNote))
        let stageDetail = silenceApp.control(withIdentifier: "recording-stage-detail")
        XCTAssertTrue(renderedText(of: stageDetail).hasPrefix("Zoom, Vivaldi"), renderedText(of: stageDetail))
        attachScreenshot(of: silenceApp, named: "pr-capture-late-app")
        mute.click()

        let missingNotice = silenceApp.control(withIdentifier: "recording-system-audio-missing")
        XCTAssertTrue(
            missingNotice.waitForExistenceFast(timeout: 10),
            "silent per-app system tap must surface the missing-audio warning")
        let fallbackButton = silenceApp.buttons["recording-switch-global-capture"]
        XCTAssertTrue(
            fallbackButton.waitForExistenceFast(timeout: 5),
            "per-app silence warning must offer switching to global system audio")
        attachScreenshot(of: silenceApp, named: "pr-capture-global-fallback")
        fallbackButton.click()
        XCTAssertFalse(missingNotice.waitForExistenceFast(timeout: 2))
        XCTAssertFalse(renderedText(of: stageDetail).contains("Vivaldi"), "global capture names no app")

        let diskFullApp = try XCUIApplication.portavoz()
        diskFullApp.launchArguments.append("-simulate-disk-full")
        diskFullApp.launchPortavoz()
        defer { finishUITestApplication(diskFullApp) }

        let diskRecord = diskFullApp.buttons["library-new-recording-button"]
        XCTAssertTrue(diskRecord.waitForExistenceFast(timeout: 15))
        diskRecord.click()

        let diskNotice = diskFullApp.control(withIdentifier: "recording-disk-full")
        XCTAssertTrue(
            diskNotice.waitForExistenceFast(timeout: 10),
            "disk-full capture error must show a dedicated disk-full warning")
        XCTAssertTrue(diskFullApp.buttons["recording-disk-full-open-storage"].waitForExistenceFast(timeout: 5))
        XCTAssertFalse(
            diskFullApp.control(withIdentifier: "recording-microphone-capture-failure").exists,
            "disk-full must not fall back to generic microphone capture failure")
        attachScreenshot(of: diskFullApp, named: "pr-recording-disk-full")
    }

    @MainActor
    func testRecordingWarnsWhenIncomingAudioClips() throws {
        let app = try XCUIApplication.portavoz(simulateSystemAudioClipping: true)
        app.launchPortavoz()
        defer { finishUITestApplication(app) }

        let record = app.buttons["library-new-recording-button"]
        XCTAssertTrue(record.waitForExistenceFast(timeout: 15))
        let isSpanish = record.label == "Nueva grabación"
        record.click()

        let warning = app.control(withIdentifier: "recording-system-audio-clipping")
        XCTAssertTrue(
            warning.waitForExistenceFast(timeout: 10),
            "sustained incoming full-scale audio must expose its transcript-quality risk")
        let expected = isSpanish
            ? "El audio de los demás se está saturando — la transcripción puede ser menos precisa."
            : "The other participants' audio is clipping — transcript accuracy may be lower."
        XCTAssertTrue(app.staticTexts[expected].exists)
        attachScreenshot(of: app, named: "recording-system-audio-clipping")

        let dismiss = app.buttons["recording-system-audio-clipping-dismiss"]
        XCTAssertTrue(dismiss.exists)
        dismiss.click()
        XCTAssertFalse(warning.exists)
    }

    @MainActor
    func testRecordingAsksWhetherTheCallEndedAndKeepsRecording() throws {
        let app = try XCUIApplication.portavoz(simulateCallEnded: true)
        app.launchPortavoz()
        defer { finishUITestApplication(app) }

        let record = app.buttons["library-new-recording-button"]
        XCTAssertTrue(record.waitForExistenceFast(timeout: 15))
        record.click()

        let question = app.control(withIdentifier: "recording-call-ended")
        XCTAssertTrue(
            question.waitForExistenceFast(timeout: 10),
            "quiet after the remote side was heard must ask whether the call ended")
        XCTAssertTrue(app.buttons["recording-call-ended-stop"].exists)
        attachScreenshot(of: app, named: "recording-call-ended")

        app.buttons["recording-call-ended-keep"].click()
        XCTAssertTrue(
            question.waitForDisappearance(timeout: 5),
            "Keep recording leaves capture running without the question")
        XCTAssertFalse(app.buttons["recording-call-ended-stop"].exists)
    }

    @MainActor
    func testUnansweredCallEndedQuestionStopsTheRecording() throws {
        let app = try XCUIApplication.portavoz(simulateCallEndedTimeout: true)
        app.launchPortavoz()
        defer { finishUITestApplication(app) }

        let record = app.buttons["library-new-recording-button"]
        XCTAssertTrue(record.waitForExistenceFast(timeout: 15))
        record.click()

        XCTAssertTrue(
            app.control(withIdentifier: "recording-failure").waitForExistenceFast(timeout: 15),
            "the countdown must stop capture and surface the fixture's no-audio outcome")
    }

    @MainActor
    func testColdRecordingStartsLiveCaptionsWhenModelBecomesReady() throws {
        let app = try XCUIApplication.portavoz(simulateLiveTranscriptionAttach: true)
        app.launchPortavoz()
        defer { finishUITestApplication(app) }

        let record = app.buttons["library-new-recording-button"]
        XCTAssertTrue(record.waitForExistenceFast(timeout: 15))
        let isSpanish = record.label == "Nueva grabación"
        record.click()

        XCTAssertTrue(
            app.waitForLiveTranscriptionAttachPreparing(),
            "the fixture must enter the model-preparing state")
        let preparing = app.control(withIdentifier: "recording-transcript-deferred")
        XCTAssertTrue(preparing.waitForExistenceFast(timeout: 20))
        XCTAssertTrue(
            app.control(withIdentifier: "recording-apuntador-state").exists,
            "the assist panel must always say what Apuntador is doing")
        let preparingPrefix = isSpanish
            ? "Grabando. Los subtítulos empiezan"
            : "Recording. Captions start"
        XCTAssertTrue(
            renderedText(of: preparing).contains(preparingPrefix),
            "expected localized preparing copy, saw: \(renderedText(of: preparing))")
        XCTAssertTrue(
            app.continueLiveTranscriptionAttachFixture(),
            "the fixture must release the model-ready transition")
        XCTAssertTrue(
            app.staticTexts["Live captions are available now."].waitForExistenceFast(
                timeout: 8))
        XCTAssertFalse(preparing.exists)
        // "Catch me up" is a standing recording control on EVERY platform:
        // tapping answers honestly when the on-device model is unavailable,
        // so presence is deterministic even where generation is not.
        XCTAssertTrue(
            app.control(withIdentifier: "recording-catch-up")
                .waitForExistenceFast(timeout: 5),
            "the recording bar must offer the catch-up action")
        attachScreenshot(of: app, named: "recording-live-transcript-hot-attach")
    }

    @MainActor
    func testOwnedTokenPreviewRetiresWithoutEnteringCanonicalCaption() throws {
        let app = try XCUIApplication.portavoz(simulateLiveTranscriptBrowsing: true)
        app.launchArguments.append("-simulate-owned-token-preview")
        app.launchPortavoz()
        defer { finishUITestApplication(app) }
        let record = app.buttons["library-new-recording-button"]
        XCTAssertTrue(record.waitForExistenceFast(timeout: 15))
        record.click()
        XCTAssertTrue(app.waitForLiveTranscriptFrontier())
        let preview = app.control(withIdentifier: "recording-live-preview-microphone")
        XCTAssertTrue(preview.waitForExistenceFast(timeout: 8))
        XCTAssertEqual(renderedText(of: preview).trimmingCharacters(in: .whitespacesAndNewlines), "anal")
        XCTAssertTrue(app.staticTexts["Estamos"].exists)
        XCTAssertTrue(app.resumeLiveTranscriptFixture())
        XCTAssertTrue(app.waitForLiveTranscriptFixtureToFinish())
        XCTAssertTrue(app.staticTexts["Estamos analizando ahora."].waitForExistenceFast(timeout: 8))
        XCTAssertFalse(preview.exists)
    }

    @MainActor
    func testLiveTranscriptYieldsFollowWhileReadingHistory() throws {
        let app = try XCUIApplication.portavoz(simulateLiveTranscriptBrowsing: true)
        app.launchPortavoz()
        defer { finishUITestApplication(app) }

        let record = app.buttons["library-new-recording-button"]
        XCTAssertTrue(record.waitForExistenceFast(timeout: 15))
        record.click()

        XCTAssertTrue(
            app.waitForLiveTranscriptFrontier(),
            "the fixture must publish a stable 18-row reading frontier")
        let transcript = app.control(withIdentifier: "recording-live-transcript")
        XCTAssertTrue(transcript.waitForExistenceFast(timeout: 8))
        XCTAssertTrue(
            app.staticTexts["History row 18 remains readable during live updates."]
                .waitForExistenceFast(timeout: 8))

        let jumpToLive = app.buttons["recording-jump-to-live"]
        // Hosted runners occasionally coalesce the first synthetic wheel
        // event. Retry the same user gesture until SwiftUI reports reader
        // ownership instead of turning one dropped event into a false failure.
        for _ in 0..<4 where !jumpToLive.exists {
            transcript.scroll(byDeltaX: 0, deltaY: 8)
        }
        XCTAssertTrue(
            jumpToLive.waitForExistenceFast(timeout: 5),
            "manual history browsing must pause automatic follow")
        let earlierRow = app.staticTexts[
            "History row 02 remains readable during live updates."
        ]
        // Step by less than half the viewport height so virtualized rows
        // cannot be skipped, then finish with a directional reveal once the
        // row materializes in AX.
        let step = max(24, min(60, (transcript.frame.height * 0.45).rounded(.down)))
        for _ in 0..<20 where !earlierRow.exists {
            transcript.scroll(byDeltaX: 0, deltaY: step)
        }
        if earlierRow.exists, !earlierRow.isHittable {
            _ = earlierRow.revealVertically(in: transcript, maxScrolls: 6, maximumStep: step)
        }
        XCTAssertTrue(
            earlierRow.isHittable,
            "the user must be able to reach an earlier closed row")
        let readerOwnedY = earlierRow.frame.midY

        XCTAssertTrue(
            app.resumeLiveTranscriptFixture(),
            "the fixture must resume only after the reader owns the viewport")
        XCTAssertTrue(
            app.waitForLiveTranscriptFixtureToFinish(),
            "the fixture must publish the six incoming rows")
        XCTAssertTrue(
            jumpToLive.exists,
            "new live captions must not steal scroll ownership from the reader")
        XCTAssertTrue(
            earlierRow.isHittable,
            "incoming rows must keep the earlier row in the viewport")
        XCTAssertEqual(
            earlierRow.frame.midY,
            readerOwnedY,
            accuracy: 1,
            "incoming rows must not reposition the reader-owned history")
        let newestRow = app.staticTexts[
            "History row 24 remains readable during live updates."
        ]
        attachScreenshot(of: app, named: "recording-live-transcript-history-paused")

        jumpToLive.click()
        XCTAssertTrue(jumpToLive.waitForDisappearance(timeout: 5))
        XCTAssertTrue(newestRow.waitForHittable(timeout: 5))
    }

    /// One live-assist journey covers objectives, proactive source disclosure,
    /// pause/resume, the next-question action, and measured talk balance.
    @MainActor
    func testRecordingOffersObjectivesNextQuestionAndTalkBalance() throws {
        let app = try XCUIApplication.portavoz(
            seedDemo: true,
            simulateNoAppleIntelligence: true,
            simulateLiveTranscriptBrowsing: true,
            simulateLiveApuntador: true,
            simulateProactiveAssist: true)
        app.launchEnvironment["PORTAVOZ_UI_TEST_DEFAULTS"] =
            #"{"companionEnabled":true}"#
        app.launchArguments.append("-seed-live-summary-ui")
        app.launchPortavoz()
        defer { finishUITestApplication(app) }

        // Read-only groups share one coherent observation. A not-yet-ready
        // group falls back to every original bounded live assertion. These
        // snapshots never provide geometry or authority for an input action.
        func contains(_ identifier: String, in snapshot: any XCUIElementSnapshot) -> Bool {
            !uiSnapshotMatches({ $0.identifier == identifier }, in: snapshot).isEmpty
        }
        func containsText(_ text: String, in snapshot: any XCUIElementSnapshot) -> Bool {
            let matches = uiSnapshotMatches({
                $0.elementType == .staticText && ($0.label == text || $0.value as? String == text)
            }, in: snapshot)
            return matches.count == 1
        }
        func statusMatches(_ text: String, in snapshot: any XCUIElementSnapshot) -> Bool {
            let matches = uiSnapshotMatches({ $0.identifier == "recording-proactive-status" }, in: snapshot)
            return matches.count == 1 && (matches[0].label == text || matches[0].value as? String == text)
        }

        let record = app.buttons["library-new-recording-button"]
        let recordDeadline = Date().addingTimeInterval(15)
        let recordObservation = try { () throws -> any XCUIElementSnapshot in
            do { return try record.snapshot() }
            catch {
                _ = try XCTUnwrap(record.waitForExistenceFast(
                    timeout: max(0, recordDeadline.timeIntervalSinceNow)) ? record : nil,
                    "the recording action must resolve inside its original readiness deadline")
                return try record.snapshot()
            }
        }()
        _ = try XCTUnwrap(Date() <= recordDeadline ? recordObservation : nil,
                          "the recording action must not be admitted after its original deadline")
        XCTAssertTrue(recordObservation.elementType == .button)
        let isSpanish = recordObservation.label == "Nueva grabación"
        record.click()

        XCTAssertTrue(
            app.waitForLiveTranscriptFrontier(),
            "the live-assist assertions require closed captions")
        let expectedQuestion = UITestLocale.environmentLocale == "es"
            ? "¿Puedes explicar por qué el despliegue pasó al viernes?"
            : "Could you explain why the rollout moved to Friday?"
        let questionOnlyStatus = UITestLocale.environmentLocale == "es"
            ? "pregunta detectada"
            : "question detected"
        let transcript = app.control(withIdentifier: "recording-live-transcript")
        try app.openAssistTab("companion")
        do {
            let deadline = Date().addingTimeInterval(10)
            let observation = try app.snapshot()
            let questionVisible = containsText(expectedQuestion, in: observation)
            let statusVisible = containsText(questionOnlyStatus, in: observation)
            let transcriptVisible = contains("recording-live-transcript", in: observation)
            let ready = questionVisible && statusVisible && transcriptVisible
            XCTAssertTrue(ready ? questionVisible : app.staticTexts[expectedQuestion]
                .waitForExistenceFast(timeout: max(0, deadline.timeIntervalSinceNow)),
                "the real bundled detector must surface the frozen bilingual question")
            XCTAssertTrue(ready ? statusVisible : app.staticTexts[questionOnlyStatus]
                .waitForExistenceFast(timeout: 5),
                "without an answer engine Apuntador must show an honest question-only card")
            XCTAssertTrue(ready ? transcriptVisible : transcript.waitForExistenceFast(timeout: 8))
        }
        try app.openAssistTab("summary")
        let liveSummary = app.control(withIdentifier: "recording-live-summary")
        let expectedLiveHighlights = UITestLocale.environmentLocale == "es"
            ? "Puntos clave en vivo"
            : "Live highlights"
        do {
            let deadline = Date().addingTimeInterval(8)
            let observation = try app.snapshot()
            let summaryVisible = contains("recording-live-summary", in: observation)
            let highlightsVisible = containsText(expectedLiveHighlights, in: observation)
            let ready = summaryVisible && highlightsVisible
            XCTAssertTrue(ready ? summaryVisible : liveSummary.waitForExistenceFast(
                timeout: max(0, deadline.timeIntervalSinceNow)),
                "without Apple Intelligence the deterministic rolling-summary checkpoint must render")
            XCTAssertTrue(ready ? highlightsVisible : app.staticTexts[expectedLiveHighlights]
                .waitForExistenceFast(timeout: 5),
                "the model-free checkpoint must disclose its extractive live highlights")
        }

        try app.openAssistTab("objectives")
        let panel = app.control(withIdentifier: "recording-objectives-panel")
        XCTAssertTrue(
            panel.waitForExistenceFast(timeout: 8),
            "the recording surface must offer the objectives panel")
        let field = app.control(withIdentifier: "recording-objective-field")
        XCTAssertTrue(field.waitForExistenceFast(timeout: 5))
        field.click()
        typeText("Cerrar el presupuesto del trimestre", in: app)
        app.control(withIdentifier: "recording-objective-add").click()
        do {
            let deadline = Date().addingTimeInterval(5)
            let observation = try app.snapshot()
            let objectiveVisible = containsText("Cerrar el presupuesto del trimestre", in: observation)
            let balanceVisible = contains("recording-talk-balance", in: observation)
            let ready = objectiveVisible && balanceVisible
            XCTAssertTrue(
                ready ? objectiveVisible : app.staticTexts["Cerrar el presupuesto del trimestre"]
                    .waitForExistenceFast(timeout: max(0, deadline.timeIntervalSinceNow)),
                "an added objective must appear in the checklist")
            XCTAssertTrue(ready ? contains("recording-translation-picker", in: observation)
                : app.control(withIdentifier: "recording-translation-picker").exists)
            XCTAssertTrue(ready ? balanceVisible
                : app.control(withIdentifier: "recording-talk-balance").waitForExistenceFast(timeout: 8),
                "closed captions must surface the talk-balance cue")
            XCTAssertFalse(ready ? contains("recording-proactive-panel", in: observation)
                : app.control(withIdentifier: "recording-proactive-panel").exists,
                "proactive help must be off until this recording explicitly opts in")
        }

        let nextQuestion = app.recordingMoreItemReadiness("recording-next-question")
        XCTAssertTrue(nextQuestion.isHittable,
            "the More menu must offer the next-question action")
        XCTAssertTrue(app.control(withIdentifier: "recording-hud").exists)
        app.recordingMoreItem("recording-proactive-assist").click()
        XCTAssertEqual(
            app.dismissRecordingMorePanel(bundleIdentifier: keyboardReceiverBundleIdentifier), .admitted)

        // Proactive help surfaces inside the unified Apuntador tab once opted in.
        try app.openAssistTab("companion")
        let proactivePanel = app.control(withIdentifier: "recording-proactive-panel")
        let objectiveSuggestion = app.control(
            withIdentifier: "recording-proactive-suggestion-open-objective")
        let expectedSource = isSpanish
            ? "Fuente: tu objetivo abierto + 16 turnos cerrados · 00:40–05:45"
            : "Source: your open objective + 16 closed turns · 00:40–05:45"
        let pause = app.control(withIdentifier: "recording-proactive-pause")
        do {
            let deadline = Date().addingTimeInterval(5)
            let observation = try app.snapshot()
            let panelVisible = contains("recording-proactive-panel", in: observation)
            let suggestionVisible = contains("recording-proactive-suggestion-open-objective", in: observation)
            let ready = panelVisible && suggestionVisible
                && containsText("Cerrar el presupuesto del trimestre", in: observation)
                && containsText(expectedSource, in: observation)
            XCTAssertTrue(ready ? panelVisible : proactivePanel.waitForExistenceFast(
                timeout: max(0, deadline.timeIntervalSinceNow)))
            XCTAssertTrue(ready ? suggestionVisible : objectiveSuggestion.waitForExistenceFast(timeout: 5),
                "an open objective after sufficient finalized conversation must produce one inert card")
            XCTAssertTrue(ready ? containsText("Cerrar el presupuesto del trimestre", in: observation)
                : app.staticTexts["Cerrar el presupuesto del trimestre"].exists)
            XCTAssertTrue(ready ? containsText(expectedSource, in: observation)
                : app.staticTexts[expectedSource].exists,
                "the suggestion must disclose its exact objective and bounded caption window")
            XCTAssertTrue(ready ? contains("recording-proactive-pause", in: observation) : pause.exists)
        }
        let proactiveStatus = app.control(
            withIdentifier: "recording-proactive-status")
        pause.click()
        let paused = isSpanish ? "En pausa" : "Paused"
        do {
            let deadline = Date().addingTimeInterval(3)
            let observation = try app.snapshot()
            let pausedMatches = statusMatches(paused, in: observation)
            XCTAssertTrue(try pausedMatches || proactiveStatus.waitForLabelOrValue(
                paused, timeout: max(0, deadline.timeIntervalSinceNow)))
            XCTAssertTrue(pausedMatches
                ? contains("recording-proactive-suggestion-open-objective", in: observation)
                : objectiveSuggestion.exists, "pause must preserve visible evidence")
        }
        pause.click()
        let running = isSpanish ? "Observando señales locales" : "Watching local signals"
        do {
            let deadline = Date().addingTimeInterval(3)
            let observation = try app.snapshot()
            XCTAssertTrue(try statusMatches(running, in: observation)
                || proactiveStatus.waitForLabelOrValue(running, timeout: max(0, deadline.timeIntervalSinceNow)))
        }

        // One panel open for both flips: the switch stays put while the
        // suggestions panel below it disappears and returns.
        // Each flip goes through the helper: a slower host can close the
        // panel between the two clicks, and the helper reopens it.
        app.recordingMoreItem("recording-proactive-assist").click()
        XCTAssertTrue(proactivePanel.waitForDisappearance(timeout: 3))
        app.recordingMoreItem("recording-proactive-assist").click()
        XCTAssertTrue(proactivePanel.waitForExistenceFast(timeout: 3))
        // The panel may stay open: the last assertion reads the suggestions
        // panel underneath, and teardown terminates the app.
        XCTAssertFalse(
            objectiveSuggestion.exists,
            "re-enabling the same recording must not repeat an emitted evidence signal")
    }

    @MainActor
    func testLiveTranslationUsesADistinctLabeledRail() throws {
        let app = try XCUIApplication.portavoz(simulateLiveTranscriptBrowsing: true)
        app.launchArguments.append("-seed-live-translation-ui")
        app.launchPortavoz()
        defer { finishUITestApplication(app) }

        let record = app.buttons["library-new-recording-button"]
        XCTAssertTrue(record.waitForExistenceFast(timeout: 15))
        let isSpanish = record.label == "Nueva grabación"
        record.click()

        XCTAssertTrue(
            app.waitForLiveTranscriptFrontier(),
            "the translated-rail assertion requires a stable caption frontier")
        let translation = app.descendants(matching: .any)
            .matching(NSPredicate(
                format: "identifier BEGINSWITH 'recording-live-translation-'"))
            .firstMatch
        XCTAssertTrue(
            translation.waitForExistenceFast(timeout: 10),
            "a translated row must expose its own labeled visual boundary")
        let targetLanguageLabel =
            isSpanish ? "Traducción al inglés" : "English translation"
        XCTAssertEqual(
            translation.label, targetLanguageLabel,
            "the translation mark must name its language for assistive technology")
        attachScreenshot(of: app, named: "recording-live-translation-rail")
    }

    @MainActor
    func testActiveRecordingRemainsReachableAfterBrowsingTheLibrary() throws {
        let app = try XCUIApplication.portavoz(
            seedDemo: true,
            simulateLiveTranscriptBrowsing: true)
        app.launchPortavoz()
        defer { finishUITestApplication(app) }

        XCTAssertTrue(app.waitForSeededLibraryToSettle())
        let homeRecord = app.buttons["home-record"]
        XCTAssertTrue(homeRecord.waitForStableFrame(timeout: 5))
        homeRecord.click()
        XCTAssertTrue(
            app.control(withIdentifier: "recording-live-transcript")
                .waitForExistenceFast(timeout: 8))

        let meeting = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH 'library-meeting-'"))
            .firstMatch
        XCTAssertTrue(app.prepareForInteraction())
        XCTAssertTrue(
            meeting.waitForStableFrame(timeout: 10),
            "the historical meeting must have a stable hit target")
        meeting.click()
        XCTAssertTrue(
            app.control(withIdentifier: "detail-transcript-title")
                .waitForExistenceFast(timeout: 10),
            "the historical meeting must replace the live route before returning")

        let returnToRecording = app.buttons["library-return-to-recording"]
        XCTAssertTrue(
            returnToRecording.waitForExistenceFast(timeout: 5),
            "an active capture must remain reachable from every library route")
        returnToRecording.click()
        XCTAssertTrue(
            app.control(withIdentifier: "recording-stop").waitForExistenceFast(timeout: 8))
        XCTAssertTrue(app.control(withIdentifier: "recording-elapsed-time").exists)
        attachScreenshot(of: app, named: "recording-return-to-live")
    }

    @MainActor
    func testSeededMeetingsGroupByRecency() throws {
        let app = try XCUIApplication.portavoz(seedDemo: true)
        app.launchPortavoz()
        defer { finishUITestApplication(app) }

        // The seeded meeting appears under a time-bucket section header, not
        // one flat "Meetings" list (design system timeline).
        XCTAssertTrue(
            app.staticTexts["Test meeting"].firstMatch.waitForExistenceFast(timeout: 15),
            "the seeded meeting must appear in the grouped library")
        // Its timestamp (Nov 2023) is old, so it lands under "Earlier".
        XCTAssertTrue(
            app.staticTexts["Earlier"].exists || app.staticTexts["Antes"].exists,
            "an old meeting must sit under the Earlier bucket")
        // The row's identifier reaches its children, so the strip is found by label.
        let spanish = UITestLocale.environmentLocale == "es"
        let strip = app.images.matching(NSPredicate(
            format: "identifier BEGINSWITH 'library-meeting-' AND label == %@",
            spanish ? "Quién habló cuándo" : "Who spoke when")).firstMatch
        XCTAssertTrue(strip.waitForExistenceFast(timeout: 5), "the seeded row draws who spoke when")
        XCTAssertTrue(
            (strip.value as? String)?.contains(spanish ? "Tú " : "You ") == true,
            "the strip reads the cast with your share")

        attachScreenshot(of: app, names: ["band-2o-library-voice-mix", "pr-library-voice-strip"])

        // Search crosses the SwiftUI binding, feature-model debounce, and
        // real FTS projection before publishing a new Library snapshot.
        let search = app.textFields["library-search-field"]
        XCTAssertTrue(search.waitForExistenceFast(timeout: 5))
        XCTAssertTrue(app.finishTextFieldEditing(identifier: "library-search-field", timeout: 5))
        // Prove the row is already visible before focusing search: the click can
        // raise a native completion surface over the sidebar, which says
        // nothing about the launch fast path under test.
        let visibleMeeting = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH 'library-meeting-'"))
            .firstMatch
        XCTAssertTrue(
            visibleMeeting.waitForHittable(timeout: 5),
            "exercise the already-visible launch fast path")
        search.click()
        XCTAssertTrue(app.waitForSeededLibraryToSettle())
        // A normal key after launch readiness must not keep editing the search.
        // This tests actual responder ownership without private focus attributes
        // or requiring a particular native suggestion popover to appear.
        typeKey("x", modifierFlags: [], in: app)
        guard search.waitForValue("", timeout: 5) else {
            XCTFail("seed readiness must finish editing even when the meeting was already hittable")
            return
        }
        search.click()
        typeText("viernes", in: app)
        XCTAssertTrue(search.waitForValue("viernes", timeout: 5))
        // Commit native editing without accepting an AutoFill suggestion over
        // the real FTS hit; retain the exact query and destination assertions.
        typeKey(.tab, modifierFlags: [], in: app)
        XCTAssertTrue(search.waitForValue("viernes", timeout: 5))
        let hit = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH 'library-search-hit-'"))
            .firstMatch
        XCTAssertTrue(
            hit.waitForExistenceFast(timeout: 10),
            "the feature model must publish the seeded transcript search hit")
        XCTAssertTrue(
            hit.label.contains("Test meeting · 00:03"),
            "the search result must expose the meeting and exact hit timestamp")
        XCTAssertTrue(hit.waitForHittable(timeout: 5))
        hit.click()
        let currentTime = app.staticTexts["player-current-time"]
        XCTAssertTrue(currentTime.waitForExistenceFast(timeout: 10))
        XCTAssertTrue(currentTime.waitForValue("0:03", timeout: 10))
        attachScreenshot(of: app, named: "band-4c-fast-local-search")
    }

    @MainActor
    func testAskConversationAnswersAndSeeksToExactCitation() throws {
        let webFixture = try ApuntadorWebFixtureDescriptor
            .loadFromRunnerEnvironment()
        let app = try XCUIApplication.portavoz(
            seedDemo: true,
            simulateNoAppleIntelligence: true,
            includeWebFixture: true)
        app.configureFeatureUITestHandshake(
            argument: "-simulate-ask-progressive-handshake",
            name: "ask-empty",
            readyEnvironmentKey: "PORTAVOZ_UI_TEST_ASK_EMPTY_READY_PATH",
            continueEnvironmentKey:
                "PORTAVOZ_UI_TEST_ASK_EMPTY_CONTINUE_PATH")
        app.configureFeatureUITestHandshake(
            argument: "-simulate-ask-progressive-handshake",
            name: "ask-evidence",
            readyEnvironmentKey: "PORTAVOZ_UI_TEST_ASK_EVIDENCE_READY_PATH",
            continueEnvironmentKey:
                "PORTAVOZ_UI_TEST_ASK_EVIDENCE_CONTINUE_PATH")
        app.configureFeatureUITestHandshake(
            argument: "-simulate-ask-progressive-handshake",
            name: "ask-notes",
            readyEnvironmentKey: "PORTAVOZ_UI_TEST_ASK_NOTES_READY_PATH",
            continueEnvironmentKey:
                "PORTAVOZ_UI_TEST_ASK_NOTES_CONTINUE_PATH")
        app.configureFeatureUITestHandshake(
            argument: "-simulate-ask-progressive-handshake",
            name: "ask-answer",
            readyEnvironmentKey: "PORTAVOZ_UI_TEST_ASK_ANSWER_READY_PATH",
            continueEnvironmentKey:
                "PORTAVOZ_UI_TEST_ASK_ANSWER_CONTINUE_PATH")
        app.launchPortavoz()
        defer { finishUITestApplication(app) }

        XCTAssertTrue(app.waitForSeededLibraryToSettle())
        app.buttons["library-ask-button"].click()
        let field = app.textFields["ask-question-field"]
        XCTAssertTrue(field.waitForExistenceFast(timeout: 10))
        XCTAssertTrue(
            app.descendants(matching: .any)["ask-source-status-library"]
                .waitForExistenceFast(timeout: 5))
        let webSource = app.descendants(matching: .any)["ask-source-web"]
        XCTAssertTrue(webSource.waitForExistenceFast(timeout: 5))
        webSource.click()
        XCTAssertTrue(
            app.descendants(matching: .any)["ask-source-status-web"]
                .waitForExistenceFast(timeout: 5),
            "Web must disclose its direct-source boundary")
        let webQuestion = UITestLocale.environmentLocale == "es"
            ? "¿Cuándo se lanza Costa?"
            : "When does Harbor launch?"
        let webPath = UITestLocale.environmentLocale == "es"
            ? "/source/fresh-es"
            : "/source/fresh-en"
        field.click()
        typeText(webQuestion, in: app)
        XCTAssertTrue(field.waitForValue(webQuestion, timeout: 5))
        let webSourceField = app.textFields["ask-web-source-field"]
        XCTAssertTrue(webSourceField.waitForExistenceFast(timeout: 5))
        webSourceField.click()
        let webURL = try XCTUnwrap(
            URL(string: webPath, relativeTo: webFixture.baseURL)?.absoluteURL)
        typeText(webURL.absoluteString, in: app)
        XCTAssertTrue(webSourceField.waitForValue(webURL.absoluteString, timeout: 5))
        let consent = app.checkBoxes["ask-web-consent"]
        XCTAssertTrue(consent.waitForEnabled(timeout: 5))
        XCTAssertFalse(
            app.buttons["ask-submit"].isEnabled,
            "Web must remain blocked before one-request consent")
        consent.click()
        XCTAssertTrue(app.buttons["ask-submit"].waitForEnabled(timeout: 5))
        app.buttons["ask-submit"].click()
        XCTAssertTrue(
            app.descendants(matching: .any)["ask-pending-source-web"]
                .waitForExistenceFast(timeout: 5))
        let webAnswer = UITestLocale.environmentLocale == "es"
            ? "Costa se lanza el 18 de septiembre a las 10:00 UTC [1]."
            : "Harbor launches September 14 at 09:00 UTC [1]."
        XCTAssertTrue(
            app.staticTexts[webAnswer].waitForExistenceFast(timeout: 10),
            "the real app must answer from the deterministic loopback page")
        let webCitation = app.descendants(matching: .any).matching(
            NSPredicate(format: "identifier BEGINSWITH 'ask-web-citation-' "
                + "AND NOT identifier ENDSWITH '-freshness'"))
            .firstMatch
        XCTAssertTrue(webCitation.waitForExistenceFast(timeout: 5))
        let freshness = app.descendants(matching: .any).matching(
            NSPredicate(format: "identifier BEGINSWITH 'ask-web-citation-' "
                + "AND identifier ENDSWITH '-freshness'"))
            .firstMatch
        XCTAssertTrue(
            freshness.waitForExistenceFast(timeout: 5),
            "the citation must disclose its observed source date and freshness")
        let freshnessText = renderedText(of: freshness)
        let expectedFreshness = UITestLocale.environmentLocale == "es"
            ? "Fuente reciente"
            : "Fresh source"
        XCTAssertTrue(freshnessText.contains(expectedFreshness), freshnessText)
        XCTAssertTrue(freshnessText.contains("2026"), freshnessText)
        XCTAssertTrue(
            app.descendants(matching: .any)["ask-exchange-source-web"]
                .waitForExistenceFast(timeout: 5))
        XCTAssertFalse(
            consent.isSelected,
            "one-request Web consent must be consumed after submission")
        attachScreenshot(of: app, named: "ask-consented-cited-web-answer")

        let notesSource = app.descendants(matching: .any)["ask-source-notes"]
        XCTAssertTrue(notesSource.waitForExistenceFast(timeout: 5))
        notesSource.click()
        XCTAssertTrue(
            app.descendants(matching: .any)["ask-source-status-notes"]
                .waitForExistenceFast(timeout: 5),
            "Notes must disclose the raw-local-note-only boundary")
        field.click()
        typeText("budget Q3", in: app)
        XCTAssertTrue(field.waitForValue("budget Q3", timeout: 5))
        app.buttons["ask-submit"].click()
        XCTAssertTrue(
            app.descendants(matching: .any)["ask-pending-source-notes"]
                .waitForExistenceFast(timeout: 5))
        XCTAssertTrue(
            app.waitForFeatureUITestHandshakeReady(
                readyEnvironmentKey:
                    "PORTAVOZ_UI_TEST_ASK_NOTES_READY_PATH"),
            "Notes generation must remain pending until its evidence is inspected")
        let pendingNote = app.buttons.matching(
            NSPredicate(
                format: "identifier BEGINSWITH 'ask-pending-note-citation-'"))
            .firstMatch
        XCTAssertTrue(
            pendingNote.waitForExistenceFast(timeout: 10),
            "the exact raw note must appear before local generation finishes")
        let expectedAuthor = UITestLocale.environmentLocale == "es" ? "Tú" : "You"
        let pendingNoteLabel = pendingNote.label
        XCTAssertTrue(pendingNoteLabel.contains(expectedAuthor), pendingNoteLabel)
        XCTAssertTrue(pendingNoteLabel.contains("Test meeting · 00:12"), pendingNoteLabel)
        XCTAssertFalse(app.staticTexts["Debes revisar el budget Q3."].exists)
        XCTAssertTrue(
            app.continueFeatureUITestHandshake(
                readyEnvironmentKey:
                    "PORTAVOZ_UI_TEST_ASK_NOTES_READY_PATH",
                continueEnvironmentKey:
                    "PORTAVOZ_UI_TEST_ASK_NOTES_CONTINUE_PATH"),
            "the Notes fixture must release generation only after evidence assertions")
        XCTAssertTrue(
            app.staticTexts["Debes revisar el budget Q3."]
                .waitForExistenceFast(timeout: 10),
            "the seeded real app must answer through the typed Notes lane")
        let noteCitation = app.buttons.matching(
            NSPredicate(format: "identifier BEGINSWITH 'ask-note-citation-'"))
            .firstMatch
        XCTAssertTrue(noteCitation.waitForExistenceFast(timeout: 5))
        XCTAssertTrue(noteCitation.label.contains(expectedAuthor), noteCitation.label)
        XCTAssertTrue(noteCitation.label.contains("Test meeting · 00:12"), noteCitation.label)
        XCTAssertTrue(
            app.descendants(matching: .any)["ask-exchange-source-notes"]
                .waitForExistenceFast(timeout: 5))

        let meetingSource = app.descendants(matching: .any)["ask-source-meeting"]
        XCTAssertTrue(meetingSource.waitForExistenceFast(timeout: 5))
        meetingSource.click()
        let meetingPicker = app.descendants(matching: .any)[
            "ask-source-meeting-picker"]
        XCTAssertTrue(meetingPicker.waitForExistenceFast(timeout: 10))
        meetingPicker.click()
        let meetingOption = app.menuItems.matching(
            NSPredicate(
                format: "identifier BEGINSWITH 'ask-source-meeting-option-'"))
            .firstMatch
        XCTAssertTrue(
            meetingOption.waitForExistenceFast(timeout: 5),
            "the exact seeded meeting must be exposed as an identified menu item")
        meetingOption.click()
        field.click()
        typeText("sinresultado", in: app)
        XCTAssertTrue(field.waitForValue("sinresultado", timeout: 5))
        XCTAssertTrue(app.buttons["ask-submit"].isEnabled)
        app.buttons["ask-submit"].click()
        XCTAssertTrue(
            app.waitForFeatureUITestHandshakeReady(
                readyEnvironmentKey:
                    "PORTAVOZ_UI_TEST_ASK_EMPTY_READY_PATH"),
            "the empty retrieval must remain cancellable until replacement")
        let pendingQuestion = app.descendants(matching: .any)[
            "ask-pending-question"]
        XCTAssertTrue(pendingQuestion.waitForExistenceFast(timeout: 5))
        XCTAssertTrue(
            app.descendants(matching: .any)["ask-pending-source-meeting"]
                .waitForExistenceFast(timeout: 5))

        field.click()
        typeText("viernes", in: app)
        XCTAssertTrue(field.waitForValue("viernes", timeout: 5))
        app.buttons["ask-submit"].click()
        XCTAssertTrue(
            app.waitForFeatureUITestHandshakeRelease(
                readyEnvironmentKey:
                    "PORTAVOZ_UI_TEST_ASK_EMPTY_READY_PATH"),
            "replacement must cancel and clean the preceding retrieval")
        XCTAssertTrue(
            try pendingQuestion.waitForLabelOrValue("viernes", timeout: 5),
            "a new Ask submission must replace pending work")

        let progressiveEvidence = app.buttons.matching(
            NSPredicate(format: "identifier BEGINSWITH 'ask-pending-citation-'"))
            .firstMatch
        XCTAssertTrue(
            progressiveEvidence.waitForExistenceFast(timeout: 10),
            "exact evidence must appear before local answer generation finishes")
        XCTAssertTrue(progressiveEvidence.label.contains("Test meeting · 00:03"))
        XCTAssertTrue(
            app.descendants(matching: .any)["ask-progress-refining"]
                .waitForExistenceFast(timeout: 5),
            "Ask must distinguish lexical evidence from semantic refinement")
        attachScreenshot(of: app, named: "ask-progressive-evidence")
        XCTAssertTrue(
            app.continueFeatureUITestHandshake(
                readyEnvironmentKey:
                    "PORTAVOZ_UI_TEST_ASK_EVIDENCE_READY_PATH",
                continueEnvironmentKey:
                    "PORTAVOZ_UI_TEST_ASK_EVIDENCE_CONTINUE_PATH"),
            "the deterministic fixture must release lexical evidence exactly once")

        XCTAssertTrue(
            app.descendants(matching: .any)["ask-progress-generating"]
                .waitForExistenceFast(timeout: 5),
            "Ask must expose answer generation after the evidence set is fenced")
        let pendingAnswer = app.staticTexts["ask-pending-answer"]
        XCTAssertTrue(
            pendingAnswer.waitForExistenceFast(timeout: 5),
            "the local answer must become readable before generation completes")
        XCTAssertTrue(renderedText(of: pendingAnswer).contains("presupuesto"))
        XCTAssertTrue(
            app.continueFeatureUITestHandshake(
                readyEnvironmentKey:
                    "PORTAVOZ_UI_TEST_ASK_ANSWER_READY_PATH",
                continueEnvironmentKey:
                    "PORTAVOZ_UI_TEST_ASK_ANSWER_CONTINUE_PATH"),
            "the deterministic fixture must release the partial answer exactly once")
        let answers = app.descendants(matching: .any).matching(
            NSPredicate(format: "identifier BEGINSWITH 'ask-answer-'"))
        XCTAssertTrue(
            waitForUITestCondition(timeout: 10) {
                answers.allElementsBoundByIndex.contains {
                    renderedText(of: $0).contains("El presupuesto se revisó y el rollout quedó para el viernes")
                }
            },
            "manual Ask must publish the seeded local answer even when Apple Foundation Models are unavailable")
        XCTAssertFalse(
            app.descendants(matching: .any)["ask-generation-unavailable"].exists,
            "the explicit manual Ask route must not be gated by Apple Intelligence")
        let citation = app.buttons.matching(
            NSPredicate(format: "identifier BEGINSWITH 'ask-evidence-' AND identifier ENDSWITH '-1-play'"))
            .firstMatch
        XCTAssertTrue(citation.waitForExistenceFast(timeout: 5))
        let moment = renderedText(of: citation)
        XCTAssertTrue(moment.contains("Test meeting") && moment.contains("00:03"), moment)
        XCTAssertTrue(
            app.descendants(matching: .any)["ask-exchange-source-meeting"]
                .waitForExistenceFast(timeout: 5))
        attachScreenshot(of: app, named: "band-6c5-full-ask-answer")

        // Who-said-it rows sit under the answer card and can start below the fold.
        XCTAssertTrue(citation.revealVertically(
            in: app.control(withIdentifier: "ask-exchange-scroll"), maxScrolls: 12, maximumStep: 400))
        citation.click()
        let currentTime = app.staticTexts["player-current-time"]
        XCTAssertTrue(currentTime.waitForExistenceFast(timeout: 10))
        XCTAssertTrue(currentTime.waitForValue("0:03", timeout: 10))
    }

    @MainActor
    func testAskConfirmedMemoryLoadsPersonCommitmentsBlockersAndBothCitations() throws {
        let app = try XCUIApplication.portavoz(
            seedDemo: true,
            seedAskMemory: true)
        app.launchPortavoz()
        defer { finishUITestApplication(app) }

        XCTAssertTrue(app.waitForSeededLibraryToSettle())
        app.buttons["library-ask-button"].click()

        let memorySurface = app.descendants(matching: .any)[
            "ask-surface-person-commitments"]
        XCTAssertTrue(memorySurface.waitForExistenceFast(timeout: 10))
        memorySurface.click()

        let title = app.descendants(matching: .any)["ask-memory-title"]
        XCTAssertTrue(title.waitForExistenceFast(timeout: 5))
        XCTAssertEqual(
            renderedText(of: title),
            UITestLocale.environmentLocale == "es"
                ? "Compromisos actuales"
                : "Current commitments")

        let person = app.buttons.matching(
            NSPredicate(format: "identifier BEGINSWITH 'ask-memory-person-'"))
            .firstMatch
        XCTAssertTrue(person.waitForExistenceFast(timeout: 10))
        XCTAssertTrue(person.label.contains("Ana"))
        person.click()

        let selected = app.descendants(matching: .any)[
            "ask-memory-selected-person"]
        XCTAssertTrue(selected.waitForExistenceFast(timeout: 5))
        XCTAssertTrue(renderedText(of: selected).contains("Ana"))
        app.buttons["ask-memory-load"].click()

        let commitment = app.descendants(matching: .any)[
            "ask-memory-commitment-B5D10000-0000-4000-8000-000000000005"]
        XCTAssertTrue(commitment.waitForExistenceFast(timeout: 10))
        XCTAssertTrue(app.staticTexts["Prepare the rollout"].exists)
        let evidence = app.buttons[
            "ask-memory-evidence-B5D10000-0000-4000-8000-000000000005-0"]
        XCTAssertTrue(evidence.waitForExistenceFast(timeout: 5))
        XCTAssertTrue(evidence.label.contains("Test meeting · 00:03"))
        attachScreenshot(of: app, named: "ask-confirmed-person-commitments")

        evidence.click()
        let currentTime = app.staticTexts["player-current-time"]
        XCTAssertTrue(currentTime.waitForExistenceFast(timeout: 10))
        XCTAssertTrue(currentTime.waitForValue("0:03", timeout: 10))
        let header = app.descendants(matching: .any)["detail-header-section"]
        XCTAssertTrue(header.staticTexts["Test meeting"].waitForExistenceFast(timeout: 5))

        // Keep both exact citation routes in one launch. Re-enter Ask through
        // the real sidebar; do not assume a citation leaves this surface open.
        let ask = app.buttons["library-ask-button"]
        XCTAssertTrue(ask.waitForStableFrame(timeout: 5))
        ask.click()
        XCTAssertTrue(selected.waitForExistenceFast(timeout: 5))
        XCTAssertTrue(renderedText(of: selected).contains("Ana"))

        let loadBlockers = app.buttons[
            "ask-memory-blockers-load-B5D10000-0000-4000-8000-000000000005"]
        XCTAssertTrue(loadBlockers.waitForExistenceFast(timeout: 10))
        XCTAssertTrue(loadBlockers.label.contains("Prepare the rollout"))
        loadBlockers.click()

        let blocker = app.descendants(matching: .any)[
            "ask-memory-blocker-B5D50000-0000-4000-8000-000000000007"]
        XCTAssertTrue(blocker.waitForExistenceFast(timeout: 10))
        XCTAssertTrue(renderedText(of: blocker).contains(
            "La revisión de seguridad debe aprobarse antes del rollout."))
        let blockedCommitment = app.descendants(matching: .any)[
            "ask-memory-blocker-commitment-B5D50000-0000-4000-8000-000000000007"]
        XCTAssertTrue(blockedCommitment.waitForExistenceFast(timeout: 5))
        XCTAssertTrue(renderedText(of: blockedCommitment).contains(
            "Prepare the rollout"))

        let primaryEvidence = app.buttons[
            "ask-memory-blocker-evidence-B5D50000-0000-4000-8000-000000000007-0"]
        let commitmentEvidence = app.buttons[
            "ask-memory-blocker-evidence-B5D50000-0000-4000-8000-000000000007-1"]
        XCTAssertTrue(primaryEvidence.waitForExistenceFast(timeout: 5))
        XCTAssertTrue(primaryEvidence.label.contains("Security review · 00:04"))
        XCTAssertTrue(commitmentEvidence.waitForExistenceFast(timeout: 5))
        XCTAssertTrue(commitmentEvidence.label.contains("Test meeting · 00:03"))
        attachScreenshot(of: app, named: "ask-confirmed-commitment-blockers")

        primaryEvidence.click()
        XCTAssertTrue(currentTime.waitForExistenceFast(timeout: 10))
        XCTAssertTrue(currentTime.waitForValue("0:04", timeout: 10))
        XCTAssertTrue(header.staticTexts["Security review"].waitForExistenceFast(timeout: 5))
    }

    @MainActor
    func testAskConfirmedMemoryLoadsAllTopicJobsAndExactCitations() throws {
        let app = try XCUIApplication.portavoz(seedDemo: true, seedAskTopicMemory: true)
        app.launchPortavoz()
        defer { finishUITestApplication(app) }
        XCTAssertTrue(app.waitForSeededLibraryToSettle())
        app.buttons["library-ask-button"].click()

        try XCTContext.runActivity(named: "Current decisions and exact citation") { _ in
            try assertExactTopicDecisionsAndEvidence(in: app)
        }
        try returnToSelectedTopic(in: app)
        try XCTContext.runActivity(named: "First discussion replaces decisions and seeks its citation") { _ in
            try assertExactTopicFirstDiscussionAndEvidence(in: app)
        }
        try returnToSelectedTopic(in: app)
        try XCTContext.runActivity(named: "Conflict replaces first discussion and retains both sources") { _ in
            try assertExactTopicDecisionConflictsAndEvidence(in: app)
        }
        try returnToSelectedTopic(in: app)
        try XCTContext.runActivity(named: "Changes since the chosen meeting replace conflicts") { _ in
            try assertExactTopicChangesSinceMeetingAndEvidence(in: app)
        }
    }

    /// A citation leaves Ask. Re-enter through the user's route and require
    /// the same selected topic, rather than reseeding or reconstructing it.
    @MainActor
    private func returnToSelectedTopic(in app: XCUIApplication) throws {
        let ask = app.buttons["library-ask-button"]
        try requireTopicStep(ask.waitForStableFrame(timeout: 5), "Ask must be reachable after a citation")
        ask.click()
        let selected = app.control(withIdentifier: "ask-topic-selected")
        try requireTopicStep(
            selected.waitForExistenceFast(timeout: 5)
                && renderedText(of: selected).contains("model rollout"),
            "Re-entering Ask must restore the selected model rollout topic")
    }

    /// A broken phase boundary ends the shared journey. Later jobs would
    /// otherwise click and type on the wrong surface and bury the first cause.
    private func requireTopicStep(_ condition: Bool, _ message: String) throws {
        _ = try XCTUnwrap(condition ? true : nil, message)
    }

    @MainActor
    private func assertExactTopicDecisionsAndEvidence(in app: XCUIApplication) throws {
        let topicSurface = app.descendants(matching: .any)[
            "ask-surface-topic-decisions"]
        XCTAssertTrue(topicSurface.waitForExistenceFast(timeout: 10))
        topicSurface.click()

        let title = app.descendants(matching: .any)["ask-topic-title"]
        XCTAssertTrue(title.waitForExistenceFast(timeout: 5))
        XCTAssertEqual(
            renderedText(of: title),
            UITestLocale.environmentLocale == "es"
                ? "Memoria del tema"
                : "Topic memory")

        let topic = app.buttons.matching(
            NSPredicate(format: "identifier BEGINSWITH 'ask-topic-option-'"))
            .firstMatch
        XCTAssertTrue(topic.waitForExistenceFast(timeout: 10))
        XCTAssertTrue(topic.label.contains("model rollout"))
        topic.click()

        let selected = app.descendants(matching: .any)["ask-topic-selected"]
        XCTAssertTrue(selected.waitForExistenceFast(timeout: 5))
        XCTAssertTrue(renderedText(of: selected).contains("model rollout"))
        app.buttons["ask-topic-load"].click()

        let decision = app.descendants(matching: .any).matching(
            NSPredicate(format: "identifier BEGINSWITH 'ask-topic-decision-'"))
            .firstMatch
        XCTAssertTrue(decision.waitForExistenceFast(timeout: 10))
        XCTAssertTrue(
            renderedText(of: decision).contains(
                "El rollout del modelo queda para el viernes."))
        let evidence = app.buttons.matching(
            NSPredicate(format: "identifier BEGINSWITH 'ask-topic-evidence-'"))
            .firstMatch
        XCTAssertTrue(evidence.waitForExistenceFast(timeout: 5))
        XCTAssertTrue(evidence.label.contains("Test meeting · 00:03"))
        attachScreenshot(of: app, named: "ask-confirmed-topic-decisions")

        evidence.click()
        let currentTime = app.staticTexts["player-current-time"]
        XCTAssertTrue(currentTime.waitForExistenceFast(timeout: 10))
        XCTAssertTrue(currentTime.waitForValue("0:03", timeout: 10))
    }

    @MainActor
    private func assertExactTopicFirstDiscussionAndEvidence(in app: XCUIApplication) throws {
        try selectTopicJob(
            "ask-topic-job-first-discussion",
            retiringResultsWithPrefix: "ask-topic-decision-", in: app)
        app.buttons["ask-topic-load"].click()

        let discussion = app.descendants(matching: .any).matching(
            NSPredicate(
                format: "identifier BEGINSWITH 'ask-topic-first-discussion-' "
                    + "AND NOT identifier BEGINSWITH "
                    + "'ask-topic-first-discussion-evidence-'"))
            .firstMatch
        XCTAssertTrue(discussion.waitForExistenceFast(timeout: 10))
        XCTAssertTrue(renderedText(of: discussion).contains("Test meeting"))
        let evidence = app.buttons.matching(
            NSPredicate(
                format: "identifier BEGINSWITH 'ask-topic-first-discussion-evidence-'"))
            .firstMatch
        XCTAssertTrue(evidence.waitForExistenceFast(timeout: 5))
        XCTAssertTrue(evidence.label.contains("Test meeting · 00:03"))
        attachScreenshot(of: app, named: "ask-confirmed-topic-first-discussion")

        evidence.click()
        let currentTime = app.staticTexts["player-current-time"]
        XCTAssertTrue(currentTime.waitForExistenceFast(timeout: 10))
        XCTAssertTrue(currentTime.waitForValue("0:03", timeout: 10))
    }

    @MainActor
    private func assertExactTopicDecisionConflictsAndEvidence(in app: XCUIApplication) throws {
        try selectTopicJob(
            "ask-topic-job-decision-conflicts",
            retiringResultsWithPrefix: "ask-topic-first-discussion-", in: app)
        app.buttons["ask-topic-load"].click()

        let conflictID = "ask-topic-conflict-B5D40000-0000-4000-8000-000000000005"
        XCTAssertTrue(app.descendants(matching: .any)[conflictID].waitForExistenceFast(timeout: 10))
        let currentEvidenceID = "ask-topic-conflict-evidence-B5D40000-0000-4000-8000-000000000005-0"
        try assertTopicResult(
            text: [
                conflictID: "El rollout del modelo queda para el viernes.",
                "ask-topic-conflict-replaced-B5D40000-0000-4000-8000-000000000005":
                    "El rollout del modelo quedaba para el jueves."
            ],
            buttons: [
                currentEvidenceID: "Test meeting · 00:03",
                "ask-topic-conflict-evidence-B5D40000-0000-4000-8000-000000000005-1":
                    "Planning baseline · 00:04"
            ], in: app)
        attachScreenshot(of: app, named: "ask-confirmed-topic-decision-conflicts")

        app.buttons[currentEvidenceID].click()
        let currentTime = app.staticTexts["player-current-time"]
        XCTAssertTrue(currentTime.waitForExistenceFast(timeout: 10))
        XCTAssertTrue(currentTime.waitForValue("0:03", timeout: 10))
    }

    @MainActor
    private func assertExactTopicChangesSinceMeetingAndEvidence(in app: XCUIApplication) throws {
        try selectTopicJob(
            "ask-topic-job-changes-since",
            retiringResultsWithPrefix: "ask-topic-conflict-", in: app)

        let anchorSearch = app.textFields["ask-topic-anchor-search"]
        XCTAssertTrue(anchorSearch.waitForExistenceFast(timeout: 5))
        anchorSearch.click()
        typeText("Planning", in: app)
        XCTAssertTrue(anchorSearch.waitForValue("Planning", timeout: 5))

        let anchor = app.buttons[
            "ask-topic-anchor-option-B5D40000-0000-4000-8000-000000000003"]
        XCTAssertTrue(anchor.waitForExistenceFast(timeout: 10))
        XCTAssertTrue(anchor.label.contains("Planning baseline"))
        anchor.click()

        let selectedAnchor = app.descendants(matching: .any)[
            "ask-topic-anchor-selected"]
        XCTAssertTrue(selectedAnchor.waitForExistenceFast(timeout: 5))
        XCTAssertTrue(renderedText(of: selectedAnchor).contains(
            "Planning baseline"))
        let load = app.buttons["ask-topic-load"]
        XCTAssertTrue(load.isEnabled)
        load.click()

        let changeID = "ask-topic-change-since-B5D40000-0000-4000-8000-000000000005"
        XCTAssertTrue(app.descendants(matching: .any)[changeID].waitForExistenceFast(timeout: 10))
        let currentEvidenceID = "ask-topic-change-since-evidence-B5D40000-0000-4000-8000-000000000005-0"
        try assertTopicResult(
            text: [
                changeID: "El rollout del modelo queda para el viernes.",
                "ask-topic-change-since-replaced-B5D40000-0000-4000-8000-000000000005":
                    "El rollout del modelo quedaba para el jueves.",
                "ask-topic-change-since-anchor": "Planning baseline"
            ],
            buttons: [
                currentEvidenceID: "Test meeting · 00:03",
                "ask-topic-change-since-evidence-B5D40000-0000-4000-8000-000000000005-1":
                    "Planning baseline · 00:04"
            ], in: app)
        attachScreenshot(of: app, named: "ask-confirmed-topic-changes-since")

        app.buttons[currentEvidenceID].click()
        let currentTime = app.staticTexts["player-current-time"]
        XCTAssertTrue(currentTime.waitForExistenceFast(timeout: 10))
        XCTAssertTrue(currentTime.waitForValue("0:03", timeout: 10))
    }

    /// One bounded observation of a complete Topic result: readiness includes
    /// every expected string, then the same observation asserts value-first
    /// text for result rows and the label of each exact evidence button.
    @MainActor
    private func assertTopicResult(
        text expectedText: [String: String],
        buttons expectedButtons: [String: String],
        in app: XCUIApplication
    ) throws {
        let observation = try uiObservation(
            of: app.windows["main-AppWindow-1"],
            types: expectedButtons.mapValues { _ in .button },
            expectedText: expectedText.merging(expectedButtons) { text, _ in text },
            message: "The complete Topic result must be observable together")
        for (identifier, text) in expectedText.sorted(by: { $0.key < $1.key }) {
            XCTAssertTrue(
                renderedText(of: try uiSnapshotElement(identifier, in: observation)).contains(text),
                "\(identifier) must render \(text)")
        }
        for (identifier, text) in expectedButtons.sorted(by: { $0.key < $1.key }) {
            XCTAssertTrue(
                try uiSnapshotElement(identifier, type: .button, in: observation).label.contains(text),
                "\(identifier) must be labelled \(text)")
        }
    }

    /// Re-entry must still show the preceding result; only then does its
    /// absence after the job change prove retirement rather than a reset.
    @MainActor
    private func selectTopicJob(
        _ jobIdentifier: String,
        retiringResultsWithPrefix retiredPrefix: String,
        in app: XCUIApplication
    ) throws {
        let preceding = app.descendants(matching: .any).matching(NSPredicate(
            format: "identifier BEGINSWITH %@", retiredPrefix))
        try requireTopicStep(
            preceding.firstMatch.waitForExistenceFast(timeout: 5),
            "The preceding Topic result must survive re-entry before the job changes")
        let job = app.descendants(matching: .any)[jobIdentifier]
        try requireTopicStep(job.waitForExistenceFast(timeout: 5), "Missing Topic job \(jobIdentifier)")
        job.click()
        // Bounded, not a single probe: AX publication may trail the click.
        // Load is not clicked until this resolves, so it still precedes Load.
        try requireTopicStep(
            waitForUITestCondition(timeout: 5) { preceding.count == 0 },
            "Changing the Topic job must retire the preceding result before loading")
    }

    @MainActor
    func testCommandPaletteSearchAnswerAndCitationSurviveNoStaleState() throws {
        let app = try XCUIApplication.portavoz(seedDemo: true)
        app.launchPortavoz()
        defer { finishUITestApplication(app) }

        XCTAssertTrue(app.waitForSeededLibraryToSettle())
        // Keep the citation destination open before invoking the resident
        // palette. Reassigning the same route does not reconstruct SwiftUI,
        // so this proves the navigation request reaches a mounted detail.
        let meeting = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH 'library-meeting-'"))
            .firstMatch
        meeting.click()
        XCTAssertTrue(
            app.control(withIdentifier: "player-current-time").waitForExistenceFast(timeout: 10))
        typeKey("k", modifierFlags: .command, in: app)
        let field = app.textFields["palette-query-field"]
        XCTAssertTrue(field.waitForExistenceFast(timeout: 10))
        let source = app.descendants(matching: .any)["palette-source-library"]
        XCTAssertTrue(source.waitForExistenceFast(timeout: 5))
        let expectedSource = UITestLocale.environmentLocale == "es"
            ? "Fuente de la respuesta: Biblioteca"
            : "Answer source: Library"
        XCTAssertTrue(try source.waitForLabelOrValue(expectedSource, timeout: 5))
        XCTAssertTrue(field.isHittable, "the palette must stay above the main window")
        field.click()
        typeText("viernes", in: app)
        XCTAssertTrue(field.waitForValue("viernes", timeout: 5))
        XCTAssertTrue(
            app.buttons["palette-hit-0"].waitForExistenceFast(timeout: 10),
            "the palette must publish instant local FTS results")
        typeKey(.return, modifierFlags: [], in: app)
        // `palette-answer` renders only from `state.answer`, which nothing but
        // `submit()` sets — so its presence *is* the proof that Enter ran the
        // full Ask workflow rather than reusing the instant FTS hits.
        //
        // Deliberately not asserting the answer's words. Those come from
        // `RAGAnswerer`, an on-device Foundation Models session: when the model
        // is unavailable or throttled the workflow honestly falls back to
        // "Closest passages from your meetings:" with the same citations.
        // Pinning the generated sentence made this gate fail about half the
        // time for a reason that was never a regression.
        // Any element type: a structured answer (bullets, tables) is a container, not one text.
        XCTAssertTrue(
            app.descendants(matching: .any)["palette-answer"].waitForExistenceFast(timeout: 20),
            "Enter must use the same full Ask workflow")
        XCTAssertTrue(app.buttons["palette-copy-answer"].exists)
        let citation = app.buttons["palette-citation-0"]
        XCTAssertTrue(citation.exists)
        XCTAssertTrue(citation.label.contains("Test meeting · 00:03"))
        let paletteWindow = app.windows["command-palette-window"]
        XCTAssertTrue(
            paletteWindow.waitForExistenceFast(timeout: 5),
            "the palette window must remain visible while showing its answer")
        attachElementScreenshot(of: paletteWindow, named: "band-6c5-command-palette-answer")

        citation.click()
        let currentTime = app.staticTexts["player-current-time"]
        XCTAssertTrue(currentTime.waitForExistenceFast(timeout: 10))
        XCTAssertTrue(currentTime.waitForValue("0:03", timeout: 10))
    }

    @MainActor
    func testLaunchRecoversInterruptedStagingAudio() throws {
        let app = try XCUIApplication.portavoz(seedRecovery: true)
        app.launchPortavoz()
        defer { finishUITestApplication(app) }

        XCTAssertTrue(
            app.waitForSeededLibraryToSettle(timeout: 30),
            "launch recovery must complete before the recovered meeting is selected")
        let meeting = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH 'library-meeting-'"))
            .firstMatch
        XCTAssertTrue(meeting.exists, "launch recovery must return interrupted audio")
        meeting.click()
        XCTAssertTrue(
            app.control(withIdentifier: "player-play-pause").waitForExistenceFast(timeout: 10),
            "the recovered CAF must be playable without loading an ML model")
        XCTAssertTrue(
            app.control(withIdentifier: "detail-refine").exists,
            "the recovered meeting must retain its explicit transcript recovery action")
    }

    @MainActor
    func testLaunchResumesDurablePostCaptureProcessing() throws {
        let app = try XCUIApplication.portavoz(seedProcessing: true)
        app.launchPortavoz()
        defer { finishUITestApplication(app) }

        XCTAssertTrue(
            app.staticTexts["Durable processing recovery"]
                .firstMatch.waitForExistenceFast(timeout: 15),
            "the durable processing fixture must remain discoverable while work resumes")
        let meeting = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH 'library-meeting-'"))
            .firstMatch
        XCTAssertTrue(meeting.waitForExistenceFast(timeout: 5))
        XCTAssertTrue(meeting.waitForHittable(timeout: 10))
        meeting.click()

        XCTAssertTrue(
            app.staticTexts["El procesamiento durable conserva este texto."]
                .waitForExistenceFast(timeout: 10),
            "diarization completion must atomically preserve the original transcript")
        XCTAssertTrue(
            app.staticTexts["Durable processing finished."]
                .waitForExistenceFast(timeout: 15),
            "the resumed worker must publish its dependent summary and refresh the detail")
        attachScreenshot(of: app, named: "durable-post-capture-recovery")
    }

    @MainActor
    func testLibrarySearchHistoryPersistsRecallsFiltersAndClears() throws {
        let storeRoot = try UITestStorage.makeDirectory()
        do {
            let app = try XCUIApplication.portavoz(
                seedDemo: true,
                makeTemporaryDirectory: { storeRoot })
            app.launchPortavoz()
            defer { finishUITestApplication(app) }

            XCTAssertTrue(app.waitForSeededLibraryToSettle(timeout: 30))

            let search = app.textFields["library-search-field"]
            XCTAssertTrue(search.waitForHittable(timeout: 5))
            search.click()
            typeText("presupuesto", in: app)
            XCTAssertTrue(search.waitForValue("presupuesto", timeout: 5))
            typeKey(.return, modifierFlags: [], in: app)

            let firstHit = app.descendants(matching: .any)
                .matching(NSPredicate(format: "identifier BEGINSWITH 'library-search-hit-'"))
                .firstMatch
            XCTAssertTrue(firstHit.waitForExistenceFast(timeout: 5))

            let clearSearch = app.buttons["library-search-clear"]
            XCTAssertTrue(clearSearch.waitForHittable(timeout: 5))
            clearSearch.click()
            XCTAssertTrue(search.waitForValue("", timeout: 5))

            search.click()
            let historyItem0 = app.buttons["library-search-history-item-0"]
            XCTAssertTrue(historyItem0.waitForExistenceFast(timeout: 5))
            XCTAssertTrue(historyItem0.label.contains("presupuesto"))

            typeText("modelo", in: app)
            XCTAssertTrue(search.waitForValue("modelo", timeout: 5))
            typeKey(.return, modifierFlags: [], in: app)

            XCTAssertTrue(clearSearch.waitForHittable(timeout: 5))
            clearSearch.click()
            XCTAssertTrue(search.waitForValue("", timeout: 5))
            search.click()

            typeKey(.upArrow, modifierFlags: [], in: app)
            XCTAssertTrue(search.waitForValue("modelo", timeout: 5))
            typeKey(.upArrow, modifierFlags: [], in: app)
            XCTAssertTrue(search.waitForValue("presupuesto", timeout: 5))
            typeKey(.downArrow, modifierFlags: [], in: app)
            XCTAssertTrue(search.waitForValue("modelo", timeout: 5))
            typeKey(.downArrow, modifierFlags: [], in: app)
            XCTAssertTrue(search.waitForValue("", timeout: 5))

            typeText("pre", in: app)
            XCTAssertTrue(search.waitForValue("pre", timeout: 5))
            XCTAssertTrue(historyItem0.waitForExistenceFast(timeout: 5))
            XCTAssertTrue(historyItem0.label.contains("presupuesto"))
            XCTAssertFalse(app.buttons["library-search-history-item-1"].exists)
            attachScreenshot(of: app, named: "pr-library-search-history")
        }

        let relaunched = try XCUIApplication.portavoz(
            makeTemporaryDirectory: { storeRoot })
        relaunched.launchPortavoz()
        defer { finishUITestApplication(relaunched) }

        // The relaunch reopens the same library without reseeding, so no seed-ready signal exists.
        XCTAssertTrue(relaunched.prepareForInteraction(timeout: 30))

        let search = relaunched.textFields["library-search-field"]
        XCTAssertTrue(search.waitForHittable(timeout: 5))
        search.click()

        let item0 = relaunched.buttons["library-search-history-item-0"]
        let item1 = relaunched.buttons["library-search-history-item-1"]
        XCTAssertTrue(item0.waitForExistenceFast(timeout: 5))
        XCTAssertTrue(item1.waitForExistenceFast(timeout: 5))
        XCTAssertTrue(item0.label.contains("modelo"))
        XCTAssertTrue(item1.label.contains("presupuesto"))

        let removeFirst = relaunched.buttons["library-search-history-remove-0"]
        XCTAssertTrue(removeFirst.waitForHittable(timeout: 5))
        removeFirst.click()
        XCTAssertTrue(
            waitForUITestCondition(timeout: 5) {
                item0.exists && item0.label.contains("presupuesto") && !item1.exists
            },
            "removing one recent search promotes the remaining entry cleanly")

        let clearHistory = relaunched.buttons["library-search-history-clear"]
        XCTAssertTrue(clearHistory.waitForHittable(timeout: 5))
        clearHistory.click()
        XCTAssertTrue(item0.waitForDisappearance(timeout: 5))
    }

    @MainActor
    func testTrashShowsWaitingForMissingDriveAndConfirmsTextOnlyPurge() throws {
        let app = try XCUIApplication.portavoz(seedDemo: true)
        let audioRoot = URL(
            fileURLWithPath: try XCTUnwrap(app.launchEnvironment["PORTAVOZ_AUDIO_ROOT"]))
        try FileManager.default.createDirectory(at: audioRoot, withIntermediateDirectories: true)
        let missingRoot = audioRoot.appendingPathComponent("disconnected-external-drive").path
        try missingRoot.write(
            to: audioRoot.appendingPathComponent("recordings-root.txt"),
            atomically: true,
            encoding: .utf8)
        app.launchArguments += ["-seed-missing-drive-trash"]
        app.launchPortavoz()
        defer { finishUITestApplication(app) }

        XCTAssertTrue(app.waitForSeededLibraryToSettle())
        let trashHeader = app.control(withIdentifier: "library-section-trash")
        XCTAssertTrue(trashHeader.waitForExistenceFast(timeout: 10))
        let waitingCount = app.control(withIdentifier: "trash-waiting-count")
        XCTAssertTrue(waitingCount.waitForExistenceFast(timeout: 10))
        XCTAssertTrue(waitingCount.label.contains("1"))
        XCTAssertTrue(waitingCount.label.contains("disconnected-external-drive"))
        trashHeader.click()

        XCTAssertTrue(app.staticTexts["Kept for 30 days, then removed for good."].waitForExistenceFast(timeout: 10))
        let waitingFooter = app.control(withIdentifier: "trash-waiting-for-drive")
        XCTAssertTrue(waitingFooter.waitForExistenceFast(timeout: 10))
        let footerText = "\(waitingFooter.label) \(waitingFooter.value as? String ?? "")"
        XCTAssertTrue(footerText.contains("1"))
        XCTAssertTrue(footerText.contains("disconnected-external-drive"))
        attachScreenshot(of: app, named: "pr-trash-missing-drive")

        let expiredID = "56100000-0000-4000-8000-000000000001"
        let restoreButton = app.buttons["trash-restore-\(expiredID)"]
        XCTAssertTrue(restoreButton.waitForExistenceFast(timeout: 10))
        restoreButton.rightClick()
        let purgeItem = app.menuItems["trash-purge-\(expiredID)"]
        XCTAssertTrue(purgeItem.waitForExistenceFast(timeout: 5))
        purgeItem.click()

        let confirm = app.buttons["trash-purge-text-only-confirm"]
        let cancel = app.buttons["trash-purge-text-only-cancel"]
        XCTAssertTrue(confirm.waitForExistenceFast(timeout: 5))
        XCTAssertTrue(cancel.exists)
        attachScreenshot(of: app, named: "pr-trash-text-only-dialog")

        cancel.click()
        XCTAssertTrue(confirm.waitForDisappearance(timeout: 5))
        XCTAssertTrue(waitingFooter.exists)

        restoreButton.rightClick()
        XCTAssertTrue(purgeItem.waitForExistenceFast(timeout: 5))
        purgeItem.click()
        XCTAssertTrue(confirm.waitForExistenceFast(timeout: 5))
        confirm.click()
        XCTAssertTrue(waitingFooter.waitForDisappearance(timeout: 10))
    }
}
