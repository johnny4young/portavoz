import AppKit
import XCTest

/// Drives a seeded meeting to verify the redesigned detail view renders —
/// the automated stand-in for eyeballing it. Launches with `-seed-demo`
/// so the library has one deterministic meeting with a transcript, a
/// tabbed summary (with a coauthoring ▸ bullet under Decisiones), meeting
/// health, chapters, a content-free privacy receipt in the right rail, and a
/// player.
final class MeetingDetailUITests: PortavozUITestCase {
    @MainActor
    func testFiveThousandSegmentDetailRendersFromDisposableScaleFixture() throws {
        let app = try XCUIApplication.portavoz(
            seedScale: true,
            scaleSegmentCount: 5_000)
        defer { finishUITestApplication(app) }
        app.launchPortavoz()
        XCTAssertTrue(
            app.waitForSeedFixtureReady(timeout: 45),
            "the disposable 5,000-segment aggregate must finish before presentation checks")

        XCTAssertTrue(
            app.staticTexts["Scale baseline · 2 h · 5000 segments"]
                .waitForExistenceFast(timeout: 30),
            "the disposable 2-hour fixture must navigate to Meeting Detail")
        let transcriptTitle = app.staticTexts["detail-transcript-title"]
        XCTAssertTrue(
            transcriptTitle.waitForExistenceFast(timeout: 10),
            "Meeting Detail must render first content for 5,000 segments")
        XCTAssertTrue(
            app.staticTexts["Scale baseline summary revision 1."].waitForExistenceFast(timeout: 15),
            "the 5,000-segment detail must render its initial summary")
        selectRailTab("marginalia", in: app)
        XCTAssertTrue(
            app.control(withIdentifier: "detail-chapters").waitForExistenceFast(timeout: 10),
            "the scale detail must complete its chapter projection")
        attachScreenshot(of: app, named: "meeting-detail-scale-5000-segments")
        XCTAssertTrue(app.revealMeetingDetailSection(.transcript))
        let rows = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH 'transcript-segment-'"))
        XCTAssertTrue(rows.firstMatch.waitForExistenceFast(timeout: 10), "the page scrolls to the first rows")
        XCTAssertLessThan(rows.count, 400, "rows stay lazy inside the page scroll")
    }

    @MainActor
    func testTwentyThousandSegmentDetailRendersFromDisposableScaleFixture() throws {
        let app = try XCUIApplication.portavoz(
            seedScale: true,
            scaleSegmentCount: 20_000,
            scaleAutoSummaryUpdate: true)
        app.configureFeatureUITestHandshake(
            argument: "-scale-auto-summary-handshake",
            name: "scale-summary-20000",
            readyEnvironmentKey: "PORTAVOZ_UI_TEST_SCALE_SUMMARY_READY_PATH",
            continueEnvironmentKey: "PORTAVOZ_UI_TEST_SCALE_SUMMARY_CONTINUE_PATH")
        defer { finishUITestApplication(app) }
        app.launchPortavoz()
        XCTAssertTrue(
            app.waitForSeedFixtureReady(timeout: 45),
            "the disposable 20,000-segment aggregate must finish before presentation checks")

        XCTAssertTrue(
            app.staticTexts["Scale baseline · 2 h · 20000 segments"]
                .waitForExistenceFast(timeout: 40),
            "the disposable 20,000-segment fixture must navigate to Meeting Detail")
        let transcriptTitle = app.staticTexts["detail-transcript-title"]
        XCTAssertTrue(
            transcriptTitle.waitForExistenceFast(timeout: 15),
            "Meeting Detail must render first content for 20,000 segments")
        let generatedDocument = app.control(withIdentifier: "detail-generated-document")
        XCTAssertTrue(
            generatedDocument.waitForExistenceFast(timeout: 15),
            "the scale detail must expose one bounded generated-document surface")
        XCTAssertTrue(
            generatedDocument.staticTexts["Scale baseline summary revision 1."].waitForExistenceFast(timeout: 15),
            "the first subscribed summary must render before the fixture updates it")
        XCTAssertTrue(
            app.continueFeatureUITestHandshake(
                readyEnvironmentKey: "PORTAVOZ_UI_TEST_SCALE_SUMMARY_READY_PATH",
                continueEnvironmentKey:
                    "PORTAVOZ_UI_TEST_SCALE_SUMMARY_CONTINUE_PATH"),
            "the test must release the summary update only after observing revision 1")
        selectRailTab("marginalia", in: app)
        XCTAssertTrue(
            app.control(withIdentifier: "detail-chapters").waitForExistenceFast(timeout: 15),
            "the 20,000-segment detail must complete its chapter projection")
        XCTAssertTrue(
            generatedDocument.staticTexts["Scale baseline summary revision 2."].waitForExistenceFast(timeout: 15),
            "the 20,000-segment detail must stay subscribed to scoped summary updates")
    }

    @MainActor
    private func resetEvidenceNavigation(
        chapter: XCUIElement, playbackToggle: XCUIElement, in app: XCUIApplication
    ) throws {
        if !(chapter.exists && chapter.isHittable) { selectRailTab("marginalia", in: app) } // one column hides it
        // The cited line starts three seconds in, so skip back after a pause that may land on it.
        for control in [chapter, playbackToggle, app.buttons["player-skip-back"]] {
            XCTAssertTrue(control.waitForHittable(timeout: 5))
            control.click()
        }
        XCTAssertTrue(
            try waitForEvidenceNavigation(in: app, selected: false),
            "reset must leave the cited timestamp AND deselect the source row")
    }

    /// The rail shows one lens at a time; its tabs are lifted near the page top so the lens stays in view.
    @MainActor
    private func selectRailTab(_ tab: String, in app: XCUIApplication) {
        let button = app.buttons["detail-rail-tab-\(tab)"]
        let page = app.control(withIdentifier: "detail-page-scroll")
        if button.waitForExistenceFast(timeout: 10), page.exists {
            let delta = page.frame.minY + 16 - button.frame.minY
            if abs(delta) >= 1 { page.scroll(byDeltaX: 0, deltaY: delta) }
        }
        XCTAssertTrue(
            button.waitForStableFrame(timeout: 5)
                || button.revealVertically(in: page, maxScrolls: 12, maximumStep: 800),
            "the rail must offer the \(tab) lens")
        button.click()
    }

    /// Privacy and action history live behind the activity chip under the
    /// title; the popover carries the auditable detail.
    @MainActor
    private func openActivity(in app: XCUIApplication) -> XCUIElement {
        app.openMeetingActivity()
    }

    @MainActor
    private func closeActivity(in app: XCUIApplication) {
        let popover = app.control(withIdentifier: "detail-activity-popover")
        guard popover.exists else { return }
        // Escape closes a transient popover; it is not a sheet, so the
        // keyboard admission rule needs no modal anchor.
        typeKey(.escape, modifierFlags: [], in: app)
        XCTAssertTrue(
            popover.waitForDisappearance(timeout: 5),
            "Escape must close the activity popover")
    }

    @MainActor
    private func waitForEvidenceNavigation(
        in app: XCUIApplication,
        selected: Bool
    ) throws -> Bool {
        try waitForUITestCondition(timeout: 5) {
            let snapshot = try app.windows["main-AppWindow-1"].snapshot()
            let rows = uiSnapshotMatches({
                $0.identifier == "transcript-segment-B5B00000-0000-4000-8000-000000000002"
            }, in: snapshot)
            let clocks = uiSnapshotMatches({ $0.identifier == "player-current-time" }, in: snapshot)
            guard rows.count == 1, clocks.count == 1,
                  let time = clocks[0].value as? String, !time.isEmpty else { return false }
            return rows[0].isSelected == selected && ((time == "0:03") == selected)
        }
    }

    /// Launches the app on the seeded meeting with isolated audio. Point
    /// PORTAVOZ_TEST_AUDIO_ROOT at a folder holding a REAL recording
    /// (Audio/<uuid>/…) to exercise the player on real audio instead.
    @MainActor
    private func launchOnSeededMeeting(
        latestRecipe: Bool = false,
        refineRunning: Bool = false,
        justRecorded: Bool = false,
        processingFailure: Bool = false,
        withoutSummary: Bool = false,
        staleDerived: Bool = false,
        commitmentInbox: Bool = false,
        simulateNoAppleIntelligence: Bool = false,
        unnamedSpeaker: Bool = false,
        aiSuggestions: Bool = false,
        abandonedSummary: Bool = false,
        simulateSkillEffectFailureOnce: Bool = false,
        simulateApuntadorRefreshSuccess: Bool = false,
        summaryEngine: String? = nil,
        compactWindow: Bool = false,
        minimumWindow: Bool = false,
        recapPasteboardName: String? = nil,
        extraArguments: [String] = []
    ) throws -> XCUIApplication {
        let app = try XCUIApplication.portavoz(
            seedDemo: true,
            seedLatestRecipe: latestRecipe,
            seedRefineRunning: refineRunning,
            seedJustRecorded: justRecorded,
            seedProcessingFailure: processingFailure,
            seedWithoutSummary: withoutSummary,
            seedStaleDerived: staleDerived,
            seedCommitmentInbox: commitmentInbox,
            simulateNoAppleIntelligence: simulateNoAppleIntelligence,
            simulateSkillEffectFailureOnce: simulateSkillEffectFailureOnce,
            simulateApuntadorRefreshSuccess: simulateApuntadorRefreshSuccess)
        if justRecorded {
            app.launchArguments += ["-mirrorAfterMeeting", "true"]
        }
        if minimumWindow {
            app.launchArguments.append("-seed-minimum-transcript-window")
        } else if compactWindow {
            app.launchArguments.append("-seed-compact-transcript-window")
        }
        if unnamedSpeaker {
            app.launchArguments.append("-seed-unnamed-speaker")
        }
        if aiSuggestions {
            app.launchArguments.append("-seed-ai-suggestions")
        }
        app.launchArguments += extraArguments
        if abandonedSummary {
            app.launchArguments.append("-seed-abandoned-summary")
        }
        if let summaryEngine {
            app.launchArguments += ["-summaryEngine", summaryEngine]
        }
        if let recapPasteboardName {
            app.launchArguments.append("-uitest-recap-pasteboard")
            app.launchEnvironment["PORTAVOZ_UI_TEST_RECAP_PASTEBOARD"] = recapPasteboardName
        }
        if let audio = ProcessInfo.processInfo.environment["PORTAVOZ_TEST_AUDIO_ROOT"] {
            app.launchEnvironment["PORTAVOZ_AUDIO_ROOT"] = audio
        }
        app.launchPortavoz()
        XCTAssertTrue(
            app.waitForSeededLibraryToSettle(),
            "the complete seeded aggregate must settle before selecting it")
        // Select the real library row by structure, not the duplicated title
        // text (it also appears under To-dos and can point at a stale scroll
        // snapshot during rapid relaunches).
        let meeting = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH 'library-meeting-'"))
            .firstMatch
        // Existing isn't enough on the coldest launch: seeding bumps
        // the scoped observation, the list re-renders, and `click` re-resolves this
        // query — against a snapshot that can already be stale ("Failed to get
        // matching snapshot"). Waiting for hittable re-resolves until it settles.
        _ = try XCTUnwrap(
            app.prepareForInteraction() ? app : nil,
            "Portavoz must own the foreground before selecting the seeded meeting")
        XCTAssertTrue(
            meeting.waitForStableFrame(timeout: 10),
            "the seeded meeting must settle after the app returns to the foreground")
        meeting.click()
        return app
    }

    @MainActor
    func testCorrectedTranscriptMarksDerivedArtifactsStale() throws {
        let app = try launchOnSeededMeeting(staleDerived: true)
        defer { finishUITestApplication(app) }
        XCTAssertTrue(app.revealMeetingDetailSection(.summary))

        XCTAssertTrue(
            app.control(withIdentifier: "detail-stale-summary")
                .waitForExistenceFast(timeout: 10),
            "a summary generated before the correction must be labelled stale")
        XCTAssertTrue(
            app.control(withIdentifier: "detail-stale-summary-regenerate")
                .waitForExistenceFast(timeout: 5),
            "the stale summary must expose explicit on-demand regeneration")
        XCTAssertFalse(
            app.buttons["detail-thin-summary-suggestion"].exists,
            "a stale summary must not compete with an unrelated thin-summary suggestion")
        selectRailTab("apuntador", in: app)
        XCTAssertTrue(
            app.control(
                withIdentifier:
                    "apuntador-card-B5F00000-0000-4000-8000-000000000002-stale")
                .waitForExistenceFast(timeout: 10),
            "an Apuntador answer generated before the correction must be labelled stale")
        XCTAssertTrue(
            app.buttons["detail-apuntador-refresh"].waitForExistenceFast(timeout: 5),
            "stale Apuntador answers must expose one explicit section refresh")
        XCTAssertFalse(
            app.control(
                withIdentifier:
                    "apuntador-card-B5F00000-0000-4000-8000-000000000002-answer-evidence-0")
                .exists,
            "stale evidence must not remain an actionable jump")
        attachScreenshot(of: app, named: "meeting-detail-stale-derived-artifacts")
    }

    @MainActor
    func testExplicitApuntadorRefreshUsesCorrectedTranscript() throws {
        let app = try launchOnSeededMeeting(
            staleDerived: true,
            simulateApuntadorRefreshSuccess: true)
        defer { finishUITestApplication(app) }

        selectRailTab("apuntador", in: app)
        let refresh = app.buttons["detail-apuntador-refresh"]
        XCTAssertTrue(
            refresh.waitForExistenceFast(timeout: 10),
            "the stale Apuntador snapshot must offer explicit regeneration")
        XCTAssertTrue(
            refresh.waitForStableFrame(timeout: 5),
            "the refresh control must settle before activation")
        refresh.click()

        XCTAssertTrue(
            app.staticTexts["El rollout corregido queda para el lunes."]
                .waitForExistenceFast(timeout: 10),
            "the refreshed answer must come from the corrected transcript projection")
        XCTAssertTrue(
            app.control(
                withIdentifier:
                    "apuntador-card-B5F00000-0000-4000-8000-000000000002-stale")
                .waitForDisappearance(timeout: 10),
            "the stale card must be replaced only after current publication succeeds")
        XCTAssertTrue(
            app.buttons["detail-apuntador-refresh"].waitForDisappearance(timeout: 10),
            "the refresh control must disappear once every card matches current corrections")
        attachScreenshot(of: app, named: "meeting-detail-apuntador-refreshed")
    }

    @MainActor
    func testNoAppleIntelligenceApuntadorRefreshPreservesStaleAnswers() throws {
        let app = try launchOnSeededMeeting(
            staleDerived: true,
            simulateNoAppleIntelligence: true)
        defer { finishUITestApplication(app) }

        selectRailTab("apuntador", in: app)
        let refresh = app.buttons["detail-apuntador-refresh"]
        XCTAssertTrue(
            refresh.waitForStableFrame(timeout: 10),
            "a Mac without Apple Intelligence must expose the explicit action without pretending it can run")
        refresh.click()

        let expectedError = UITestLocale.environmentLocale == "es"
            ? "El Apuntador no está disponible: "
                + "Apple Intelligence está desactivado (Ajustes del Sistema → Apple Intelligence y Siri)"
            : "Apuntador is unavailable: "
                + "Apple Intelligence is turned off (System Settings → Apple Intelligence & Siri)"
        XCTAssertTrue(
            app.staticTexts[expectedError].waitForExistenceFast(timeout: 10),
            "a Mac without Apple Intelligence must explain the exact model requirement")
        XCTAssertTrue(
            app.control(
                withIdentifier:
                    "apuntador-card-B5F00000-0000-4000-8000-000000000002-stale")
                .exists,
            "an unavailable provider must preserve the previous stale snapshot")
        XCTAssertTrue(
            app.buttons["detail-apuntador-refresh"].exists,
            "the explicit retry must remain available after an unavailable pass")
    }

    @MainActor
    func testTranscriptCorrectionKeepsOriginalEvidenceAndDurableUndo() throws {
        let app = try launchOnSeededMeeting()
        defer { finishUITestApplication(app) }
        XCTAssertTrue(app.revealMeetingDetailSection(.transcript))

        let correct = app.buttons[
            "transcript-correct-B5B00000-0000-4000-8000-000000000002"]
        XCTAssertTrue(
            correct.waitForExistenceFast(timeout: 10),
            "a stable accepted source row must expose its correction action")
        let transcriptScroll = app.control(withIdentifier: "detail-page-scroll")
        guard correct.revealVertically(in: transcriptScroll, maxScrolls: 4) else {
            XCTFail("the correction action must be fully visible before activation")
            return
        }
        let correctFrame = correct.frame
        XCTAssertGreaterThanOrEqual(
            correctFrame.width,
            28,
            "the correction action must expose a usable pointer target")
        XCTAssertGreaterThanOrEqual(
            correctFrame.height,
            28,
            "the correction action must expose a usable pointer target")
        correct.click()

        let editor = app.control(withIdentifier: "transcript-correction-editor")
        XCTAssertTrue(
            editor.waitForExistenceFast(timeout: 5),
            "text and speaker editing must use one focused accessible surface")
        let originalEvidence = app.control(
            withIdentifier: "transcript-correction-original-evidence")
        XCTAssertTrue(originalEvidence.waitForExistenceFast(timeout: 5))
        originalEvidence.click()
        let acceptedEvidence = app.staticTexts[
            "El rollout del modelo queda para el viernes."]
        XCTAssertTrue(
            acceptedEvidence.waitForExistenceFast(timeout: 5),
            "the accepted transcript must remain available as immutable evidence")

        let textEditor = app.textViews["transcript-correction-text"]
        XCTAssertTrue(textEditor.waitForExistenceFast(timeout: 5))
        textEditor.click()
        typeKey("a", modifierFlags: .command, in: app, modalAnchor: "transcript-correction-text")
        let correction = "El rollout del modelo queda para el lunes."
        typeText(correction, in: app, modalAnchor: "transcript-correction-text")
        XCTAssertTrue(textEditor.waitForValue(correction, timeout: 5))
        let speakerPicker = app.popUpButtons["transcript-correction-speaker"]
        XCTAssertTrue(speakerPicker.waitForExistenceFast(timeout: 5))
        speakerPicker.click()
        let localSpeaker = app.menuItems["Me"]
        XCTAssertTrue(
            localSpeaker.waitForExistenceFast(timeout: 5),
            "one focused edit must support speaker correction beside text")
        localSpeaker.click()
        attachScreenshot(of: app, named: "transcript-correction-original-evidence")
        app.buttons["transcript-correction-save"].click()

        let transcript = app.control(withIdentifier: "detail-transcript-section")
        let correctedReading = transcript.descendants(matching: .staticText)
            .matching(NSPredicate(
                format: "label == %@ OR value == %@",
                "El rollout del modelo queda para el lunes.",
                "El rollout del modelo queda para el lunes."))
            .firstMatch
        XCTAssertTrue(
            correctedReading.waitForExistenceFast(timeout: 10),
            "the composed Meeting Detail reading must update after persistence")
        XCTAssertTrue(correct.waitForExistenceFast(timeout: 5))
        XCTAssertTrue(
            correct.revealVertically(in: transcriptScroll, maxScrolls: 4),
            "the corrected source action must remain visible before undo")
        correct.click()
        let undo = app.buttons["transcript-correction-undo"]
        XCTAssertTrue(
            undo.waitForExistenceFast(timeout: 5),
            "an active correction must expose durable restore-based undo")
        undo.click()

        let restoredReading = transcript.descendants(matching: .staticText)
            .matching(NSPredicate(
                format: "label == %@ OR value == %@",
                "El rollout del modelo queda para el viernes.",
                "El rollout del modelo queda para el viernes."))
            .firstMatch
        XCTAssertTrue(
            restoredReading.waitForExistenceFast(timeout: 10),
            "undo must restore the accepted reading without deleting history")
    }

    @MainActor
    func testShortWindowPageReachesSummaryAndTranscriptCorrection() throws {
        let compactHeight = try assertShortWindowPage(minimumWindow: false)
        let minimumHeight = try assertShortWindowPage(minimumWindow: true)
        XCTAssertLessThan(
            minimumHeight, compactHeight,
            "native minimum content height includes titlebar chrome but stays below 620pt")
    }

    /// A short window has no separate panes: the summary, a cited source and
    /// a transcript correction are all reached by scrolling one page.
    @MainActor
    private func assertShortWindowPage(minimumWindow: Bool) throws -> CGFloat {
        let app = try launchOnSeededMeeting(
            compactWindow: !minimumWindow,
            minimumWindow: minimumWindow)
        defer { finishUITestApplication(app) }

        let window = app.windows["main-AppWindow-1"]
        XCTAssertTrue(window.waitForStableFrame(timeout: 10))
        XCTAssertLessThanOrEqual(
            window.frame.height, 640,
            "the disposable fixture must actually use a compact window")
        let page = app.control(withIdentifier: "detail-page-scroll")
        XCTAssertTrue(page.waitForExistenceFast(timeout: 10), "the meeting reads as one scrolling page")
        XCTAssertFalse(app.buttons["detail-compact-summary"].exists, "no pane selector splits the page")
        XCTAssertTrue(app.buttons["player-play-pause"].waitForExistenceFast(timeout: 10))

        XCTAssertTrue(
            app.control(withIdentifier: "detail-generated-document").waitForExistenceFast(timeout: 5),
            "the generated summary opens the page")
        if !minimumWindow {
            let source = app.control(withIdentifier: "summary-evidence-0")
            XCTAssertTrue(source.waitForExistenceFast(timeout: 5))
            XCTAssertTrue(source.revealVertically(in: page, maxScrolls: 8))
            source.click()
            XCTAssertTrue(
                try waitForEvidenceNavigation(in: app, selected: true),
                "a cited source scrolls the page to its transcript row")
        }

        XCTAssertTrue(app.revealMeetingDetailSection(.transcript))
        let correct = app.buttons["transcript-correct-B5B00000-0000-4000-8000-000000000002"]
        guard correct.waitForExistenceFast(timeout: 10) else {
            attachScreenshot(of: app, named: "short-window-transcript-target-absent")
            XCTFail("correction action absent; page=\(page.frame) window=\(window.frame)")
            return window.frame.height
        }
        guard correct.revealVertically(in: page, maxScrolls: 8) else {
            attachScreenshot(of: app, named: "short-window-transcript-reveal-failure")
            XCTFail(
                "correction action unreachable; target=\(correct.frame) page=\(page.frame) "
                    + "window=\(window.frame) hittable=\(correct.isHittable)")
            return window.frame.height
        }
        let player = app.control(withIdentifier: "detail-player-section")
        if player.exists {
            XCTAssertLessThanOrEqual(correct.frame.maxY, player.frame.minY, "the docked player never covers a row")
        }
        correct.click()
        XCTAssertTrue(
            app.control(withIdentifier: "transcript-correction-editor")
                .waitForExistenceFast(timeout: 5),
            "the action must open the real correction editor")
        return window.frame.height
    }

    @MainActor
    func testTranscriptStructuralCorrectionsSplitMergeHideAndRestoreEvidence() throws {
        let app = try launchOnSeededMeeting()
        defer { finishUITestApplication(app) }
        XCTAssertTrue(app.revealMeetingDetailSection(.transcript))

        let sourceID = "B5B00000-0000-4000-8000-000000000002"
        let neighborID = "B5F00000-0000-4000-8000-000000000001"
        let correct = app.buttons["transcript-correct-\(sourceID)"]
        XCTAssertTrue(correct.waitForExistenceFast(timeout: 10))
        let transcriptScroll = app.control(withIdentifier: "detail-page-scroll")
        guard correct.revealVertically(in: transcriptScroll, maxScrolls: 4) else {
            XCTFail("the structural correction action must be fully visible before activation")
            return
        }
        correct.click()

        let split = app.buttons["transcript-structure-split"]
        XCTAssertTrue(
            split.waitForExistenceFast(timeout: 5),
            "one accepted line with spoken duration must offer an explicit split")
        split.click()
        XCTAssertTrue(app.control(
            withIdentifier: "transcript-structure-split-first").exists)
        XCTAssertTrue(app.control(
            withIdentifier: "transcript-structure-split-second").exists)
        XCTAssertTrue(app.control(
            withIdentifier: "transcript-structure-split-time").exists)
        attachScreenshot(of: app, named: "transcript-structural-split-evidence")
        app.buttons["transcript-structure-confirm"].click()

        XCTAssertTrue(
            app.staticTexts["El rollout del modelo"].waitForExistenceFast(timeout: 5))
        XCTAssertTrue(app.staticTexts["queda para el viernes."].exists)
        let splitCorrection = app.buttons.matching(NSPredicate(
            format: "identifier BEGINSWITH %@",
            "transcript-correct-\(sourceID)-")).firstMatch
        XCTAssertTrue(
            splitCorrection.waitForExistenceFast(timeout: 5),
            "each visible split part must retain a unique correction route")
        XCTAssertTrue(
            splitCorrection.revealVertically(in: transcriptScroll, maxScrolls: 4),
            "the split source action must be fully visible before restore")
        splitCorrection.click()
        let splitUndo = app.buttons["transcript-structure-undo"]
        XCTAssertTrue(splitUndo.waitForExistenceFast(timeout: 5))
        splitUndo.click()
        let correctionEditor = app.control(
            withIdentifier: "transcript-correction-editor")
        XCTAssertTrue(
            correctionEditor.waitForDisappearance(timeout: 5),
            "split undo must finish and dismiss before resolving the restored row")

        XCTAssertTrue(
            app.staticTexts["El rollout del modelo queda para el viernes."]
                .waitForExistenceFast(timeout: 5),
            "restoring a split must recover the exact accepted line")
        XCTAssertTrue(correct.waitForExistenceFast(timeout: 5))
        XCTAssertTrue(
            correct.revealVertically(in: transcriptScroll, maxScrolls: 4),
            "the restored source action must be fully visible before merge")
        correct.click()

        let merge = app.buttons["transcript-structure-merge-\(neighborID)"]
        XCTAssertTrue(
            merge.waitForExistenceFast(timeout: 5),
            "merge must name the explicit adjacent accepted line")
        merge.click()
        let sheet = app.sheets.firstMatch
        XCTAssertTrue(sheet.staticTexts["El rollout del modelo queda para el viernes."].exists)
        XCTAssertTrue(sheet.staticTexts["¿Cuándo es el rollout?"].exists)
        attachScreenshot(of: app, named: "transcript-structural-correction-evidence")
        app.buttons["transcript-structure-confirm"].click()

        XCTAssertTrue(
            app.staticTexts[
                "El rollout del modelo queda para el viernes. ¿Cuándo es el rollout?"
            ].waitForExistenceFast(timeout: 5),
            "an explicit merge must preserve both accepted texts")

        XCTAssertTrue(correct.waitForExistenceFast(timeout: 5))
        XCTAssertTrue(
            correct.revealVertically(in: transcriptScroll, maxScrolls: 4),
            "the merged source action must be fully visible before restore")
        correct.click()
        let undo = app.buttons["transcript-structure-undo"]
        XCTAssertTrue(
            undo.waitForExistenceFast(timeout: 5),
            "merged evidence must expose durable restore-based undo")
        undo.click()
        XCTAssertTrue(
            correctionEditor.waitForDisappearance(timeout: 5),
            "merge undo must finish and dismiss before resolving the restored row")

        let restoredReading = app.control(
            withIdentifier: "detail-transcript-section").staticTexts[
            "El rollout del modelo queda para el viernes."]
        XCTAssertTrue(
            restoredReading.waitForExistenceFast(timeout: 5),
            "restore-based merge undo must reactivate the accepted reading")
        XCTAssertTrue(correct.waitForExistenceFast(timeout: 5))
        XCTAssertTrue(
            correct.revealVertically(in: transcriptScroll, maxScrolls: 4),
            "the restored source action must be fully visible before hiding")
        correct.click()
        let hide = app.buttons["transcript-structure-suppress"]
        XCTAssertTrue(hide.waitForExistenceFast(timeout: 5))
        hide.click()
        app.buttons["transcript-structure-confirm"].click()

        XCTAssertTrue(
            restoredReading.waitForDisappearance(timeout: 10),
            "hiding must remove the accepted reading from the visible transcript")

        let hiddenLines = app.buttons["transcript-hidden-lines"]
        XCTAssertTrue(
            hiddenLines.waitForExistenceFast(timeout: 5),
            "suppressed speech must remain discoverable as hidden evidence")
        hiddenLines.click()
        let hiddenSheet = app.control(withIdentifier: "transcript-hidden-lines-sheet")
        XCTAssertTrue(hiddenSheet.waitForExistenceFast(timeout: 5))
        XCTAssertTrue(hiddenSheet.staticTexts[
            "El rollout del modelo queda para el viernes."
        ].exists)
        let restore = app.buttons.matching(NSPredicate(
            format: "identifier BEGINSWITH 'transcript-hidden-restore-'"
        )).firstMatch
        XCTAssertTrue(restore.waitForExistenceFast(timeout: 5))
        restore.click()

        XCTAssertTrue(
            restoredReading.waitForExistenceFast(timeout: 5),
            "restore must recover the accepted row without erasing history")
    }

    @MainActor
    func testUnnamedSpeakerOffersExplicitNameSuggestions() throws {
        let app = try launchOnSeededMeeting(unnamedSpeaker: true, extraArguments: ["-seed-speaker-name-suggestion"])
        defer { finishUITestApplication(app) }

        let stored = app.control(withIdentifier: "detail-name-suggestion-S1")
        XCTAssertTrue(waitForUITestCondition(timeout: 10) { renderedText(of: stored).contains("Nadia") }, "stored, unasked")
        XCTAssertTrue(app.control(withIdentifier: "detail-header-section").waitForExistenceFast(timeout: 10),
                      "meeting identity and participants must stay inside the header section")
        let suggestNames = app.control(withIdentifier: "detail-suggest-names")
        XCTAssertFalse(suggestNames.exists, "a shown suggestion replaces the manual button")
        attachScreenshot(of: app, named: "meeting-name-suggestions")
        let dismiss = app.buttons["detail-name-suggestion-dismiss-S1"]
        // macOS 26 can keep hit-testing the previous page until the resting pointer
        // moves. A click then scrolls the header out of view to reach the button.
        if !dismiss.waitForStableFrame(timeout: 2) {
            dismiss.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).hover()
        }
        XCTAssertTrue(
            dismiss.waitForStableFrame(timeout: 5),
            "button \(dismiss.frame) in page \(app.control(withIdentifier: "detail-page-scroll").frame)")
        dismiss.click()
        XCTAssertTrue(suggestNames.waitForExistenceFast(timeout: 10), "Suggest names returns as a manual retry")
        XCTAssertFalse(
            app.control(withIdentifier: "cast-speaker-Me").label.isEmpty,
            "the local speaker remains distinct from remote naming candidates")
        XCTAssertTrue(app.control(withIdentifier: "detail-header-section").waitForStableFrame(timeout: 5),
                      "the detail header must finish its navigation transition")
    }

    @MainActor
    func testAConfidentVoiceMatchNamesTheSpeakerAndCanBeUndone() throws {
        let app = try launchOnSeededMeeting(extraArguments: ["-seed-voice-match", "-seed-auto-named-speaker"])
        defer { finishUITestApplication(app) }
        let pill = app.control(withIdentifier: "cast-speaker-S1")
        let pillShowsMarta = { "\(pill.label) \(pill.value as? String ?? "")".contains("Marta") }

        let chip = app.control(withIdentifier: "detail-voice-auto-S1")
        // The chip sits in the margin beside its line, and the transcript is one
        // lazy stack (D697), so it exists only once the transcript is in view.
        XCTAssertTrue(app.revealMeetingDetailSection(.transcript))
        XCTAssertTrue(chip.waitForExistenceFast(timeout: 20), "a name applied after capture offers its Undo")
        XCTAssertTrue(chip.revealVertically(
            in: app.control(withIdentifier: "detail-page-scroll"), maxScrolls: 12, maximumStep: 600))
        attachScreenshot(of: app, named: "pr-margin-voice-match")
        XCTAssertTrue(waitForUITestCondition(timeout: 10, pillShowsMarta), "the cast shows the recognized name")
        XCTAssertTrue(app.control(withIdentifier: "detail-voice-auto-keep-S1").exists)
        let undo = app.control(withIdentifier: "detail-voice-auto-undo-S1")
        XCTAssertTrue(undo.waitForHittable(timeout: 5))
        undo.click()

        XCTAssertTrue(chip.waitForDisappearance(timeout: 10))
        XCTAssertTrue(waitForUITestCondition(timeout: 10) { !pillShowsMarta() }, "Undo clears the name")
        XCTAssertFalse(app.control(withIdentifier: "detail-voice-suggestion-S1").exists, "an undone match stays away")
        XCTAssertTrue(app.revealMeetingDetailSection(.summary))
        let standfirst = app.control(withIdentifier: "detail-standfirst")
        XCTAssertTrue(waitForUITestCondition(timeout: 10) { renderedText(of: standfirst).contains("S1 revisó") }, "summary")
    }

    @MainActor
    func testAISuggestionsCanBeIgnoredAndPlaybackOffersClearMix() throws {
        let app = try launchOnSeededMeeting(
            unnamedSpeaker: true,
            aiSuggestions: true)
        defer { finishUITestApplication(app) }

        let titleDismiss = app.buttons["detail-title-suggestion-dismiss"]
        XCTAssertTrue(titleDismiss.waitForExistenceFast(timeout: 10))
        titleDismiss.click()
        XCTAssertFalse(app.buttons["detail-title-suggestion"].exists)

        XCTAssertTrue(app.revealMeetingDetailSection(.summary))
        let recipeDismiss = app.buttons["detail-recipe-suggestion-dismiss"]
        XCTAssertTrue(recipeDismiss.waitForExistenceFast(timeout: 10))
        recipeDismiss.click()
        XCTAssertFalse(app.buttons["detail-recipe-suggestion"].exists)

        let suggestNames = app.control(withIdentifier: "detail-suggest-names")
        XCTAssertTrue(suggestNames.waitForExistenceFast(timeout: 5))
        suggestNames.click()
        let nameDismiss = app.buttons["detail-name-suggestion-dismiss-S1"]
        XCTAssertTrue(nameDismiss.waitForExistenceFast(timeout: 10))
        nameDismiss.click()
        XCTAssertFalse(app.buttons["detail-name-suggestion-S1"].exists)

        let clearMix = app.buttons["player-clear-playback"]
        XCTAssertTrue(clearMix.waitForExistenceFast(timeout: 10) && clearMix.isSelected, "two channels offer the clear mix, on")
        clearMix.click()
        XCTAssertTrue(waitForUITestCondition(timeout: 5) { !clearMix.isSelected }, "the clear mix is reversible")
        attachScreenshot(of: app, named: "dismissible-ai-suggestions-and-clear-playback")
    }

    @MainActor
    func testStandfirstControlsStayWholeInTheNarrowestWindow() throws {
        let app = try launchOnSeededMeeting(aiSuggestions: true, extraArguments: ["-seed-narrow-window"])
        defer { finishUITestApplication(app) }

        XCTAssertTrue(app.revealMeetingDetailSection(.summary))
        let standfirst = app.control(withIdentifier: "detail-standfirst")
        let generated = app.control(withIdentifier: "detail-generated-document")
        let recipe = app.buttons["detail-recipe-suggestion"]
        XCTAssertTrue(recipe.waitForExistenceFast(timeout: 10))
        XCTAssertTrue(generated.waitForStableFrame(timeout: 5))
        XCTAssertGreaterThanOrEqual(recipe.frame.minY, standfirst.frame.maxY, "the suggestion follows the lede")
        XCTAssertLessThanOrEqual(
            recipe.frame.maxY, generated.frame.maxY - 6, "the suggestion sits above the closing rule, not on it")
        let source = app.control(withIdentifier: "summary-evidence-0")
        let dismiss = app.buttons["detail-recipe-suggestion-dismiss"]
        for control in [recipe, dismiss, source] {
            XCTAssertLessThanOrEqual(control.frame.maxX, generated.frame.maxX + 1, "\(control) stays in the column")
        }
        XCTAssertFalse(
            app.staticTexts["Stays on this Mac. Included only when you export a .portavoz file."].exists,
            "the privacy note lives in the review menu's help")

        let reviewMenu = app.control(withIdentifier: "summary-feedback-menu")
        XCTAssertTrue(reviewMenu.waitForHittable(timeout: 5), "claim review is reachable in the summary margin")
        reviewMenu.click()
        let unsupported = app.menuItems["summary-feedback-unsupported"]
        XCTAssertTrue(unsupported.waitForExistenceFast(timeout: 5))
        XCTAssertTrue(app.menuItems["summary-feedback-correction"].exists)
        unsupported.click()
        let status = app.control(withIdentifier: "summary-feedback-status")
        XCTAssertTrue(status.waitForExistenceFast(timeout: 5))
        let clear = app.buttons["summary-feedback-clear"]
        XCTAssertTrue(clear.waitForHittable(timeout: 5))
        XCTAssertLessThanOrEqual(clear.frame.maxX, generated.frame.maxX + 1)
        attachScreenshot(of: app, named: "pr-meeting-standfirst-narrow")
        clear.click()
        XCTAssertTrue(status.waitForDisappearance(timeout: 5))
    }

    @MainActor
    func testVoiceStripsRunUpToTheirRowControls() throws {
        let app = try launchOnSeededMeeting()
        defer { finishUITestApplication(app) }

        let strips = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH 'voice-turns-'"))
        XCTAssertTrue(waitForUITestCondition(timeout: 10) { strips.count >= 2 })
        XCTAssertTrue(app.control(withIdentifier: "detail-voices").waitForStableFrame(timeout: 5))
        for strip in strips.allElementsBoundByIndex {
            let label = strip.identifier.replacingOccurrences(of: "voice-turns-", with: "")
            let only = app.buttons["voice-only-\(label)"]
            XCTAssertTrue(only.exists, label)
            let gap = only.frame.minX - strip.frame.maxX
            XCTAssertTrue((0...24).contains(gap), "\(label)'s strip ends \(gap) pt before Only")
        }
        attachScreenshot(of: app, named: "pr-meeting-voices-strips")
    }

    @MainActor
    func testManyVoicesKeepSixInTheCastAndFoldTheRestIntoOthers() throws {
        let app = try launchOnSeededMeeting(extraArguments: ["-seed-many-voices"])
        defer { finishUITestApplication(app) }

        let others = app.control(withIdentifier: "cast-others")
        XCTAssertTrue(others.waitForExistenceFast(timeout: 10))
        for label in ["Me", "S2", "S3", "S4", "S5", "S6"] {
            XCTAssertTrue(app.control(withIdentifier: "cast-speaker-\(label)").exists, label)
        }
        XCTAssertFalse(app.control(withIdentifier: "cast-speaker-S11").exists, "folded voices start hidden")
        XCTAssertTrue(app.buttons["voice-only-S2"].exists, "every voice row plays just that voice")
        XCTAssertTrue(app.control(withIdentifier: "detail-header-section").waitForStableFrame(timeout: 5))
        attachScreenshot(of: app, named: "pr-many-voices-cast")

        others.click()
        let folded = app.control(withIdentifier: "cast-speaker-S11")
        XCTAssertTrue(folded.waitForExistenceFast(timeout: 5))
        XCTAssertTrue(app.control(withIdentifier: "cast-speaker-S1").exists)
        attachScreenshot(of: app, named: "pr-many-voices-others-open")

        app.buttons["voice-only-S11"].click()
        others.click()
        XCTAssertTrue(
            app.control(withIdentifier: "cast-speaker-S1").waitForDisappearance(timeout: 5),
            "collapsing folds the quiet voices again")
        XCTAssertTrue(folded.exists, "a folded voice playing alone keeps its row and its Only control")
    }

    @MainActor
    func testFamilyControlsShapeCastSuggestionsTabsAndCommitmentCards() throws {
        let app = try launchOnSeededMeeting(
            commitmentInbox: true,
            unnamedSpeaker: true,
            aiSuggestions: true)
        defer { finishUITestApplication(app) }

        let header = app.control(withIdentifier: "detail-header-section")
        XCTAssertTrue(header.waitForExistenceFast(timeout: 10))
        XCTAssertTrue(app.buttons["detail-title-suggestion"].waitForExistenceFast(timeout: 10))
        XCTAssertTrue(app.control(withIdentifier: "cast-speaker-S1").exists)
        XCTAssertTrue(header.waitForStableFrame(timeout: 5))
        attachScreenshot(of: app, named: "pr-family-cast-and-suggestions")

        XCTAssertTrue(app.revealMeetingDetailSection(.summary))
        let summaryTab = app.control(withIdentifier: "summary-tab-0")
        XCTAssertTrue(summaryTab.waitForExistenceFast(timeout: 10))
        XCTAssertTrue(summaryTab.isSelected, "the selected tab is exposed as selected")

        XCTAssertTrue(app.revealMeetingDetailSection(.transcript))
        let candidateID = "B5E00000-0000-4000-8000-000000000001"
        let caption = app.control(withIdentifier: "margin-commitment-\(candidateID)-caption")
        XCTAssertTrue(
            caption.waitForExistenceFast(timeout: 10),
            "a commitment card names what it holds and when it is due")
        attachScreenshot(of: app, named: "pr-family-tabs-and-cards")
    }

    @MainActor
    func testMeetingPageReadsLikeADocument() throws {
        let app = try launchOnSeededMeeting(aiSuggestions: true)
        defer { finishUITestApplication(app) }

        let kicker = app.control(withIdentifier: "detail-kicker")
        XCTAssertTrue(kicker.waitForExistenceFast(timeout: 10))
        XCTAssertTrue(
            renderedText(of: kicker).localizedCaseInsensitiveContains("30 min")
                && renderedText(of: kicker).localizedCaseInsensitiveContains("Español"),
            "the line above the title carries duration and spoken language")
        XCTAssertTrue(app.buttons["detail-privacy-receipt"].exists, "the privacy receipt sits on the date line")
        XCTAssertTrue(app.buttons["detail-title-suggestion"].waitForExistenceFast(timeout: 10))

        for identifier in ["skill-offer-menu", "detail-refine", "detail-export-menu", "detail-more-menu"] {
            XCTAssertTrue(
                app.control(withIdentifier: identifier).waitForExistenceFast(timeout: 10),
                "\(identifier) lives in the toolbar")
        }
        let standfirst = app.control(withIdentifier: "detail-standfirst")
        XCTAssertTrue(app.revealMeetingDetailSection(.summary))
        XCTAssertTrue(standfirst.waitForExistenceFast(timeout: 10), "the summary opens the page as its lede")
        XCTAssertTrue(app.control(withIdentifier: "summary-tab-0").isSelected)
        XCTAssertTrue(app.control(withIdentifier: "summary-tab-todos").waitForLabelContaining("0/1", timeout: 5))
        XCTAssertTrue(
            app.control(withIdentifier: "detail-structure-menu").waitForExistenceFast(timeout: 5),
            "Structure must be promoted beside the summary instead of buried inside Regenerate")
        XCTAssertTrue(app.control(withIdentifier: "detail-header-section").waitForStableFrame(timeout: 5))
        attachScreenshot(of: app, named: "pr-meeting-document-header")

        let more = app.control(withIdentifier: "detail-more-menu")
        more.click()
        XCTAssertTrue(app.menuItems["detail-rename"].waitForExistenceFast(timeout: 5))
        XCTAssertTrue(app.menuItems["detail-delete"].exists, "deleting moves behind More")
        typeKey(.escape, modifierFlags: [], in: app)
    }

    @MainActor
    func testTranscriptReadsAsChaptersAndTurns() throws {
        let app = try launchOnSeededMeeting(
            aiSuggestions: true, extraArguments: ["-seed-wide-window", "-AppleInterfaceStyle", "Light"])
        defer { finishUITestApplication(app) }

        // A 1024 pt screen only has room for the speaker margin without the sidebar.
        app.setSidebar(visible: false)
        XCTAssertTrue(app.revealMeetingDetailSection(.transcript))
        let line = app.transcriptLine("El rollout del modelo queda para el viernes.")
        XCTAssertTrue(line.waitForExistenceFast(timeout: 10))
        XCTAssertTrue(app.control(withIdentifier: "detail-transcript-section").waitForStableFrame(timeout: 5))

        let opening = app.control(withIdentifier: "transcript-chapter-0")
        XCTAssertTrue(opening.waitForExistenceFast(timeout: 10), "the first chapter heads the transcript")
        let later = app.control(withIdentifier: "transcript-chapter-200")
        XCTAssertTrue(later.exists, "the later turn opens its own chapter inside the transcript")
        XCTAssertTrue(
            renderedText(of: later).contains("Cerremos con los próximos pasos del rollout")
                || later.staticTexts["Cerremos con los próximos pasos del rollout"].exists,
            "a chapter heading carries its title")
        // You, Ana, then You again after the chapter break; Ana's second line continues her turn.
        let speakers = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH 'transcript-speaker-'"))
        XCTAssertTrue(waitForUITestCondition(timeout: 5) { speakers.count == 3 },
                      "a name opens each turn, not each line")
        attachScreenshot(of: app, named: "pr-meeting-transcript-chapters")

        let ana = speakers.matching(NSPredicate(format: "label == 'Ana'")).firstMatch
        XCTAssertTrue(ana.waitForHittable(timeout: 5))
        XCTAssertLessThan(ana.frame.maxX, line.frame.minX, "a wide column keeps the speaker in the left margin")
        ana.click()
        XCTAssertTrue(
            app.control(withIdentifier: "speaker-rename-save").waitForExistenceFast(timeout: 5),
            "the name in the margin renames that voice")
        typeKey(.escape, modifierFlags: [], in: app, modalAnchor: "speaker-rename-save")
    }

    @MainActor
    func testNarrowTranscriptPutsTheSpeakerAboveTheLine() throws {
        let app = try launchOnSeededMeeting(aiSuggestions: true, extraArguments: ["-seed-narrow-window"])
        defer { finishUITestApplication(app) }

        XCTAssertTrue(app.revealMeetingDetailSection(.transcript))
        let line = app.transcriptLine("El rollout del modelo queda para el viernes.")
        XCTAssertTrue(line.waitForExistenceFast(timeout: 10))
        let ana = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH 'transcript-speaker-' AND label == 'Ana'"))
            .firstMatch
        XCTAssertTrue(ana.waitForExistenceFast(timeout: 5))
        XCTAssertTrue(waitForUITestCondition(timeout: 5) { ana.frame.maxY <= line.frame.minY + 1 },
                      "a narrow column moves the speaker above the line")
        let opening = app.control(withIdentifier: "transcript-chapter-0")
        XCTAssertTrue(opening.waitForExistenceFast(timeout: 5))
        XCTAssertTrue(
            renderedText(of: opening).hasPrefix("Revisemos"),
            "a narrow chapter leads with its title so it shares the turn text's edge: \(renderedText(of: opening))")
        XCTAssertEqual(opening.frame.minX, ana.frame.minX, accuracy: 2, "chapter and turn share one edge")
        attachScreenshot(of: app, named: "pr-meeting-transcript-narrow")
    }

    @MainActor
    func testNarrowMeetingPageReadsAsOneColumn() throws {
        let app = try launchOnSeededMeeting(
            commitmentInbox: true, extraArguments: ["-seed-narrow-window", "-AppleInterfaceStyle", "Light"])
        defer { finishUITestApplication(app) }

        let standfirst = app.control(withIdentifier: "detail-standfirst")
        XCTAssertTrue(standfirst.waitForExistenceFast(timeout: 10))
        XCTAssertTrue(app.control(withIdentifier: "detail-header-section").waitForStableFrame(timeout: 5))
        XCTAssertFalse(app.buttons["detail-compact-transcript"].exists, "no pane selector hides the standfirst")
        let generated = app.control(withIdentifier: "detail-generated-document")
        XCTAssertEqual(standfirst.frame.minX, generated.frame.minX, accuracy: 2, "the counts move above the lede")
        XCTAssertGreaterThanOrEqual(generated.frame.width, 480, "the standfirst keeps a readable measure")
        let rail = app.control(withIdentifier: "detail-secondary-rail")
        XCTAssertTrue(rail.exists)
        XCTAssertGreaterThan(rail.frame.minY, standfirst.frame.maxY, "the margin moves below the summary")
        XCTAssertEqual(rail.frame.minX, standfirst.frame.minX, accuracy: 2, "one column, no margin beside it")
        XCTAssertTrue(app.buttons["player-play-pause"].waitForExistenceFast(timeout: 10))
        assertPlayerControlsShareOneRow(in: app)
        attachScreenshot(of: app, named: "pr-meeting-page-scroll-narrow")

        let page = app.control(withIdentifier: "detail-page-scroll")
        XCTAssertTrue(app.revealMeetingDetailSection(.transcript))
        let title = app.control(withIdentifier: "detail-transcript-title")
        let opening = app.control(withIdentifier: "transcript-chapter-0")
        XCTAssertTrue(opening.waitForExistenceFast(timeout: 5))
        XCTAssertLessThan(opening.frame.minY - title.frame.maxY, 40, "the first chapter sits under the transcript title")

        let commitment = { (action: String) in
            app.descendants(matching: .any).matching(NSPredicate(
                format: "identifier BEGINSWITH 'margin-commitment-' AND identifier ENDSWITH %@", "-\(action)")).firstMatch
        }
        let confirm = commitment("confirm")
        let done = commitment("done")
        XCTAssertTrue(confirm.waitForExistenceFast(timeout: 10))
        XCTAssertTrue(confirm.revealVertically(in: page, maxScrolls: 12, maximumStep: 120))
        XCTAssertTrue(confirm.isHittable && done.isHittable, "the commitment card renders whole, its buttons reachable")
    }

    @MainActor
    func testWideMeetingPagePutsTheMarginBesideTheReadingColumn() throws {
        let app = try launchOnSeededMeeting(extraArguments: ["-seed-wide-window", "-AppleInterfaceStyle", "Light"])
        defer { finishUITestApplication(app) }

        app.setSidebar(visible: false)
        let standfirst = app.control(withIdentifier: "detail-standfirst")
        XCTAssertTrue(standfirst.waitForExistenceFast(timeout: 10))
        let rail = app.control(withIdentifier: "detail-secondary-rail")
        XCTAssertTrue(rail.waitForStableFrame(timeout: 5))
        XCTAssertGreaterThan(rail.frame.minX, standfirst.frame.maxX, "the margin sits beside the summary")
        XCTAssertEqual(rail.frame.width, 300, accuracy: 41, "the margin is about 300 points")
        let generated = app.control(withIdentifier: "detail-generated-document")
        XCTAssertEqual(rail.frame.minY, generated.frame.minY, accuracy: 2, "the margin starts level with the standfirst")
        XCTAssertGreaterThanOrEqual(rail.frame.minX - standfirst.frame.minX, 480, "the standfirst keeps a readable measure")
        let title = app.control(withIdentifier: "detail-transcript-title")
        XCTAssertLessThan(title.frame.maxX, rail.frame.minX, "the transcript keeps the reading column")
        attachScreenshot(of: app, named: "pr-meeting-page-scroll")
    }

    @MainActor
    func testPlayerDocksAcrossTheDetailUnderThePage() throws {
        let app = try launchOnSeededMeeting(extraArguments: ["-seed-wide-window", "-AppleInterfaceStyle", "Light"])
        defer { finishUITestApplication(app) }

        let page = app.control(withIdentifier: "detail-page-scroll")
        let player = app.control(withIdentifier: "detail-player-section")
        XCTAssertTrue(app.buttons["player-play-pause"].waitForExistenceFast(timeout: 15))
        XCTAssertTrue(player.waitForStableFrame(timeout: 5))
        // The paper background may extend under the floating sidebar, so only the leading edge is a bound.
        XCTAssertLessThanOrEqual(player.frame.minX, page.frame.minX + 1, "the player spans the detail, not a column")
        XCTAssertEqual(player.frame.maxX, page.frame.maxX, accuracy: 1, "the player spans the detail, not a column")
        XCTAssertGreaterThanOrEqual(player.frame.minY, page.frame.maxY - 1, "the player sits under the page")
        let rail = app.control(withIdentifier: "detail-secondary-rail")
        let header = app.control(withIdentifier: "detail-header-section")
        XCTAssertTrue(rail.waitForExistenceFast(timeout: 5))
        XCTAssertTrue(header.waitForExistenceFast(timeout: 5))
        let waveform = app.control(withIdentifier: "player-strip")
        XCTAssertTrue(waveform.waitForStableFrame(timeout: 5), "the waveform replaces the fallback slider")
        XCTAssertEqual(waveform.frame.minX, header.frame.minX, accuracy: 2, "the scrubber starts with the page text")
        XCTAssertGreaterThanOrEqual(waveform.frame.maxX, rail.frame.maxX - 2, "the scrubber runs under the margin too")
        assertPlayerControlsShareOneRow(in: app)
        let readout = app.control(withIdentifier: "player-readout").label
        XCTAssertTrue(readout.contains("You"), "the readout names the voice under the playhead: \(readout)")

        XCTAssertTrue(app.revealMeetingDetailSection(.transcript))
        for _ in 0..<4 { page.scroll(byDeltaX: 0, deltaY: -2000) }
        let rows = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH 'transcript-segment-'"))
        XCTAssertTrue(waitForUITestCondition(timeout: 5) { rows.count > 0 })
        let last = try XCTUnwrap(rows.allElementsBoundByIndex.max { $0.frame.maxY < $1.frame.maxY })
        XCTAssertTrue(last.waitForStableFrame(timeout: 5))
        XCTAssertLessThanOrEqual(
            last.frame.maxY, player.frame.minY,
            "the last transcript line ends above the player; row=\(last.frame) player=\(player.frame)")
        attachScreenshot(of: app, named: "pr-meeting-docked-player")
    }

    /// Play, time, toggles, speed and options stay on one line at every window width.
    @MainActor
    private func assertPlayerControlsShareOneRow(in app: XCUIApplication) {
        let play = app.buttons["player-play-pause"]
        for identifier in ["player-current-time", "player-skip-silence", "player-only-my-voice",
                           "player-clear-playback", "player-speed", "player-options"] {
            let control = app.control(withIdentifier: identifier)
            XCTAssertTrue(control.exists, identifier)
            XCTAssertEqual(control.frame.midY, play.frame.midY, accuracy: 8, "\(identifier) shares the play row")
        }
    }

    @MainActor
    func testFailedDurableProcessingOffersOneRecoveryAction() throws {
        let app = try launchOnSeededMeeting(processingFailure: true)
        defer { finishUITestApplication(app) }

        XCTAssertTrue(
            app.control(withIdentifier: "detail-trust-section")
                .waitForExistenceFast(timeout: 10),
            "durable recovery and privacy state must stay inside the trust section")
        XCTAssertTrue(
            app.control(withIdentifier: "detail-processing-status")
                .waitForExistenceFast(timeout: 10),
            "a durable failure must be visible beside the meeting")
        let retry = app.buttons["detail-retry-processing"]
        XCTAssertTrue(
            retry.waitForExistenceFast(timeout: 5),
            "a terminal durable failure must expose one explicit retry action")
        attachScreenshot(of: app, named: "meeting-detail-processing-recovery")
        retry.click()
    }

    @MainActor
    func testNoAppleIntelligenceSummaryFailureOpensExactSetupAndExplainsApuntador() throws {
        let app = try launchOnSeededMeeting(
            withoutSummary: true,
            simulateNoAppleIntelligence: true,
            summaryEngine: "appleOnDevice")
        defer { finishUITestApplication(app) }
        XCTAssertTrue(app.revealMeetingDetailSection(.summary))

        let generate = app.buttons["detail-generate-summary"]
        XCTAssertTrue(
            generate.waitForExistenceFast(timeout: 10),
            "a meeting without a summary must offer generation")
        generate.click()

        let openSettings = app.buttons["detail-summary-open-settings"]
        XCTAssertTrue(
            openSettings.waitForExistenceFast(timeout: 10),
            "an unavailable Apple engine must offer an actionable Settings route")
        openSettings.click()

        XCTAssertTrue(
            app.control(withIdentifier: "settings-summary-engine-picker")
                .waitForExistenceFast(timeout: 10),
            "the recovery action must land directly in Intelligence Settings")
        XCTAssertTrue(
            app.control(withIdentifier: "settings-summary-apple-unavailable").exists,
            "the selected Apple engine must explain that Apple Intelligence is off")
        if UITestLocale.environmentLocale == "es" {
            let localizedRecommendations = [
                "Apple Intelligence: resúmenes en el dispositivo, gratis y rápidos.",
                "Ollama local: resúmenes 100 % en tu Mac, sin Apple Intelligence.",
                "Modelo local integrado: resúmenes sin instalar nada.",
                "No hay ningún motor local de resúmenes."
            ]
            XCTAssertTrue(
                localizedRecommendations.contains { app.staticTexts[$0].exists },
                "the recommendation must cross the app localization boundary")
        }
        attachScreenshot(of: app, named: "no-apple-intelligence-summary-actionable-settings")

        XCTAssertTrue(
            app.finishSettingsSearchEditing(timeout: 5),
            "the recovery deep link must finish search editing without changing its destination")
        XCTAssertEqual(app.textFields["settings-search-field"].value as? String, "")

        let status = app.control(withIdentifier: "settings-apuntador-status")
        XCTAssertTrue(
            status.waitForExistenceFast(timeout: 5),
            "the Intelligence pane must explain Apuntador's capability without Apple Intelligence")
        let toggle = app.control(withIdentifier: "settings-apuntador-enabled")
        XCTAssertTrue(
            toggle.exists,
            "a Mac without Apple Intelligence must expose the bundled detector instead of a dead gate")
        let expectedDetectionStatus = UITestLocale.environmentLocale == "es"
                ? "Apuntador: solo preguntas"
                : "Apuntador: questions only"
        let detectionStatus = try accessibleText(of: status)
        XCTAssertTrue(
            detectionStatus.contains(expectedDetectionStatus),
            "the status must distinguish working detection from optional answer generation; "
                + "saw '\(detectionStatus)'")
        let cause = app.control(withIdentifier: "settings-apuntador-status-cause")
        XCTAssertTrue(cause.exists, "one cause line must follow the status")
        attachScreenshot(of: app, named: "no-apple-intelligence-apuntador-requirements")
    }

    @MainActor
    func testMeetingReviewSurfacesRemainCompleteAndActionable() throws {
        let app = try launchOnSeededMeeting()
        defer { finishUITestApplication(app) }
        XCTAssertTrue(app.revealMeetingDetailSection(.transcript))

        // Start in the default transcript pane, then visit the summary once.
        // The notes, right rail, and generated document remain independently
        // asserted before the only durable mutation below.
        let secondaryRail = app.control(withIdentifier: "detail-secondary-rail")
        _ = try uiObservation(
            of: secondaryRail,
            requiring: Set(["secondary-rail", "rail-tab-marginalia", "rail-tab-apuntador", "rail-tab-people"].map { "detail-\($0)" }),
            timeout: 10,
            message: "the independent secondary review boundary must expose labeled rail lenses")
        XCTAssertTrue(
            app.control(withIdentifier: "detail-meeting-health").waitForExistenceFast(timeout: 5),
            "meeting health counts must surface inside the Voices header")
        XCTAssertTrue(
            app.buttons["detail-privacy-receipt"].waitForExistenceFast(timeout: 10),
            "the header must show the local privacy chip")
        let activity = openActivity(in: app)
        XCTAssertTrue(
            activity.descendants(matching: .any)["privacy-remote-event-0"]
                .waitForExistenceFast(timeout: 5),
            "the fixture's content-free remote summary attempt must be auditable")
        let syncDisclosure = activity.descendants(matching: .any)[
            "detail-privacy-receipt-sync"]
        XCTAssertTrue(
            syncDisclosure.exists,
            "the receipt must disclose the acknowledged private iCloud copy")
        let expectedSyncDescription = UITestLocale.environmentLocale == "es"
            ? "El texto de esta reunión se cifró en tu Mac antes de guardarse en tu base de datos privada de iCloud."
            : "This meeting's text was encrypted on your Mac before it was stored in your private iCloud database."
        XCTAssertTrue(
            syncDisclosure.waitForValue(expectedSyncDescription, timeout: 5))
        closeActivity(in: app)
        XCTAssertTrue(
            app.control(withIdentifier: "detail-transcript-section").exists,
            "the transcript must expose its correction-ready reading boundary")
        selectRailTab("marginalia", in: app)
        let chapterObservation = try uiObservation(
            of: secondaryRail,
            requiring: ["detail-chapters", "chapter-200"],
            timeout: 5,
            message: "the marginalia lens must expose the seeded later turn at 200 s")
        XCTAssertTrue(
            try uiSnapshotElement("chapter-200", in: chapterObservation).isEnabled,
            "a chapter backed by saved audio must be actionable")
        // Resolve the live target again for interaction; never reuse snapshot geometry.
        let laterChapter = secondaryRail.descendants(matching: .any)["chapter-200"]
        XCTAssertTrue(
            app.prepareForInteraction(),
            "Portavoz must be foreground before activating chapter navigation")
        XCTAssertTrue(
            laterChapter.waitForStableFrame(),
            "the chapter control must finish layout before activation")
        laterChapter.click()
        let currentTime = app.control(withIdentifier: "player-current-time")
        XCTAssertTrue(currentTime.waitForValueOtherThan("0:00", timeout: 5))
        XCTAssertTrue(app.pauseMeetingPlayback(), "a following playhead would scroll the one-column rail away")
        selectRailTab("apuntador", in: app)
        _ = try uiObservation(
            of: secondaryRail,
            requiring: ["detail-apuntador", "apuntador-card-6"],
            timeout: 5,
            message: "the right rail must show the persisted Apuntador answer for review")
        attachScreenshot(
            of: app,
            names: [
                "meeting-detail-privacy-receipt",
                "meeting-detail-transcript-navigation",
            ])

        // The transcript rendered (this line is unique to the transcript).
        XCTAssertTrue(app.revealMeetingDetailSection(.transcript))
        XCTAssertTrue(
            app.staticTexts["Revisemos el presupuesto de transcripción."]
                .waitForExistenceFast(timeout: 10),
            "the detail view must render the seeded transcript")
        XCTAssertTrue(app.revealMeetingDetailSection(.summary))
        selectRailTab("marginalia", in: app)
        let notesSection = app.control(withIdentifier: "detail-notes-section")
        XCTAssertTrue(
            notesSection.waitForExistenceFast(timeout: 10),
            "notes must retain one explicit presentation boundary")
        XCTAssertTrue(
            notesSection.descendants(matching: .any)["detail-notes-title"]
                .waitForExistenceFast(timeout: 10),
            "a meeting with notes must surface the My notes section")
        XCTAssertTrue(
            notesSection.descendants(matching: .any)["detail-enhance-notes"]
                .waitForExistenceFast(timeout: 5),
            "a meeting with transcript and notes must offer the enhance menu")
        attachScreenshot(of: app, named: "meeting-detail-my-notes")
        XCTAssertTrue(app.revealMeetingDetailSection(.summary), "selecting the lens lifted the tabs to the top")

        XCTAssertTrue(
            app.control(withIdentifier: "detail-refine").exists,
            "the action row must offer the refine control")
        let generatedDocument = app.control(withIdentifier: "detail-generated-document")
        XCTAssertTrue(
            generatedDocument.waitForExistenceFast(timeout: 10),
            "generated claims and commitments must stay inside one document section")

        // The default "Summary" tab shows the Executive Brief (overview + scannable digest).
        XCTAssertTrue(generatedDocument.staticTexts["El equipo revisó el presupuesto y fijó el rollout."]
            .waitForExistenceFast(timeout: 10))
        XCTAssertTrue(generatedDocument.descendants(matching: .any)["detail-executive-brief"]
            .waitForExistenceFast(timeout: 5))
        XCTAssertFalse(
            generatedDocument.descendants(matching: .any)["summary-tab-2"].exists,
            "the canonical commitment appendix must not duplicate the typed To-dos tab")

        // The ▸ coauthoring marker lives under the Decisiones section, now
        // behind its own tab — switching to it reveals the bullet.
        let decisionsTab = generatedDocument.descendants(matching: .any)["summary-tab-1"]
        XCTAssertTrue(app.prepareForInteraction())
        XCTAssertTrue(decisionsTab.waitForStableFrame(timeout: 5))
        decisionsTab.click()
        XCTAssertTrue(
            app.staticTexts["▸"].waitForExistenceFast(timeout: 5),
            "the Decisiones tab must reveal the ▸ coauthored bullet (D28)")

        // A real mutation crosses MeetingDetailModel's client and the scoped
        // summary observation returns the completed count to the same view.
        let todosTab = generatedDocument.descendants(matching: .any)["summary-tab-todos"]
        XCTAssertTrue(todosTab.waitForStableFrame(timeout: 5))
        todosTab.click()
        let actionItem = generatedDocument.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH 'action-item-'"))
            .firstMatch
        guard actionItem.waitForStableFrame(timeout: 10) else {
            XCTFail("the seeded action item must expose a stable actionable boundary")
            return
        }
        actionItem.click()
        let updatedTodosTab = generatedDocument.descendants(matching: .any)[
            "summary-tab-todos"]
        XCTAssertTrue(updatedTodosTab.waitForLabelContaining("1/1", timeout: 10))
        attachScreenshot(of: app, named: "meeting-detail-generated-document")
    }

    @MainActor
    func testEvidenceSourcesJumpToTheirExactTranscriptAndAudio() throws {
        let app = try launchOnSeededMeeting()
        defer { finishUITestApplication(app) }
        XCTAssertTrue(app.revealMeetingDetailSection(.summary))

        let source = app.control(withIdentifier: "summary-evidence-0")
        guard source.waitForExistenceFast(timeout: 10) else {
            XCTFail("the overview must expose its persisted transcript source")
            return
        }
        attachScreenshot(of: app, named: "pr-executive-brief-summary")
        XCTAssertEqual(
            source.value as? String,
            "El rollout del modelo queda para el viernes.")
        XCTAssertTrue(
            app.prepareForInteraction(),
            "Portavoz must be foreground before activating a summary source")
        XCTAssertTrue(
            source.waitForStableFrame(),
            "the localized source control must finish layout before activation")
        source.click()

        let citedRow = app.control(
            withIdentifier: "transcript-segment-B5B00000-0000-4000-8000-000000000002")
        XCTAssertTrue(
            citedRow.waitForExistenceFast(timeout: 5),
            "source navigation must focus the exact persisted transcript segment")
        XCTAssertTrue(try waitForEvidenceNavigation(in: app, selected: true))
        attachScreenshot(of: app, named: "meeting-detail-summary-evidence")

        let resetChapter = app.control(withIdentifier: "chapter-0")
        let playbackToggle = app.control(withIdentifier: "player-play-pause")
        try resetEvidenceNavigation(
            chapter: resetChapter,
            playbackToggle: playbackToggle,
            in: app)

        XCTAssertTrue(app.revealMeetingDetailSection(.summary))
        let decisions = app.control(withIdentifier: "summary-tab-1")
        XCTAssertTrue(decisions.waitForExistenceFast(timeout: 10))
        decisions.click()
        let decisionSource = app.control(
            withIdentifier: "summary-decision-0-0-evidence-0")
        guard decisionSource.waitForExistenceFast(timeout: 5) else {
            XCTFail("the first decision must expose its exact transcript source")
            return
        }
        XCTAssertEqual(
            decisionSource.value as? String,
            "El rollout del modelo queda para el viernes.")
        decisionSource.click()
        XCTAssertTrue(try waitForEvidenceNavigation(in: app, selected: true))
        attachScreenshot(of: app, named: "meeting-detail-decision-evidence")

        try resetEvidenceNavigation(
            chapter: resetChapter,
            playbackToggle: playbackToggle,
            in: app)

        XCTAssertTrue(app.revealMeetingDetailSection(.summary))
        let todos = app.control(withIdentifier: "summary-tab-todos")
        XCTAssertTrue(todos.waitForExistenceFast(timeout: 10))
        todos.click()
        let actionItemSource = app.control(
            withIdentifier:
                "summary-action-item-B5E00000-0000-4000-8000-000000000001-evidence-0")
        guard actionItemSource.waitForExistenceFast(timeout: 5) else {
            XCTFail("the action item must expose its exact transcript source")
            return
        }
        let ownerID = "summary-todo-owner-B5E00000-0000-4000-8000-000000000001"
        let dueID = "summary-todo-due-B5E00000-0000-4000-8000-000000000001"
        XCTAssertTrue(app.descendants(matching: .any)[ownerID].waitForExistenceFast(timeout: 5))
        XCTAssertTrue(app.descendants(matching: .any)[dueID].waitForExistenceFast(timeout: 5))
        XCTAssertEqual(actionItemSource.value as? String, "El rollout del modelo queda para el viernes.")
        attachScreenshot(of: app, named: "pr-summary-owner-and-evidence")
        actionItemSource.click()
        XCTAssertTrue(try waitForEvidenceNavigation(in: app, selected: true))
        attachScreenshot(of: app, named: "meeting-detail-action-item-evidence")

        try resetEvidenceNavigation(chapter: resetChapter, playbackToggle: playbackToggle, in: app)

        selectRailTab("apuntador", in: app)
        XCTAssertTrue(
            app.control(withIdentifier: "detail-apuntador-section")
                .waitForExistenceFast(timeout: 10),
            "persisted Companion evidence must retain one accessible section boundary")
        let apuntadorSource = app.control(
            withIdentifier:
                "apuntador-card-B5F00000-0000-4000-8000-000000000002-answer-evidence-0")
        guard apuntadorSource.waitForExistenceFast(timeout: 10) else {
            XCTFail("the Apuntador answer must expose its exact transcript source")
            return
        }
        XCTAssertEqual(
            apuntadorSource.value as? String,
            "El rollout del modelo queda para el viernes.")
        apuntadorSource.click()
        XCTAssertTrue(try waitForEvidenceNavigation(in: app, selected: true))
        attachScreenshot(of: app, named: "meeting-detail-apuntador-evidence")
    }

    /// The explicit gesture that promotes a generated decision to durable
    /// truth with an optional topic. Runs against the disposable seed, so the
    /// confirmation lands in the temp store and the badge proves the durable
    /// state round-tripped, not just that a sheet closed.
    @MainActor
    func testDecisionCanBeConfirmedAboutATopic() throws {
        let app = try launchOnSeededMeeting()
        defer { finishUITestApplication(app) }
        XCTAssertTrue(app.revealMeetingDetailSection(.summary))

        let decisions = app.control(withIdentifier: "summary-tab-1")
        XCTAssertTrue(decisions.waitForExistenceFast(timeout: 10))
        decisions.click()

        let confirm = app.control(withIdentifier: "summary-decision-0-0-confirm")
        XCTAssertTrue(
            confirm.waitForExistenceFast(timeout: 5),
            "an unconfirmed decision over current evidence offers the gesture")
        confirm.click()

        let sheet = app.control(withIdentifier: "decision-confirm-sheet")
        XCTAssertTrue(sheet.waitForExistenceFast(timeout: 5))
        let statement = app.control(withIdentifier: "decision-confirm-statement")
        XCTAssertTrue(statement.exists, "the sheet quotes the exact statement")

        let field = app.textFields["decision-confirm-topic-field"]
        XCTAssertTrue(field.waitForExistenceFast(timeout: 5))
        field.click()
        typeText("atlasrollout", in: app, modalAnchor: "decision-confirm-topic-field")
        guard field.waitForValue("atlasrollout", timeout: 5),
              app.finishTextFieldEditing(
                identifier: "decision-confirm-topic-field", timeout: 5,
                modalAnchor: "decision-confirm-topic-field")
        else { return XCTFail("the topic editor must preserve the exact topic before confirmation") }
        app.control(withIdentifier: "decision-confirm-submit").click()

        let badge = app.control(withIdentifier: "summary-decision-0-0-confirmed")
        XCTAssertTrue(
            badge.waitForExistenceFast(timeout: 10),
            "the durable confirmation renders as the badge")
        XCTAssertTrue(
            badge.label.contains("atlasrollout"),
            "the badge names the topic; saw '\(badge.label)'")
        XCTAssertFalse(
            app.control(withIdentifier: "summary-decision-0-0-confirm").exists,
            "the gesture does not offer itself twice")
        attachScreenshot(of: app, named: "meeting-detail-decision-confirmed")

        // The badge doubles as the retraction entry: withdrawing the link
        // returns the observation to its unconfirmed-topic reading (the
        // decision itself stays confirmed, so the badge loses the topic).
        badge.click()
        let retract = app.menuItems.matching(NSPredicate(
            format: "identifier BEGINSWITH %@",
            "summary-decision-0-0-retract-")).firstMatch
        XCTAssertTrue(
            retract.waitForExistenceFast(timeout: 5),
            "each linked topic offers its withdrawal from the badge menu")
        retract.click()

        let unlinked = app.control(withIdentifier: "summary-decision-0-0-confirmed")
        XCTAssertTrue(
            unlinked.waitForLabelNotContaining("atlasrollout", timeout: 10))
        attachScreenshot(of: app, named: "meeting-detail-decision-topic-retracted")
    }

    /// Q12/D316 — one launch, the whole skill journey: the banner proposes,
    /// the sheet previews the exact artifact, confirming leaves a durable
    /// receipt and retires the offer, and dismissing is terminal. Condensed
    /// deliberately: every stage shares the launch instead of paying one app
    /// start per assertion.
    @MainActor
    func testSkillProposalJourneyFromBannerToReceipt() throws {
        let board = NSPasteboard(name: .init("app.portavoz.recap-test.\(UUID().uuidString)"))
        defer { board.releaseGlobally() }
        let app = try launchOnSeededMeeting(recapPasteboardName: board.name.rawValue)
        defer { finishUITestApplication(app) }

        let menu = app.control(withIdentifier: "skill-offer-menu")
        XCTAssertTrue(
            menu.waitForExistenceFast(timeout: 10),
            "a processed meeting with a summary must surface skill offers")
        XCTAssertTrue(app.prepareForInteraction())
        XCTAssertTrue(
            menu.waitForStableFrame(timeout: 5),
            "the localized skill menu must settle before opening")

        // 1 · Preview: the sheet shows the exact draft before any claim.
        menu.click()
        let recapItem = app.menuItems["skill-offer-recap-draft"]
        guard recapItem.waitForExistenceFast(timeout: 5) else {
            XCTFail("the open skill menu must expose the recap proposal")
            return
        }
        recapItem.click()
        let sheet = app.control(withIdentifier: "skill-confirm-sheet")
        XCTAssertTrue(sheet.waitForExistenceFast(timeout: 5))
        let cancel = app.buttons["skill-confirm-cancel"]
        XCTAssertTrue(cancel.waitForExistenceFast(timeout: 5))
        XCTAssertTrue(cancel.isEnabled)
        let body = app.control(withIdentifier: "skill-confirm-preview-body")
        XCTAssertTrue(body.waitForExistenceFast(timeout: 5))
        let subjectElement = app.control(
            withIdentifier: "skill-confirm-preview-subject")
        let subject = (subjectElement.value as? String) ?? subjectElement.label
        let previewBody = (body.value as? String) ?? body.label

        // 2 · Confirm: the effect lands on the clipboard and the durable
        // receipt renders in the trust rail.
        let submit = app.buttons["skill-confirm-submit"]
        XCTAssertTrue(
            submit.waitForStableFrame(timeout: 5),
            "the confirmation sheet must expose a stable submit button")
        submit.click()
        _ = openActivity(in: app)
        let receipt = app.control(withIdentifier: "skill-receipt-recap-draft")
        guard receipt.waitForExistenceFast(timeout: 10) else {
            XCTFail("a confirmed run must leave its auditable receipt")
            return
        }
        XCTAssertTrue(
            receipt.label.contains("—"),
            "the receipt announces skill and outcome; saw '\(receipt.label)'")
        let copied = board.string(forType: .string) ?? ""
        XCTAssertEqual(
            copied,
            "\(subject)\n\n\(previewBody)",
            "the clipboard must contain the exact artifact the user approved")
        closeActivity(in: app)

        // 3 · A succeeded recap retires only that offer; external and export
        // adapters remain independent user intents.
        let refreshedMenu = app.control(withIdentifier: "skill-offer-menu")
        XCTAssertTrue(
            refreshedMenu.waitForStableFrame(timeout: 5),
            "the offer menu must settle after the confirmed offer reload")
        let emailDismiss = app.menuItems[
            "skill-offer-dismiss-email-recap-draft"]
        let gistDismiss = app.menuItems[
            "skill-offer-dismiss-secret-gist-publish"]
        let exportDismiss = app.menuItems["skill-offer-dismiss-package-export"]

        // AppKit can discard the first synthetic menu-open event while the
        // confirmed offer's view identity is being replaced. Re-resolve the
        // control and retry that presentation once; the proposal assertions
        // below still fail closed if the refreshed product menu is incomplete.
        for attempt in 0 ..< 2 where !emailDismiss.exists {
            refreshedMenu.click()
            if emailDismiss.waitForExistenceFast(timeout: 3) { break }
            if attempt == 0 {
                typeKey(.escape, modifierFlags: [], in: app)
                XCTAssertTrue(refreshedMenu.waitForStableFrame(timeout: 5))
            }
        }
        XCTAssertTrue(
            emailDismiss.exists,
            "email handoff remains an independent unperformed intent")
        XCTAssertTrue(
            exportDismiss.exists,
            "each export destination is a new intent, so export keeps offering")
        XCTAssertTrue(
            gistDismiss.exists,
            "remote Gist publication remains an independent unperformed intent")
        XCTAssertFalse(
            app.menuItems["skill-offer-recap-draft"].exists,
            "the draft exists — the offer must not ask again")
        emailDismiss.click()
        // Native menu tracking may remain active while its dynamic offers
        // reload. Close only this observed owned menu before reopening it;
        // later offer-retirement assertions still prove every action landed.
        if gistDismiss.exists || exportDismiss.exists {
            typeKey(.escape, modifierFlags: [], in: app)
            XCTAssertTrue(exportDismiss.waitForDisappearance(timeout: 5))
        }

        // 4 · Dismissing every remaining offer is terminal: the menu itself
        // leaves only after every independent intent is settled or dismissed.
        XCTAssertTrue(menu.waitForStableFrame(timeout: 5))
        menu.click()
        XCTAssertTrue(gistDismiss.waitForExistenceFast(timeout: 5))
        gistDismiss.click()
        if exportDismiss.exists {
            typeKey(.escape, modifierFlags: [], in: app)
            XCTAssertTrue(exportDismiss.waitForDisappearance(timeout: 5))
        }
        XCTAssertTrue(menu.waitForStableFrame(timeout: 5))
        menu.click()
        XCTAssertTrue(exportDismiss.waitForExistenceFast(timeout: 5))
        exportDismiss.click()
        XCTAssertTrue(menu.waitForDisappearance(timeout: 5))
        attachScreenshot(of: app, named: "meeting-detail-skill-receipt")
    }

    /// D327 — the external boundary stays review-first: exact summary-derived
    /// text, no inferred recipients, an explicit sync warning, and a separate
    /// Send action in the user's email app. The disposable UI adapter traverses
    /// the production proposal/effect path without launching the host client.
    @MainActor
    func testEmailRecapSkillPreviewsAndHandsOffWithoutSending() throws {
        let app = try launchOnSeededMeeting()
        defer { finishUITestApplication(app) }

        let menu = app.control(withIdentifier: "skill-offer-menu")
        XCTAssertTrue(menu.waitForExistenceFast(timeout: 10))
        XCTAssertTrue(menu.waitForStableFrame(timeout: 10))
        menu.click()
        let email = app.menuItems["skill-offer-email-recap-draft"]
        guard email.waitForExistenceFast(timeout: 5) else {
            XCTFail("the meeting must expose its review-first email draft")
            return
        }
        email.click()

        let sheet = app.control(withIdentifier: "skill-confirm-sheet")
        XCTAssertTrue(sheet.waitForExistenceFast(timeout: 5))
        let subjectElement = app.control(
            withIdentifier: "skill-confirm-preview-subject")
        let bodyElement = app.control(
            withIdentifier: "skill-confirm-preview-body")
        XCTAssertTrue(subjectElement.waitForExistenceFast(timeout: 5))
        XCTAssertTrue(bodyElement.waitForExistenceFast(timeout: 5))
        let subject = (subjectElement.value as? String) ?? subjectElement.label
        let body = (bodyElement.value as? String) ?? bodyElement.label
        XCTAssertFalse(subject.trimmingCharacters(in: .whitespaces).isEmpty)
        XCTAssertTrue(
            body.contains("El equipo revisó el presupuesto"),
            "the email body must come from the exact seeded summary")

        let recipientPolicy = app.control(
            withIdentifier: "skill-confirm-email-recipient-policy")
        let boundary = app.control(
            withIdentifier: "skill-confirm-email-boundary")
        XCTAssertTrue(recipientPolicy.waitForExistenceFast(timeout: 5))
        XCTAssertTrue(boundary.waitForExistenceFast(timeout: 5))
        let expectedRecipientCopy = UITestLocale.environmentLocale == "es"
            ? "Sin destinatarios — los eliges en tu app de correo."
            : "No recipients — you choose them in your email app."
        let recipientText = try accessibleText(of: recipientPolicy)
        XCTAssertTrue(
            recipientText.contains(expectedRecipientCopy),
            "expected recipient policy in accessible text, got: \(recipientText)")
        let expectedBoundaryCopy = UITestLocale.environmentLocale == "es"
            ? "Portavoz nunca lo envía."
            : "Portavoz never sends it."
        let boundaryText = try accessibleText(of: boundary)
        XCTAssertTrue(
            boundaryText.contains(expectedBoundaryCopy),
            "expected email boundary in accessible text, got: \(boundaryText)")

        let submit = app.buttons["skill-confirm-submit"]
        XCTAssertTrue(submit.waitForStableFrame(timeout: 5))
        let expectedSubmit = UITestLocale.environmentLocale == "es"
            ? "Abrir borrador de email"
            : "Open email draft"
        XCTAssertEqual(submit.label, expectedSubmit)
        submit.click()

        _ = openActivity(in: app)
        let receipt = app.control(
            withIdentifier: "skill-receipt-email-recap-draft")
        XCTAssertTrue(
            receipt.waitForExistenceFast(timeout: 10),
            "successful composer handoff must leave a content-free receipt")
        let expectedReceipt = UITestLocale.environmentLocale == "es"
            ? "entrega solicitada"
            : "handoff requested"
        XCTAssertTrue(
            receipt.label.localizedCaseInsensitiveContains(expectedReceipt),
            "the receipt must say handoff, never sent or delivered")
        XCTAssertEqual(
            app.state,
            .runningForeground,
            "UI automation must never launch the host email application")
        closeActivity(in: app)

        menu.click()
        XCTAssertFalse(
            app.menuItems["skill-offer-email-recap-draft"].exists,
            "a successful handoff retires only the email intent")
        XCTAssertTrue(app.menuItems["skill-offer-recap-draft"].exists)
        XCTAssertTrue(app.menuItems["skill-offer-secret-gist-publish"].exists)
        XCTAssertTrue(app.menuItems["skill-offer-package-export"].exists)
        attachScreenshot(of: app, named: "meeting-detail-email-recap-handoff")
    }

    /// D328/D434 — one launch covers both GitHub mutations. Exact Gist
    /// Markdown and one cited action-item issue are visible before their
    /// independent confirmations; disposable gateways write real content-free
    /// egress receipts without touching Keychain or the network.
    @MainActor
    func testSecretGistSkillPreviewsPublishesAndReceiptsExactDocument() throws {
        let app = try launchOnSeededMeeting()
        defer { finishUITestApplication(app) }

        // The offer loads asynchronously; poll existence before requiring a stable frame.
        let menu = app.control(withIdentifier: "skill-offer-menu")
        XCTAssertTrue(menu.waitForExistenceFast(timeout: 10))
        XCTAssertTrue(menu.waitForStableFrame(timeout: 10))
        menu.click()
        let gist = app.menuItems["skill-offer-secret-gist-publish"]
        guard gist.waitForExistenceFast(timeout: 5) else {
            XCTFail("the meeting must expose one review-first Gist proposal")
            return
        }
        gist.click()

        // Wait for asynchronous content, then require its owning sheet snapshot.
        let sheet = app.control(withIdentifier: "skill-confirm-sheet")
        let boundary = app.control(
            withIdentifier: "skill-confirm-gist-boundary")
        XCTAssertTrue(boundary.waitForExistenceFast(timeout: 5))
        let preview = try sheet.snapshot()
        let destinationText = try accessibleText("skill-confirm-gist-destination", in: preview)
        XCTAssertTrue(destinationText.contains("test-meeting.md"))
        XCTAssertTrue(destinationText.contains("api.github.com"))
        let bodyText = try accessibleText("skill-confirm-preview-body", in: preview)
        XCTAssertTrue(bodyText.contains("# Test meeting"))
        XCTAssertTrue(
            bodyText.contains("El rollout del modelo queda para el viernes."),
            "the exact canonical document must include the seeded transcript")
        let expectedBoundary = UITestLocale.environmentLocale == "es"
            ? "Cualquier persona con el enlace puede leerlo."
            : "Anyone with the link can read it."
        XCTAssertTrue(
            try accessibleText("skill-confirm-gist-boundary", in: preview).contains(expectedBoundary),
            "the remote audience boundary must be explicit")

        let submit = app.buttons["skill-confirm-submit"]
        XCTAssertTrue(submit.waitForStableFrame(timeout: 5))
        let expectedSubmit = UITestLocale.environmentLocale == "es"
            ? "Publicar Gist secreto"
            : "Publish secret Gist"
        XCTAssertEqual(submit.label, expectedSubmit)
        submit.click()

        let resultURL = app.control(withIdentifier: "gist-result-url")
        XCTAssertTrue(
            resultURL.waitForExistenceFast(timeout: 10),
            "successful publication must return its transient provider URL")
        XCTAssertTrue(try accessibleText(of: resultURL).contains(
            "https://gist.github.com/portavoz/skill-preview"))
        XCTAssertTrue(app.buttons["gist-result-copy-link"].exists)
        XCTAssertTrue(app.buttons["gist-result-open-link"].exists)
        let dismissResult = app.buttons["gist-result-dismiss"]
        XCTAssertTrue(dismissResult.exists)
        dismissResult.click()

        XCTAssertTrue(app.revealMeetingDetailSection(.summary))
        let todos = app.control(withIdentifier: "summary-tab-todos")
        XCTAssertTrue(todos.waitForHittable(timeout: 5))
        todos.click()
        let issueAction = app.buttons[
            "action-item-B5E00000-0000-4000-8000-000000000001-github"]
        XCTAssertTrue(
            issueAction.waitForHittable(timeout: 5),
            "one current pending action item must expose its issue action")
        issueAction.click()

        let issueSheet = app.control(withIdentifier: "github-issue-sheet")
        let repository = app.textFields["github-issue-repository"]
        XCTAssertTrue(repository.waitForHittable(timeout: 5))
        repository.click()
        // The click owns the native editor; its completion surface may cover
        // the field. Send text to that editor rather than re-targeting the field.
        typeText("portavoz/demo", in: app, modalAnchor: "github-issue-repository")
        guard repository.waitForValue("portavoz/demo", timeout: 5),
              app.finishTextFieldEditing(
                identifier: "github-issue-repository", timeout: 5,
                modalAnchor: "github-issue-repository")
        else {
            XCTFail("the exact repository must survive native editor handoff before review")
            return
        }
        let reviewIssue = app.buttons["github-issue-review"]
        XCTAssertTrue(reviewIssue.waitForHittable(timeout: 5))
        reviewIssue.click()

        let issueBoundary = app.control(
            withIdentifier: "github-issue-boundary")
        XCTAssertTrue(issueBoundary.waitForExistenceFast(timeout: 5))
        let issuePreview = try issueSheet.snapshot()
        let issueDestinationText = try accessibleText("github-issue-preview-repository", in: issuePreview)
        let issueBodyText = try accessibleText("github-issue-preview-body", in: issuePreview)
        let issueCitationText = try accessibleText("github-issue-citation-0", in: issuePreview)
        XCTAssertTrue(issueDestinationText.contains("portavoz/demo"))
        XCTAssertTrue(issueDestinationText.contains("api.github.com"))
        XCTAssertTrue(try accessibleText("github-issue-preview-title", in: issuePreview).contains("Prepare the rollout"))
        XCTAssertTrue(issueBodyText.contains("Test meeting"))
        XCTAssertTrue(issueBodyText.contains("Ana"))
        XCTAssertTrue(issueBodyText.contains(
            "El rollout del modelo queda para el viernes."))
        XCTAssertTrue(issueCitationText.contains("00:03"))
        XCTAssertTrue(issueCitationText.contains(
            "El rollout del modelo queda para el viernes."))
        let expectedIssueBoundary = UITestLocale.environmentLocale == "es"
            ? "crea un issue"
            : "creates one issue"
        XCTAssertTrue(
            try accessibleText("github-issue-boundary", in: issuePreview)
                .localizedCaseInsensitiveContains(expectedIssueBoundary))

        let createIssue = app.buttons["github-issue-confirm"]
        XCTAssertTrue(createIssue.waitForHittable(timeout: 5))
        let expectedCreateIssue = UITestLocale.environmentLocale == "es"
            ? "Crear un issue"
            : "Create one issue"
        XCTAssertEqual(createIssue.label, expectedCreateIssue)
        createIssue.click()

        let issueResultURL = app.control(withIdentifier: "github-issue-result-url")
        XCTAssertTrue(issueResultURL.waitForExistenceFast(timeout: 10))
        XCTAssertTrue(try accessibleText(of: issueResultURL).contains(
            "https://github.com/portavoz/demo/issues/42"))
        app.buttons["github-issue-result-dismiss"].click()

        let activity = openActivity(in: app)
        let receiptIDs = ["skill-receipt-secret-gist-publish", "skill-receipt-github-issue-create"]
        let receipts = activity.descendants(matching: .any).matching(NSPredicate(
            format: "identifier IN %@", receiptIDs as NSArray))
        XCTAssertTrue(waitForUITestCondition(timeout: 10) { receipts.count == receiptIDs.count })
        let ledger = try activity.snapshot()
        let gistReceipts = uiSnapshotMatches({ $0.identifier == receiptIDs[0] }, in: ledger)
        XCTAssertEqual(gistReceipts.count, 1)
        let expectedGist = UITestLocale.environmentLocale == "es" ? "publicado" : "published"
        XCTAssertTrue(try XCTUnwrap(gistReceipts.first).label.localizedCaseInsensitiveContains(expectedGist))
        let expectedIssue = UITestLocale.environmentLocale == "es" ? "Issue de GitHub — creado" : "GitHub issue — created"
        XCTAssertTrue(try accessibleText(receiptIDs[1], in: ledger).localizedCaseInsensitiveContains(expectedIssue))
        let remoteRows = uiSnapshotMatches({
            $0.elementType == .staticText && $0.identifier.hasPrefix("privacy-remote-event-")
        }, in: ledger)
        let remoteTexts = remoteRows.map {
            [$0.label, $0.value as? String].compactMap { $0 }.joined(separator: " ")
        }
        // The fixture contributes one summary event. Each explicit publication
        // must add its own operation/host pair, never overwrite or duplicate it.
        let operations = UITestLocale.environmentLocale == "es"
            ? ["Material para el resumen", "Exportación de la reunión", "Pendiente de GitHub"]
            : ["Summary material", "Meeting export", "GitHub action item"]
        let expectedEvents = zip(operations, ["api.example.com", "api.github.com", "api.github.com"])
        XCTAssertEqual(remoteTexts.count, operations.count)
        for (operation, host) in expectedEvents {
            XCTAssertEqual(remoteTexts.filter { $0.contains(operation) && $0.contains(host) }.count, 1,
                           "the ledger must contain exactly one \(operation) event for \(host)")
        }
        attachScreenshot(of: app, named: "meeting-detail-github-issue-receipts")

        XCTAssertTrue(app.openSettingsWindow())
        XCTAssertTrue(app.openSettingsCategory(
            "settings-category-skills",
            revealing: "settings-skills-pause-all"))
        let settingsReceiptIDs = ["settings-skill-receipt-secret-gist-publish", "settings-skill-receipt-github-issue-create"]
        let settingsReceipts = app.descendants(matching: .any).matching(NSPredicate(
            format: "identifier IN %@", settingsReceiptIDs as NSArray))
        XCTAssertTrue(waitForUITestCondition(timeout: 10) { settingsReceipts.count == settingsReceiptIDs.count })
        let settingsWindow = app.windows.containing(.any, identifier: settingsReceiptIDs[0]).firstMatch
        let settingsLedger = try settingsWindow.snapshot()
        let expectedSettingsStatus = UITestLocale.environmentLocale == "es"
            ? "Gist secreto publicado"
            : "Secret Gist published"
        XCTAssertTrue(
            try accessibleText(settingsReceiptIDs[0], in: settingsLedger).contains(expectedSettingsStatus))
        let expectedSettingsIssueReceipt = UITestLocale.environmentLocale == "es"
            ? "Issue de GitHub creado"
            : "GitHub issue created"
        XCTAssertTrue(try accessibleText(settingsReceiptIDs[1], in: settingsLedger)
            .localizedCaseInsensitiveContains(expectedSettingsIssueReceipt))
    }

    @MainActor
    private func accessibleText(of element: XCUIElement) throws -> String {
        // Read both attributes from one observation rather than two AX queries.
        // Snapshot failures propagate to XCTest; never fall back to stale text.
        let snapshot = try element.snapshot()
        return [snapshot.label, snapshot.value as? String]
            .compactMap { $0 }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    @MainActor
    private func accessibleText(
        _ identifier: String,
        in snapshot: any XCUIElementSnapshot
    ) throws -> String {
        let matches = uiSnapshotMatches({ $0.identifier == identifier }, in: snapshot)
        XCTAssertEqual(matches.count, 1, "expected exactly one \(identifier) in this observation")
        let element = try XCTUnwrap(matches.first)
        return [element.label, element.value as? String]
            .compactMap { $0 }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    /// D321 — a failed effect keeps the sheet and retries the original durable
    /// proposal. A fresh proposal UUID would collide with the claimed
    /// idempotency key, so this real-app journey fails against the old wiring.
    @MainActor
    func testFailedSkillEffectRetriesItsOriginalProposal() throws {
        let board = NSPasteboard(name: .init("app.portavoz.recap-test.\(UUID().uuidString)"))
        defer { board.releaseGlobally() }
        let app = try launchOnSeededMeeting(
            simulateSkillEffectFailureOnce: true, recapPasteboardName: board.name.rawValue)
        defer { finishUITestApplication(app) }

        let menu = app.control(withIdentifier: "skill-offer-menu")
        XCTAssertTrue(menu.waitForExistenceFast(timeout: 10))
        XCTAssertTrue(menu.waitForStableFrame(timeout: 10))
        menu.click()
        let recap = app.menuItems["skill-offer-recap-draft"]
        XCTAssertTrue(recap.waitForExistenceFast(timeout: 5))
        recap.click()

        let sheet = app.control(withIdentifier: "skill-confirm-sheet")
        let submit = app.buttons["skill-confirm-submit"]
        guard sheet.waitForExistenceFast(timeout: 10) else {
            XCTFail("the recap preview sheet must survive asynchronous store reads")
            return
        }
        XCTAssertTrue(app.prepareForInteraction())
        guard submit.waitForStableFrame(timeout: 10) else {
            XCTFail("the recap preview must expose its stable confirmation control")
            return
        }
        let previewBody = app.control(withIdentifier: "skill-confirm-preview-body")
        let previewSubject = app.control(
            withIdentifier: "skill-confirm-preview-subject")
        let body = (previewBody.value as? String) ?? previewBody.label
        let subject = (previewSubject.value as? String) ?? previewSubject.label

        submit.click()
        let failure = app.control(withIdentifier: "skill-confirm-error")
        XCTAssertTrue(
            failure.waitForExistenceFast(timeout: 10),
            "the recoverable failure must be visible inside the open sheet")
        XCTAssertTrue(submit.waitForEnabled(timeout: 10))
        XCTAssertTrue(
            sheet.exists,
            "a failed effect must keep its exact preview available for retry")

        XCTAssertTrue(app.prepareForInteraction())
        XCTAssertTrue(submit.waitForStableFrame(timeout: 5))
        submit.click()
        _ = openActivity(in: app)
        let receipt = app.control(withIdentifier: "skill-receipt-recap-draft")
        XCTAssertTrue(
            receipt.waitForExistenceFast(timeout: 10),
            "the retry must settle the original claim as succeeded")
        XCTAssertFalse(sheet.exists)
        XCTAssertEqual(
            board.string(forType: .string),
            "\(subject)\n\n\(body)",
            "retry must deliver the same preview that was confirmed")
        attachScreenshot(of: app, named: "meeting-detail-skill-retry-receipt")
    }

    @MainActor
    func testCommitmentInboxRequiresEvidenceReviewBeforeConfirmation() throws {
        let app = try launchOnSeededMeeting(commitmentInbox: true)
        defer { finishUITestApplication(app) }
        XCTAssertTrue(app.revealMeetingDetailSection(.summary))

        let candidateID = "B5E00000-0000-4000-8000-000000000001"
        XCTAssertFalse(app.control(withIdentifier: "detail-commitment-inbox").exists, "an anchored candidate leaves the inbox")
        XCTAssertTrue(app.revealMeetingDetailSection(.transcript))
        let card = app.control(withIdentifier: "margin-commitment-\(candidateID)")
        XCTAssertTrue(card.waitForExistenceFast(timeout: 10), "an unconfirmed item is offered for review beside its line")
        XCTAssertTrue(
            renderedText(of: app.control(withIdentifier: "margin-commitment-\(candidateID)-attribution"))
                .contains("Ana said it and owns it"),
            "only an exact canonical participant link may name the owner")
        let more = app.control(withIdentifier: "margin-commitment-\(candidateID)-more")
        XCTAssertTrue(more.waitForHittable(timeout: 5))
        more.click()
        XCTAssertTrue(app.menuItems["margin-commitment-\(candidateID)-dismiss"].waitForExistenceFast(timeout: 5))
        typeKey(.escape, modifierFlags: [], in: app)
        XCTAssertTrue(app.control(withIdentifier: "margin-commitment-\(candidateID)-confirm").exists)
        attachScreenshot(of: app, named: "meeting-detail-commitment-inbox")

        XCTAssertTrue(app.revealMeetingDetailSection(.summary))
        let todos = app.control(withIdentifier: "summary-tab-todos")
        XCTAssertTrue(todos.waitForHittable(timeout: 5))
        todos.click()
        for control in ["defer", "dismiss", "github"] {
            XCTAssertTrue(app.control(withIdentifier: "action-item-\(candidateID)-\(control)").exists, control)
        }
        let review = app.control(withIdentifier: "action-item-\(candidateID)-confirm")
        XCTAssertTrue(review.waitForExistenceFast(timeout: 5))
        attachScreenshot(of: app, named: "pr-meeting-detail-todos-inline-review")
        review.click()
        XCTAssertTrue(
            app.control(withIdentifier: "commitment-editor").waitForExistenceFast(timeout: 5),
            "the user must get one explicit wording, owner, and deadline review boundary")
        XCTAssertTrue(
            app.finishTextFieldEditing(
                identifier: "commitment-editor-title", timeout: 5,
                modalAnchor: "commitment-editor-title"),
            "owner selection must start after the proposed wording finishes editing unchanged")
        XCTAssertEqual(
            app.textFields["commitment-editor-title"].value as? String,
            "Prepare the rollout")
        let editor = app.control(withIdentifier: "commitment-editor")
        let ownerPickers = editor.descendants(matching: .popUpButton)
        XCTAssertEqual(ownerPickers.count, 1, "the editor must expose exactly one native owner picker")
        let ownerPicker = ownerPickers.firstMatch
        XCTAssertTrue(
            ownerPicker.waitForExistenceFast(timeout: 5),
            "the editor's native owner picker must be reachable")
        ownerPicker.click()
        let me = app.menuItems["commitment-owner-me"]
        XCTAssertTrue(
            me.waitForExistenceFast(timeout: 5),
            "the local user must be distinct from an external person and an unassigned owner")
        me.click()
        attachScreenshot(of: app, named: "meeting-detail-commitment-self-assignment")
        app.control(withIdentifier: "commitment-editor-confirm").click()

        XCTAssertTrue(review.waitForDisappearance(timeout: 10))
        let marginConfirm = app.control(withIdentifier: "margin-commitment-\(candidateID)-confirm")
        XCTAssertTrue(marginConfirm.waitForDisappearance(timeout: 10), "a confirmed card stops asking to be confirmed")
    }

    @MainActor
    func testSummaryFeedbackIsExplicitReversibleAndLocal() throws {
        let app = try launchOnSeededMeeting()
        defer { finishUITestApplication(app) }
        XCTAssertTrue(app.revealMeetingDetailSection(.summary))

        let reviewMenu = app.control(withIdentifier: "summary-feedback-menu")
        XCTAssertTrue(
            reviewMenu.waitForExistenceFast(timeout: 10),
            "an evidenced overview must expose explicit review controls")
        XCTAssertTrue(
            reviewMenu.waitForStableFrame(),
            "the localized feedback control must finish layout before activation")
        XCTAssertFalse(
            app.control(withIdentifier: "summary-feedback-status").exists,
            "nothing describes an assessment before one is set")
        reviewMenu.click()
        let unsupported = app.menuItems["summary-feedback-unsupported"]
        XCTAssertTrue(unsupported.waitForExistenceFast(timeout: 5))
        unsupported.click()
        XCTAssertTrue(
            app.control(withIdentifier: "summary-feedback-status").waitForExistenceFast(timeout: 5),
            "the unsupported assessment must stay visibly attached to the claim")

        reviewMenu.click()
        let correctionItem = app.menuItems["summary-feedback-correction"]
        XCTAssertTrue(correctionItem.waitForExistenceFast(timeout: 5))
        XCTAssertTrue(
            app.menuItems["summary-feedback-clear-menu"].exists,
            "a set assessment can be cleared from the review menu")
        correctionItem.click()
        let sheet = app.sheets.firstMatch
        XCTAssertTrue(
            sheet.waitForExistenceFast(timeout: 5),
            "correction must use an explicit editor instead of rewriting generated text")
        let editor = sheet.textViews["summary-feedback-correction-text"]
        XCTAssertTrue(editor.waitForExistenceFast(timeout: 5))
        XCTAssertTrue(editor.waitForStableFrame(timeout: 5))
        editor.click()
        let correction = "El rollout queda para el lunes tras QA"
        typeText(correction, in: app, modalAnchor: "summary-feedback-correction-text")
        XCTAssertTrue(editor.waitForValue(correction, timeout: 5))
        app.control(withIdentifier: "summary-feedback-save").click()

        XCTAssertTrue(
            app.staticTexts["El rollout queda para el lunes tras QA"]
                .waitForExistenceFast(timeout: 5),
            "the saved correction must be visible without replacing the generated overview")
        XCTAssertTrue(
            app.staticTexts["El equipo revisó el presupuesto y fijó el rollout."].exists,
            "feedback must not mutate the immutable generated summary")
        attachScreenshot(of: app, named: "meeting-detail-summary-feedback")

        let feedbackStatus = app.control(withIdentifier: "summary-feedback-status")
        app.control(withIdentifier: "summary-feedback-clear").click()
        XCTAssertTrue(feedbackStatus.waitForDisappearance(timeout: 5))

        app.control(withIdentifier: "summary-tab-todos").click()
        XCTAssertTrue(
            reviewMenu.waitForDisappearance(timeout: 5),
            "the overview's review menu leaves with the overview, so it never acts on a hidden claim")
    }

    @MainActor
    func testNamedSpeakerCanBeRememberedAsCanonicalPerson() throws {
        let app = try launchOnSeededMeeting()
        defer { finishUITestApplication(app) }

        let speaker = app.control(withIdentifier: "cast-speaker-S1")
        XCTAssertTrue(
            speaker.waitForExistenceFast(timeout: 10),
            "the observed participant must expose a stable rename boundary")
        speaker.rightClick()
        let rename = app.menuItems["cast-speaker-rename-S1"]
        XCTAssertTrue(rename.waitForExistenceFast(timeout: 5), "a voice row renames from its context menu")
        rename.click()

        let field = app.textFields["speaker-name-field"]
        XCTAssertTrue(field.waitForExistenceFast(timeout: 5))
        typeKey("a", modifierFlags: .command, in: app, modalAnchor: "speaker-rename-save")
        typeText("Ana", in: app, modalAnchor: "speaker-rename-save")
        XCTAssertTrue(field.waitForValue("Ana", timeout: 5))
        // Commit text editing before activating Save, so a native name-completion
        // popover never covers the buttons.
        typeKey(.tab, modifierFlags: [], in: app, modalAnchor: "speaker-rename-save")
        XCTAssertTrue(field.waitForValue("Ana", timeout: 5))
        let save = app.control(withIdentifier: "speaker-rename-save")
        XCTAssertTrue(save.waitForHittable(timeout: 5))
        save.click()
        XCTAssertTrue(field.waitForDisappearance(timeout: 5))

        let remember = app.buttons["person-remember-offer"]
        XCTAssertTrue(
            remember.waitForExistenceFast(timeout: 5),
            "a confirmed meeting-local name must offer explicit person memory")
        remember.click()

        let expectedValue = UITestLocale.environmentLocale == "es"
            ? "Vinculado a una persona recordada"
            : "Linked to a remembered person"
        XCTAssertTrue(speaker.waitForValue(expectedValue, timeout: 5))
        XCTAssertFalse(
            app.buttons["person-remember-offer"].exists,
            "the explicit offer must clear after the atomic link succeeds")
        attachScreenshot(of: app, named: "meeting-detail-confirmed-person-memory")
    }

    @MainActor
    func testMostRecentRecipeRemainsVisibleAfterReload() throws {
        let app = try launchOnSeededMeeting(latestRecipe: true)
        defer { finishUITestApplication(app) }
        XCTAssertTrue(app.revealMeetingDetailSection(.summary))

        let badge = app.control(withIdentifier: "summary-badge")
        XCTAssertTrue(
            badge.waitForExistenceFast(timeout: 10),
            "the active summary must expose its recipe-aware badge")
        XCTAssertEqual(
            badge.value as? String,
            "v1 · es · Standup",
            "the latest Standup snapshot must remain selected after Meeting Detail reloads")
        XCTAssertTrue(
            app.staticTexts["El resumen de standup sigue visible después de recargar."]
                .waitForExistenceFast(timeout: 5),
            "reload must not replace the latest structured summary with the older General one")
    }

    @MainActor
    func testFreshQualifyingMeetingShowsThePostMeetingMirror() throws {
        let app = try launchOnSeededMeeting(justRecorded: true)
        defer { finishUITestApplication(app) }

        XCTAssertTrue(
            app.control(withIdentifier: "mirror-card").waitForExistenceFast(timeout: 10),
            "an opted-in fresh qualifying meeting must show its factual mirror")
        attachScreenshot(of: app, named: "meeting-detail-post-meeting-mirror")
    }

    @MainActor
    func testRunningRefineCanBeCanceledWithoutChangingTheTranscript() throws {
        let app = try launchOnSeededMeeting(refineRunning: true)
        defer { finishUITestApplication(app) }

        XCTAssertTrue(
            app.control(withIdentifier: "detail-actions").waitForExistenceFast(timeout: 10),
            "meeting actions must retain one accessible section boundary")
        let refine = app.control(withIdentifier: "detail-refine")
        XCTAssertTrue(refine.waitForExistenceFast(timeout: 10))
        XCTAssertTrue(
            refine.waitForValue("cancel", timeout: 10),
            "the injected running refine must settle before cancellation")
        refine.click()

        XCTAssertTrue(refine.waitForValue("refine", timeout: 5))
        XCTAssertTrue(app.revealMeetingDetailSection(.transcript))
        XCTAssertTrue(
            app.staticTexts["Revisemos el presupuesto de transcripción."].exists,
            "canceling a quality pass must leave the current transcript visible")
    }

    @MainActor
    func testReopeningAMeetingResumesWhereListeningStopped() throws {
        let app = try launchOnSeededMeeting()
        defer { finishUITestApplication(app) }

        let play = app.buttons["player-play-pause"]
        let currentTime = app.control(withIdentifier: "player-current-time")
        XCTAssertTrue(play.waitForExistenceFast(timeout: 15))
        XCTAssertTrue(currentTime.waitForValue("0:00", timeout: 5))
        play.click()
        play.click()
        let waveform = app.control(withIdentifier: "player-strip")
        XCTAssertTrue(waveform.waitForHittable(timeout: 5))
        waveform.click()  // seek to the six-second fixture's center without playing
        XCTAssertTrue(waitForUITestCondition(timeout: 5) {
            ["0:02", "0:03", "0:04"].contains(currentTime.value as? String ?? "")
        })
        let stoppedAt = try XCTUnwrap(currentTime.value as? String)

        let insights = app.control(withIdentifier: "library-insights-button")
        XCTAssertTrue(insights.waitForStableFrame(timeout: 5))
        insights.click()
        let meeting = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH 'library-meeting-'"))
            .firstMatch
        XCTAssertTrue(meeting.waitForStableFrame(timeout: 10))
        meeting.click()

        XCTAssertTrue(play.waitForExistenceFast(timeout: 15))
        let resumed = currentTime.waitForValue(stoppedAt, timeout: 10)
        attachScreenshot(of: app, named: "pr-meeting-detail-resume-position")
        XCTAssertTrue(resumed, "reopening the meeting must resume at \(stoppedAt)")
    }

    /// One launch in the order the player needs: the clip wants a fresh paused
    /// cursor, and playback goes last because it runs to the end of the file.
    @MainActor
    func testPlayerMarksAClipJumpsFromALineAndPlaysOneVoice() throws {
        let app = try launchOnSeededMeeting()
        defer { finishUITestApplication(app) }

        XCTAssertTrue(app.buttons["player-play-pause"].waitForExistenceFast(timeout: 15))
        let currentTime = app.control(withIdentifier: "player-current-time")
        XCTAssertTrue(app.staticTexts["/ 0:06"].exists, "this journey requires the disposable six-second fixture")
        XCTAssertTrue(currentTime.waitForValue("0:00", timeout: 5))
        let options = app.control(withIdentifier: "player-options")
        options.click()
        app.menuItems["clip-mark-start"].click()
        XCTAssertTrue(currentTime.waitForValue("0:00", timeout: 5), "Start must be marked before seeking")

        let waveform = app.control(withIdentifier: "player-strip")
        XCTAssertTrue(waveform.waitForHittable(timeout: 5))
        waveform.click()  // seek to the identified waveform's center without starting playback
        XCTAssertTrue(waitForUITestCondition(timeout: 5) {
            guard let clock = currentTime.value as? String else { return false }
            return ["0:01", "0:02", "0:03", "0:04", "0:05"].contains(clock)
        }, "End must be strictly between the zero Start and six-second EOF")
        let beforeMenu = try XCTUnwrap(currentTime.value as? String)
        options.click()
        let beforeEnd = try XCTUnwrap(currentTime.value as? String)
        let evidence = XCTAttachment(string: "fixture=0:06; start=0:00; beforeMenu=\(beforeMenu); beforeEnd=\(beforeEnd)")
        evidence.name = "clip-cursor-before-end"
        evidence.lifetime = .keepAlways
        add(evidence)
        XCTAssertEqual(beforeEnd, beforeMenu, "the paused cursor must stay fixed while opening the menu")
        XCTAssertTrue(["0:01", "0:02", "0:03", "0:04", "0:05"].contains(beforeEnd))
        app.menuItems["clip-mark-end"].click()
        XCTAssertTrue(currentTime.waitForValue(beforeEnd, timeout: 5))

        XCTAssertTrue(
            app.buttons["clip-export"].waitForExistenceFast(timeout: 5),
            "marking a valid in/out range must reveal the export button")
        attachScreenshot(of: app, named: "clip-paused-export")

        XCTAssertTrue(app.revealMeetingDetailSection(.transcript))
        let line = app.transcriptLine("El rollout del modelo queda para el viernes.")
        XCTAssertTrue(line.waitForExistenceFast(timeout: 10))
        line.click()

        XCTAssertTrue(
            waitForUITestCondition(timeout: 5) {
                ["0:03", "0:04", "0:05"].contains(currentTime.value as? String ?? "")
            },
            "clicking the words of a line, not only its time, must jump to that moment")

        let skipBack = app.buttons["player-skip-back"]
        XCTAssertTrue(skipBack.waitForHittable(timeout: 5))
        skipBack.click()
        XCTAssertTrue(
            currentTime.waitForValue("0:00", timeout: 5),
            "focused playback must start before the other voice so it has one to jump past")
        let play = app.buttons["player-play-pause"]
        XCTAssertTrue(
            app.control(withIdentifier: "detail-player-section").exists,
            "the complete playback dock must retain one accessible section boundary")
        XCTAssertTrue(app.buttons["player-skip-back"].exists)
        XCTAssertTrue(app.buttons["player-skip-forward"].exists)
        XCTAssertTrue(app.control(withIdentifier: "player-speed").exists)
        XCTAssertTrue(app.control(withIdentifier: "player-strip").exists)
        XCTAssertTrue(options.exists, "clip marks live in the options menu")
        XCTAssertTrue(app.buttons["player-skip-silence"].isSelected, "the player offers skipping dead time, on")
        let more = app.control(withIdentifier: "detail-more-menu")
        XCTAssertTrue(more.waitForHittable(timeout: 5))
        more.click()
        XCTAssertTrue(
            app.menuItems["detail-compress-audio"].waitForExistenceFast(timeout: 5),
            "raw seeded meeting audio must keep its compression action")
        XCTAssertFalse(
            app.menuItems["detail-trim-silence"].exists,
            "a meeting without a long silent tail must not offer to trim it")
        typeKey(.escape, modifierFlags: [], in: app)
        XCTAssertTrue(play.exists)
        // Playing audio keeps the transcript's active row in view; let the line end first.
        _ = currentTime.waitForValueChange(from: "0:00", timeout: 5)
        XCTAssertTrue(currentTime.waitForValue("0:00", timeout: 10), "the line plays to its end")
        XCTAssertTrue(app.revealMeetingDetailSection(.summary), "the Voices table sits above the transcript")
        let onlyMe = app.buttons["voice-only-Me"]
        XCTAssertTrue(onlyMe.waitForHittable(timeout: 5), "a meeting with two voices offers per-voice playback")
        let initialTime = String(describing: currentTime.value)
        onlyMe.click()
        XCTAssertTrue(
            waitForUITestCondition(timeout: 5) { onlyMe.isSelected }, "Only shows which voice is playing")
        XCTAssertTrue(app.buttons["player-only-my-voice"].isSelected, "the player's toggle shows the same focus")
        XCTAssertTrue(
            currentTime.waitForValueChange(from: initialTime, timeout: 5),
            "playback must advance instead of merely accepting the click")
        XCTAssertTrue(
            waitForUITestCondition(timeout: 15) { currentTime.value as? String == "0:00" },
            "focused playback must jump past the other voice and finish instead of stalling on the jump")
        attachScreenshot(of: app, named: "meeting-detail-waveform")
    }
    /// The export menu is the only path to subtitle files, so both the SRT
    /// and VTT items must exist for a seeded diarized meeting.
    @MainActor
    func testExportMenuOffersSubtitleFormats() throws {
        let app = try launchOnSeededMeeting(staleDerived: true)
        defer { finishUITestApplication(app) }

        XCTAssertTrue(
            app.control(withIdentifier: "detail-actions").waitForExistenceFast(timeout: 10),
            "exports must remain inside the explicit meeting-actions boundary")
        let menu = app.control(withIdentifier: "detail-export-menu")
        XCTAssertTrue(
            menu.waitForExistenceFast(timeout: 10),
            "the action row must offer the export menu")
        menu.click()
        XCTAssertTrue(
            app.menuItems["detail-export-srt"].waitForExistenceFast(timeout: 5),
            "the diarized transcript must export as SRT")
        XCTAssertTrue(
            app.menuItems["detail-export-vtt"].waitForExistenceFast(timeout: 5),
            "the diarized transcript must export as VTT")
        let provenance = app.menuItems["detail-export-correction-provenance-off"]
        XCTAssertTrue(
            provenance.waitForExistenceFast(timeout: 5),
            "the export menu must disclose the opt-in correction provenance control")
        XCTAssertTrue(provenance.isEnabled)
        provenance.click()

        menu.click()
        let included = app.menuItems["detail-export-correction-provenance-on"]
        XCTAssertTrue(included.waitForExistenceFast(timeout: 5))
        attachScreenshot(of: app, named: "meeting-detail-correction-aware-export")
        // Close the menu without exporting — the save panel is native UI.
        typeKey(.escape, modifierFlags: [], in: app)
    }

    /// FEATURE-003: the recap opens as an editable draft the user reviews
    /// before choosing a destination — and it never carries the transcript.
    @MainActor
    func testRecapSheetDraftsFromTheSummaryWithoutTheTranscript() throws {
        let app = try launchOnSeededMeeting()
        defer { finishUITestApplication(app) }

        let menu = app.control(withIdentifier: "detail-export-menu")
        XCTAssertTrue(menu.waitForExistenceFast(timeout: 10))
        menu.click()
        let recapItem = app.menuItems["detail-share-recap"]
        XCTAssertTrue(
            recapItem.waitForExistenceFast(timeout: 5),
            "a summarized meeting must offer the recap")
        recapItem.click()

        XCTAssertTrue(
            app.control(withIdentifier: "recap-title").waitForExistenceFast(timeout: 10),
            "the recap opens for review instead of sending anything")
        let editor = app.control(withIdentifier: "recap-body")
        XCTAssertTrue(editor.waitForExistenceFast(timeout: 5))
        let draft = (editor.value as? String) ?? ""
        XCTAssertTrue(
            draft.contains("Pendientes"),
            "the seeded Spanish summary produces a Spanish recap, saw: \(draft)")
        XCTAssertTrue(
            draft.contains("Ana"),
            "open commitments carry their owner")
        XCTAssertFalse(
            draft.contains("Revisemos el presupuesto de transcripción."),
            "the recap is summary-derived: no transcript line may appear in it")
        XCTAssertTrue(app.control(withIdentifier: "recap-copy").exists)
        XCTAssertTrue(app.control(withIdentifier: "recap-privacy-note").exists)
        attachScreenshot(of: app, named: "meeting-detail-share-recap")
        app.control(withIdentifier: "recap-done").click()
    }

    @MainActor
    func testRegenerateMenuOffersEveryDetailLevel() throws {
        let app = try launchOnSeededMeeting()
        defer { finishUITestApplication(app) }
        XCTAssertTrue(app.revealMeetingDetailSection(.summary))

        let menu = app.control(withIdentifier: "detail-regenerate-menu")
        XCTAssertTrue(menu.waitForExistenceFast(timeout: 10))
        XCTAssertTrue(app.prepareForInteraction())
        XCTAssertTrue(menu.waitForStableFrame(timeout: 5))
        menu.click()
        let detail = app.menuItems["detail-summary-detail-menu"]
        guard detail.waitForExistenceFast(timeout: 5) else {
            XCTFail("the regenerate menu must offer the Detail submenu")
            return
        }
        detail.click()
        for level in ["brief", "standard", "detailed"] {
            XCTAssertTrue(
                app.menuItems["detail-summary-detail-\(level)"].waitForExistenceFast(timeout: 5),
                "the Detail submenu must offer \(level)")
        }
        typeKey(.escape, modifierFlags: [], in: app)
        typeKey(.escape, modifierFlags: [], in: app)
    }

}
