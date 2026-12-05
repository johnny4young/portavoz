import Darwin
import Foundation
@testable import PortavozCLIKit
import XCTest

/// Every case passes a temporary `--db` so no test opens the real library.
@MainActor
final class CLIExitStatusTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("portavoz-cli-exit-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private var dbPath: String { directory.appendingPathComponent("library.sqlite").path }

    func testUsageErrorsExitSixtyFourWithDiagnosticsOnStderr() async throws {
        let cases: [[String]] = [
            [],
            ["nope"],
            ["export", "--db", dbPath],
            ["export", "--meeting", UUID().uuidString, "--bogus"],
            ["meetings", "show", "not-a-uuid", "--db", dbPath],
            ["meetings", "nope", "--db", dbPath],
            ["ask", "--db", dbPath],
            ["transcribe"],
            ["issues", "--db", dbPath],
            ["secrets"],
        ]
        for arguments in cases {
            let run = await capture { await PortavozCLI.dispatch(arguments: arguments) }
            XCTAssertEqual(run.status, 64, "\(arguments)")
            XCTAssertEqual(run.stdout, "", "\(arguments)")
            XCTAssertFalse(run.stderr.isEmpty, "\(arguments)")
        }
    }

    func testHelpPrintsUsageAndSucceeds() async {
        let run = await capture { await PortavozCLI.dispatch(arguments: ["--help"]) }
        XCTAssertEqual(run.status, 0)
        XCTAssertTrue(run.stdout.contains("Usage:"))
    }

    func testRuntimeFailureExitsOneAndKeepsStdoutClean() async throws {
        let run = await capture {
            await PortavozCLI.dispatch(arguments: [
                "export", "--meeting", UUID().uuidString, "--db", self.dbPath,
            ])
        }
        XCTAssertEqual(run.status, 1)
        XCTAssertEqual(run.stdout, "")
        XCTAssertTrue(run.stderr.hasPrefix("error: "), run.stderr)
    }

    func testSuccessfulCommandExitsZero() async {
        let run = await capture {
            await PortavozCLI.dispatch(arguments: ["meetings", "search", "budget", "--db", self.dbPath])
        }
        XCTAssertEqual(run.status, 0)
        XCTAssertEqual(run.stdout, "No matches.\n")
        XCTAssertEqual(run.stderr, "")
    }

    private struct Run {
        let status: Int32
        let stdout: String
        let stderr: String
    }

    private func capture(_ body: () async -> Int32) async -> Run {
        let out = directory.appendingPathComponent("stdout-\(UUID().uuidString)")
        let err = directory.appendingPathComponent("stderr-\(UUID().uuidString)")
        fflush(stdout)
        fflush(stderr)
        let savedOut = dup(STDOUT_FILENO)
        let savedErr = dup(STDERR_FILENO)
        let outFD = open(out.path, O_WRONLY | O_CREAT | O_TRUNC, 0o600)
        let errFD = open(err.path, O_WRONLY | O_CREAT | O_TRUNC, 0o600)
        dup2(outFD, STDOUT_FILENO)
        dup2(errFD, STDERR_FILENO)
        let status = await body()
        fflush(stdout)
        fflush(stderr)
        dup2(savedOut, STDOUT_FILENO)
        dup2(savedErr, STDERR_FILENO)
        for descriptor in [savedOut, savedErr, outFD, errFD] { close(descriptor) }
        return Run(
            status: status,
            stdout: (try? String(contentsOf: out, encoding: .utf8)) ?? "",
            stderr: (try? String(contentsOf: err, encoding: .utf8)) ?? "")
    }
}
