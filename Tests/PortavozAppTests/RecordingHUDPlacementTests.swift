import AppKit
import XCTest

@testable import portavoz_app

final class RecordingHUDPlacementTests: XCTestCase {
    private let main = NSRect(x: 0, y: 0, width: 1_440, height: 875)
    private let external = NSRect(x: 1_440, y: 0, width: 1_920, height: 1_055)
    private let size = NSSize(width: 400, height: 88)

    func testFirstShowParksTopRightUnderTheMenuBar() {
        let origin = RecordingHUDPlacement.restoredOrigin(saved: nil, size: size, screens: [main], main: main)
        let margin = RecordingHUDPlacement.margin
        XCTAssertEqual(origin, NSPoint(x: main.maxX - size.width - margin, y: main.maxY - size.height - margin))
    }

    func testRestoreKeepsTheEdgeThePanelGrowsFrom() {
        // Upper half, grown downward to 200 pt: the top edge is what the user placed.
        let upper = NSRect(x: 300, y: 500, width: 400, height: 200)
        let top = RecordingHUDPlacement.restoredOrigin(saved: upper, size: size, screens: [main], main: main)
        XCTAssertEqual(top.y + size.height, upper.maxY)
        XCTAssertEqual(top.x, upper.minX)

        // Lower half, grown upward: the bottom edge stays.
        let lower = NSRect(x: 120, y: 40, width: 400, height: 260)
        let bottom = RecordingHUDPlacement.restoredOrigin(saved: lower, size: size, screens: [main], main: main)
        XCTAssertEqual(bottom, NSPoint(x: lower.minX, y: lower.minY))
    }

    func testRestoreFollowsTheScreenItWasLeftOn() {
        let saved = NSRect(x: 2_000, y: 600, width: 400, height: 88)
        let origin = RecordingHUDPlacement.restoredOrigin(
            saved: saved, size: size, screens: [main, external], main: main)
        XCTAssertEqual(origin, saved.origin)
    }

    func testADisconnectedOrPartlyOffScreenSpotIsPulledBackInside() {
        let gone = NSRect(x: 4_000, y: 600, width: 400, height: 88)
        let orphan = RecordingHUDPlacement.restoredOrigin(saved: gone, size: size, screens: [main], main: main)
        XCTAssertTrue(main.contains(NSRect(origin: orphan, size: size)), "\(orphan)")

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
        let frame = NSRect(x: 10, y: 20, width: 400, height: 88)

        RecordingHUDFrameMemory(arguments: ["-use-temp-store"], defaults: defaults).frame = frame
        XCTAssertNil(defaults.string(forKey: RecordingHUDPlacement.defaultsKey))
        XCTAssertEqual(RecordingHUDFrameMemory(arguments: ["-use-temp-store"], defaults: defaults).frame, frame)

        let real = RecordingHUDFrameMemory(arguments: [], defaults: defaults)
        real.frame = frame
        XCTAssertEqual(RecordingHUDFrameMemory(arguments: [], defaults: defaults).frame, frame)
    }
}
