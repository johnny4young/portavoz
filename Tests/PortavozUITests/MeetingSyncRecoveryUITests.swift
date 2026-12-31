import XCTest

final class MeetingSyncRecoveryUITests: PortavozUITestCase {
    @MainActor
    func testReceiptDisclosesClientEncryptedCopyByDefault() throws {
        let app = try XCUIApplication.portavoz(seedDemo: true)
        app.launchPortavoz()
        defer { finishUITestApplication(app) }

        try openSeededMeeting(in: app)
        let activity = app.openMeetingActivity()
        let syncDisclosure = activity.descendants(matching: .any)[
            "detail-privacy-receipt-sync"]
        XCTAssertTrue(
            syncDisclosure.waitForExistenceFast(timeout: 5),
            "the receipt must disclose the acknowledged private iCloud copy")
        let expected = UITestLocale.environmentLocale == "es"
            ? "El texto de esta reunión se cifró en tu Mac antes de guardarse en tu base de datos privada de iCloud."
            : "This meeting's text was encrypted on your Mac before it was stored in your private iCloud database."
        XCTAssertTrue(syncDisclosure.waitForValue(expected, timeout: 5))
        attachScreenshot(of: app, named: "pr-sync-receipt-encrypted")
    }

    @MainActor
    func testReceiptUsesNeutralCopyWhenEncryptionIsUnverified() throws {
        let app = try XCUIApplication.portavoz(
            seedDemo: true,
            seedSyncReceiptUnverified: true)
        app.launchPortavoz()
        defer { finishUITestApplication(app) }

        try openSeededMeeting(in: app)
        let activity = app.openMeetingActivity()
        let syncDisclosure = activity.descendants(matching: .any)[
            "detail-privacy-receipt-sync"]
        XCTAssertTrue(
            syncDisclosure.waitForExistenceFast(timeout: 5),
            "the receipt must disclose the acknowledged private iCloud copy")
        let expected = UITestLocale.environmentLocale == "es"
            ? "Guardado en tu base de datos privada de iCloud."
            : "Stored in your private iCloud database."
        XCTAssertTrue(syncDisclosure.waitForValue(expected, timeout: 5))
        let value = syncDisclosure.value as? String ?? ""
        XCTAssertFalse(value.contains("encrypted on your Mac"))
        attachScreenshot(of: app, named: "pr-sync-receipt-unverified")
    }

    @MainActor
    private func openSeededMeeting(in app: XCUIApplication) throws {
        XCTAssertTrue(
            app.waitForSeededLibraryToSettle(),
            "the complete seeded aggregate must settle before selecting it")
        let meeting = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH 'library-meeting-'"))
            .firstMatch
        _ = try XCTUnwrap(
            app.prepareForInteraction() ? app : nil,
            "Portavoz must own the foreground before selecting the seeded meeting")
        XCTAssertTrue(meeting.waitForHittable(timeout: 10))
        meeting.click()
        XCTAssertTrue(
            app.buttons["detail-privacy-receipt"].waitForExistenceFast(timeout: 10),
            "the meeting detail header must show the privacy receipt chip")
    }
}
