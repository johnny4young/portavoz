import AppKit
import XCTest

/// The text a static element renders: SwiftUI exposes some labels only
/// through `value`, others only through `label`.
@MainActor
func renderedText(of element: XCUIElement) -> String {
    guard let value = element.value as? String, !value.isEmpty else {
        return element.label
    }
    return value
}

/// The locale a run explicitly requested. Journeys assert against this rather
/// than `Locale.current`, which describes the XCTest process and does not
/// follow the app when a run reuses prebuilt products instead of the project.
enum UITestLocale {
    static var environmentLocale: String? {
        let value = ProcessInfo.processInfo.environment["PORTAVOZ_UI_TEST_LOCALE"]
        return ["en", "es"].contains(value) ? value : nil
    }

    @MainActor
    static func apply(_ locale: String?, to app: XCUIApplication) {
        guard let locale else { return }
        app.launchArguments += [
            "-AppleLanguages", "(\(locale))",
            "-AppleLocale", locale == "es" ? "es_ES" : "en_US"
        ]
    }
}

private let notificationCenterAlertOverride =
    "PORTAVOZ_UI_TEST_ALLOW_NOTIFICATION_CENTER_ALERTS"

enum AutomationEntityUITestRoute: String {
    case meeting
    case person
    case commitment
}

extension XCUIApplication {
    /// The split view's own toggle carries only a localized label, so it is
    /// addressed as the window toolbar's leading button and checked by its effect.
    @MainActor
    func setSidebar(visible: Bool) {
        let today = buttons["library-home-button"]
        guard today.exists != visible else { return }
        let toggle = windows.firstMatch.toolbars.buttons.firstMatch
        XCTAssertTrue(toggle.waitForStableFrame(timeout: 5))
        toggle.click()
        XCTAssertTrue(
            waitForUITestCondition(timeout: 5) { today.exists == visible },
            "the sidebar must end \(visible ? "shown" : "hidden")")
    }

    enum MeetingDetailSection { case summary, transcript }

    /// The meeting page scrolls as one document: the header and summary open
    /// it and the transcript follows, so this scrolls until that part is in view.
    @MainActor
    func revealMeetingDetailSection(
        _ section: MeetingDetailSection,
        timeout: TimeInterval = 10
    ) -> Bool {
        let target = control(withIdentifier: section == .summary ? "detail-header-section" : "detail-transcript-title")
        let page = control(withIdentifier: "detail-page-scroll")
        guard target.waitForExistenceFast(timeout: timeout), page.exists else { return false }
        guard section == .summary else {
            // Lift the transcript title near the top so its first rows are in view.
            scrollPage(page, by: page.frame.minY + 16 - target.frame.minY, hovering: target)
            guard target.waitForStableFrame(timeout: 2) else { return false }
            return page.frame.contains(target.frame)
                || target.revealVertically(in: page, maxScrolls: 12, maximumStep: 800)
        }
        // One scroll past the page top clamps there, but a synthesized scroll can fall short.
        for _ in 0..<3 {
            if !page.frame.contains(target.frame) {
                scrollPage(page, by: page.frame.minY + 48 - target.frame.minY, hovering: target)
            }
            guard target.waitForStableFrame(timeout: 2) else { return false }
            // A header with many voices can be taller than the page; its top is enough.
            if target.frame.minY >= page.frame.minY - 1 && target.frame.minY < page.frame.maxY { return true }
        }
        return false
    }

    @MainActor
    private func scrollPage(_ page: XCUIElement, by delta: CGFloat, hovering target: XCUIElement) {
        guard abs(delta) >= 1 else { return }
        page.scroll(byDeltaX: 0, deltaY: delta)
        // macOS 26 can keep hit-testing the pre-scroll page until the resting pointer moves.
        target.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: 8, dy: 8)).hover()
    }

    /// The host may be either appearance; the dark flag is honoured only by
    /// the disposable store.
    static func appearanceArguments(dark: Bool) -> [String] {
        dark ? ["-seed-dark-appearance"] : ["-seed-light-appearance"]
    }

    @MainActor
    static func portavoz(
        seedDemo: Bool = false,
        seedShowcase: Bool = false,
        seedScale: Bool = false,
        scaleSegmentCount: Int? = nil,
        scaleAutoSummaryUpdate: Bool = false,
        seedLatestRecipe: Bool = false,
        seedBrief: Bool = false,
        seedRefineRunning: Bool = false,
        seedJustRecorded: Bool = false,
        seedRecovery: Bool = false,
        seedProcessing: Bool = false,
        seedProcessingFailure: Bool = false,
        seedWithoutSummary: Bool = false,
        seedStaleDerived: Bool = false,
        seedCommitmentInbox: Bool = false,
        seedCommitmentRadar: Bool = false,
        seedAskMemory: Bool = false,
        seedAskTopicMemory: Bool = false,
        seedBackgroundWork: Bool = false,
        enableBackgroundWorkFixture: Bool = false,
        simulateNoAppleIntelligence: Bool = false,
        simulateRecordingStartFailure: Bool = false,
        simulateSystemCaptureStall: Bool = false,
        simulateSystemAudioClipping: Bool = false,
        simulateCallEnded: Bool = false,
        simulateCallEndedTimeout: Bool = false,
        simulateLiveTranscriptionAttach: Bool = false,
        simulateLiveTranscriptBrowsing: Bool = false,
        simulateLiveApuntador: Bool = false,
        simulateProactiveAssist: Bool = false,
        simulateInterviewAssist: Bool = false,
        simulateSemanticAssetsMissing: Bool = false,
        simulateSkillEffectFailureOnce: Bool = false,
        simulateApuntadorRefreshSuccess: Bool = false,
        simulateAppIntent: Bool = false,
        simulateStopAppIntent: Bool = false,
        simulateAppEntityRoute: AutomationEntityUITestRoute? = nil,
        showMenuBarContent: Bool = false,
        openSettings: Bool = false,
        showOnboarding: Bool = false,
        includeWebFixture: Bool = false,
        seedSyncReceiptUnverified: Bool = false,
        simulateSyncUnsupportedFormat: Bool = false,
        simulateSyncFailedRecovery: Bool = false,
        launchLocale: String? = UITestLocale.environmentLocale,
        makeTemporaryDirectory: @MainActor () throws -> URL = UITestStorage.makeDirectory
    ) throws -> XCUIApplication {
        let processTempRoot = try makeTemporaryDirectory()
        let app = XCUIApplication()
        try UITestStorage.register(app)
        app.launchArguments = [
            "-NSTreatUnknownArgumentsAsOpen", "NO",
            "-NSAutomaticWindowAnimationsEnabled", "NO", "-NSWindowResizeTime", "0.001", "-NSScrollAnimationEnabled", "NO",
            "-ApplePersistenceIgnoreState", "YES", "-use-temp-store", "-reset-app-language", "-reset-sidebar",
        ]
        if seedDemo {
            app.launchArguments.append("-seed-demo")
            app.launchEnvironment["PORTAVOZ_UI_TEST_SEED_READY_PATH"] =
                processTempRoot.appendingPathComponent("portavoz-seed-ready-\(UUID().uuidString)").path
        }
        if seedShowcase {
            app.launchArguments.append("-seed-showcase")
            app.launchEnvironment["PORTAVOZ_UI_TEST_SEED_READY_PATH"] =
                processTempRoot.appendingPathComponent("portavoz-showcase-ready-\(UUID().uuidString)").path
        }
        if seedScale {
            app.launchArguments.append("-seed-scale")
            app.launchEnvironment["PORTAVOZ_UI_TEST_SEED_READY_PATH"] =
                processTempRoot.appendingPathComponent("portavoz-scale-ready-\(UUID().uuidString)").path
        }
        if let scaleSegmentCount {
            app.launchArguments += ["-scale-segments", String(scaleSegmentCount)]
        }
        if scaleAutoSummaryUpdate { app.launchArguments.append("-scale-auto-summary-update") }
        if seedLatestRecipe { app.launchArguments.append("-seed-latest-recipe") }
        if seedBrief { app.launchArguments.append("-seed-brief") }
        if seedRefineRunning { app.launchArguments.append("-seed-refine-running") }
        if seedJustRecorded { app.launchArguments.append("-seed-just-recorded") }
        if seedRecovery {
            app.launchArguments.append("-seed-recovery")
            app.launchEnvironment["PORTAVOZ_UI_TEST_SEED_READY_PATH"] =
                processTempRoot.appendingPathComponent("portavoz-recovery-ready-\(UUID().uuidString)").path
        }
        if seedProcessing { app.launchArguments.append("-seed-processing") }
        if seedProcessingFailure { app.launchArguments.append("-seed-processing-failure") }
        if seedWithoutSummary { app.launchArguments.append("-seed-without-summary") }
        if seedStaleDerived { app.launchArguments.append("-seed-stale-derived") }
        if seedCommitmentInbox { app.launchArguments.append("-seed-commitment-inbox") }
        if seedCommitmentRadar { app.launchArguments.append("-seed-commitment-radar") }
        if seedAskMemory { app.launchArguments.append("-seed-ask-memory") }
        if seedAskTopicMemory { app.launchArguments.append("-seed-ask-topic-memory") }
        if seedBackgroundWork { app.launchArguments.append("-seed-background-work") }
        if enableBackgroundWorkFixture {
            app.launchArguments.append("-enable-background-work-fixture")
        }
        if simulateNoAppleIntelligence {
            app.launchArguments.append("-simulate-no-apple-intelligence")
        }
        if simulateRecordingStartFailure {
            app.launchArguments.append("-simulate-recording-start-failure")
        }
        if simulateSystemCaptureStall {
            app.launchArguments.append("-simulate-system-capture-stall")
        }
        if simulateSystemAudioClipping {
            app.launchArguments.append("-simulate-system-audio-clipping")
        }
        if simulateCallEnded || simulateCallEndedTimeout {
            app.launchArguments.append("-simulate-call-ended")
        }
        if simulateCallEndedTimeout {
            app.launchArguments.append("-simulate-call-ended-timeout")
        }
        if simulateLiveTranscriptionAttach {
            app.launchArguments.append("-simulate-live-transcription-attach")
            let signalID = UUID().uuidString
            app.launchEnvironment["PORTAVOZ_UI_TEST_ATTACH_PREPARING_PATH"] =
                processTempRoot.appendingPathComponent("portavoz-attach-preparing-\(signalID)").path
            app.launchEnvironment["PORTAVOZ_UI_TEST_ATTACH_CONTINUE_PATH"] =
                processTempRoot.appendingPathComponent("portavoz-attach-continue-\(signalID)").path
        }
        if simulateLiveTranscriptBrowsing {
            app.launchArguments.append("-simulate-live-transcript-browsing")
            let signalID = UUID().uuidString
            app.launchEnvironment["PORTAVOZ_UI_TEST_LIVE_FRONTIER_PATH"] =
                processTempRoot.appendingPathComponent("portavoz-live-frontier-\(signalID)").path
            app.launchEnvironment["PORTAVOZ_UI_TEST_LIVE_RESUME_PATH"] =
                processTempRoot.appendingPathComponent("portavoz-live-resume-\(signalID)").path
            app.launchEnvironment["PORTAVOZ_UI_TEST_LIVE_COMPLETE_PATH"] =
                processTempRoot.appendingPathComponent("portavoz-live-complete-\(signalID)").path
        }
        if simulateLiveApuntador {
            app.launchArguments.append("-simulate-live-apuntador")
        }
        if simulateProactiveAssist {
            app.launchArguments.append("-simulate-proactive-assist")
        }
        if simulateInterviewAssist {
            app.launchArguments.append("-simulate-interview-assist")
        }
        if simulateSemanticAssetsMissing {
            app.launchArguments.append("-simulate-semantic-assets-missing")
        }
        if simulateSkillEffectFailureOnce {
            app.launchArguments.append("-simulate-skill-effect-failure-once")
        }
        if simulateApuntadorRefreshSuccess {
            app.launchArguments.append("-simulate-apuntador-refresh-success")
        }
        if simulateAppIntent {
            app.launchArguments.append("-simulate-app-intent")
        }
        if simulateStopAppIntent {
            app.launchArguments.append("-simulate-stop-app-intent")
        }
        appendAppEntityRoute(simulateAppEntityRoute, to: app)
        if showMenuBarContent {
            app.launchArguments.append("-show-menu-bar-content")
        }
        if openSettings { app.launchArguments.append("-portavoz-open-settings") }
        if showOnboarding { app.launchArguments.append("-show-onboarding") }
        if seedSyncReceiptUnverified {
            app.launchArguments.append("-uitest-sync-receipt-unverified")
        }
        if simulateSyncUnsupportedFormat {
            app.launchArguments.append("-uitest-sync-unsupported-format")
        }
        if simulateSyncFailedRecovery {
            app.launchArguments.append("-uitest-sync-failed-recovery")
        }
        // AppKit and fixtures share this app-owned child of the test's
        // explicit scratch, never a path inside the runner's app container.
        app.launchEnvironment["TMPDIR"] = processTempRoot.path + "/"
        app.launchEnvironment["PORTAVOZ_AUDIO_ROOT"] =
            processTempRoot.appendingPathComponent("audio", isDirectory: true).path
        app.launchEnvironment["PORTAVOZ_UI_TEST_DATABASE_PATH"] =
            processTempRoot.appendingPathComponent("library.sqlite").path
        // The host preflight accepts this exact value only after a local
        // operator has opted into the category-scoped D432 override. Forward
        // that decision to the disposable app process so its test windows can
        // stay above the accepted Notification Center modal without reading,
        // dismissing, or answering it. CI never sets this value.
        if ProcessInfo.processInfo.environment[
            notificationCenterAlertOverride] == "true" {
            app.launchEnvironment[notificationCenterAlertOverride] = "true"
        }
        if includeWebFixture,
           let webFixture = ProcessInfo.processInfo.environment[
            "PORTAVOZ_UI_WEB_FIXTURE_PAYLOAD"],
           !webFixture.isEmpty {
            app.launchEnvironment["PORTAVOZ_UI_WEB_FIXTURE_PAYLOAD"] =
                webFixture
        }
        UITestLocale.apply(launchLocale, to: app)
        return app
    }

    @MainActor
    private static func appendAppEntityRoute(
        _ route: AutomationEntityUITestRoute?,
        to app: XCUIApplication
    ) {
        guard let route else { return }
        app.launchArguments += ["-simulate-app-entity-route", route.rawValue]
    }

    /// Throws instead of failing so a misplaced window never reaches XCTest's
    /// screenshot-failure teardown path.
    @MainActor
    func requireDisposableMainWindowOnZeroScreen() throws {
        let window = windows["main-AppWindow-1"]
        let contained = waitForUITestCondition(timeout: 5) {
            guard window.exists else { return false }
            let frame = window.frame
            return frame.minX >= 0 && frame.minY >= 0
        }
        _ = try XCTUnwrap(contained ? window : nil,
                          "Restored disposable windows must stay on the zero screen before screenshots")
    }

    @MainActor
    func launchPortavoz() {
        let shouldOpenSettings = launchArguments.contains("-portavoz-open-settings")
        if shouldOpenSettings {
            // Exercise the production Settings command without teaching the
            // app process a test-only window lifecycle.
            launchArguments.removeAll { $0 == "-portavoz-open-settings" }
        }
        if state != .notRunning {
            terminate()
            XCTAssertTrue(
                wait(for: .notRunning, timeout: 10),
                "the preceding Portavoz process must terminate before relaunch")
        }
        XCTAssertTrue(
            waitForPortavozProcessExit(),
            "the preceding Portavoz process must leave the running-app inventory")
        UITestStorage.prepareLaunch(self)
        launch()
        // Request our own activation before observing foreground readiness.
        // Another app may legitimately have raised its window during launch.
        activate()
        XCTAssertTrue(
            wait(for: .runningForeground, timeout: 15),
            "Portavoz must remain in the foreground after launch")
        let mainWindow = windows["main-AppWindow-1"]
        XCTAssertTrue(
            mainWindow.waitForHittable(timeout: 15),
            "the disposable main window must be actionable before UI assertions")
        UITestStorage.recordLaunch(self)
        if shouldOpenSettings {
            // Command-comma targets the owned application, not the record
            // button. Prove the real Settings destination in openSettingsWindow.
            XCTAssertTrue(
                openSettingsWindow(),
                "the Settings command must open the settings window")
            let general = buttons["settings-category-general"]
            let generalFrame = general.frame
            XCTAssertGreaterThanOrEqual(
                generalFrame.minX,
                0,
                "temporary Settings must stay on AppKit's zero screen")
            XCTAssertGreaterThanOrEqual(
                generalFrame.minY,
                0,
                "temporary Settings must stay inside the zero screen's visible frame")
        }
    }

    @MainActor
    func control(withIdentifier identifier: String) -> XCUIElement {
        descendants(matching: .any)[identifier]
    }

    /// A transcript line's text, not a margin card that quotes the same words.
    func transcriptLine(_ text: String) -> XCUIElement {
        descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH 'transcript-segment-'"))
            .staticTexts[text]
    }

    /// Pauses the docked player; a toggle that lands as the audio ends is retried.
    @MainActor
    func pauseMeetingPlayback(timeout: TimeInterval = 5) -> Bool {
        let toggle = buttons["player-play-pause"]
        let play = UITestLocale.environmentLocale == "es" ? "Reproducir" : "Play"
        return waitForUITestCondition(timeout: timeout) {
            if toggle.label == play { return true }
            toggle.click()
            return false
        }
    }

    /// Privacy and action history live behind the activity chip under a
    /// meeting's title; the popover carries the auditable detail.
    @MainActor
    func openMeetingActivity(
        timeout: TimeInterval = 10,
        file: StaticString = #filePath,
        line: UInt = #line
    ) -> XCUIElement {
        let popover = control(withIdentifier: "detail-activity-popover")
        if !popover.exists {
            // A sheet that is still going away leaves an unmappable host in
            // the tree and makes the chip's own hit test throw on the hosted
            // runner; let every sheet and dialog finish first.
            guard waitForUITestCondition(timeout: timeout, {
                self.sheets.count == 0 && self.dialogs.count == 0
            }) else {
                XCTFail("a sheet or dialog never closed before the activity chip", file: file, line: line)
                return popover
            }
            let chip = buttons["detail-privacy-receipt"]
            guard revealMeetingDetailSection(.summary, timeout: timeout),
                  chip.waitForExistenceFast(timeout: timeout),
                  chip.waitForStableFrame(timeout: timeout)
            else {
                XCTFail("the header never offered the activity chip", file: file, line: line)
                return popover
            }
            chip.click()
        }
        if !popover.waitForExistenceFast(timeout: 5) {
            XCTFail("the activity popover never opened from the chip", file: file, line: line)
        }
        return popover
    }

    /// Secondary recording actions live in the More panel; a journey that
    /// needs one opens the panel first and gets the control back.
    @MainActor
    func recordingMoreItem(
        _ identifier: String,
        timeout: TimeInterval = 8,
        file: StaticString = #filePath,
        line: UInt = #line
    ) -> XCUIElement {
        recordingMoreItemReadiness(identifier, timeout: timeout, file: file, line: line).element
    }

    /// The immediately observed target proof can also serve a read-only
    /// assertion. Input still resolves the live element through XCTest.
    @MainActor
    func recordingMoreItemReadiness(
        _ identifier: String,
        timeout: TimeInterval = 8,
        file: StaticString = #filePath,
        line: UInt = #line
    ) -> (element: XCUIElement, isHittable: Bool) {
        let panel = control(withIdentifier: "recording-more-panel")
        if !panel.exists {
            let more = control(withIdentifier: "recording-more")
            guard more.waitForHittable(timeout: timeout) else {
                XCTFail("the recording bar never offered its More panel", file: file, line: line)
                return (panel, false)
            }
            more.click()
        }
        let item = panel.descendants(matching: .any)[identifier]
        let isHittable = item.waitForHittable(timeout: timeout)
        if !isHittable {
            XCTFail("the More panel never offered \(identifier)", file: file, line: line)
        }
        return (item, isHittable)
    }

    /// Closes the More panel when it is open. Escape goes through the owned
    /// keyboard admission (the popover is not a sheet, so no modal anchor);
    /// a synthesized outside click is swallowed by the popover instead.
    @MainActor
    @discardableResult
    func dismissRecordingMorePanel(bundleIdentifier: String) -> UITestKeyboardAdmission {
        let panel = control(withIdentifier: "recording-more-panel")
        guard panel.exists else { return .admitted }
        let admission = typeKeyIfOwned(
            .escape, modifierFlags: [], bundleIdentifier: bundleIdentifier)
        if admission == .admitted {
            _ = panel.waitForDisappearance(timeout: 3)
        }
        return admission
    }

    /// The live assist area shows one panel at a time (D504), so a journey
    /// that asserts a panel must open its tab first. Fails with the tab name
    /// rather than letting the panel's own assertion time out.
    @MainActor
    @discardableResult
    func openAssistTab(
        _ tab: String,
        timeout: TimeInterval = 8,
        file: StaticString = #filePath,
        line: UInt = #line
    ) throws -> XCUIElement {
        let button = buttons["recording-assist-tab-\(tab)"]
        _ = try XCTUnwrap(prepareForInteraction(timeout: timeout) ? self : nil,
                          "Portavoz must own the native receiver before assist-tab input", file: file, line: line)
        _ = try XCTUnwrap(button.waitForStableFrame(timeout: timeout) ? button : nil,
                          "the \(tab) assist tab must be hittable and settled", file: file, line: line)
        button.click()
        _ = try XCTUnwrap(try button.waitForResolvedSelection(timeout: timeout) ? button : nil,
                          "the \(tab) assist tab must acknowledge selection before field input", file: file, line: line)
        return button
    }

    /// Reassert Portavoz as the foreground app before a critical interaction.
    ///
    /// Full-suite runs can overlap with unrelated apps that legitimately raise
    /// their own windows. XCUITest then reports Portavoz controls as not
    /// hittable even though their layout is valid. Reactivating the app is
    /// non-destructive and avoids teaching the harness to dismiss or terminate
    /// arbitrary third-party windows.
    @MainActor
    func prepareForInteraction(timeout: TimeInterval = 10) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        activate()
        guard wait(for: .runningForeground, timeout: timeout) else { return false }
        // Share the original deadline; a cached XCTest foreground state alone
        // must not authorize a click before the native receiver acknowledges it.
        return waitForUITestCondition(timeout: max(0, deadline.timeIntervalSinceNow)) {
            hasObservedNativeReceiver(bundleIdentifier: Self.portavozUITestHostBundleIdentifier)
        }
    }

    /// Ensures the production Settings window is open without dismissing or
    /// terminating an unrelated foreground app. A single bounded retry covers
    /// the case where macOS consumes Command-comma only to reactivate Portavoz.
    @MainActor
    func openSettingsWindow(timeout: TimeInterval = 10) -> Bool {
        let general = buttons["settings-category-general"]
        if general.exists {
            guard prepareForInteraction(timeout: timeout) else { return false }
            return general.waitForStableFrame(
                timeout: timeout,
                stableFor: 0.1) && finishSettingsSearchEditing(timeout: timeout)
        }

        for attempt in 0..<2 {
            guard prepareForInteraction(timeout: timeout) else { continue }
            guard typeKeyIfOwned(
                XCUIKeyboardKey(rawValue: ","), modifierFlags: .command,
                bundleIdentifier: Self.portavozUITestHostBundleIdentifier) == .admitted
            else { return false }
            if general.waitForStableFrame(
                timeout: attempt == 0 ? 2 : timeout,
                stableFor: 0.1
            ) {
                return finishSettingsSearchEditing(timeout: timeout)
            }
        }
        return false
    }

    /// Settings focuses its search field on every route in, and that field's
    /// completion surface can cover the category sidebar.
    @MainActor
    func finishSettingsSearchEditing(timeout: TimeInterval) -> Bool {
        finishTextFieldEditing(identifier: "settings-search-field", timeout: timeout)
    }

    /// End one field's native editor and prove its value survived.
    @MainActor
    func finishTextFieldEditing(
        identifier: String,
        timeout: TimeInterval,
        modalAnchor: String? = nil
    ) -> Bool {
        handOffTextFieldEditing(
            identifier: identifier, timeout: timeout, modalAnchor: modalAnchor).succeeded
    }

    /// Ends the named field's native editor through ordinary keyboard traversal.
    /// Tab moves whatever owns focus, so a field that is not the active editor
    /// receives no key at all: traversal would otherwise move focus into it and
    /// still preserve its value. The field is never clicked either, because its
    /// own completion surface can cover it and turn that click into an
    /// interruption. A window whose only key view is this field keeps focus
    /// here, so the post-condition is the released surface plus the exact value.
    /// Never choose a suggestion, change system preferences, or dismiss prompts.
    @MainActor
    func handOffTextFieldEditing(
        identifier: String,
        timeout: TimeInterval,
        modalAnchor: String? = nil
    ) -> UITestTextFieldEditingHandoff {
        let field = textFields[identifier]
        guard field.waitForExistenceFast(timeout: timeout) else { return .fieldUnavailable }
        guard let editing = field.observedKeyboardFocus else { return .focusUnobservable }
        guard editing else { return .notEditing }
        guard let originalValue = field.value as? String else { return .fieldUnavailable }
        guard let stillEditing = field.observedKeyboardFocus else { return .focusUnobservable }
        guard stillEditing else { return .notEditing }
        let admission = typeKeyIfOwned(
            .tab, modifierFlags: [], bundleIdentifier: Self.portavozUITestHostBundleIdentifier,
            modalAnchor: modalAnchor)
        guard admission == .admitted else { return .keyboardRefused(admission) }
        guard field.waitForValue(originalValue, timeout: timeout) else { return .valueChanged }
        guard waitForUITestCondition(timeout: timeout, { field.isHittable })
        else { return .surfaceRetained }
        return .finished
    }

    /// Selects a Settings category and proves its exact destination appeared.
    /// The first missed interaction is retried without recording a premature
    /// assertion failure; a persistent product failure still fails the caller.
    @MainActor
    func openSettingsCategory(
        _ identifier: String,
        revealing expectedControlIdentifier: String,
        timeout: TimeInterval = 10
    ) -> Bool {
        let category = buttons[identifier]
        let categoryList = control(withIdentifier: "settings-category-list")
        let expectedControl = control(withIdentifier: expectedControlIdentifier)
        for attempt in 0..<2 {
            // Only a completion surface over the sidebar needs the hand-off again.
            guard prepareForInteraction(timeout: timeout),
                  (category.exists && category.isHittable) || finishSettingsSearchEditing(timeout: timeout)
            else { continue }
            bringSettingsCategoryIntoView(identifier: identifier, inside: categoryList)
            guard category.waitForHittable(timeout: timeout) else { continue }
            category.click()
            if expectedControl.waitForExistenceFast(timeout: attempt == 0 ? 2 : 5) {
                return true
            }
        }
        return false
    }

    /// SwiftUI can report a clipped sidebar button as hittable even when its
    /// synthesized click lands outside the scroll viewport. Bring the whole
    /// row into the identified viewport before clicking; this is required when
    /// localized two-line labels make the category list taller than the window.
    @MainActor
    private func bringSettingsCategoryIntoView(
        identifier: String,
        inside categoryList: XCUIElement
    ) {
        let category = buttons[identifier]
        for _ in 0..<3 {
            // Co-observe the common exact-ID geometry. If SwiftUI exposes only
            // a propagated query alias, retain the original live geometry path
            // rather than silently skipping its containment check.
            var observed: (viewport: CGRect, row: CGRect)?
            if let observation = try? snapshot() {
                let lists = uiSnapshotMatches({
                    $0.identifier == "settings-category-list" && $0.elementType == .scrollView
                }, in: observation)
                let categories = uiSnapshotMatches({
                    $0.identifier == identifier && $0.elementType == .button
                }, in: observation)
                if lists.count == 1, categories.count == 1 {
                    observed = (lists[0].frame, categories[0].frame)
                }
            }
            if observed == nil {
                guard categoryList.exists, category.exists else { return }
                observed = (categoryList.frame, category.frame)
            }
            guard let observed else { return }
            let (viewport, row) = observed
            guard !viewport.isEmpty, !row.isEmpty else { return }
            if row.minY >= viewport.minY && row.maxY <= viewport.maxY {
                return
            }

            let deltaY: CGFloat
            if row.maxY > viewport.maxY {
                let distance = row.maxY - viewport.maxY + 12
                deltaY = -min(max(distance, 120), 600)
            } else if row.minY < viewport.minY {
                let distance = viewport.minY - row.minY + 12
                deltaY = min(max(distance, 120), 600)
            } else {
                return
            }
            categoryList.scroll(byDeltaX: 0, deltaY: deltaY)
        }
    }

    /// Seeded-library launches mutate the sidebar once after the first frame.
    /// Waiting for the row to become hittable keeps a later toolbar click from
    /// resolving against the pre-seed accessibility snapshot.
    @MainActor
    func waitForSeededLibraryToSettle(
        timeout: TimeInterval = 45,
        file: StaticString = #filePath,
        line: UInt = #line
    ) -> Bool {
        guard waitForSeedFixtureReady(timeout: timeout) else {
            XCTFail(
                "the seed fixture never signalled ready within \(timeout)s",
                file: file, line: line)
            return false
        }
        guard prepareForInteraction(timeout: timeout) else {
            XCTFail("Portavoz never reached the foreground", file: file, line: line)
            return false
        }

        // The disposable app legitimately owns keyboard focus while XCUITest
        // launches it. A keystroke from another local process can therefore
        // land in SwiftUI's first text field and filter every seeded row before
        // the test has interacted with the app. Recover from that observable
        // state instead of retrying a launch or asking the operator to stop
        // using the machine; ordinary search journeys type only after this
        // launch boundary.
        let meeting = descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH 'library-meeting-'"))
            .firstMatch
        let search = textFields["library-search-field"]
        let receiver = Self.portavozUITestHostBundleIdentifier
        if !meeting.isHittable,
           search.exists,
           let query = search.value as? String,
           !query.isEmpty {
            search.click()
            guard typeKeyIfOwned(
                XCUIKeyboardKey(rawValue: "a"), modifierFlags: .command,
                bundleIdentifier: receiver) == .admitted,
                typeKeyIfOwned(.delete, modifierFlags: [], bundleIdentifier: receiver) == .admitted,
                typeKeyIfOwned(.return, modifierFlags: [], bundleIdentifier: receiver) == .admitted
            else {
                XCTFail(
                    "Portavoz did not own keyboard input while clearing a stray search query; "
                        + "no further key was sent",
                    file: file, line: line)
                return false
            }
            windows["main-AppWindow-1"]
                .coordinate(withNormalizedOffset: CGVector(dx: 0.75, dy: 0.5))
                .click()
        }

        if search.exists {
            let handoff = handOffTextFieldEditing(
                identifier: "library-search-field", timeout: timeout)
            guard handoff.succeeded else {
                XCTFail(
                    "the Library search editor did not hand off: \(handoff.diagnosis)",
                    file: file, line: line)
                return false
            }
        }

        // A visible row can coexist with a live native search editor. Its
        // fast path may run only after the same editing handoff as recovery.
        if meeting.isHittable { return true }

        // A hosted runner's window is shorter than a local display, so a
        // fixture that lengthens the sidebar can leave the first meeting below
        // the fold. There it exists but is never hittable, and the wait below
        // would burn its whole timeout for a reason the failure never states.
        scrollSidebarRowIntoView(meeting)
        if meeting.waitForHittable(timeout: timeout) { return true }
        XCTFail(
            meeting.exists
                ? "a seeded meeting row exists but never became hittable within "
                    + "\(timeout)s. The sidebar is probably taller than this "
                    + "window: check whether a fixture added agenda, to-do, or "
                    + "meeting rows above it."
                : "no seeded meeting row ever appeared within \(timeout)s",
            file: file, line: line)
        return false
    }

    /// Brings a sidebar row into the viewport when it renders below the fold.
    /// Purely additive: when no enclosing scroll view is found, or the row is
    /// already reachable, this leaves the UI exactly as it was.
    @MainActor
    private func scrollSidebarRowIntoView(_ row: XCUIElement) {
        guard row.exists, !row.isHittable else { return }
        let window = windows["main-AppWindow-1"]
        guard window.exists else { return }
        let containers = window.scrollViews
        for index in 0..<containers.count {
            let container = containers.element(boundBy: index)
            guard container.exists else { continue }
            let viewport = container.frame
            let frame = row.frame
            guard !frame.isEmpty,
                  viewport.minX <= frame.midX,
                  frame.midX <= viewport.maxX
            else { continue }
            for _ in 0..<6 {
                if row.isHittable { return }
                let current = row.frame
                guard !current.isEmpty else { return }
                let distance = current.maxY > viewport.maxY
                    ? current.maxY - viewport.maxY + 24
                    : viewport.minY - current.minY + 24
                let direction: CGFloat = current.maxY > viewport.maxY ? -1 : 1
                container.scroll(
                    byDeltaX: 0,
                    deltaY: direction * min(max(distance, 120), 600))
            }
            return
        }
    }

    /// Waits only for the disposable seed transaction. Menu-bar UI tests mount
    /// the production resident content instead of Library, so they cannot use
    /// a meeting-row accessibility element as their readiness signal.
    @MainActor
    func waitForSeedFixtureReady(timeout: TimeInterval = 45) -> Bool {
        guard let readyPath = launchEnvironment["PORTAVOZ_UI_TEST_SEED_READY_PATH"] else {
            return false
        }
        guard waitForFile(atPath: readyPath, timeout: timeout) else { return false }
        try? FileManager.default.removeItem(atPath: readyPath)
        return true
    }

    @MainActor
    func waitForLiveTranscriptionAttachPreparing(timeout: TimeInterval = 20) -> Bool {
        waitForUITestSignal(
            environmentKey: "PORTAVOZ_UI_TEST_ATTACH_PREPARING_PATH",
            timeout: timeout)
    }

    @MainActor
    func continueLiveTranscriptionAttachFixture() -> Bool {
        markUITestSignal(environmentKey: "PORTAVOZ_UI_TEST_ATTACH_CONTINUE_PATH")
    }

    @MainActor
    func waitForLiveTranscriptFrontier(timeout: TimeInterval = 20) -> Bool {
        waitForUITestSignal(
            environmentKey: "PORTAVOZ_UI_TEST_LIVE_FRONTIER_PATH",
            timeout: timeout)
    }

    @MainActor
    func resumeLiveTranscriptFixture() -> Bool {
        markUITestSignal(environmentKey: "PORTAVOZ_UI_TEST_LIVE_RESUME_PATH")
    }

    @MainActor
    func waitForLiveTranscriptFixtureToFinish(timeout: TimeInterval = 20) -> Bool {
        waitForUITestSignal(
            environmentKey: "PORTAVOZ_UI_TEST_LIVE_COMPLETE_PATH",
            timeout: timeout)
    }

    private func markUITestSignal(environmentKey: String) -> Bool {
        guard let path = launchEnvironment[environmentKey] else { return false }
        return FileManager.default.createFile(atPath: path, contents: Data())
    }

    private func waitForUITestSignal(
        environmentKey: String,
        timeout: TimeInterval
    ) -> Bool {
        guard let path = launchEnvironment[environmentKey] else { return false }
        return waitForFile(atPath: path, timeout: timeout)
    }

    private func waitForFile(
        atPath path: String,
        timeout: TimeInterval
    ) -> Bool {
        waitForUITestCondition(timeout: timeout, pollInterval: 0.02) {
            FileManager.default.fileExists(atPath: path)
        }
    }
}

extension XCUIElement {
    /// Avoid XCTest's one-second first poll when the element is already in the
    /// accessibility tree. Asynchronous states retain the same bounded wait.
    @MainActor
    func waitForExistenceFast(timeout: TimeInterval) -> Bool {
        waitForUITestCondition(timeout: timeout) { self.exists }
    }

    @MainActor
    func waitForValueChange(
        from initialValue: String,
        timeout: TimeInterval
    ) -> Bool {
        let changed = {
            self.exists && String(describing: self.value) != initialValue
        }
        return waitForUITestCondition(timeout: timeout, changed)
    }

    /// A successful fresh target snapshot proves both resolution/presence and
    /// the selected trait atomically. An indeterminate target throws before
    /// any following field action instead of using stale input geometry.
    @MainActor
    func waitForResolvedSelection(timeout: TimeInterval) throws -> Bool {
        try waitForUITestCondition(timeout: timeout) { try self.snapshot().isSelected }
    }

    @MainActor
    func waitForSelection(timeout: TimeInterval) -> Bool {
        waitForUITestCondition(timeout: timeout) {
            self.exists && self.isSelected
        }
    }

    @MainActor
    func waitForDisappearance(timeout: TimeInterval) -> Bool {
        waitForUITestCondition(timeout: timeout) { !self.exists }
    }

    /// Prove that a control stays absent for a bounded observation window.
    /// Unlike an inverted XCTest predicate, this uses the same short,
    /// run-loop-driven probes as positive state waits.
    @MainActor
    func remainsAbsent(for duration: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(duration)
        while Date() < deadline {
            if exists { return false }
            let nextProbe = min(deadline, Date().addingTimeInterval(0.05))
            _ = RunLoop.current.run(mode: .default, before: nextProbe)
        }
        return !exists
    }

    @MainActor
    func waitForHittable(timeout: TimeInterval) -> Bool {
        waitForUITestCondition(timeout: timeout) { self.isHittable }
    }

    @MainActor
    func waitForEnabled(timeout: TimeInterval) -> Bool {
        waitForUITestCondition(timeout: timeout) {
            self.exists && self.isEnabled
        }
    }

    @MainActor
    func waitForValue(_ expectedValue: String, timeout: TimeInterval) -> Bool {
        waitForUITestCondition(timeout: timeout) {
            self.value as? String == expectedValue
        }
    }

    @MainActor
    func waitForValueOtherThan(_ value: String, timeout: TimeInterval) -> Bool {
        waitForUITestCondition(timeout: timeout) {
            self.exists && self.value as? String != value
        }
    }

    @MainActor
    func waitForLabelContaining(_ text: String, timeout: TimeInterval) -> Bool {
        waitForUITestCondition(timeout: timeout) {
            self.label.contains(text)
        }
    }

    @MainActor
    func waitForLabelNotContaining(_ text: String, timeout: TimeInterval) -> Bool {
        waitForUITestCondition(timeout: timeout) {
            self.exists && !self.label.contains(text)
        }
    }

    /// Observe the two alternative text attributes together. Absence remains
    /// an asynchronous false state, while a failed native resolution throws
    /// instead of authorizing a later input from an indeterminate observation.
    @MainActor
    func waitForLabelOrValue(_ text: String, timeout: TimeInterval) throws -> Bool {
        try waitForUITestCondition(timeout: timeout) {
            guard self.exists else { return false }
            let observation = try self.snapshot()
            return observation.label == text || observation.value as? String == text
        }
    }

    /// Localized and asynchronously populated SwiftUI content can expose a
    /// hittable accessibility element one frame before its final layout.
    /// Wait for the hit target itself to stop moving so `click()` cannot use a
    /// stale activation point and silently miss the intended control.
    @MainActor
    func waitForStableFrame(
        timeout: TimeInterval = 5,
        stableFor stableInterval: TimeInterval = 0.25
    ) -> Bool {
        var candidateFrame: CGRect?
        var stableSince: Date?
        let originalProbeInterval = stableInterval > 0 ? stableInterval : 0.05
        // Native attribute reads also spend stability time. Observe sooner,
        // but keep the original elapsed-duration acceptance floor below.
        let stableProbeInterval = min(originalProbeInterval, max(0.05, stableInterval / 2))
        return waitForUITestCondition(
            timeout: timeout,
            pollInterval: stableProbeInterval
        ) {
            // `isHittable` is already a safe absence/disabled/occlusion query.
            // Gate the frame read with it instead of paying a separate remote
            // `exists` query and then repeating hittability for the same edge.
            guard self.isHittable else {
                candidateFrame = nil
                stableSince = nil
                return false
            }
            let currentFrame = self.frame
            guard !currentFrame.isEmpty else {
                candidateFrame = nil
                stableSince = nil
                return false
            }
            if currentFrame != candidateFrame {
                // The preceding guard owns actionable candidate admission.
                // The next run-loop probe repeats that guard at the requested
                // stability boundary before reading the accepted frame.
                candidateFrame = currentFrame
                stableSince = Date()
                return stableInterval <= 0
            }
            guard let candidateStableSince = stableSince,
                  Date().timeIntervalSince(candidateStableSince) >= stableInterval
            else {
                return false
            }
            return true
        }
    }

    /// Reveals one control inside a bounded vertical viewport without fixed
    /// host-sized wheel gestures. Intermediate positions observe only a real
    /// frame change; the more expensive hittable/stable proof runs once the
    /// target is geometrically contained.
    @MainActor
    func revealVertically(
        in viewportElement: XCUIElement,
        maxScrolls: Int = 8,
        maximumStep: CGFloat = 48
    ) -> Bool {
        guard exists, viewportElement.exists, maximumStep > 0 else {
            return false
        }
        var viewportFrame = viewportElement.frame.insetBy(dx: 0, dy: 4)
        guard !viewportFrame.isEmpty else { return false }

        if viewportFrame.contains(frame),
           waitForStableContainedFrame(
               in: viewportElement,
               timeout: 1)
        {
            return true
        }

        for _ in 0..<maxScrolls {
            guard exists, viewportElement.exists else { return false }
            let controlFrame = frame
            let rawViewportFrame = viewportElement.frame
            viewportFrame = rawViewportFrame.insetBy(dx: 0, dy: 4)
            guard !controlFrame.isEmpty else { return false }
            guard !viewportFrame.isEmpty else { return false }

            let deltaY: CGFloat
            if controlFrame.maxY > viewportFrame.maxY {
                let distance = controlFrame.maxY - viewportFrame.maxY + 8
                deltaY = -min(max(distance, 12), maximumStep)
            } else if controlFrame.minY < viewportFrame.minY {
                let distance = viewportFrame.minY - controlFrame.minY + 8
                deltaY = min(max(distance, 12), maximumStep)
            } else {
                // Geometric containment can precede AppKit hit-test ownership
                // while a transformed transcript row is settling. Move the
                // target toward the viewport center instead of returning a
                // false terminal result; native XCUI click would otherwise do
                // this same automatic reveal after the assertion has failed.
                let inwardDelta = viewportFrame.midY - controlFrame.midY
                if abs(inwardDelta) >= 1 {
                    deltaY = min(max(inwardDelta, -maximumStep), maximumStep)
                } else {
                    deltaY = controlFrame.midY >= viewportFrame.midY ? -12 : 12
                }
            }

            viewportElement.scroll(byDeltaX: 0, deltaY: deltaY)
            let geometryChanged = waitForUITestCondition(
                timeout: 0.5,
                pollInterval: 0.02
            ) {
                let updatedFrame = self.frame
                let updatedViewportFrame = viewportElement.frame
                return (!updatedFrame.isEmpty && updatedFrame != controlFrame)
                    || (!updatedViewportFrame.isEmpty
                        && updatedViewportFrame != rawViewportFrame)
            }

            viewportFrame = viewportElement.frame.insetBy(dx: 0, dy: 4)
            if viewportFrame.contains(frame),
               waitForStableContainedFrame(
                   in: viewportElement,
                   timeout: 1)
            {
                return true
            }
            // One synthesized wheel event can be coalesced by AppKit while a
            // scroll view is settling. Treat only the total bounded attempt
            // budget as terminal evidence that the target cannot be revealed.
            if !geometryChanged { continue }
        }
        return false
    }

    /// Materializes an accessibility element that precedes a visible semantic
    /// anchor in a SwiftUI scroll view, then applies the ordinary containment
    /// proof. SwiftUI may omit a fully clipped row from AX even when its model
    /// state has already been admitted, so existence cannot be the first gate.
    @MainActor
    func revealVertically(
        in viewportElement: XCUIElement,
        above anchorElement: XCUIElement,
        maxScrolls: Int = 6,
        maximumStep: CGFloat = 48
    ) -> Bool {
        guard viewportElement.exists,
              anchorElement.exists,
              maximumStep > 0
        else {
            return false
        }
        if exists {
            return revealVertically(
                in: viewportElement,
                maxScrolls: maxScrolls,
                maximumStep: maximumStep)
        }

        for attempt in 0..<maxScrolls {
            let anchorFrame = anchorElement.exists
                ? anchorElement.frame
                : .null
            viewportElement.scroll(byDeltaX: 0, deltaY: maximumStep)
            let materializedOrMoved = waitForUITestCondition(
                timeout: 0.5,
                pollInterval: 0.02
            ) {
                if self.exists { return true }
                guard anchorElement.exists else { return false }
                let updatedAnchorFrame = anchorElement.frame
                return !anchorFrame.isEmpty
                    && !updatedAnchorFrame.isEmpty
                    && updatedAnchorFrame != anchorFrame
            }
            if exists {
                return revealVertically(
                    in: viewportElement,
                    maxScrolls: max(0, maxScrolls - attempt - 1),
                    maximumStep: maximumStep)
            }
            // An ignored wheel event is not terminal; the total attempt count
            // remains the bounded failure authority.
            if !materializedOrMoved { continue }
        }
        return false
    }

    @MainActor
    private func waitForStableContainedFrame(
        in viewportElement: XCUIElement,
        timeout: TimeInterval,
        stableFor stableInterval: TimeInterval = 0.1
    ) -> Bool {
        var candidateFrame: CGRect?
        var stableSince: Date?
        let stableProbeInterval = stableInterval > 0 ? stableInterval : 0.05
        return waitForUITestCondition(
            timeout: timeout,
            pollInterval: stableProbeInterval
        ) {
            let controlFrame = self.frame
            let viewportFrame = viewportElement.frame.insetBy(dx: 0, dy: 4)
            guard !controlFrame.isEmpty,
                  !viewportFrame.isEmpty,
                  viewportFrame.contains(controlFrame),
                  self.isHittable
            else {
                candidateFrame = nil
                stableSince = nil
                return false
            }
            if candidateFrame != controlFrame {
                candidateFrame = controlFrame
                stableSince = Date()
                return stableInterval <= 0
            }
            guard let stableSince else { return false }
            return Date().timeIntervalSince(stableSince) >= stableInterval
        }
    }
}

extension XCTestCase {
    @MainActor
    func attachScreenshot(of app: XCUIApplication, named name: String) {
        attachScreenshot(of: app, names: [name])
    }

    @MainActor
    func attachScreenshot(of app: XCUIApplication, names: [String]) {
        let window = app.windows.firstMatch
        let screenshot = window.screenshot()
        for name in names {
            let attachment = XCTAttachment(screenshot: screenshot)
            attachment.name = name
            attachment.lifetime = .keepAlways
            add(attachment)
        }
    }

    @MainActor
    func attachElementScreenshot(of element: XCUIElement, named name: String) {
        let attachment = XCTAttachment(screenshot: element.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
