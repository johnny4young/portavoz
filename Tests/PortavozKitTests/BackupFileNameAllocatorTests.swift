@testable import ApplicationKit
import XCTest

final class BackupFileNameAllocatorTests: XCTestCase {
    func testPrefixesReservedDeviceNamesInAnyCaseAndBeforeAnExtension() {
        var allocator = BackupFileNameAllocator(existing: [])
        for title in ["prn", "Aux", "nul", "COM1", "lpt9", "con.txt"] {
            XCTAssertEqual(allocator.nextFileName(for: title), "meeting-\(title).md")
        }
    }

    func testBoundsLongTitlesByUTF8BytesOnScalarBoundaries() {
        var allocator = BackupFileNameAllocator(existing: [])
        XCTAssertEqual(
            allocator.nextFileName(for: String(repeating: "会", count: 120)),
            String(repeating: "会", count: 66) + ".md")
        XCTAssertEqual(
            allocator.nextFileName(for: String(repeating: "🎙", count: 80)),
            String(repeating: "🎙", count: 50) + ".md")
    }

    func testNamesDifferingOnlyByCaseOrWidthCollide() {
        var allocator = BackupFileNameAllocator(existing: ["Café.md"])
        XCTAssertEqual(allocator.nextFileName(for: "CAFÉ"), "CAFÉ 2.md")
        XCTAssertEqual(allocator.nextFileName(for: "Ｃafé"), "Ｃafé 3.md")
    }
}
