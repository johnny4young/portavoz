import GRDB
import XCTest

@testable import StorageKit

final class SQLLikePatternTests: XCTestCase {
    func testWildcardsAndTheEscapeCharacterAreEscaped() {
        XCTAssertEqual(SQLLikePattern.escaped("100%"), "100\\%")
        XCTAssertEqual(SQLLikePattern.escaped("a_b"), "a\\_b")
        XCTAssertEqual(SQLLikePattern.escaped("C:\\x"), "C:\\\\x")
        XCTAssertEqual(SQLLikePattern.escaped("\\%_"), "\\\\\\%\\_")
        XCTAssertEqual(SQLLikePattern.contains("a_%"), "%a\\_\\%%")
        XCTAssertEqual(SQLLikePattern.prefix("a\\"), "a\\\\%")
    }

    func testPatternsMatchLiterallyUnderEscapeBackslash() throws {
        let queue = try DatabaseQueue()
        try queue.read { db in
            func matches(_ text: String, _ pattern: String) throws -> Bool {
                try Bool.fetchOne(db, sql: "SELECT ? LIKE ? ESCAPE '\\'", arguments: [text, pattern]) ?? false
            }
            XCTAssertTrue(try matches("rate 100% up", SQLLikePattern.contains("100%")))
            XCTAssertFalse(try matches("rate 1000 up", SQLLikePattern.contains("100%")))
            XCTAssertTrue(try matches("a_b", SQLLikePattern.contains("a_b")))
            XCTAssertFalse(try matches("axb", SQLLikePattern.contains("a_b")))
            XCTAssertTrue(try matches("C:\\x\\y", SQLLikePattern.prefix("C:\\x")))
            XCTAssertFalse(try matches("xC:\\x", SQLLikePattern.prefix("C:\\x")))
        }
    }
}
