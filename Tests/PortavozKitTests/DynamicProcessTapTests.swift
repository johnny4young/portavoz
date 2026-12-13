@testable import AudioCaptureKit
import Foundation
import PortavozCore
import XCTest

final class DynamicProcessTapTests: XCTestCase {
    func testWebKitGPUIsRecognizedAsSafariHelperOnlyWhenSafariIsAllowed() {
        XCTAssertEqual(
            AudioProcessCatalog.canonicalBundleID(
                for: "com.apple.WebKit.GPU",
                in: ["com.apple.Safari", "us.zoom.xos"]),
            "com.apple.Safari")
        XCTAssertNil(
            AudioProcessCatalog.canonicalBundleID(
                for: "com.apple.WebKit.GPU",
                in: ["us.zoom.xos", "com.google.Chrome"]))
    }

    func testProcessTapRecordsDynamicallyAddedProcessIDsInCaptureReport() {
        let tap = ProcessTapSource(processIDs: [101])
        XCTAssertNil(tap.captureReport.addedProcessIDs)

        let addedFirst = tap.applyDiscoveredProcessIDs([101, 205, 309])
        XCTAssertEqual(addedFirst, [205, 309])
        XCTAssertEqual(tap.captureReport.addedProcessIDs, [205, 309])

        // Re-reporting already-tapped PIDs is a no-op and does not duplicate.
        let addedAgain = tap.applyDiscoveredProcessIDs([101, 205, 309])
        XCTAssertTrue(addedAgain.isEmpty)
        XCTAssertEqual(tap.captureReport.addedProcessIDs, [205, 309])

        // Non-positive PIDs are rejected.
        let addedInvalid = tap.applyDiscoveredProcessIDs([-1, 0, 412])
        XCTAssertEqual(addedInvalid, [412])
        XCTAssertEqual(tap.captureReport.addedProcessIDs, [205, 309, 412])
    }

    func testGlobalTapDoesNotRecordAddedProcessIDs() async {
        let tap = ProcessTapSource(processIDs: [101])
        await tap.switchToGlobalCapture(excluding: [777])
        let added = tap.applyDiscoveredProcessIDs([888])
        XCTAssertTrue(added.isEmpty)
    }
}
