import Foundation
import PortavozCore
import StorageKit
import XCTest

@testable import portavoz_app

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

    func testServicesReadyProbeIsWrittenOnlyWhenTheDatabaseOpens() async throws {
        let workspace = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: workspace) }
        for (name, extraArguments, isWritten) in [
            ("opened", [], true),
            ("failed", ["-simulate-database-open-failure"], false),
        ] {
            let marker = workspace.appendingPathComponent("\(name)-ready")
            let model = AppLaunchModel(
                arguments: [
                    "Portavoz", "-use-temp-store",
                    BenchResourceLaunchProbe.servicesReadyOption, marker.path
                ] + extraArguments,
                environment: [
                    "PORTAVOZ_UI_TEST_DATABASE_PATH": workspace.appendingPathComponent("\(name).sqlite").path
                ])
            let deadline = ContinuousClock.now + .seconds(30)
            while ContinuousClock.now < deadline {
                if case .opening = model.phase {} else { break }
                try await Task.sleep(for: .milliseconds(10))
            }
            XCTAssertEqual(model.services != nil, isWritten)
            // The marker is queued on the main actor when the services become ready.
            try await Task.sleep(for: .milliseconds(200))

            XCTAssertEqual(
                try? String(contentsOf: marker, encoding: .utf8),
                isWritten ? BenchResourceLaunchProbe.Marker.servicesReady.rawValue : nil,
                name)
        }
    }

    func testLaunchEmptiesTheWALThatACrashLeftAndKeepsItsCommits() async throws {
        let workspace = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: workspace) }
        let runningURL = workspace.appendingPathComponent("running.sqlite")
        let databaseURL = workspace.appendingPathComponent("crashed.sqlite")
        let replacedTitle = "sentinel-replaced-title-vbn31"
        let meeting = Meeting(title: replacedTitle, startedAt: Date())
        let running = try MeetingStore(databaseURL: runningURL)
        try await running.save(meeting)
        try await running.renameMeeting(meeting.id, title: "Kept title")
        for suffix in ["", "-wal"] {
            try FileManager.default.copyItem(
                atPath: runningURL.path + suffix, toPath: databaseURL.path + suffix)
        }
        let walURL = URL(fileURLWithPath: databaseURL.path + "-wal")
        func walHoldsReplacedTitle() throws -> Bool {
            try Data(contentsOf: walURL).range(of: Data(replacedTitle.utf8)) != nil
        }
        XCTAssertTrue(try walHoldsReplacedTitle())

        let model = AppLaunchModel(
            arguments: ["Portavoz", "-use-temp-store"],
            environment: ["PORTAVOZ_UI_TEST_DATABASE_PATH": databaseURL.path])

        let deadline = ContinuousClock.now + .seconds(5)
        while try walHoldsReplacedTitle(), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertFalse(try walHoldsReplacedTitle())
        let meetings = try await XCTUnwrap(model.services).store.meetings()
        XCTAssertEqual(meetings.map(\.title), ["Kept title"])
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
