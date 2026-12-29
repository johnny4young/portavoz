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
        let onMainThread = Mutex<[Bool]>([])
        let secrets = ManageSecrets(storage: SecretStorageProbe {
            onMainThread.withLock { $0.append(Thread.isMainThread) }
        })
        let identifier = SecretIdentifier(rawValue: "thread.check")

        try await secrets.set("value", for: identifier)
        _ = try await secrets.contains(identifier)
        _ = try await secrets.value(for: identifier)
        try await secrets.delete(identifier)

        XCTAssertEqual(onMainThread.withLock { $0 }, [false, false, false, false])
    }

    func testStorageErrorsReachTheCaller() async {
        struct Unavailable: Error {}
        let secrets = ManageSecrets(storage: SecretStorageProbe { throw Unavailable() })
        let identifier = SecretIdentifier(rawValue: "failing.secret")
        let operations: [(name: String, run: () async throws -> Void)] = [
            ("set", { try await secrets.set("value", for: identifier) }),
            ("value", { _ = try await secrets.value(for: identifier) }),
            ("contains", { _ = try await secrets.contains(identifier) }),
            ("delete", { try await secrets.delete(identifier) }),
        ]

        for operation in operations {
            do {
                try await operation.run()
                XCTFail("\(operation.name) hid the storage error")
            } catch {
                XCTAssertTrue(error is Unavailable, "\(operation.name) threw \(error)")
            }
        }
    }
}

private struct SecretStorageProbe: SecretStoring {
    let onAccess: @Sendable () throws -> Void
    private let backing = TestSecretStorage()

    init(onAccess: @escaping @Sendable () throws -> Void) { self.onAccess = onAccess }

    func value(for identifier: SecretIdentifier) throws -> String? {
        try onAccess()
        return try backing.value(for: identifier)
    }

    func set(_ secret: String, for identifier: SecretIdentifier) throws {
        try onAccess()
        try backing.set(secret, for: identifier)
    }

    func delete(_ identifier: SecretIdentifier) throws {
        try onAccess()
        try backing.delete(identifier)
    }
}
