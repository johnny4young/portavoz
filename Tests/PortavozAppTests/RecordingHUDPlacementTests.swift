import AppKit
import XCTest

@testable import portavoz_app

final class RecordingHUDPlacementTests: XCTestCase {
    private let main = NSRect(x: 0, y: 0, width: 1_440, height: 875)
    private let external = NSRect(x: 1_440, y: 0, width: 1_920, height: 1_055)
    private let size = NSSize(width: 400, height: 88)

    func testFirstShowParksTopRightUnderTheMenuBar() {
        let frame = RecordingHUDPlacement.frame(anchor: nil, size: size, screens: [main], main: main)
        let margin = RecordingHUDPlacement.margin
        XCTAssertEqual(frame.origin, NSPoint(x: main.maxX - size.width - margin, y: main.maxY - size.height - margin))
    }

    func testAPanelDroppedInTheUpperHalfReopensAtTheSameTopEdgeAfterGrowingDown() {
        // Dropped at y 432–520 (midY above the 437.5 middle), then grown down to 340 pt.
        let anchor = RecordingHUDAnchor(dropped: NSRect(x: 300, y: 432, width: 400, height: 88), in: main)
        let grown = RecordingHUDPlacement.frame(
            anchor: anchor, size: NSSize(width: 400, height: 340), screens: [main], main: main)
        XCTAssertEqual(grown.maxY, 520, "growth keeps the top edge")

        let reopened = RecordingHUDPlacement.frame(anchor: anchor, size: size, screens: [main], main: main)
        XCTAssertEqual(reopened, NSRect(x: 300, y: 432, width: 400, height: 88))
    }

    func testAPanelDroppedInTheLowerHalfKeepsItsBottomEdge() {
        let anchor = RecordingHUDAnchor(dropped: NSRect(x: 120, y: 40, width: 400, height: 88), in: main)
        XCTAssertEqual(anchor.edge, .bottom)
        let grown = RecordingHUDPlacement.frame(
            anchor: anchor, size: NSSize(width: 400, height: 260), screens: [main], main: main)
        XCTAssertEqual(grown.minY, 40)
        XCTAssertEqual(RecordingHUDPlacement.frame(anchor: anchor, size: size, screens: [main], main: main).minY, 40)
    }

    func testRestoreFollowsTheScreenItWasLeftOn() {
        let anchor = RecordingHUDAnchor(dropped: NSRect(x: 2_000, y: 600, width: 400, height: 88), in: external)
        let frame = RecordingHUDPlacement.frame(anchor: anchor, size: size, screens: [main, external], main: main)
        XCTAssertEqual(frame.origin, NSPoint(x: 2_000, y: 600))
    }

    func testADisconnectedDisplayClampsTheShownFrameButTheAnchorBringsItBack() {
        let anchor = RecordingHUDAnchor(dropped: NSRect(x: 2_000, y: 600, width: 400, height: 88), in: external)

        let unplugged = RecordingHUDPlacement.frame(anchor: anchor, size: size, screens: [main], main: main)
        XCTAssertTrue(main.contains(unplugged), "\(unplugged)")

        let pluggedBack = RecordingHUDPlacement.frame(
            anchor: anchor, size: size, screens: [main, external], main: main)
        XCTAssertEqual(pluggedBack.origin, NSPoint(x: 2_000, y: 600), "the clamp never replaced the anchor")
    }

    func testAPartlyOffScreenFrameIsPulledBackInside() {
        let straddling = NSRect(x: 1_300, y: 820, width: 400, height: 88)
        let clamped = RecordingHUDPlacement.clamped(straddling, into: main)
        XCTAssertTrue(main.contains(clamped), "\(clamped)")
        XCTAssertEqual(clamped.maxX, main.maxX)
        XCTAssertEqual(clamped.maxY, main.maxY)
    }

    func testScreenChoiceUsesTheLargestOverlap() {
        let mostlyExternal = NSRect(x: 1_300, y: 400, width: 400, height: 88)
        XCTAssertEqual(RecordingHUDPlacement.screen(for: mostlyExternal, among: [main, external]), external)
        XCTAssertNil(RecordingHUDPlacement.screen(for: NSRect(x: -900, y: 0, width: 400, height: 88), among: [main]))
    }

    @MainActor
    func testUITestLaunchesNeverWriteTheUsersDefaults() async throws {
        let suite = "RecordingHUDPlacementTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let anchor = RecordingHUDAnchor(x: 10, edge: .bottom, y: 20)

        RecordingHUDFrameMemory(arguments: ["-use-temp-store"], defaults: defaults).anchor = anchor
        XCTAssertNil(defaults.object(forKey: RecordingHUDPlacement.defaultsKey))
        XCTAssertEqual(RecordingHUDFrameMemory(arguments: ["-use-temp-store"], defaults: defaults).anchor, anchor)

        RecordingHUDFrameMemory(arguments: [], defaults: defaults).anchor = anchor
        XCTAssertEqual(RecordingHUDFrameMemory(arguments: [], defaults: defaults).anchor, anchor)
    }
}
