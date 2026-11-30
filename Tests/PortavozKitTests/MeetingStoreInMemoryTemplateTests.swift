import Foundation
import GRDB
import PortavozCore
@testable import StorageKit
import XCTest

final class MeetingStoreInMemoryTemplateTests: XCTestCase {
    func testClonedInMemoryStoresAreIsolatedAndSupportForeignKeysFTSAndTriggers() async throws {
        let beforeStoreA = Date().addingTimeInterval(-1)
        let storeA = try MeetingStore.inMemory()
        let storeB = try MeetingStore.inMemory()

        let foreignKeysEnabled = try await storeA.database.read { db in
            try Int.fetchOne(db, sql: "PRAGMA foreign_keys")
        }
        let trackingStartedAt = try await storeB.database.read { db in
            try Date.fetchOne(
                db,
                sql: "SELECT trackingStartedAt FROM privacyReceiptCoverage WHERE id = ?",
                arguments: ["meeting-content-egress"])
        }
        XCTAssertEqual(foreignKeysEnabled, 1, "cloned in-memory stores must enforce foreign keys")
        XCTAssertNotNil(trackingStartedAt)
        if let trackingStartedAt {
            XCTAssertGreaterThanOrEqual(trackingStartedAt, beforeStoreA)
        }

        let meeting = Meeting(title: "Template Isolation Check", startedAt: Date())
        let segment = TranscriptSegment(
            meetingID: meeting.id,
            channel: .microphone,
            text: "Unique quantum verification token alpha99",
            startTime: 0,
            endTime: 5,
            isFinal: true)
        try await storeA.save(meeting)
        try await storeA.save([segment])

        let hitsA = try await storeA.search("alpha99")
        let hitsB = try await storeB.search("alpha99")
        let meetingsB = try await storeB.meetings()

        XCTAssertEqual(hitsA.count, 1)
        XCTAssertTrue(hitsB.isEmpty, "FTS state must never leak between cloned in-memory stores")
        XCTAssertTrue(meetingsB.isEmpty, "meetings written to storeA must never appear in storeB")
    }

    func testConcurrentInMemoryStoreCloningIsSafeAndIsolated() async throws {
        try await withThrowingTaskGroup(of: Int.self) { group in
            for idx in 0..<12 {
                group.addTask {
                    let store = try MeetingStore.inMemory()
                    let meeting = Meeting(title: "Concurrent \(idx)", startedAt: Date())
                    try await store.save(meeting)
                    return try await store.meetings().count
                }
            }
            var counts: [Int] = []
            for try await count in group {
                counts.append(count)
            }
            XCTAssertEqual(counts.count, 12)
            XCTAssertTrue(counts.allSatisfy { $0 == 1 })
        }
    }
}
