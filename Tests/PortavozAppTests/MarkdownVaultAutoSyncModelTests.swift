import Foundation
import PortavozCore
import StorageKit
import XCTest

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
        let suiteName = "MarkdownVaultAutoSyncModelTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent(suiteName, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        let model = MarkdownVaultAutoSyncModel(store: store, defaults: defaults)
        model.chooseFolder(folder)
        model.isEnabled = true

        let firstPass = Task { await model.syncRecentCompletedMeetings(limit: 3) }
        var yields = 0
        while !model.isSyncing, yields < 1_000 {
            await Task.yield()
            yields += 1
        }
        XCTAssertTrue(model.isSyncing)
        await model.syncRecentCompletedMeetings(limit: 3)
        await firstPass.value

        XCTAssertEqual(model.lastSyncedCount, 3)
    }
}
