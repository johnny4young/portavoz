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

    func testATrailingOptionWithoutItsValueIsAUsageError() {
        for option in ["--file", "--language", "--vocab", "--db", "--models-dir"] {
            XCTAssertThrowsError(
                try RefineCommand.Options.parse([uuid.uuidString, option]), option
            ) { error in
                XCTAssertEqual(error as? CLIUsageError, CLIUsageError("error: \(option) needs a value"))
            }
        }
        let meeting = ["--meeting", uuid.uuidString]
        for option in ["--format", "--out", "--db"] {
            XCTAssertThrowsError(try ExportCommand.Options.parse(meeting + [option]), option) { error in
                XCTAssertEqual(error as? CLIUsageError, CLIUsageError("error: \(option) needs a value"))
            }
            XCTAssertThrowsError(try ExportCommand.Options.parse(meeting + [option, ""]), option) { error in
                XCTAssertEqual(error as? CLIUsageError, CLIUsageError("error: \(option) needs a value"))
            }
        }
        XCTAssertThrowsError(try ExportCommand.Options.parse(["--meeting"]))
        for format in ["pdf", "srt", "vtt"] {
            XCTAssertThrowsError(
                try ExportCommand.Options.parse(meeting + ["--format", format]),
                format)
        }
    }

    func testModelsVerifyFailsWhenArtifactsAreMissing() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("portavoz-cli-models-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let status = await ModelsCommand.run(
            ["verify", "--models-dir", directory.path], platform: CLIPlatformDependencies())

        XCTAssertEqual(status, CLIExitStatus.failure)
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

    /// Following a planted link would redirect meeting content onto another
    /// file, so the link itself is replaced, as an atomic `Data.write` does.
    func testExportOverASymlinkReplacesTheLinkAndLeavesItsDestination() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("portavoz-cli-link-\(UUID().uuidString)", isDirectory: true)
        let elsewhere = directory.appendingPathComponent("elsewhere", isDirectory: true)
        try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let destination = elsewhere.appendingPathComponent("note.md")
        try Data("untouched".utf8).write(to: destination)
        let link = directory.appendingPathComponent("note.md")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: destination)

        try await CLIFileAdapter().write(Data("new export".utf8), to: link)

        let attributes = try FileManager.default.attributesOfItem(atPath: link.path)
        XCTAssertEqual(attributes[.type] as? FileAttributeType, .typeRegular)
        XCTAssertEqual(attributes[.posixPermissions] as? Int, 0o600)
        XCTAssertEqual(try String(contentsOf: link, encoding: .utf8), "new export")
        XCTAssertEqual(try String(contentsOf: destination, encoding: .utf8), "untouched")
    }

    func testExportToADirectoryFailsWithoutWriting() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("portavoz-cli-dir-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        do {
            try await CLIFileAdapter().write(Data("export".utf8), to: directory)
            XCTFail("a directory is not an export target")
        } catch let error as CLIProductAdapterError {
            XCTAssertTrue(error.localizedDescription.contains(directory.lastPathComponent))
        }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path), [])
    }

    func testExportToACharacterDeviceWritesInPlace() async throws {
        try await CLIFileAdapter().write(Data("discarded".utf8), to: URL(fileURLWithPath: "/dev/null"))
    }

    func testExportToAFIFOWritesInPlace() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("portavoz-cli-fifo-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let fifo = directory.appendingPathComponent("pipe")
        XCTAssertEqual(mkfifo(fifo.path, S_IRUSR | S_IWUSR), 0)
        // A non-blocking reader lets the writer open the FIFO without a thread.
        let reader = open(fifo.path, O_RDONLY | O_NONBLOCK)
        XCTAssertGreaterThanOrEqual(reader, 0)
        defer { close(reader) }

        try await CLIFileAdapter().write(Data("piped export".utf8), to: fifo)

        var buffer = [UInt8](repeating: 0, count: 64)
        let count = read(reader, &buffer, buffer.count)
        XCTAssertEqual(String(decoding: buffer.prefix(max(count, 0)), as: UTF8.self), "piped export")
        var status = stat()
        XCTAssertEqual(lstat(fifo.path, &status), 0)
        XCTAssertEqual(status.st_mode & S_IFMT, S_IFIFO)
    }

    func testExportToAClosedPipeReturnsBrokenPipeInsteadOfTerminating() async throws {
        var descriptors: [Int32] = [0, 0]
        XCTAssertEqual(pipe(&descriptors), 0)
        close(descriptors[0])
        defer { close(descriptors[1]) }

        do {
            try await CLIFileAdapter().write(
                Data("broken pipe".utf8),
                to: URL(fileURLWithPath: "/dev/fd/\(descriptors[1])"))
            XCTFail("writing to a closed pipe must throw EPIPE")
        } catch let error as NSError {
            let underlying = (error.userInfo[NSUnderlyingErrorKey] as? NSError) ?? error
            XCTAssertEqual(underlying.domain, NSPOSIXErrorDomain)
            XCTAssertEqual(underlying.code, Int(EPIPE))
        }
    }

    func testDiagnosticsWriteIgnoresABrokenStderrPipe() {
        var descriptors: [Int32] = [0, 0]
        XCTAssertEqual(pipe(&descriptors), 0)
        close(descriptors[0])
        _ = fcntl(descriptors[1], F_SETNOSIGPIPE, 1)
        let savedErr = dup(STDERR_FILENO)
        XCTAssertGreaterThanOrEqual(savedErr, 0)
        dup2(descriptors[1], STDERR_FILENO)
        defer {
            dup2(savedErr, STDERR_FILENO)
            close(savedErr)
            close(descriptors[1])
        }

        CLIDiagnostics.write("broken stderr")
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
        XCTAssertNil(SecretsCommand.token(from: ["set-github-token", ""]) { nil })
        XCTAssertNil(SecretsCommand.token(from: ["set-github-token", "   \n"]) { nil })
    }
}
