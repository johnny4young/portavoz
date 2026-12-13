import ApplicationKit
import Foundation
import GRDB
import IntegrationsKit
import PortavozCore
import XCTest

@testable import PortavozCLIKit
@testable import StorageKit

final class CLIMcpLiveSnapshotTests: XCTestCase {
    private let utc = TimeZone(secondsFromGMT: 0)!
    /// 2026-12-04 15:00:00 UTC
    private let startedAt = Date(timeIntervalSince1970: 1_796_396_400)

    func testOptInIsOffByDefaultAndRefusesWithoutLeakingActiveCallContent() async throws {
        let store = try MeetingStore.inMemory()
        let enabled = try await store.isMCPLiveWindowEnabled()
        XCTAssertFalse(enabled, "MCP live recording read must default to OFF")

        let meetingID = try await seedActiveRecording(in: store, title: "Confidential Board Call")
        try await store.persistRecordingInput(
            [ContextItem(meetingID: meetingID, kind: .note, content: "[Decision] Secret acquisition price", timestamp: 60)],
            removing: [],
            for: meetingID)
        // Attempting to sync captions while disabled must be a no-op.
        try await store.syncLiveRecordingCaptions(
            [LiveTimelineTurn(startTime: 30, speakerLabel: "Me", text: "Top secret quarterly figures")],
            for: meetingID)

        let server = makeServer(store: store, now: startedAt.addingTimeInterval(120))
        let text = try await callSnapshotTool(on: server, arguments: [:])

        XCTAssertTrue(text.hasPrefix("portavoz-live-window/1 status=disabled\n"))
        XCTAssertTrue(text.contains("off by default"))
        XCTAssertTrue(text.contains("Settings"))
        XCTAssertFalse(text.contains(meetingID.rawValue.uuidString))
        XCTAssertFalse(text.contains("Confidential Board Call"))
        XCTAssertFalse(text.contains("Secret acquisition price"))
        XCTAssertFalse(text.contains("Top secret quarterly figures"))
    }

    func testOptInOnWithNoActiveRecordingReturnsInactiveNotice() async throws {
        let store = try MeetingStore.inMemory()
        try await store.setMCPLiveWindowEnabled(true)

        // A finished meeting must never appear as an active live recording.
        let finished = Meeting(
            title: "Finished Standup",
            startedAt: startedAt,
            endedAt: startedAt.addingTimeInterval(600),
            language: "en",
            lifecycleState: .ready)
        try await store.save(finished)

        let server = makeServer(store: store, now: startedAt.addingTimeInterval(900))
        let text = try await callSnapshotTool(on: server, arguments: [:])

        XCTAssertTrue(text.hasPrefix("portavoz-live-window/1 status=inactive\n"))
        XCTAssertTrue(text.contains("No live recording is currently in progress."))
        XCTAssertFalse(text.contains("Finished Standup"))
    }

    func testOptInOnWithActiveRecordingReturnsDisclosedBoundedSnapshotAndClampsWindow() async throws {
        let store = try MeetingStore.inMemory()
        try await store.setMCPLiveWindowEnabled(true)

        let meetingID = try await seedActiveRecording(in: store, title: "Architecture Review")
        try await store.persistRecordingInput(
            [
                ContextItem(meetingID: meetingID, kind: .note, content: "[Decision] Old decision at minute 1", timestamp: 60),
                ContextItem(meetingID: meetingID, kind: .note, content: "[Action] Ship snapshot tool", timestamp: 1_500)
            ],
            removing: [],
            for: meetingID)
        try await store.syncLiveRecordingCaptions(
            [
                LiveTimelineTurn(startTime: 120, speakerLabel: "Me", text: "Earlier intro outside default 15 minute window."),
                LiveTimelineTurn(startTime: 1_440, speakerLabel: "S1", text: "Let's finalize the MCP live window schema.")
            ],
            for: meetingID)

        let now = startedAt.addingTimeInterval(1_800) // 30 min in
        let server = makeServer(store: store, now: now)

        // Default 15-minute window excludes minute 1-2 entries and keeps minute 24-25 entries.
        let defaultSnapshot = try await callSnapshotTool(on: server, arguments: [:])
        let lines = defaultSnapshot.components(separatedBy: "\n")
        XCTAssertTrue(lines[0].contains("portavoz-live-window/1"))
        XCTAssertTrue(lines[0].contains("meeting=\(meetingID.rawValue.uuidString)"))
        XCTAssertTrue(lines[0].contains("status=recording"))
        XCTAssertTrue(lines[0].contains("window_minutes=15"))
        XCTAssertTrue(lines[0].contains("markers_only=false"))
        XCTAssertTrue(lines[1].contains("Live, unrefined in-progress recording snapshot"))
        XCTAssertFalse(defaultSnapshot.contains("Earlier intro"))
        XCTAssertFalse(defaultSnapshot.contains("Old decision"))
        XCTAssertTrue(defaultSnapshot.contains("- 15:24 · S1: Let's finalize the MCP live window schema."))
        XCTAssertTrue(defaultSnapshot.contains("- 15:25 · [Action] Ship snapshot tool"))

        // Requesting 120 minutes clamps to maximum 30 minutes and includes earlier items.
        let clampedMax = try await callSnapshotTool(on: server, arguments: ["lastMinutes": 120])
        XCTAssertTrue(clampedMax.contains("window_minutes=\(LiveTimelineOptions.maximumWindowMinutes)"))
        XCTAssertTrue(clampedMax.contains("Old decision at minute 1"))
        XCTAssertTrue(clampedMax.contains("Earlier intro"))

        // Requesting 0 minutes clamps to minimum 1 minute.
        let clampedMin = try await callSnapshotTool(on: server, arguments: ["lastMinutes": 0])
        XCTAssertTrue(clampedMin.contains("window_minutes=\(LiveTimelineOptions.minimumWindowMinutes)"))

        // markersOnly excludes spoken turns.
        let markersOnly = try await callSnapshotTool(
            on: server, arguments: ["lastMinutes": 30, "markersOnly": true])
        XCTAssertTrue(markersOnly.contains("markers_only=true"))
        XCTAssertTrue(markersOnly.contains("[Action] Ship snapshot tool"))
        XCTAssertFalse(markersOnly.contains("Let's finalize the MCP live window schema."))
    }

    func testOptingOutAtomicallyErasesLiveCaptionsAndImmediatelyRefusesReads() async throws {
        let store = try MeetingStore.inMemory()
        try await store.setMCPLiveWindowEnabled(true)
        let meetingID = try await seedActiveRecording(in: store, title: "Ops Call")
        try await store.syncLiveRecordingCaptions(
            [LiveTimelineTurn(startTime: 60, speakerLabel: "Me", text: "Sensitive live caption")],
            for: meetingID)

        // Confirm present while enabled.
        let before = try await store.activeMeetingLiveWindow()
        guard case .active(let window) = before else {
            return XCTFail("Expected active window before opt-out")
        }
        XCTAssertEqual(window.turns.count, 1)

        // Disabling erases ephemeral live captions immediately.
        try await store.setMCPLiveWindowEnabled(false)
        let afterDisable = try await store.activeMeetingLiveWindow()
        XCTAssertEqual(afterDisable, .disabled)

        // Re-enabling without a new sync sees zero leftover captions from before opt-out.
        try await store.setMCPLiveWindowEnabled(true)
        let afterReenable = try await store.activeMeetingLiveWindow()
        guard case .active(let cleanWindow) = afterReenable else {
            return XCTFail("Expected active window after re-enabling")
        }
        XCTAssertTrue(cleanWindow.turns.isEmpty, "turning opt-in off must erase buffered live captions immediately")
    }

    func testStrictArgumentValidationRejectsBridgedBooleansAndNonIntegers() async throws {
        let store = try MeetingStore.inMemory()
        try await store.setMCPLiveWindowEnabled(true)
        let server = makeServer(store: store, now: startedAt)

        let badMinutes = try await callSnapshotRaw(on: server, arguments: ["lastMinutes": true])
        XCTAssertEqual(badMinutes["isError"] as? Bool, true)

        let badMarkers = try await callSnapshotRaw(on: server, arguments: ["markersOnly": 1])
        XCTAssertEqual(badMarkers["isError"] as? Bool, true)
    }

    func testMigrationFromV69ToV70CreatesPolicyDefaultOffAndCaptionIndex() throws {
        let database = try DatabaseQueue()
        try StorageSchema.migrator().migrate(database, upTo: "v69")
        try StorageSchema.migrator().migrate(database, upTo: "v70")

        try database.read { db in
            let allow = try Bool.fetchOne(
                db, sql: "SELECT allowLiveRecordingRead FROM mcpLiveWindowPolicy WHERE id = 1")
            XCTAssertEqual(allow, false)

            let indexes = try String.fetchAll(
                db, sql: "SELECT name FROM pragma_index_list('liveRecordingCaption')")
            XCTAssertTrue(indexes.contains("liveRecordingCaption_on_meetingID_ordinal"))
        }
    }

    func testLeavingRecordingLifecycleClearsEphemeralCaptions() async throws {
        let store = try MeetingStore.inMemory()
        try await store.setMCPLiveWindowEnabled(true)
        let meetingID = try await seedActiveRecording(in: store, title: "Interrupted Call")
        try await store.syncLiveRecordingCaptions(
            [LiveTimelineTurn(startTime: 45, speakerLabel: "Me", text: "In-progress sentence")],
            for: meetingID)

        try await store.markMeetingNeedsAttention(meetingID, errorCode: "capture.interrupted")
        let after = try await store.activeMeetingLiveWindow()
        XCTAssertEqual(after, .inactive)
    }

    // MARK: - Helpers

    private func seedActiveRecording(in store: MeetingStore, title: String) async throws -> MeetingID {
        let meetingID = MeetingID()
        let directory = "Audio/\(meetingID.rawValue.uuidString)"
        let meeting = Meeting(
            id: meetingID,
            title: title,
            startedAt: startedAt,
            endedAt: nil,
            language: nil,
            audioDirectory: directory,
            lifecycleState: .recording)
        let asset = AudioAsset(
            meetingID: meetingID,
            channel: .microphone,
            role: .capture,
            relativePath: AudioCapturePath.stagingRelativePath(directory: directory, channel: .microphone),
            healthStatus: .pending)
        try await store.beginRecording(meeting, assets: [asset])
        return meetingID
    }

    func testCombiningMarkSpeakerLabelRespectsSQLiteUnicodeScalarLimit() async throws {
        let store = try MeetingStore.inMemory()
        try await store.setMCPLiveWindowEnabled(true)
        let meetingID = try await seedActiveRecording(in: store, title: "Unicode Check")

        // 150 grapheme clusters = 300 Unicode scalars; SQLite length() counts scalars.
        let longLabel = String(repeating: "e\u{0301}", count: 150)
        try await store.syncLiveRecordingCaptions(
            [LiveTimelineTurn(startTime: 10, speakerLabel: longLabel, text: "Still stored cleanly.")],
            for: meetingID)

        let window = try await store.activeMeetingLiveWindow()
        guard case .active(let snapshot) = window else {
            return XCTFail("expected active window")
        }
        XCTAssertEqual(snapshot.turns.count, 1)
        XCTAssertLessThanOrEqual(snapshot.turns[0].speakerLabel.unicodeScalars.count, 200)
    }

    func testMcpCommandRejectsMalformedFlagsAndExitsOneOnUnreadableDatabase() async {
        XCTAssertThrowsError(try McpCommand.parseDatabasePath(["--db"]))
        XCTAssertThrowsError(try McpCommand.parseDatabasePath(["--db", ""]))
        XCTAssertThrowsError(try McpCommand.parseDatabasePath(["--bogus"]))
        XCTAssertEqual(try? McpCommand.parseDatabasePath(["--db", "/tmp/a.sqlite"]), "/tmp/a.sqlite")

        let platform = CLIPlatformDependencies()
        let usageStatus = await McpCommand.execute(["--db"], platform: platform)
        XCTAssertEqual(usageStatus, 64)

        let unknownStatus = await McpCommand.execute(["--bogus"], platform: platform)
        XCTAssertEqual(unknownStatus, 64)

        let openFailureStatus = await McpCommand.execute(
            ["--db", "/dev/null/unreadable.sqlite"], platform: platform)
        XCTAssertEqual(openFailureStatus, 1)
    }

    private func makeServer(store: MeetingStore, now: Date) -> MCPServer {
        let reader = ReadActiveMeetingSnapshot.local(
            store: store,
            now: { now },
            timeZone: utc)
        let tools = MeetingToolbox.tools(
            library: .local(store: store),
            ask: AskMeetings(
                retrieval: EmptyRetriever(),
                answering: EmptyAnswerer()),
            activeMeetingWindow: reader)
        return MCPServer(instructions: MeetingToolbox.serverInstructions, tools: tools)
    }

    private func callSnapshotTool(
        on server: MCPServer,
        arguments: [String: Any]
    ) async throws -> String {
        let result = try await callSnapshotRaw(on: server, arguments: arguments)
        XCTAssertEqual(result["isError"] as? Bool, false)
        let content = try XCTUnwrap(result["content"] as? [[String: Any]])
        return try XCTUnwrap(content.first?["text"] as? String)
    }

    private func callSnapshotRaw(
        on server: MCPServer,
        arguments: [String: Any]
    ) async throws -> [String: Any] {
        let request: [String: Any] = [
            "jsonrpc": "2.0",
            "id": 1,
            "method": "tools/call",
            "params": [
                "name": "get_active_meeting_snapshot",
                "arguments": arguments
            ]
        ]
        let lineData = try JSONSerialization.data(withJSONObject: request)
        let line = try XCTUnwrap(String(data: lineData, encoding: .utf8))
        let rawResponse = await server.handleLine(line)
        let responseLine = try XCTUnwrap(rawResponse)
        let envelope = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(responseLine.utf8)) as? [String: Any])
        return try XCTUnwrap(envelope["result"] as? [String: Any])
    }
}

private struct EmptyRetriever: AskMeetingRetrieving {
    func search(query: String, limit: Int) async throws -> [AskSearchResult] { [] }
    func retrieve(question: String, limit: Int) async throws -> [AskCitation] { [] }
}

private struct EmptyAnswerer: AskMeetingAnswering {
    func answer(question: String, citations: [AskCitation]) async throws -> String? { nil }
}
