import Foundation
import PortavozCore
@testable import PortavozCLIKit
import XCTest

final class CLIArgumentParsingTests: XCTestCase {
    private let uuid = UUID()

    func testRefineFindsTheMeetingAfterOptions() throws {
        let options = try RefineCommand.Options.parse(["--db", "x.sqlite", uuid.uuidString])
        XCTAssertEqual(options.dbPath, "x.sqlite")
        XCTAssertEqual(options.meetingID, MeetingID(rawValue: uuid))

        let withFile = try RefineCommand.Options.parse(
            ["--file", "a.wav", uuid.uuidString, "--threshold", "0.4"])
        XCTAssertEqual(withFile.file, "a.wav")
        XCTAssertEqual(withFile.clusteringThreshold, 0.4)
        XCTAssertEqual(withFile.meetingID, MeetingID(rawValue: uuid))
    }

    func testRefineRejectsAMissingOrSecondMeeting() {
        XCTAssertThrowsError(try RefineCommand.Options.parse(["--db", "x.sqlite"]))
        XCTAssertThrowsError(try RefineCommand.Options.parse([uuid.uuidString, "extra"]))
        XCTAssertThrowsError(try RefineCommand.Options.parse([uuid.uuidString, "--bogus"]))
    }
}
