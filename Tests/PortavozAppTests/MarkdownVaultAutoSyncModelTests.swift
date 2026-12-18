import Foundation
import PortavozCore
import StorageKit
import XCTest

@testable import PortavozTestSupport
@testable import portavoz_app

@MainActor
final class MarkdownVaultAutoSyncModelTests: XCTestCase {
    func testVaultSyncIsProWhenTurnedOnAndWhenItRuns() async throws {
        let model = MarkdownVaultAutoSyncModel(store: try MeetingStore.inMemory(), defaults: makeIsolatedDefaults().defaults)
        let gate = RecordingProAccessGate()
        gate.allows = false
        model.proAccess = gate

        model.isEnabled = true
        XCTAssertFalse(model.isEnabled)

        gate.allows = true
        model.isEnabled = true
        XCTAssertTrue(model.isEnabled)
        gate.allows = false
        model.enforcePro()
        XCTAssertFalse(model.isEnabled)
        XCTAssertEqual(gate.requests.first?.spends, true, "turning sync on spends the taste")
        XCTAssertEqual(gate.requests.last?.spends, false, "a background check never spends it")
    }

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

        let gate = SyncPassGate()
        let model = MarkdownVaultAutoSyncModel(
            store: store,
            defaults: defaults,
            onPassStarted: gate.pauseFirstPass)
        model.chooseFolder(folder)
        model.isEnabled = true

        let firstPass = Task { await model.syncRecentCompletedMeetings(limit: 2) }
        await gate.waitUntilPaused()
        XCTAssertTrue(model.isSyncing)
        await model.syncRecentCompletedMeetings(limit: 3)
        gate.release()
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

        let gate = SyncPassGate()
        let model = MarkdownVaultAutoSyncModel(
            store: store,
            defaults: defaults,
            onPassStarted: gate.pauseFirstPass)
        model.chooseFolder(folder)
        model.isEnabled = true

        let syncNow = Task { await model.syncNow() }
        await gate.waitUntilPaused()
        XCTAssertTrue(model.isSyncing)
        await model.syncRecentCompletedMeetings(limit: 5)
        model.isEnabled = false
        gate.release()
        await syncNow.value

        XCTAssertEqual(model.lastSyncedCount, 8, "the queued automatic pass must not run")
    }

    private func exportedFileCount(in folder: URL) throws -> Int {
        try FileManager.default.contentsOfDirectory(atPath: folder.path)
            .filter { $0.hasSuffix(".md") }
            .count
    }
}

@MainActor
private final class SyncPassGate {
    private var paused = false
    private var hasPausedOnce = false
    private var pauseWaiter: CheckedContinuation<Void, Never>?
    private var releaseWaiter: CheckedContinuation<Void, Never>?

    func pauseFirstPass() async {
        guard !hasPausedOnce else { return }
        hasPausedOnce = true
        paused = true
        pauseWaiter?.resume()
        pauseWaiter = nil
        await withCheckedContinuation { continuation in
            releaseWaiter = continuation
        }
    }

    func waitUntilPaused() async {
        if paused { return }
        await withCheckedContinuation { continuation in
            pauseWaiter = continuation
        }
    }

    func release() {
        releaseWaiter?.resume()
        releaseWaiter = nil
    }
}
