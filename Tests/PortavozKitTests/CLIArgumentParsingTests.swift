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

    func testExportRejectsGistCombinationsItWouldSilentlyIgnore() throws {
        let meeting = ["--meeting", uuid.uuidString]
        for invalid in [
            ["--gist", "--format", "pdf"],
            ["--gist", "--out", "notes.md"],
            ["--public"],
            ["--public", "--out", "notes.md"],
        ] {
            XCTAssertThrowsError(try ExportCommand.Options.parse(meeting + invalid), "\(invalid)")
        }

        let gist = try ExportCommand.Options.parse(meeting + ["--gist", "--public", "--format", "md"])
        XCTAssertTrue(gist.gist)
        XCTAssertTrue(gist.isPublic)
        XCTAssertEqual(gist.format, .markdown)
        let pdf = try ExportCommand.Options.parse(meeting + ["--format", "pdf", "--out", "a.pdf"])
        XCTAssertEqual(pdf.out, "a.pdf")
        XCTAssertFalse(pdf.gist)
    }

    func testMeetingListDatesIgnoreTheUserCalendarAndLocale() {
        let formatter = MeetingsCommand.listingDateFormatter()
        XCTAssertEqual(formatter.locale.identifier, "en_US_POSIX")
        XCTAssertEqual(formatter.calendar.identifier, .gregorian)
        XCTAssertTrue(formatter.string(from: Date(timeIntervalSince1970: 1_780_000_000)).hasPrefix("2026-"))
    }

    func testExportFileReplacesAtomicallyAsOwnerOnly() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("portavoz-cli-write-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("notes.md")
        try Data("previous export".utf8).write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: url.path)

        try await CLIFileAdapter().write(Data("new export".utf8), to: url)

        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "new export")
        let mode = try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int
        XCTAssertEqual(mode, 0o600)
    }

    func testSecretsReadTheTokenFromStdinUnlessGivenOnTheCommandLine() {
        let piped = SecretsCommand.token(from: ["set-github-token"]) { "  ghp_example \n" }
        XCTAssertEqual(piped?.value, "ghp_example")
        XCTAssertEqual(piped?.fromArguments, false)
        let dash = SecretsCommand.token(from: ["set-linear-token", "-"]) { "lin_example" }
        XCTAssertEqual(dash?.value, "lin_example")
        XCTAssertEqual(dash?.fromArguments, false)
        XCTAssertNil(SecretsCommand.token(from: ["set-github-token"]) { "  \n" })
        XCTAssertNil(SecretsCommand.token(from: ["set-github-token"]) { nil })

        let positional = SecretsCommand.token(from: ["set-github-token", "ghp_argv"]) {
            XCTFail("stdin must not be read when a token is given")
            return nil
        }
        XCTAssertEqual(positional?.value, "ghp_argv")
        XCTAssertEqual(positional?.fromArguments, true)
    }
}
