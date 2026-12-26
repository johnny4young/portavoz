import Foundation
import PortavozCore
import SQLite3
import XCTest

@testable import portavoz_app
@testable import StorageKit

@MainActor
final class AppLaunchModelTests: XCTestCase {
    func testFailureProducesContentFreeDiagnosticWithoutConstructingNormalUI() async throws {
        let workspace = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: workspace) }
        let databaseURL = workspace.appendingPathComponent(
            "private-person-name-secret.sqlite")
        try Data("private transcript phrase".utf8).write(to: databaseURL)
        let rawMessage = "raw failure with /Users/private/person and transcript"
        let timestamp = Date(timeIntervalSince1970: 1_790_000_000)
        let model = AppLaunchModel(
            arguments: ["Portavoz", "-use-temp-store"],
            environment: ["PORTAVOZ_UI_TEST_DATABASE_PATH": databaseURL.path],
            now: { timestamp },
            servicesFactory: { throw LaunchTestError(message: rawMessage) })

        guard case let .databaseUnavailable(failure) = model.phase else {
            return XCTFail("Expected the recovery phase")
        }
        XCTAssertTrue(failure.databaseFilePresent)
        XCTAssertEqual(failure.databaseFileBytes, 25)
        XCTAssertNil(model.services)

        let data = try model.diagnosticData(for: failure, generatedAt: timestamp)
        let json = try XCTUnwrap(String(data: data, encoding: .utf8))
        XCTAssertFalse(json.contains(databaseURL.path))
        XCTAssertFalse(json.contains(databaseURL.lastPathComponent))
        XCTAssertFalse(json.contains(rawMessage))
        XCTAssertFalse(json.contains("private transcript phrase"))
        XCTAssertTrue(json.contains(#""authority" : "system""#))
        XCTAssertTrue(json.contains(#""filePresent" : true"#))
    }

    func testRetryCanReplaceFailureWithOneCompleteServiceGraph() async throws {
        let workspace = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: workspace) }
        let databaseURL = workspace.appendingPathComponent("retry.sqlite")
        let arguments = ["Portavoz", "-use-temp-store"]
        let environment = ["PORTAVOZ_UI_TEST_DATABASE_PATH": databaseURL.path]
        var attempts = 0
        let model = AppLaunchModel(
            arguments: arguments,
            environment: environment,
            servicesFactory: {
                attempts += 1
                if attempts == 1 {
                    throw LaunchTestError(message: "first attempt")
                }
                return try AppServices(
                    arguments: arguments,
                    environment: environment)
            })
        XCTAssertNil(model.services)

        await model.retry()

        XCTAssertEqual(attempts, 2)
        XCTAssertNotNil(model.services)
        guard case .ready = model.phase else {
            return XCTFail("Expected retry to publish the complete service graph")
        }
    }

    func testDiagnosticExportIsPrivateAndTracksOnlyBoundedState() async throws {
        let workspace = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: workspace) }
        let databaseURL = workspace.appendingPathComponent("failed.sqlite")
        try Data("not user content".utf8).write(to: databaseURL)
        let destination = workspace.appendingPathComponent("diagnostics.json")
        try Data("stale diagnostics".utf8).write(to: destination)
        let model = AppLaunchModel(
            arguments: ["Portavoz", "-use-temp-store"],
            environment: ["PORTAVOZ_UI_TEST_DATABASE_PATH": databaseURL.path],
            servicesFactory: { throw LaunchTestError(message: "private raw error") })

        await model.exportDiagnostics(to: destination)

        XCTAssertEqual(model.diagnosticsState, .succeeded)
        XCTAssertEqual(try permissions(of: destination), 0o600)
        let exported = try String(contentsOf: destination, encoding: .utf8)
        XCTAssertFalse(exported.contains(databaseURL.path))
        XCTAssertFalse(exported.contains("private raw error"))
        XCTAssertFalse(exported.contains("stale diagnostics"))
        let leavesHiddenStage = try FileManager.default.contentsOfDirectory(
            at: workspace,
            includingPropertiesForKeys: nil).contains {
            $0.lastPathComponent.hasPrefix(".portavoz-launch-diagnostics-")
        }
        XCTAssertFalse(leavesHiddenStage)
    }

    func testSimulatedOpenFailureRequiresDisposableStore() async {
        let production = AppStorageIsolationPolicy(
            arguments: ["Portavoz", "-simulate-database-open-failure"])
        let disposable = AppStorageIsolationPolicy(
            arguments: [
                "Portavoz", "-use-temp-store",
                "-simulate-database-open-failure"
            ])

        XCTAssertFalse(production.simulatesDatabaseOpenFailure)
        XCTAssertTrue(disposable.simulatesDatabaseOpenFailure)
    }

    func testImplicitDisposableDatabaseIdentityDoesNotDriftAcrossRetry() async throws {
        let model = AppLaunchModel(
            arguments: ["Portavoz", "-use-temp-store"],
            environment: [:],
            servicesFactory: { throw LaunchTestError(message: "failure") })
        guard case let .databaseUnavailable(firstFailure) = model.phase else {
            return XCTFail("Expected a failed launch")
        }

        await model.retry()

        guard case let .databaseUnavailable(secondFailure) = model.phase else {
            return XCTFail("Expected retry to preserve the failed state")
        }
        XCTAssertEqual(secondFailure.databaseURL, firstFailure.databaseURL)
    }

    func testDefaultLaunchOpensMeetingStoreOffMainActorAndReachesReady() async throws {
        let workspace = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: workspace) }
        let databaseURL = workspace.appendingPathComponent("async-launch.sqlite")
        let model = AppLaunchModel(
            arguments: ["Portavoz", "-use-temp-store"],
            environment: ["PORTAVOZ_UI_TEST_DATABASE_PATH": databaseURL.path])

        guard case .opening = model.phase else {
            return XCTFail(
                "Expected default launch to return immediately in .opening while SQLite migrates off MainActor")
        }

        let deadline = ContinuousClock.now + .seconds(5)
        while ContinuousClock.now < deadline {
            if case .ready = model.phase { break }
            try await Task.sleep(for: .milliseconds(10))
        }

        guard case let .ready(services) = model.phase else {
            return XCTFail("Expected async store open to publish .ready")
        }
        XCTAssertTrue(PortavozAppDelegate.services === services)
    }

    func testLaunchCheckpointsLeftoverDeletedTextInWALOffMainActor() async throws {
        let workspace = try temporaryDirectory()
        let openDir = workspace.appendingPathComponent("open", isDirectory: true)
        let leftDir = workspace.appendingPathComponent("left", isDirectory: true)
        let manager = FileManager.default
        try manager.createDirectory(at: openDir, withIntermediateDirectories: true)
        try manager.createDirectory(at: leftDir, withIntermediateDirectories: true)

        let openDatabaseURL = openDir.appendingPathComponent("portavoz.sqlite")
        let leftDatabaseURL = leftDir.appendingPathComponent("portavoz.sqlite")
        let token = "walleftovertoken582"
        let tokenBytes = Data(token.utf8)

        let keptMeeting = Meeting(title: "Kept meeting after launch checkpoint", startedAt: Date())
        let secretMeeting = Meeting(title: token, startedAt: Date())

        let openStore = try MeetingStore(databaseURL: openDatabaseURL)
        try await openStore.save(keptMeeting)

        var readerDB: OpaquePointer?
        XCTAssertEqual(
            sqlite3_open_v2(openDatabaseURL.path, &readerDB, SQLITE_OPEN_READONLY, nil),
            SQLITE_OK)
        defer {
            if let readerDB {
                sqlite3_exec(readerDB, "ROLLBACK", nil, nil, nil)
                sqlite3_close(readerDB)
            }
            try? openStore.database.close()
        }
        XCTAssertEqual(sqlite3_exec(readerDB, "BEGIN; SELECT COUNT(*) FROM meeting;", nil, nil, nil), SQLITE_OK)

        try await openStore.save(secretMeeting)
        try await openStore.delete(secretMeeting.id)
        try await openStore.purge(secretMeeting.id)

        // Copy only .sqlite and -wal (simulating abrupt exit before checkpoint).
        try manager.copyItem(at: openDatabaseURL, to: leftDatabaseURL)
        try manager.copyItem(
            atPath: openDatabaseURL.path + "-wal",
            toPath: leftDatabaseURL.path + "-wal")

        let walBefore = try Data(contentsOf: URL(fileURLWithPath: leftDatabaseURL.path + "-wal"))
        XCTAssertNotNil(walBefore.range(of: tokenBytes), "Fixture must trap deleted token in -wal")

        let model = AppLaunchModel(
            arguments: ["Portavoz", "-use-temp-store"],
            environment: ["PORTAVOZ_UI_TEST_DATABASE_PATH": leftDatabaseURL.path])

        var launchedServices: AppServices?
        defer {
            try? launchedServices?.store.database.close()
            PortavozAppDelegate.services = nil
            try? manager.removeItem(at: workspace)
        }

        let readyDeadline = ContinuousClock.now + .seconds(5)
        while ContinuousClock.now < readyDeadline {
            if case let .ready(services) = model.phase {
                launchedServices = services
                break
            }
            try await Task.sleep(for: .milliseconds(10))
        }
        let services = try XCTUnwrap(launchedServices, "Expected launch to reach .ready")

        let walPath = leftDatabaseURL.path + "-wal"
        let checkpointDeadline = ContinuousClock.now + .seconds(5)
        var walSize: UInt64 = .max
        while ContinuousClock.now < checkpointDeadline {
            if let size = (try? manager.attributesOfItem(atPath: walPath)[.size] as? NSNumber)?.uint64Value {
                walSize = size
                if walSize == 0 { break }
            }
            try await Task.sleep(for: .milliseconds(25))
        }

        XCTAssertEqual(walSize, 0, "Launch checkpoint should truncate leftover -wal to 0 bytes")
        let walAfter = try Data(contentsOf: URL(fileURLWithPath: walPath))
        let dbAfter = try Data(contentsOf: leftDatabaseURL)
        XCTAssertNil(walAfter.range(of: tokenBytes), "Deleted token must not remain in -wal")
        XCTAssertNil(dbAfter.range(of: tokenBytes), "Deleted token must not remain in .sqlite")
        let meetings = try await services.store.meetings()
        XCTAssertEqual(meetings.map(\.id), [keptMeeting.id])
    }

    func testAttachedReaderAtLaunchDoesNotStallReadyOrInitialReads() async throws {
        let workspace = try temporaryDirectory()
        let manager = FileManager.default
        let databaseURL = workspace.appendingPathComponent("reader-attached.sqlite")
        let keptMeeting = Meeting(title: "Readable with attached reader", startedAt: Date())

        let seedStore = try MeetingStore(databaseURL: databaseURL)
        try await seedStore.save(keptMeeting)

        var readerDB: OpaquePointer?
        XCTAssertEqual(
            sqlite3_open_v2(databaseURL.path, &readerDB, SQLITE_OPEN_READONLY, nil),
            SQLITE_OK)
        XCTAssertEqual(sqlite3_exec(readerDB, "BEGIN; SELECT COUNT(*) FROM meeting;", nil, nil, nil), SQLITE_OK)
        try seedStore.database.close()

        var launchedServices: AppServices?
        defer {
            if let readerDB {
                sqlite3_exec(readerDB, "ROLLBACK", nil, nil, nil)
                sqlite3_close(readerDB)
            }
            try? launchedServices?.store.database.close()
            PortavozAppDelegate.services = nil
            try? manager.removeItem(at: workspace)
        }

        let start = ContinuousClock.now
        let model = AppLaunchModel(
            arguments: ["Portavoz", "-use-temp-store"],
            environment: ["PORTAVOZ_UI_TEST_DATABASE_PATH": databaseURL.path])

        let readyDeadline = ContinuousClock.now + .seconds(5)
        while ContinuousClock.now < readyDeadline {
            if case let .ready(services) = model.phase {
                launchedServices = services
                break
            }
            try await Task.sleep(for: .milliseconds(10))
        }
        let services = try XCTUnwrap(launchedServices, "Expected launch to reach .ready")
        let meetings = try await services.store.meetings()
        let elapsed = ContinuousClock.now - start

        XCTAssertLessThan(elapsed, .milliseconds(1_500))
        XCTAssertEqual(meetings.map(\.id), [keptMeeting.id])
    }

    private func temporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(
            "PortavozLaunchModel-\(UUID().uuidString)",
            isDirectory: true)
        try FileManager.default.createDirectory(
            at: url,
            withIntermediateDirectories: false)
        return url
    }

    private func permissions(of url: URL) throws -> Int {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        return (attributes[.posixPermissions] as? NSNumber)?.intValue ?? -1
    }
}

private struct LaunchTestError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}
