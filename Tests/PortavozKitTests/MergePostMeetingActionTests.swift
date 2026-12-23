import ApplicationKit
import AudioPlaybackKit
import AVFoundation
import Foundation
import GRDB
import PortavozCore
import XCTest
@testable import PortavozTestSupport
@testable import StorageKit

/// Real imports, summaries and merges over one library: the post-meeting action
/// runs at most once for everything a merged meeting is made of.
final class MergePostMeetingActionTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_790_000_000)

    private enum Part { case imported, recorded, recordedAndRan }

    func testAMergedMeetingRunsTheActionAtMostOnceInTotal() async throws {
        let cases: [(parts: [Part], runs: Int)] = [
            ([.imported, .imported], 0),
            ([.imported, .recorded], 0),
            ([.imported, .recordedAndRan], 1),
            ([.recorded, .imported], 1),
            ([.recordedAndRan, .imported], 1),
            ([.recorded, .recordedAndRan], 1),
            ([.recordedAndRan, .recorded], 1)
        ]
        for (parts, runs) in cases {
            let queue = try SummaryQueue()
            defer { queue.fixture.remove() }
            let earlier = try await make(parts[0], at: 0, in: queue)
            let later = try await make(parts[1], at: 100, in: queue)
            let merged = try await merge(earlier, later, in: queue)
            XCTAssertEqual(merged, earlier)
            let actions = await queue.capabilities.actionMeetingIDs()
            XCTAssertEqual(actions.count, runs, "\(parts)")
        }
    }

    func testARunAbsorbedByAnImportStillCountsInTheNextMerge() async throws {
        let queue = try SummaryQueue()
        defer { queue.fixture.remove() }
        let first = try await make(.recorded, at: 0, in: queue)
        let imported = try await make(.imported, at: 100, in: queue)
        let last = try await make(.recordedAndRan, at: 200, in: queue)
        let merged = try await merge(imported, last, in: queue)
        _ = try await merge(first, merged, in: queue)
        let actions = await queue.capabilities.actionMeetingIDs()
        XCTAssertEqual(actions, [last])
    }

    func testAMergedImportWritesItsFirstSummaryWithItsStoredPreferencesAndPurgeErasesThem() async throws {
        let queue = try SummaryQueue()
        defer { queue.fixture.remove() }
        let store = queue.fixture.store
        let imported = try await make(.imported, at: 0, in: queue, planner: NoImportSummary())
        let later = try await make(.recordedAndRan, at: 100, in: queue)
        _ = try await merge(imported, later, in: queue)

        let jobs = try await store.processingJobs(for: imported)
        XCTAssertFalse(jobs.contains { $0.kind == .audioImport }, "the merge drops the import's own rows")
        let request = await queue.provider.requests().last
        XCTAssertEqual(request?.meetingID, imported)
        XCTAssertEqual(request?.targetLanguage, "es")
        XCTAssertEqual(request?.glossary, ["C++", "café"])

        for id in [imported, later] {
            try await store.delete(id)
            try await store.purge(id)
        }
        let left = try await events(in: store)
        XCTAssertEqual(left, 0)
    }

    func testImportsFromBeforeTheirRowExistedKeepTheirRuleAndPreferences() async throws {
        // Earlier versions left no row, or a plain claim when they ran the action.
        let olderRows = [
            "DELETE FROM outboxEvent",
            "UPDATE outboxEvent SET kind = 'post-meeting-action', payloadJSON = '{}', attempts = 1"
        ]
        for sql in olderRows {
            let queue = try SummaryQueue()
            defer { queue.fixture.remove() }
            let store = queue.fixture.store
            let earlier = try await make(.imported, at: 0, in: queue, planner: NoImportSummary())
            let later = try await make(.imported, at: 100, in: queue, planner: NoImportSummary())
            try await store.database.write { db in try db.execute(sql: sql) }
            _ = try await merge(earlier, later, in: queue)

            let request = await queue.provider.requests().last
            XCTAssertEqual(request?.targetLanguage, "es", sql)
            XCTAssertEqual(request?.glossary, ["C++", "café"], sql)
            let actions = await queue.capabilities.actionMeetingIDs()
            XCTAssertTrue(actions.isEmpty, sql)
            let kept = try await store.audioImportPreferences(for: later)
            XCTAssertEqual(kept?.vocabulary, ["C++", "café"], sql)
            let rows = try await events(in: store)
            XCTAssertEqual(rows, 2, sql)
        }
    }

    func testTheStoredPreferencesNeverReachAnotherMac() async throws {
        let queue = try SummaryQueue()
        defer { queue.fixture.remove() }
        let store = queue.fixture.store
        let imported = try await make(.imported, at: 0, in: queue)
        let own = try await events(in: store)
        XCTAssertEqual(own, 1)
        let pending = try await store.pendingMeetingSyncChange(for: imported)
        let envelope = try await store.meetingSyncEnvelope(for: XCTUnwrap(pending), sourceDeviceID: UUID())
        let sent = String(describing: envelope)
        XCTAssertTrue(sent.contains("Don’t send 2."), "the transcript is what travels")
        XCTAssertFalse(sent.contains("C++"))

        let other = try MeetingStore.inMemory()
        try await store.sendMeetings(to: other)
        let received = try await other.detail(imported)
        XCTAssertNotNil(received)
        let copied = try await events(in: other)
        XCTAssertEqual(copied, 0)
    }

    private func events(in store: MeetingStore) async throws -> Int {
        try await store.database.read { db in try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM outboxEvent") ?? 0 }
    }

    private func make(
        _ part: Part, at offset: TimeInterval, in queue: SummaryQueue,
        planner: (any ImportSummaryPlanning)? = nil
    ) async throws -> MeetingID {
        let recordedAt = start.addingTimeInterval(offset)
        guard part != .imported else {
            try FileManager.default.removeItem(at: queue.fixture.source)
            try writeSecondOfAudio(to: queue.fixture.source)
            // An import is dated by the end of its file.
            try FileManager.default.setAttributes(
                [.modificationDate: recordedAt.addingTimeInterval(1)], ofItemAtPath: queue.fixture.source.path)
            let input = try await queue.fixture.admit(summary: .fixed(.spanish))
            try await queue.importAll(at: start, planner: planner)
            _ = await queue.drain(at: start)
            return input.meetingID
        }
        let directory = "Audio/\(UUID().uuidString)"
        let folder = queue.fixture.root.appendingPathComponent(directory, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try writeSecondOfAudio(to: folder.appendingPathComponent("system.caf"))
        let meeting = Meeting(
            title: "Recorded", startedAt: recordedAt, endedAt: recordedAt.addingTimeInterval(1), language: "en",
            audioDirectory: directory, lifecycleState: .ready)
        try await queue.fixture.store.save(meeting)
        try await queue.fixture.store.save([TranscriptSegment(
            meetingID: meeting.id, channel: .system, text: "We ship on Friday.", language: "en",
            startTime: 0, endTime: 1, isFinal: true)])
        if part == .recordedAndRan { try await writeSummary(of: meeting.id, in: queue) }
        return meeting.id
    }

    /// Merges and writes the summary the app queues for the merged meeting.
    private func merge(_ first: MeetingID, _ second: MeetingID, in queue: SummaryQueue) async throws -> MeetingID {
        let result = try await MergeMeetings(
            store: queue.fixture.store,
            resolver: TestAudioResolver(root: queue.fixture.root),
            audioRoot: TestAudioRoot(root: queue.fixture.root),
            playbackLeases: MeetingAudioPlaybackLeaseRegistry(),
            directoryLock: MeetingAudioDirectoryLock(),
            storageMutex: RecordingStorageOperationMutex(),
            syncExposure: { .meetings([]) }
        ).execute(MergeMeetingsRequest(firstMeetingID: first, secondMeetingID: second))
        XCTAssertNotNil(result.newAudioDirectory)
        try await writeSummary(of: result.targetMeetingID, in: queue)
        return result.targetMeetingID
    }

    private func writeSummary(of id: MeetingID, in queue: SummaryQueue) async throws {
        let written = await queue.provider.requests().count
        let queued = try await queue.workflow(at: start, store: queue.fixture.store).requeueSummary(for: id)
        XCTAssertTrue(queued)
        _ = await queue.drain(at: start)
        let requests = await queue.provider.requests()
        XCTAssertEqual(requests.count, written + 1)
    }

    private func writeSecondOfAudio(to url: URL) throws {
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1))
        let file = try AVAudioFile(forWriting: url, settings: format.settings)
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 16_000))
        buffer.frameLength = 16_000
        try file.write(from: buffer)
    }
}
