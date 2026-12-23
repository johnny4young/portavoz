import XCTest

/// Today: the default destination for someone who lives in calls. The next
/// meeting, open work, recent meetings, and one-click questions must all be
/// reachable from one screen without scrolling or typing.
final class HomeUITests: PortavozUITestCase {
    @MainActor
    func testTodayShowsEverythingAboveTheFoldAndActsWithoutTyping() throws {
        let app = try XCUIApplication.portavoz(
            seedDemo: true,
            seedBrief: true,
            simulateLiveTranscriptBrowsing: true)
        app.launchPortavoz()
        defer { finishUITestApplication(app) }

        XCTAssertTrue(app.waitForSeededLibraryToSettle())
        let title = app.staticTexts["home-title"]
        XCTAssertTrue(title.waitForExistenceFast(timeout: 10))
        if let locale = UITestLocale.environmentLocale {
            XCTAssertEqual(renderedText(of: title), locale == "es" ? "Hoy" : "Today")
        }
        XCTAssertTrue(app.buttons["library-home-button"].isSelected)

        // The day and Ask sit in the title-bar row, level with each other.
        let window = app.windows.firstMatch.frame
        let askField = app.control(withIdentifier: "home-ask-field")
        XCTAssertTrue(askField.waitForExistenceFast(timeout: 5), "Ask is one field on Today")
        XCTAssertLessThan(title.frame.maxY, window.minY + 52, "Today lives in the title bar")
        XCTAssertEqual(title.frame.midY, askField.frame.midY, accuracy: 6, "Ask shares the title row")

        let (todo, recent, record) = assertTodayFitsAboveTheFold(app)
        XCTAssertTrue(app.staticTexts["Presupuesto rollout"].exists)
        XCTAssertTrue(todo.label.contains("Prepare the rollout"), todo.label)
        let radarLink = app.buttons["home-radar-link"]
        XCTAssertTrue(radarLink.exists, "the review queue links to Radar from the to-dos")
        XCTAssertTrue(radarLink.label.contains("Radar"), radarLink.label)
        attachScreenshot(of: app, named: "home-today")
        attachScreenshot(of: app, named: "pr-home-countdown-hero")

        // The field's glyph offers questions; one reaches Ask already submitted.
        let suggestions = app.descendants(matching: .any)["home-ask-suggestions"]
        XCTAssertTrue(suggestions.waitForStableFrame(timeout: 5))
        suggestions.click()
        let chip = app.menuItems["home-ask-chip-0"]
        XCTAssertTrue(chip.waitForExistenceFast(timeout: 5))
        attachScreenshot(of: app, named: "pr-home-ask-suggestions")
        chip.click()
        XCTAssertTrue(app.control(withIdentifier: "ask-question-field").waitForExistenceFast(timeout: 10))
        XCTAssertTrue(
            waitForUITestCondition(timeout: 15) {
                app.control(withIdentifier: "ask-pending-question").exists
                    || app.descendants(matching: .any)
                        .matching(NSPredicate(format: "identifier BEGINSWITH 'ask-answer-'"))
                        .firstMatch.exists
            },
            "the chip must submit its question, not only prefill it")
        XCTAssertTrue(app.buttons["library-ask-button"].isSelected)

        // Back on Today, the agenda offers a brief.
        let today = app.buttons["library-home-button"]
        XCTAssertTrue(today.waitForStableFrame(timeout: 5))
        today.click()
        let brief = app.buttons["home-upcoming-brief-ui-test-upcoming-rollout"]
        XCTAssertTrue(brief.waitForStableFrame(timeout: 10))
        brief.click()
        XCTAssertTrue(app.control(withIdentifier: "brief-title").waitForExistenceFast(timeout: 10))
        XCTAssertTrue(app.staticTexts["Presupuesto rollout"].exists)
        let close = app.buttons["brief-close-button"]
        XCTAssertTrue(close.waitForStableFrame(timeout: 5))
        close.click()

        XCTAssertTrue(app.buttons["home-todo-filter-team"].isSelected, "Today keeps the Team filter after a visit")
        // Checking a to-do is the same durable action as in Radar: the open
        // row leaves Today once the Library observation confirms it.
        let toggle = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH 'home-todo-toggle-'"))
            .firstMatch
        // Opening the brief records its source, so the card now has lines; in a
        // narrow window it stacks under the hero and open work scrolls into view.
        let scroll = app.scrollViews["home-scroll"]
        XCTAssertTrue(toggle.revealVertically(in: scroll))
        XCTAssertTrue(toggle.waitForStableFrame(timeout: 5))
        toggle.click()
        XCTAssertTrue(
            waitForUITestCondition(timeout: 10) { !todo.exists },
            "a completed to-do must leave the open list")

        // A recent meeting opens its detail; Today remains one click away.
        XCTAssertTrue(recent.revealVertically(in: scroll))
        XCTAssertTrue(recent.waitForStableFrame(timeout: 5))
        recent.click()
        XCTAssertTrue(app.staticTexts["Test meeting"].waitForExistenceFast(timeout: 10))
        XCTAssertTrue(app.control(withIdentifier: "player-options").waitForExistenceFast(timeout: 10))
        let home = app.buttons["library-home-button"]
        XCTAssertTrue(home.waitForStableFrame(timeout: 5))
        home.click()
        XCTAssertTrue(title.waitForExistenceFast(timeout: 10))

        // The hero also offers a linked recording, which ends the journey.
        XCTAssertTrue(record.waitForStableFrame(timeout: 10))
        record.click()
        // The event-linked recording starts like the brief's own Record action;
        // the real title is assigned when the meeting is saved at Stop.
        XCTAssertTrue(app.control(withIdentifier: "recording-live-transcript").waitForExistenceFast(timeout: 10))
        XCTAssertTrue(app.buttons["library-return-to-recording"].waitForExistenceFast(timeout: 5))
    }

    /// Every Today surface is visible inside the window without scrolling.
    @MainActor
    @discardableResult
    private func assertTodayFitsAboveTheFold(
        _ app: XCUIApplication
    ) -> (todo: XCUIElement, recent: XCUIElement, record: XCUIElement) {
        let window = app.windows.firstMatch.frame
        let askField = app.control(withIdentifier: "home-ask-field")
        let upcoming = app.control(withIdentifier: "home-upcoming-ui-test-upcoming-rollout")
        XCTAssertTrue(upcoming.waitForExistenceFast(timeout: 10))
        let mineFilter = app.buttons["home-todo-filter-mine"]
        let teamFilter = app.buttons["home-todo-filter-team"]
        XCTAssertTrue(teamFilter.waitForExistenceFast(timeout: 10))
        XCTAssertTrue(mineFilter.isSelected, "Mine is the default Yours to do filter")
        XCTAssertTrue(window.contains(teamFilter.frame), "the Team filter sits above the fold")
        teamFilter.click()
        let todo = app.descendants(matching: .any)
            .matching(NSPredicate(
                format: "identifier BEGINSWITH 'home-todo-' AND NOT identifier BEGINSWITH 'home-todo-toggle-' AND NOT identifier BEGINSWITH 'home-todo-filter-'"))
            .firstMatch
        XCTAssertTrue(todo.waitForExistenceFast(timeout: 10))
        let recent = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH 'home-recent-'"))
            .firstMatch
        XCTAssertTrue(recent.waitForExistenceFast(timeout: 10))
        let countdown = app.descendants(matching: .any)["home-upcoming-countdown"]
        XCTAssertTrue(countdown.waitForExistenceFast(timeout: 5), "the next meeting counts down")
        let record = app.buttons["home-upcoming-record-ui-test-upcoming-rollout"]
        for element in [upcoming, countdown, record, todo, recent, askField] {
            XCTAssertTrue(element.exists, "\(element) must render")
            XCTAssertTrue(window.contains(element.frame), "\(element) must sit above the fold")
        }
        // An empty brief card is never rendered, keeping the hero clean.
        let emptyBrief = app.descendants(matching: .any)["home-brief-empty"]
        XCTAssertFalse(emptyBrief.exists, "an empty brief placeholder must stay hidden")
        return (todo, recent, record)
    }

    @MainActor
    func testTodayKeepsEverythingAboveTheFoldAtTheMinimumWindow() throws {
        let app = try XCUIApplication.portavoz(seedDemo: true, seedBrief: true)
        app.launchArguments += ["-seed-narrow-window", "-AppleInterfaceStyle", "Light"]
        app.launchPortavoz()
        defer { finishUITestApplication(app) }

        XCTAssertTrue(app.waitForSeededLibraryToSettle())
        assertTodayFitsAboveTheFold(app)
        attachScreenshot(of: app, named: "pr-home-minimum-window")
    }

    @MainActor
    func testBriefCardShowsWhatEachPersonSaidLastTime() throws {
        let app = try XCUIApplication.portavoz(seedDemo: true, seedBrief: true)
        app.launchArguments += ["-seed-brief-previous", "-seed-wide-window", "-AppleInterfaceStyle", "Light"]
        app.launchPortavoz()
        defer { finishUITestApplication(app) }

        XCTAssertTrue(app.waitForSeededLibraryToSettle())
        let card = app.descendants(matching: .any)["home-brief"]
        XCTAssertTrue(card.waitForExistenceFast(timeout: 15), "the hero's previous occurrence fills the brief")
        let rows = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH 'home-brief-person-'"))
        XCTAssertTrue(
            waitForUITestCondition(timeout: 10) { rows.count == 2 }, "one row per person heard last time")
        let countdown = app.descendants(matching: .any)["home-upcoming-countdown"]
        XCTAssertTrue(countdown.waitForExistenceFast(timeout: 5))
        // A 1024 pt window with the sidebar showing steps the countdown down to keep the brief beside it.
        XCTAssertTrue(card.waitForStableFrame(timeout: 5))
        XCTAssertGreaterThan(card.frame.minX, countdown.frame.maxX, "the brief sits beside the countdown")
        XCTAssertLessThan(card.frame.minY, countdown.frame.maxY, "level with the countdown, not under it")
        attachScreenshot(of: app, named: "pr-home-brief-card")

        // A row opens the previous meeting at the moment the line was said.
        let ana = rows.matching(NSPredicate(format: "label CONTAINS 'no confirmed owner'")).firstMatch
        XCTAssertTrue(ana.waitForStableFrame(timeout: 5))
        ana.click()
        XCTAssertTrue(
            app.staticTexts.matching(NSPredicate(format: "value CONTAINS 'no confirmed owner' OR label CONTAINS 'no confirmed owner'"))
                .firstMatch.waitForExistenceFast(timeout: 10),
            "the source meeting's transcript opens")
        XCTAssertFalse(card.exists)

        // Back on Today, the card opens the full brief.
        let today = app.buttons["library-home-button"]
        XCTAssertTrue(today.waitForStableFrame(timeout: 5))
        today.click()
        let open = app.buttons["home-brief-open"]
        XCTAssertTrue(open.waitForStableFrame(timeout: 10))
        open.click()
        XCTAssertTrue(app.control(withIdentifier: "brief-title").waitForExistenceFast(timeout: 10))
        let close = app.buttons["brief-close-button"]
        XCTAssertTrue(close.waitForStableFrame(timeout: 5))
        close.click()
    }

    @MainActor
    func testWhoSpokeTodayLeadsTheDayAxisAndOpensItsMeetings() throws {
        let app = try XCUIApplication.portavoz(seedDemo: true, seedBrief: true)
        app.launchArguments += ["-seed-today-voices", "-seed-just-ended", "-seed-wide-window", "-AppleInterfaceStyle", "Light"]
        app.launchPortavoz()
        defer { finishUITestApplication(app) }

        XCTAssertTrue(app.waitForSeededLibraryToSettle())
        let section = app.descendants(matching: .any)["home-who-spoke"]
        XCTAssertTrue(section.waitForExistenceFast(timeout: 15), "today's meetings fill the section")
        let summary = app.staticTexts["home-who-spoke-summary"]
        XCTAssertTrue(summary.waitForExistenceFast(timeout: 5))
        XCTAssertTrue(
            waitForUITestCondition(timeout: 10) {
                let text = renderedText(of: summary)
                return text.hasPrefix("3 meetings recorded · ") && text.hasSuffix(" · 1 to go")
            },
            "recorded meetings, their length and what is still ahead")
        let you = app.descendants(matching: .any)["home-talker-me"]
        let marta = app.descendants(matching: .any)["home-talker-name-marta"]
        XCTAssertTrue(you.waitForExistenceFast(timeout: 5), "you lead the talkers")
        XCTAssertTrue(marta.exists)
        XCTAssertTrue(marta.label.contains("2 meetings"), marta.label)
        let unnamed = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH 'home-talker-speaker-'"))
        XCTAssertEqual(unnamed.count, 1, "a voice nobody named keeps its own column")
        XCTAssertTrue(unnamed.firstMatch.label.contains("not named yet"))
        XCTAssertLessThanOrEqual(you.frame.minX, marta.frame.minX)

        let axis = app.descendants(matching: .any)["home-day-axis"]
        let meetings = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH 'home-day-meeting-'"))
        let upcoming = app.descendants(matching: .any)["home-day-upcoming-ui-test-upcoming-rollout"]
        let now = app.descendants(matching: .any)["home-day-now"]
        XCTAssertTrue(axis.waitForExistenceFast(timeout: 5))
        XCTAssertEqual(meetings.count, 3, "each recorded meeting sits on the axis")
        XCTAssertTrue(upcoming.exists, "the next meeting waits on the axis")
        XCTAssertTrue(now.exists)
        XCTAssertGreaterThan(upcoming.frame.minX, now.frame.minX, "what is ahead sits after the now line")
        XCTAssertGreaterThan(axis.frame.minY, marta.frame.maxY, "talk time leads, the axis follows")

        // A 1024 pt screen only has room for the wide layout without the sidebar.
        app.setSidebar(visible: false)
        let scroll = app.scrollViews["home-scroll"]
        XCTAssertTrue(axis.revealVertically(in: scroll))
        XCTAssertTrue(axis.waitForStableFrame(timeout: 5))
        attachScreenshot(of: app, named: "pr-home-who-spoke-today")

        // A meeting that ended two minutes ago keeps its title, set before the now pill.
        let justEnded = meetings.matching(NSPredicate(format: "label BEGINSWITH 'Roadmap check-in'")).firstMatch
        XCTAssertTrue(justEnded.waitForStableFrame(timeout: 5))
        XCTAssertLessThan(
            justEnded.frame.minX, now.frame.minX - 40,
            "the button reaches back to a title before the pill, not just the strip under it")

        // Its title opens the meeting.
        justEnded.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.25)).click()
        XCTAssertTrue(
            app.staticTexts.matching(NSPredicate(format: "value CONTAINS 'Turn 1 of Roadmap check-in' OR label CONTAINS 'Turn 1 of Roadmap check-in'"))
                .firstMatch.waitForExistenceFast(timeout: 10),
            "the axis opens that meeting")
        XCTAssertFalse(section.exists)
        app.setSidebar(visible: true)
    }

    @MainActor
    func testWorkRowsSayWhoSaidItAndWhereListeningStopped() throws {
        let app = try XCUIApplication.portavoz(seedDemo: true, seedBrief: true)
        app.launchArguments += ["-seed-pick-up", "-seed-wide-window", "-AppleInterfaceStyle", "Light"]
        app.launchPortavoz()
        defer { finishUITestApplication(app) }

        XCTAssertTrue(app.waitForSeededLibraryToSettle())
        showTeamToDos(in: app)
        let todo = app.descendants(matching: .any)
            .matching(NSPredicate(
                format: "identifier BEGINSWITH 'home-todo-' AND NOT identifier BEGINSWITH 'home-todo-toggle-' AND NOT identifier BEGINSWITH 'home-todo-filter-'"))
            .firstMatch
        XCTAssertTrue(todo.waitForExistenceFast(timeout: 10))
        XCTAssertTrue(
            waitForUITestCondition(timeout: 10) { todo.label.contains("Ana said it") },
            "the to-do names who said it: \(todo.label)")
        // The meeting is from another day, so its date sits between the title and the moment.
        XCTAssertNotNil(
            todo.label.range(of: #"Test meeting · [^·]*\d+[^·]* · 00:03"#, options: .regularExpression), todo.label)
        let recent = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH 'home-recent-'"))
            .firstMatch
        XCTAssertTrue(recent.waitForExistenceFast(timeout: 10))
        XCTAssertTrue(
            waitForUITestCondition(timeout: 10) { recent.label.contains("stopped at 03:20") },
            "the row shows where listening stopped: \(recent.label)")
        XCTAssertTrue(recent.label.contains("1 open"), recent.label)
        XCTAssertFalse(
            app.descendants(matching: .any)
                .matching(NSPredicate(format: "identifier BEGINSWITH 'library-upcoming-'")).firstMatch.exists,
            "the sidebar lists past meetings only")

        // A 1024 pt screen only has room for the wide layout without the sidebar.
        app.setSidebar(visible: false)
        let scroll = app.scrollViews["home-scroll"]
        XCTAssertTrue(recent.revealVertically(in: scroll))
        XCTAssertTrue(recent.waitForStableFrame(timeout: 5))
        XCTAssertTrue(app.buttons["home-todo-filter-team"].isSelected, "a wider page keeps the Team filter")
        attachScreenshot(of: app, named: "pr-home-pick-up-and-todos")
        app.setSidebar(visible: true)

        recent.click()
        XCTAssertTrue(app.control(withIdentifier: "player-current-time").waitForExistenceFast(timeout: 15))
    }

    @MainActor
    func testEveryTodaySurfaceDrawsTheSamePeople() throws {
        for dark in [false, true] {
            let app = try XCUIApplication.portavoz(seedDemo: true, seedBrief: true)
            app.launchArguments += ["-seed-brief-previous", "-seed-pick-up", "-seed-today-voices", "-seed-wide-window"]
            app.launchArguments += XCUIApplication.appearanceArguments(dark: dark)
            app.launchPortavoz()

            XCTAssertTrue(app.waitForSeededLibraryToSettle())
            let rows = app.descendants(matching: .any)
                .matching(NSPredicate(format: "identifier BEGINSWITH 'home-brief-person-'"))
            XCTAssertTrue(waitForUITestCondition(timeout: 15) { rows.count == 2 }, "the brief lists who spoke")
            showTeamToDos(in: app)
            let todo = app.descendants(matching: .any)
                .matching(NSPredicate(
                    format: "identifier BEGINSWITH 'home-todo-' AND NOT identifier BEGINSWITH 'home-todo-toggle-' AND NOT identifier BEGINSWITH 'home-todo-filter-'"))
                .firstMatch
            XCTAssertTrue(waitForUITestCondition(timeout: 10) { todo.label.contains("said it") }, todo.label)
            let recent = app.descendants(matching: .any)
                .matching(NSPredicate(format: "identifier BEGINSWITH 'home-recent-'"))
                .firstMatch
            XCTAssertTrue(waitForUITestCondition(timeout: 10) { recent.label.contains("stopped at") }, recent.label)
            // A 1024 pt screen only has room for the wide layout without the sidebar.
            app.setSidebar(visible: false)
            XCTAssertTrue(recent.waitForStableFrame(timeout: 5))
            attachScreenshot(of: app, named: dark ? "pr-home-page-voices-dark" : "pr-home-page-voices")
            finishUITestApplication(app)
        }
    }

    @MainActor
    func testPendingAutomationsOpenTheirSettings() throws {
        let app = try XCUIApplication.portavoz(seedDemo: true, seedBrief: true)
        app.launchArguments += ["-seed-duplicate-skill-proposals", "-seed-wide-window", "-AppleInterfaceStyle", "Light"]
        app.launchPortavoz()
        defer { finishUITestApplication(app) }

        XCTAssertTrue(app.waitForSeededLibraryToSettle())
        // Returning to Today re-reads the count after the fixture has seeded.
        let ask = app.buttons["library-ask-button"]
        XCTAssertTrue(ask.waitForStableFrame(timeout: 5))
        ask.click()
        let today = app.buttons["library-home-button"]
        XCTAssertTrue(today.waitForStableFrame(timeout: 5))
        today.click()

        let pill = app.buttons["home-automations"]
        XCTAssertTrue(pill.waitForStableFrame(timeout: 10), "pending suggestions show in Today's header")
        let title = app.staticTexts["home-title"]
        XCTAssertEqual(pill.frame.midY, title.frame.midY, accuracy: 6, "the pill shares the title-bar row")
        let countdown = app.descendants(matching: .any)["home-upcoming-countdown"]
        XCTAssertTrue(countdown.waitForExistenceFast(timeout: 5))
        XCTAssertLessThan(
            countdown.frame.maxY, app.buttons["home-upcoming-record-ui-test-upcoming-rollout"].frame.minY,
            "the countdown leads the hero, the actions close it")
        // Without an earlier occurrence the empty brief placeholder stays hidden even when wide.
        app.setSidebar(visible: false)
        let empty = app.descendants(matching: .any)["home-brief-empty"]
        XCTAssertFalse(empty.exists, "a first meeting must not show an empty brief placeholder")
        attachScreenshot(of: app, named: "pr-home-wide-header")
        pill.click()
        XCTAssertTrue(
            app.control(withIdentifier: "settings-skills-pause-all").waitForExistenceFast(timeout: 10),
            "the pill opens Settings on Automations")
    }

    @MainActor
    func testNarrowToolbarFoldsAskIntoItsGlyph() throws {
        let app = try XCUIApplication.portavoz(seedDemo: true, seedBrief: true)
        app.launchArguments += ["-seed-duplicate-skill-proposals", "-seed-narrow-window", "-AppleInterfaceStyle", "Light"]
        app.launchPortavoz()
        defer { finishUITestApplication(app) }

        XCTAssertTrue(app.waitForSeededLibraryToSettle())
        // Returning to Today re-reads the count after the fixture has seeded.
        let askRoute = app.buttons["library-ask-button"]
        XCTAssertTrue(askRoute.waitForStableFrame(timeout: 5))
        askRoute.click()
        let today = app.buttons["library-home-button"]
        XCTAssertTrue(today.waitForStableFrame(timeout: 5))
        today.click()

        // The day and the pill keep their full width; Ask folds into its glyph.
        let window = app.windows.firstMatch.frame
        let pill = app.buttons["home-automations"]
        XCTAssertTrue(pill.waitForStableFrame(timeout: 10))
        let open = app.buttons["home-ask-open"]
        XCTAssertTrue(open.waitForExistenceFast(timeout: 5), "a narrow toolbar keeps Ask as its glyph")
        XCTAssertFalse(app.control(withIdentifier: "home-ask-field").exists, "the field is never squeezed")
        let title = app.staticTexts["home-title"]
        for element in [title, open, pill] {
            XCTAssertTrue(window.contains(element.frame), "\(element) stays inside the window")
            XCTAssertEqual(element.frame.midY, title.frame.midY, accuracy: 6, "\(element) shares the title row")
        }
        XCTAssertLessThan(title.frame.maxX, open.frame.minX)
        XCTAssertLessThan(open.frame.maxX, pill.frame.minX)
        attachScreenshot(of: app, named: "pr-home-narrow-toolbar")

        // The glyph opens the whole field, which asks as the wide one does.
        open.click()
        let field = app.control(withIdentifier: "home-ask-field")
        XCTAssertTrue(field.waitForExistenceFast(timeout: 5))
        XCTAssertTrue(app.descendants(matching: .any)["home-ask-suggestions"].exists)
        attachScreenshot(of: app, named: "pr-home-narrow-ask")
        field.click()
        typeText("What is still", in: app)
        // Closing the popover keeps the draft for the next time it opens.
        typeKey(.escape, modifierFlags: [], in: app)
        XCTAssertTrue(waitForUITestCondition(timeout: 5) { !field.exists })
        open.click()
        XCTAssertTrue(field.waitForExistenceFast(timeout: 5))
        XCTAssertEqual(field.value as? String, "What is still", "the draft survives the popover closing")
        field.click()
        typeKey(.rightArrow, modifierFlags: .command, in: app)
        typeText(" open?\n", in: app)
        XCTAssertTrue(app.control(withIdentifier: "ask-question-field").waitForExistenceFast(timeout: 10))
        XCTAssertTrue(app.buttons["library-ask-button"].isSelected)
    }

    @MainActor
    func testUnnamedSpeakerInTodayCanBeRenamedInline() throws {
        let app = try XCUIApplication.portavoz(seedDemo: true, seedBrief: true)
        app.launchArguments += [
            "-seed-unnamed-todo", "-seed-speaker-name-suggestion", "-seed-wide-window", "-AppleInterfaceStyle", "Light",
        ]
        // The owner, a duplicate and a name already taken in the meeting must drop out.
        app.launchEnvironment["PORTAVOZ_UI_TEST_DEFAULTS"] = #"{"companionUserName":"Morgan Lee"}"#
        app.launchPortavoz()
        defer { finishUITestApplication(app) }

        XCTAssertTrue(app.waitForSeededLibraryToSettle())
        // The unnamed voice is the proposed owner, so the to-do is someone else's.
        showTeamToDos(in: app)
        let todo = app.descendants(matching: .any)
            .matching(NSPredicate(
                format: "identifier BEGINSWITH 'home-todo-' AND NOT identifier BEGINSWITH 'home-todo-toggle-' AND NOT identifier BEGINSWITH 'home-todo-filter-'"))
            .firstMatch
        XCTAssertTrue(todo.waitForExistenceFast(timeout: 10))
        XCTAssertTrue(
            waitForUITestCondition(timeout: 10) { todo.label.contains("S1 said it") },
            "expected unnamed speaker label before rename: \(todo.label)")

        let renameButton = app.buttons
            .matching(NSPredicate(format: "identifier BEGINSWITH 'home-speaker-rename-'"))
            .firstMatch
        XCTAssertTrue(renameButton.waitForExistenceFast(timeout: 10))
        renameButton.click()

        let suggestion = app.buttons["home-speaker-rename-suggestion"]
        XCTAssertTrue(suggestion.waitForExistenceFast(timeout: 5), "the suggestion found after capture comes first")
        XCTAssertTrue(suggestion.label.contains("Nadia"), suggestion.label)
        let first = app.buttons["home-speaker-rename-candidate-0"]
        XCTAssertTrue(first.waitForExistenceFast(timeout: 5))
        let leadsTheRow = abs(suggestion.frame.minY - first.frame.minY) < 1
            && suggestion.frame.minX < first.frame.minX
        XCTAssertTrue(
            suggestion.frame.minY < first.frame.minY || leadsTheRow,
            "one tap away, ahead of the candidates")
        XCTAssertEqual(first.label, "Elena", "calendar names lead the candidates")
        XCTAssertEqual(app.buttons["home-speaker-rename-candidate-1"].label, "Bruno", "then remembered voices")
        XCTAssertFalse(
            app.buttons["home-speaker-rename-candidate-2"].exists,
            "the owner, a case-folded duplicate and a taken name are never offered")
        attachScreenshot(of: app, named: "pr-home-inline-speaker-rename")

        // Free text is validated like the candidates: a name in use is refused in place.
        let field = app.control(withIdentifier: "home-speaker-rename-field")
        let save = app.buttons["home-speaker-rename-save"]
        XCTAssertTrue(field.waitForExistenceFast(timeout: 5))
        field.click()
        typeText("Carlos", in: app)
        XCTAssertTrue(save.waitForHittable(timeout: 5))
        save.click()
        let refusal = app.control(withIdentifier: "home-speaker-rename-error")
        XCTAssertTrue(refusal.waitForExistenceFast(timeout: 5), "a taken name must be refused inside the popover")
        XCTAssertTrue(renderedText(of: refusal).contains("Carlos"), renderedText(of: refusal))
        attachScreenshot(of: app, named: "pr-home-inline-speaker-rename-refused")

        field.click()
        typeKey("a", modifierFlags: .command, in: app)
        typeText("Paula", in: app)
        save.click()
        XCTAssertTrue(
            waitForUITestCondition(timeout: 10) { todo.label.contains("Paula said it") },
            "renaming inline must update Today immediately: \(todo.label)")
        XCTAssertFalse(renameButton.exists, "rename pill disappears once speaker is named")

        // The summary that named S1 now names Paula.
        todo.click()
        XCTAssertTrue(app.revealMeetingDetailSection(.summary))
        let standfirst = app.control(withIdentifier: "detail-standfirst")
        XCTAssertTrue(standfirst.waitForExistenceFast(timeout: 10))
        XCTAssertTrue(
            waitForUITestCondition(timeout: 10) { renderedText(of: standfirst).contains("Paula") },
            "the rename must reach the summary: \(renderedText(of: standfirst))")
    }

    @MainActor
    private func showTeamToDos(in app: XCUIApplication) {
        let team = app.buttons["home-todo-filter-team"]
        XCTAssertTrue(team.waitForExistenceFast(timeout: 10), "the seed holds to-dos for other people")
        team.click()
    }
}
