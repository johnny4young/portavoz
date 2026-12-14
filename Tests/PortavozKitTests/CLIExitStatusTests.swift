import Darwin
import Foundation
@testable import PortavozCLIKit
import PortavozCore
import StorageKit
import XCTest

/// Every case passes a temporary `--db` so no test opens the real library.
@MainActor
final class CLIExitStatusTests: XCTestCase {
    private var directory: URL!

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("portavoz-cli-exit-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private var dbPath: String { directory.appendingPathComponent("library.sqlite").path }

    func testUsageErrorsExitSixtyFourWithDiagnosticsOnStderr() async throws {
        let cases: [[String]] = [
            [],
            ["nope"],
            ["devices", "--bogus"],
            ["export", "--db", dbPath],
            ["export", "--meeting", UUID().uuidString, "--bogus"],
            ["meetings", "show", "not-a-uuid", "--db", dbPath],
            ["meetings", "list", "--db"],
            ["meetings", "list", "--bogus"],
            ["meetings", "show", UUID().uuidString, "--db"],
            ["meetings", "search", "budget", "--db"],
            ["meetings", "nope", "--db", dbPath],
            ["models", "verify", "--models-dir"],
            ["models", "path", "--bogus"],
            ["export", "--meeting", UUID().uuidString, "--db", ""],
            ["export", "--meeting", UUID().uuidString, "--format", "pdf", "--db", dbPath],
            ["export", "--meeting", UUID().uuidString, "--format", "srt", "--db", dbPath],
            ["ask", "--db", dbPath],
            ["transcribe"],
            ["transcribe", "--file", "a.wav", "--models-dir"],
            ["summarize", "--file", "a.wav", "--save", "--db"],
            ["voice", "enroll", "--file"],
            ["voice", "status", "--models-dir"],
            ["issues", "--db", dbPath],
            ["issues", "--meeting", UUID().uuidString, "--github", "o/r", "--db"],
            ["issues", "--meeting", UUID().uuidString, "--github", "o/r", "--linear-team", "ENG"],
            ["secrets"],
            ["mcp", "--bogus"],
            ["bench-m2"],
            ["bench-m2", "--bogus"],
            ["bench-fts", "--bogus"],
            ["bench-fts", "--meetings", "0"],
            ["bench-live"],
            ["bench-live", "--bogus"],
            ["bench-voice-distances"],
            ["bench-voice-distances", "--bogus"],
            ["bench-scale", "--bogus"],
            ["bench-semantic", "--bogus"],
            ["bench-waveform", "--bogus"],
            ["bench-spotlight", "--bogus"],
            ["bench-capture", "--bogus"],
            ["bench-ask-quality", "--bogus"],
            ["bench-ask-attribution", "--bogus"],
            ["bench-retrieval-chunks", "--bogus"],
            ["bench-commitment-link-quality", "--bogus"],
            ["bench-commitment-link-similarity", "--bogus"],
            ["bench-private-commitment-link-similarity", "--bogus"],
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
        XCTAssertTrue(run.stdout.contains("Exit codes:"))
    }

    func testUnreadableInputsExitSixtyFiveOnStderr() async throws {
        let missing = directory.appendingPathComponent("missing.wav").path
        let missingJSON = directory.appendingPathComponent("missing.json").path
        let missingRTTM = directory.appendingPathComponent("missing.rttm").path
        let outputJSON = directory.appendingPathComponent("out.json").path
        let dummyAudio = directory.appendingPathComponent("dummy.wav")
        try Data("stub".utf8).write(to: dummyAudio)
        let unreadable = directory.appendingPathComponent("unreadable.wav")
        try Data("stub".utf8).write(to: unreadable)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: unreadable.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: unreadable.path) }
        let emptyRTTM = directory.appendingPathComponent("empty.rttm")
        try Data("".utf8).write(to: emptyRTTM)
        let sha = String(repeating: "a", count: 64)
        let commit = String(repeating: "b", count: 40)

        var cases: [[String]] = [
            ["bench-m2", "--batch-file", missing],
            ["bench-m2", "--batch-file", directory.path],
            ["bench-live", "--file", missing],
            ["bench-live", "--file", directory.path],
            ["bench-voice-distances", "--file", missing],
            ["bench-voice-distances", "--file", directory.path],
            ["bench-waveform", "--mic", missing],
            ["bench-waveform", "--mic", directory.path],
            ["transcribe", "--file", missing],
            ["diarize", "--file", missing],
            ["summarize", "--file", missing],
            ["voice", "enroll", "--file", missing],
            ["der", "--file", missing, "--reference", emptyRTTM.path],
            ["der", "--file", dummyAudio.path, "--reference", missingRTTM],
            ["der", "--file", dummyAudio.path, "--reference", emptyRTTM.path],
            ["meetings", "refine", UUID().uuidString, "--file", missing, "--db", dbPath],
            ["bench-ask-quality", "--fixture", missingJSON, "--output", outputJSON, "--build", "test", "--commit", commit],
            ["bench-commitment-link-quality", "--fixture", missingJSON, "--output", outputJSON],
            [
                "bench-retrieval-chunks",
                "--fixture", missingJSON,
                "--output", outputJSON,
                "--build", "test",
                "--commit", commit,
                "--fixture-sha256", sha,
                "--toolchain-sha256", sha,
                "--host-profile", "test-mac",
                "--retrieval-unit", "segment",
            ],
        ]
        // Root ignores chmod 000, so include the permission check only when non-root.
        if geteuid() != 0 {
            cases.append(["bench-waveform", "--mic", unreadable.path])
            cases.append(["bench-m2", "--batch-file", unreadable.path])
        }
        for arguments in cases {
            let run = await capture { await PortavozCLI.dispatch(arguments: arguments) }
            XCTAssertEqual(run.status, 65, "\(arguments)")
            XCTAssertEqual(run.stdout, "", "\(arguments)")
            XCTAssertFalse(run.stderr.isEmpty, "\(arguments)")
        }
    }

    func testNemotronAndAttributionUsageConstraintsExitSixtyFour() async throws {
        let dummyAudio = directory.appendingPathComponent("dummy.wav")
        try Data("stub".utf8).write(to: dummyAudio)

        let nemotronRun = await capture {
            await PortavozCLI.dispatch(arguments: [
                "bench-live", "--file", dummyAudio.path, "--engine", "nemotron-latin-1120",
            ])
        }
        XCTAssertEqual(nemotronRun.status, 64)
        XCTAssertEqual(nemotronRun.stdout, "")
        XCTAssertFalse(nemotronRun.stderr.isEmpty)

        let attributionBadFlag = await capture {
            await PortavozCLI.dispatch(arguments: ["bench-ask-attribution", "--bogus-flag"])
        }
        XCTAssertEqual(attributionBadFlag.status, 64)
        XCTAssertTrue(attributionBadFlag.stderr.contains("--bogus-flag"), attributionBadFlag.stderr)

        XCTAssertEqual(CLIExitStatus.unavailable, 69)
        let unavailableRun = await capture {
            CLIDiagnostics.unavailable("error: local capability unavailable")
        }
        XCTAssertEqual(unavailableRun.status, 69)
        XCTAssertEqual(unavailableRun.stdout, "")
        XCTAssertEqual(unavailableRun.stderr, "error: local capability unavailable\n")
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

    func testSuccessfulCommandExitsZero() async throws {
        _ = try MeetingStore(databaseURL: URL(fileURLWithPath: dbPath))
        let run = await capture {
            await PortavozCLI.dispatch(arguments: ["meetings", "search", "budget", "--db", self.dbPath])
        }
        XCTAssertEqual(run.status, 0)
        XCTAssertEqual(run.stdout, "No matches.\n")
        XCTAssertEqual(run.stderr, "")
    }

    func testMeetingsShowUsesAssignedSpeakerNames() async throws {
        let store = try MeetingStore(databaseURL: URL(fileURLWithPath: dbPath))
        let meeting = Meeting(title: "Weekly", startedAt: Date(timeIntervalSince1970: 1_780_000_000))
        let speaker = Speaker(meetingID: meeting.id, label: "Speaker 2", displayName: "Ana")
        try await store.save(meeting)
        try await store.save([speaker])
        try await store.save([TranscriptSegment(
            meetingID: meeting.id, speakerID: speaker.id, channel: .system,
            text: "Ship it on Friday.", startTime: 65, endTime: 68, isFinal: true)])

        let run = await capture {
            await PortavozCLI.dispatch(arguments: [
                "meetings", "show", meeting.id.rawValue.uuidString, "--db", self.dbPath,
            ])
        }

        XCTAssertEqual(run.status, 0)
        XCTAssertTrue(run.stdout.contains("speakers: Ana\n"), run.stdout)
        XCTAssertTrue(run.stdout.contains("[01:05] Ana: Ship it on Friday."), run.stdout)
        XCTAssertFalse(run.stdout.contains("Speaker 2"))
    }

    func testExportToDevStdoutWritesOnlyTheExportedDocument() async throws {
        let store = try MeetingStore(databaseURL: URL(fileURLWithPath: dbPath))
        let meeting = Meeting(title: "Weekly", startedAt: Date(timeIntervalSince1970: 1_780_000_000))
        let speaker = Speaker(meetingID: meeting.id, label: "Speaker 1", displayName: "Ana")
        try await store.save(meeting)
        try await store.save([speaker])
        try await store.save([TranscriptSegment(
            meetingID: meeting.id, speakerID: speaker.id, channel: .system,
            text: "Ship it on Friday.", startTime: 0, endTime: 3, isFinal: true)])

        let run = await capture {
            await PortavozCLI.dispatch(arguments: [
                "export", "--meeting", meeting.id.rawValue.uuidString,
                "--format", "srt", "--out", "/dev/stdout", "--db", self.dbPath,
            ])
        }

        XCTAssertEqual(run.status, 0)
        XCTAssertTrue(run.stdout.contains("Ship it on Friday."), run.stdout)
        XCTAssertFalse(run.stdout.contains("OK →"), run.stdout)
        XCTAssertEqual(run.stderr, "")
    }

    func testSummarizeBYOKWithoutModelExitsSixtyFourWhenNoSavedModelExists() async {
        let run = await capture {
            await SummarizeCommand.run(
                ["--file", "meeting.wav", "--byok", "https://api.example.com/v1"],
                platform: CLIPlatformDependencies(),
                savedBYOKModel: { nil })
        }

        XCTAssertEqual(run.status, 64)
        XCTAssertEqual(run.stdout, "")
        XCTAssertTrue(run.stderr.contains("--byok-model"), run.stderr)
    }

    func testSummarizeBYOKRejectsExplicitEmptyModelWithoutFallingBack() async {
        let run = await capture {
            await SummarizeCommand.run(
                ["--file", "meeting.wav", "--byok", "https://api.example.com/v1", "--byok-model", "   "],
                platform: CLIPlatformDependencies(),
                savedBYOKModel: { "custom-saved-model" })
        }

        XCTAssertEqual(run.status, 64)
        XCTAssertEqual(run.stdout, "")
        XCTAssertTrue(run.stderr.contains("--byok-model"), run.stderr)
    }

    func testSummarizeBYOKFallsBackToSavedModelBeforeCheckingAPIKey() async {
        let run = await capture {
            await SummarizeCommand.run(
                ["--file", "meeting.wav", "--byok", "https://api.example.com/v1"],
                platform: CLIPlatformDependencies(),
                savedBYOKModel: { "custom-saved-model" })
        }

        // Saved model passes model resolution and proceeds to the API key check.
        XCTAssertNotEqual(run.status, 64)
        XCTAssertFalse(run.stderr.contains("--byok-model"), run.stderr)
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
