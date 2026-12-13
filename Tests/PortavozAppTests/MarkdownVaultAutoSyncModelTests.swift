import Foundation
import PortavozCore
import StorageKit
import XCTest

@testable import PortavozTestSupport
@testable import portavoz_app

@MainActor
final class MarkdownVaultAutoSyncModelTests: XCTestCase {
    func testAutomaticSyncQueuedDuringAPassStaysLimited() async throws {
        let store = try MeetingStore.inMemory()
        for index in 0..<8 {
            try await store.save(Meeting(
                title: "Meeting \(index)",
                startedAt: Date(timeIntervalSince1970: TimeInterval(index * 100)),
                lifecycleState: .ready))
        }
        let defaults = makeIsolatedDefaults().defaults
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("MarkdownVaultAutoSyncModelTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        let model = MarkdownVaultAutoSyncModel(store: store, defaults: defaults)
        model.chooseFolder(folder)
        model.isEnabled = true

        let firstPass = Task { await model.syncRecentCompletedMeetings(limit: 2) }
        await waitUntilSyncing(model)
        await model.syncRecentCompletedMeetings(limit: 3)
        await firstPass.value

        // The queued pass ran (3, not the first pass's 2) and stayed limited (not 8).
        XCTAssertEqual(model.lastSyncedCount, 3)
        XCTAssertEqual(try exportedFileCount(in: folder), 3)
    }

    func testAutomaticSyncQueuedDuringSyncNowStopsWhenAutoSyncIsTurnedOff() async throws {
        let store = try MeetingStore.inMemory()
        for index in 0..<8 {
            try await store.save(Meeting(
                title: "Meeting \(index)",
                startedAt: Date(timeIntervalSince1970: TimeInterval(index * 100)),
                lifecycleState: .ready))
        }
        let defaults = makeIsolatedDefaults().defaults
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("MarkdownVaultAutoSyncModelTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        let model = MarkdownVaultAutoSyncModel(store: store, defaults: defaults)
        model.chooseFolder(folder)
        model.isEnabled = true

        let syncNow = Task { await model.syncNow() }
        await waitUntilSyncing(model)
        await model.syncRecentCompletedMeetings(limit: 5)
        model.isEnabled = false
        await syncNow.value

        XCTAssertEqual(model.lastSyncedCount, 8, "the queued automatic pass must not run")
    }

    private func waitUntilSyncing(_ model: MarkdownVaultAutoSyncModel) async {
        var yields = 0
        while !model.isSyncing, yields < 1_000 {
            await Task.yield()
            yields += 1
        }
        XCTAssertTrue(model.isSyncing)
    }

    private func exportedFileCount(in folder: URL) throws -> Int {
        try FileManager.default.contentsOfDirectory(atPath: folder.path)
            .filter { $0.hasSuffix(".md") }
            .count
    }
}
