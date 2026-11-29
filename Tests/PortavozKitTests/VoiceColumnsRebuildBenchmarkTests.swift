import Foundation
import GRDB
import PortavozCore
@testable import StorageKit
import XCTest

/// The first strip rebuild after an upgrade drops the cache: every library row
/// asks for its strip, in the store's rebuild chunks. Set
/// PORTAVOZ_VOICE_COLUMNS_REBUILD_BENCHMARK=1 for the 10 000-meeting library.
final class VoiceColumnsRebuildBenchmarkTests: XCTestCase {
    func testAnUpgradedLibraryRebuildsInBoundedWrites() async throws {
        let report = try await measure(meetings: 60, segmentsPerMeeting: 40)
        XCTAssertEqual(report.built, 60)
        let chunk = MeetingStore.voiceColumnsRebuildChunk
        XCTAssertEqual(report.writes, [50, 10].reduce(0) { $0 + ($1 + chunk - 1) / chunk })
    }

    func testTenThousandMeetingLibrary() async throws {
        guard ProcessInfo.processInfo.environment["PORTAVOZ_VOICE_COLUMNS_REBUILD_BENCHMARK"] == "1" else {
            throw XCTSkip("Set PORTAVOZ_VOICE_COLUMNS_REBUILD_BENCHMARK=1 to measure the 10 000-meeting rebuild.")
        }
        let report = try await measure(meetings: 10_000, segmentsPerMeeting: 300)
        print("""
            voice-columns-rebuild meetings=10000 segmentsPerMeeting=300 \
            chunk=\(MeetingStore.voiceColumnsRebuildChunk) writes=\(report.writes) \
            totalSeconds=\(String(format: "%.1f", report.total)) \
            p50Ms=\(String(format: "%.1f", report.percentile(0.5) * 1_000)) \
            p95Ms=\(String(format: "%.1f", report.percentile(0.95) * 1_000)) \
            maxMs=\(String(format: "%.1f", (report.holds.max() ?? 0) * 1_000))
            """)
        XCTAssertEqual(report.built, 10_000)
        XCTAssertLessThan(report.percentile(0.95), 0.25, "one rebuild write must stay inside the interactive budget")
    }

    private struct Report {
        var holds: [TimeInterval] = []
        var built = 0
        var total: TimeInterval = 0
        var writes: Int { holds.count }

        func percentile(_ fraction: Double) -> TimeInterval {
            let sorted = holds.sorted()
            guard !sorted.isEmpty else { return 0 }
            return sorted[min(sorted.count - 1, Int(Double(sorted.count) * fraction))]
        }
    }

    /// Seeds a file library without cached strips, the state v66 leaves, then
    /// asks for every strip in the Library adapter's chunks of 50.
    private func measure(meetings: Int, segmentsPerMeeting: Int) async throws -> Report {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("portavoz-voice-rebuild-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try MeetingStore(databaseURL: root.appendingPathComponent("portavoz.sqlite"))
        let ids = (0..<meetings).map { _ in MeetingID() }
        try await store.database.write { db in
            let now = Date()
            let meeting = try db.makeStatement(sql: """
                INSERT INTO meeting (id, title, startedAt, endedAt, retention, createdAt, updatedAt)
                VALUES (?, 'Weekly', ?, ?, 'keep', ?, ?)
                """)
            let speaker = try db.makeStatement(sql: """
                INSERT INTO speaker (id, meetingID, label, isMe, createdAt, updatedAt) VALUES (?, ?, ?, ?, ?, ?)
                """)
            let segment = try db.makeStatement(sql: """
                INSERT INTO segment
                    (id, meetingID, speakerID, channel, text, startTime, endTime, isFinal, createdAt, updatedAt)
                VALUES (?, ?, ?, ?, 'a line of ordinary meeting speech', ?, ?, 1, ?, ?)
                """)
            for id in ids {
                let key = id.rawValue.uuidString
                let me = UUID().uuidString
                let other = UUID().uuidString
                try meeting.execute(arguments: [key, now, now.addingTimeInterval(2_700), now, now])
                try speaker.execute(arguments: [me, key, "Me", true, now, now])
                try speaker.execute(arguments: [other, key, "S1", false, now, now])
                for index in 0..<segmentsPerMeeting {
                    let start = Double(index) * 9
                    let mine = index % 3 == 0
                    try segment.execute(arguments: [
                        UUID().uuidString, key, mine ? me : other, mine ? "microphone" : "system",
                        start, start + 8, now, now,
                    ])
                }
            }
        }
        var report = Report()
        let clock = ContinuousClock()
        let started = clock.now
        for start in stride(from: 0, to: ids.count, by: 50) {
            let chunk = Array(ids[start..<min(ids.count, start + 50)])
            let strips = try await store.voiceColumns(for: chunk, recordingRebuildHolds: { report.holds.append($0) })
            report.built += strips.count
        }
        report.total = (clock.now - started) / .seconds(1)
        return report
    }
}
