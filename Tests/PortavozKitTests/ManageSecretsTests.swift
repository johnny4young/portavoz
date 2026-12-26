import ApplicationKit
import Foundation
import PortavozCore
import Synchronization
import XCTest

final class ManageSecretsTests: XCTestCase {
    func testRoundTripAndDeleteUseInjectedStorage() async throws {
        let storage = TestSecretStorage()
        let secrets = ManageSecrets(storage: storage)
        let identifier = SecretIdentifier(rawValue: "test.secret")

        let initiallyStored = try await secrets.contains(identifier)
        XCTAssertFalse(initiallyStored)
        try await secrets.set("first", for: identifier)
        let first = try await secrets.value(for: identifier)
        XCTAssertEqual(first, "first")

        try await secrets.set("replacement", for: identifier)
        let replacement = try await secrets.value(for: identifier)
        XCTAssertEqual(replacement, "replacement")

        try await secrets.delete(identifier)
        let deleted = try await secrets.value(for: identifier)
        XCTAssertNil(deleted)
    }

    @MainActor
    func testOperationsExecuteOffMainThread() async throws {
        let observer = MainThreadObservingSecretStorage()
        let secrets = ManageSecrets(storage: observer)
        let identifier = SecretIdentifier(rawValue: "thread.check")

        try await secrets.set("value", for: identifier)
        _ = try await secrets.contains(identifier)
        _ = try await secrets.value(for: identifier)
        try await secrets.delete(identifier)

        XCTAssertEqual(observer.callCount, 4)
        XCTAssertFalse(observer.everCalledOnMainThread)
    }

    func testStorageErrorsPropagateAcrossBoundary() async {
        let secrets = ManageSecrets(storage: FailingSecretStorage())
        let identifier = SecretIdentifier(rawValue: "failing.secret")

        do {
            _ = try await secrets.value(for: identifier)
            XCTFail("expected storage read error to propagate")
        } catch let error as FailingSecretStorage.StubError {
            XCTAssertEqual(error, .unavailable)
        } catch {
            XCTFail("unexpected error: \(error)")
        }

        do {
            try await secrets.set("v", for: identifier)
            XCTFail("expected storage write error to propagate")
        } catch let error as FailingSecretStorage.StubError {
            XCTAssertEqual(error, .unavailable)
        } catch {
            XCTFail("unexpected error: \(error)")
        }
    }
}

private final class MainThreadObservingSecretStorage: SecretStoring, Sendable {
    private struct State {
        var values: [SecretIdentifier: String] = [:]
        var callCount = 0
        var everCalledOnMainThread = false
    }

    private let state = Mutex(State())

    var callCount: Int { state.withLock(\.callCount) }
    var everCalledOnMainThread: Bool { state.withLock(\.everCalledOnMainThread) }

    private func recordThread() {
        let isMain = Thread.isMainThread
        state.withLock {
            $0.callCount += 1
            if isMain { $0.everCalledOnMainThread = true }
        }
    }

    func value(for identifier: SecretIdentifier) throws -> String? {
        recordThread()
        return state.withLock { $0.values[identifier] }
    }

    func contains(_ identifier: SecretIdentifier) throws -> Bool {
        recordThread()
        return state.withLock { $0.values[identifier] != nil }
    }

    func set(_ value: String, for identifier: SecretIdentifier) throws {
        recordThread()
        state.withLock { $0.values[identifier] = value }
    }

    func delete(_ identifier: SecretIdentifier) throws {
        recordThread()
        state.withLock { _ = $0.values.removeValue(forKey: identifier) }
    }
}

private struct FailingSecretStorage: SecretStoring {
    enum StubError: Error, Equatable { case unavailable }

    func value(for _: SecretIdentifier) throws -> String? { throw StubError.unavailable }
    func contains(_: SecretIdentifier) throws -> Bool { throw StubError.unavailable }
    func set(_: String, for _: SecretIdentifier) throws { throw StubError.unavailable }
    func delete(_: SecretIdentifier) throws { throw StubError.unavailable }
}
