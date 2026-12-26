import ApplicationKit
import AVFoundation
import Darwin
import Foundation
@testable import IntelligenceKit
import NaturalLanguage
@testable import PortavozCLIKit
import PortavozCore
@testable import StorageKit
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

        let untouchedDB = directory.appendingPathComponent("should-not-be-created.sqlite").path
        let saveRun = await capture {
            await PortavozCLI.dispatch(
                arguments: ["summarize", "--file", missing, "--save", "--db", untouchedDB])
        }
        XCTAssertEqual(saveRun.status, 65)
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: untouchedDB),
            "summarize --save must validate input before creating a database")
    }

    func testMissingEmbeddingAssetsExitSixtyNine() async throws {
        let askFixture = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Fixtures/AskQuality/public-synthetic-v2.json")
        let linkFixture = CommitmentLinkQualityProductBenchmarkTests.canonicalFixtureURL
        let privateFixture = try CommitmentLinkQualityProductBenchmarkTests.writePrivateFixture(
            to: directory.appendingPathComponent("private", isDirectory: true))
        let output = directory.appendingPathComponent("out.json").path
        let identity = ["--build", "test", "--commit", String(repeating: "b", count: 40)]

        let missing = FailingEmbeddingRuntime(error: SentenceEmbedder.EmbedderError.assetsUnavailable)
        let commands: [(name: String, run: () async -> Int32)] = [
            ("bench-ask-quality", { await BenchAskQualityCommand.run(
                ["--fixture", askFixture.path, "--output", output] + identity, runtime: missing) }),
            ("bench-ask-attribution", { await BenchAskQualityCommand.run(
                ["--fixture", askFixture.path, "--output", output] + identity,
                attribution: true, runtime: missing) }),
            ("bench-commitment-link-quality", { await BenchCommitmentLinkQualityCommand.run(
                ["--fixture", linkFixture.path, "--output", output], runtime: missing) }),
            ("bench-commitment-link-similarity", { await BenchCommitmentLinkSimilarityCommand.run(
                ["--fixture", linkFixture.path, "--output", output] + identity, runtime: missing) }),
            ("bench-private-commitment-link-similarity", { await BenchPrivateLinkSimilarityCommand.run(
                ["--fixture", privateFixture.path, "--output", output] + identity, runtime: missing) }),
        ]
        for command in commands {
            let run = await capture(command.run)
            XCTAssertEqual(run.status, 69, command.name)
            XCTAssertEqual(run.stdout, "", command.name)
            XCTAssertTrue(run.stderr.hasPrefix("\(command.name) error: "), run.stderr)
        }

        let failures: [(error: any Error, status: Int32)] = [
            (SentenceEmbedder.EmbedderError.unsupported, 69),
            (CLIAppleSentenceBoundaryEmbeddingError.unavailable("es"), 69),
            (RetrievalChunkEvidenceError.semanticEmbeddingUnavailable, 69),
            (CocoaError(.fileWriteUnknown), 1),
        ]
        for (error, status) in failures {
            let run = await capture { CLIDiagnostics.embeddingFailure(error, command: "bench") }
            XCTAssertEqual(run.status, status, "\(error)")
        }
    }

    func testAFailedAssetRequestExitsSixtyNineAndCancellationStaysCancellation() async throws {
        try await SentenceEmbedder.requireAssets { .available }
        let requests: [() async throws -> NLContextualEmbedding.AssetsResult] = [
            { throw URLError(.notConnectedToInternet) },
            { throw NSError(domain: "NLNaturalLanguageErrorDomain", code: 7) },
            { .notAvailable },
            { .error },
        ]
        for (index, request) in requests.enumerated() {
            do {
                try await SentenceEmbedder.requireAssets(request)
                XCTFail("request \(index) must fail")
            } catch {
                let run = await capture { CLIDiagnostics.embeddingFailure(error, command: "bench") }
                XCTAssertEqual(run.status, 69, "request \(index): \(error)")
            }
        }
        do {
            try await SentenceEmbedder.requireAssets { throw CancellationError() }
            XCTFail("cancellation must propagate")
        } catch {
            XCTAssertTrue(error is CancellationError, "\(error)")
        }
    }

    /// The empty model folder keeps a regression from loading the user's models.
    func testUndecodableInputsExitSixtyFiveBeforeAnyModelLoads() async throws {
        let text = directory.appendingPathComponent("text.wav")
        try Data("not audio".utf8).write(to: text)
        let audio = directory.appendingPathComponent("tone.wav")
        try Self.writeSilentAudio(to: audio)
        let latin1 = directory.appendingPathComponent("latin1.txt")
        try Data([0x63, 0x61, 0x66, 0xE9]).write(to: latin1)
        let rttm = directory.appendingPathComponent("reference.rttm")
        try Data("SPEAKER tone 1 0.0 1.0 <NA> <NA> a <NA> <NA>\n".utf8).write(to: rttm)
        let models = ["--models-dir", directory.appendingPathComponent("models").path]

        let cases: [[String]] = [
            ["transcribe", "--file", text.path] + models,
            ["diarize", "--file", text.path] + models,
            ["summarize", "--file", text.path] + models,
            ["voice", "enroll", "--file", text.path] + models,
            ["meetings", "refine", UUID().uuidString, "--file", text.path, "--db", dbPath] + models,
            ["der", "--file", text.path, "--reference", rttm.path] + models,
            ["der", "--file", audio.path, "--reference", latin1.path] + models,
            ["bench-m2", "--batch-file", text.path] + models,
            ["bench-live", "--file", text.path] + models,
            ["bench-live", "--file", audio.path, "--reference", latin1.path] + models,
            ["bench-voice-distances", "--file", text.path] + models,
            ["bench-waveform", "--mic", text.path],
        ]
        for arguments in cases {
            let run = await capture { await PortavozCLI.dispatch(arguments: arguments) }
            XCTAssertEqual(run.status, 65, "\(arguments)")
            XCTAssertEqual(run.stdout, "", "\(arguments)")
            XCTAssertFalse(run.stderr.isEmpty, "\(arguments)")
        }
    }

    func testAFileWithoutReadPermissionIsNotReportedAsMissing() async throws {
        try XCTSkipIf(geteuid() == 0, "root ignores file permissions")
        let locked = directory.appendingPathComponent("locked.wav")
        try Self.writeSilentAudio(to: locked)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: locked.path)
        for command in [["transcribe"], ["diarize"], ["voice", "enroll"]] {
            let run = await capture {
                await PortavozCLI.dispatch(arguments: command + ["--file", locked.path])
            }
            XCTAssertEqual(run.status, 65, "\(command)")
            XCTAssertEqual(run.stderr, "error: cannot read audio file: \(locked.path)\n", "\(command)")
        }
        XCTAssertEqual(
            AnalyzeAudioFileError.inputFileUnreadable("/a.wav").localizedDescription,
            "cannot read audio file: /a.wav")
    }

    func testSilentSystemChannelWarningGoesToStderr() async {
        let silent = await capture { RecordCommand.warnIfSystemChannelSilent(peak: 0); return 0 }
        XCTAssertEqual(silent.stdout, "")
        XCTAssertTrue(silent.stderr.contains("PURE SILENCE"), silent.stderr)

        for peak in [nil, 0.2] as [Float?] {
            let quiet = await capture { RecordCommand.warnIfSystemChannelSilent(peak: peak); return 0 }
            XCTAssertEqual(quiet.stdout + quiet.stderr, "")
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

    func testInMemoryDatabaseSupportsReadOnlyCLIWithoutCreatingFilesOnDisk() async {
        let memoryRun = await capture {
            await PortavozCLI.dispatch(arguments: ["meetings", "list", "--db", ":memory:"])
        }
        XCTAssertEqual(memoryRun.status, 0, memoryRun.stderr)
        XCTAssertTrue(memoryRun.stderr.isEmpty, memoryRun.stderr)

        let missingPath = directory.appendingPathComponent("missing.sqlite").path
        let missingRun = await capture {
            await PortavozCLI.dispatch(arguments: ["mcp", "--db", missingPath])
        }
        XCTAssertEqual(missingRun.status, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: missingPath))
    }

    func testSidecarlessWALDatabaseEmitsNeedsReopenGuidanceOnStderr() async throws {
        let sidecarlessURL = directory.appendingPathComponent("sidecarless.sqlite")
        let store = try MeetingStore(databaseURL: sidecarlessURL)
        try await store.save(Meeting(title: "Needs reopen CLI test", startedAt: Date()))
        _ = await store.checkpoint()
        try store.database.close()

        let manager = FileManager.default
        try? manager.removeItem(atPath: sidecarlessURL.path + "-wal")
        try? manager.removeItem(atPath: sidecarlessURL.path + "-shm")

        let mcpRun = await capture {
            await PortavozCLI.dispatch(arguments: ["mcp", "--db", sidecarlessURL.path])
        }
        XCTAssertEqual(mcpRun.status, 1)
        XCTAssertTrue(mcpRun.stderr.contains("Open Portavoz once"), mcpRun.stderr)

        let listRun = await capture {
            await PortavozCLI.dispatch(arguments: ["meetings", "list", "--db", sidecarlessURL.path])
        }
        XCTAssertEqual(listRun.status, 1)
        XCTAssertTrue(listRun.stderr.contains("Open Portavoz once"), listRun.stderr)
    }

    private struct Run {
        let status: Int32
        let stdout: String
        let stderr: String
    }

    private static func writeSilentAudio(to url: URL) throws {
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1))
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 16_000))
        buffer.frameLength = 16_000
        try AVAudioFile(forWriting: url, settings: format.settings).write(from: buffer)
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

private struct FailingEmbeddingRuntime: SemanticEmbeddingRuntimeClient {
    let error: any Error

    var hasAvailableAssets: Bool { get async { false } }

    func semanticEmbeddingProfile() async -> SemanticEmbeddingProfile? { nil }

    func prepare(allowAssetDownload _: Bool) async throws { throw error }

    func withPreparedEmbedding<Result: Sendable>(
        allowAssetDownload _: Bool,
        operation _: @Sendable (_ embedder: any SemanticTextEmbedding) async throws -> Result
    ) async throws -> Result {
        throw error
    }
}
