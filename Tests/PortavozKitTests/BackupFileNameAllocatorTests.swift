@testable import ApplicationKit
import XCTest

final class BackupFileNameAllocatorTests: XCTestCase {
    func testPrefixesWindowsReservedDeviceNames() {
        var allocator = BackupFileNameAllocator(existing: [])
        for name in ["CON", "prn", "Aux", "nul", "COM1", "lpt9", "con.txt"] {
            let fileName = allocator.nextFileName(for: name)
            XCTAssertTrue(
                fileName.hasPrefix("meeting-"),
                "expected reserved name \(name) to be prefixed, got \(fileName)")
        }
    }

    func testBoundsUTF8BytesOnScalarBoundariesForCJKAndEmoji() {
        var allocator = BackupFileNameAllocator(existing: [])
        let longCJK = String(repeating: "会", count: 120) // 360 UTF-8 bytes
        let cjkName = allocator.nextFileName(for: longCJK)
        XCTAssertTrue(cjkName.hasSuffix(".md"))
        XCTAssertLessThanOrEqual(cjkName.utf8.count, 203)

        let longEmoji = String(repeating: "🎙", count: 80) // 320 UTF-8 bytes
        let emojiName = allocator.nextFileName(for: longEmoji)
        XCTAssertTrue(emojiName.hasSuffix(".md"))
        XCTAssertLessThanOrEqual(emojiName.utf8.count, 203)
    }

    func testResolvesCaseWidthAndNormalizationCollisionsDeterministically() {
        // "Cafe\u{0301}" (NFD) vs "Caf\u{00E9}" (NFC) and uppercase variants must collide.
        var allocator = BackupFileNameAllocator(existing: ["Café.md"])
        XCTAssertEqual(allocator.nextFileName(for: "Cafe\u{0301}"), "Cafe\u{0301} 2.md")
        XCTAssertEqual(allocator.nextFileName(for: "CAFÉ"), "CAFÉ 3.md")
    }

    func testSanitizesPathSeparatorsAndEmptyTitles() {
        var allocator = BackupFileNameAllocator(existing: [])
        XCTAssertEqual(allocator.nextFileName(for: "Q3/Q4: Plan?"), "Q3-Q4- Plan-.md")
        XCTAssertEqual(allocator.nextFileName(for: "  ...  "), "meeting.md")
        XCTAssertEqual(allocator.nextFileName(for: ""), "meeting 2.md")
    }
}
