import Foundation
import PortavozCore
import Security
import XCTest

@testable import PlatformKit

final class KeychainSecretReplacementTests: XCTestCase {
    private let identifier = SecretIdentifier(rawValue: "app.portavoz.tests.injected")

    /// All Security state is a locked process-local fixture, never the host Keychain.
    private final class SecurityFixture: @unchecked Sendable {
        private let lock = NSLock()
        private var data: Data?
        private var accessibility: String?
        private var updateStatuses: [OSStatus]
        private var addStatus: OSStatus
        private var contender: Data?
        private var operations: [String] = []
        private var replacementKeys: [String] = []
        private var updateQueryKeys: [String] = []
        private var copyQueryKeys: [String] = []

        init(
            data: Data? = nil, accessibility: String? = nil,
            updateStatuses: [OSStatus] = [], addStatus: OSStatus = errSecSuccess,
            contender: Data? = nil
        ) {
            self.data = data
            self.accessibility = accessibility
            self.updateStatuses = updateStatuses
            self.addStatus = addStatus
            self.contender = contender
        }

        var client: KeychainSecretStore.SecurityClient {
            .init(
                update: { self.update($0, attributes: $1) },
                add: { self.add($0) },
                copyMatching: { self.read($0) },
                delete: { _ in self.delete() })
        }

        func snapshot() -> (data: Data?, accessibility: String?, operations: [String], keys: [String]) {
            lock.withLock { (data, accessibility, operations, replacementKeys) }
        }

        /// Keys of the last update query; SecItemUpdate rejects return/limit keys.
        func lastUpdateQueryKeys() -> [String] {
            lock.withLock { updateQueryKeys }
        }

        /// Keys of the last read query; reads alone carry return/limit keys.
        func lastCopyQueryKeys() -> [String] {
            lock.withLock { copyQueryKeys }
        }

        private func update(_ query: CFDictionary, attributes: CFDictionary) -> OSStatus {
            lock.withLock {
                operations.append("update")
                updateQueryKeys = (query as NSDictionary).allKeys.compactMap { $0 as? String }.sorted()
                let values = attributes as NSDictionary
                replacementKeys = values.allKeys.compactMap { $0 as? String }.sorted()
                if !updateStatuses.isEmpty {
                    let status = updateStatuses.removeFirst()
                    if status != errSecSuccess { return status }
                }
                guard data != nil else { return errSecItemNotFound }
                data = values[kSecValueData as String] as? Data
                return errSecSuccess
            }
        }

        private func add(_ query: CFDictionary) -> OSStatus {
            lock.withLock {
                operations.append("add")
                if let contender {
                    data = contender
                    accessibility = "contender-accessibility"
                    self.contender = nil
                    return errSecDuplicateItem
                }
                guard addStatus == errSecSuccess else { return addStatus }
                guard data == nil else { return errSecDuplicateItem }
                let values = query as NSDictionary
                data = values[kSecValueData as String] as? Data
                accessibility = values[kSecAttrAccessible as String] as? String
                return errSecSuccess
            }
        }

        private func read(_ query: CFDictionary) -> (status: OSStatus, data: Data?) {
            lock.withLock {
                copyQueryKeys = (query as NSDictionary).allKeys.compactMap { $0 as? String }.sorted()
                return (data == nil ? errSecItemNotFound : errSecSuccess, data)
            }
        }

        private func delete() -> OSStatus {
            lock.withLock {
                operations.append("delete")
                data = nil
                return errSecSuccess
            }
        }
    }

    func testFailedUpdatePreservesValueAndAccessibilityWithoutAddOrDelete() throws {
        let original = Data("original-fixture".utf8)
        let fixture = SecurityFixture(
            data: original, accessibility: "original-accessibility",
            updateStatuses: [errSecAuthFailed])
        let store = KeychainSecretStore(security: fixture.client)

        XCTAssertThrowsError(try store.set("replacement-fixture", for: identifier)) { error in
            XCTAssertFalse(error.localizedDescription.contains("original-fixture"))
            XCTAssertFalse(error.localizedDescription.contains("replacement-fixture"))
        }
        let state = fixture.snapshot()
        XCTAssertEqual(state.data, original)
        XCTAssertEqual(state.accessibility, "original-accessibility")
        XCTAssertEqual(state.operations, ["update"])
        XCTAssertEqual(state.keys, [kSecValueData as String])
    }

    func testMissingItemCreatesWithDeviceOnlyAccessibility() throws {
        let fixture = SecurityFixture()
        let store = KeychainSecretStore(security: fixture.client)
        try store.set("created-fixture", for: identifier)

        let state = fixture.snapshot()
        XCTAssertEqual(state.data, Data("created-fixture".utf8))
        XCTAssertEqual(state.accessibility, kSecAttrAccessibleWhenUnlockedThisDeviceOnly as String)
        XCTAssertEqual(state.operations, ["update", "add"])
    }

    func testSuccessfulReplacementChangesOnlyTheValue() throws {
        let fixture = SecurityFixture(
            data: Data("original-fixture".utf8), accessibility: "original-accessibility")
        let store = KeychainSecretStore(security: fixture.client)
        try store.set("replacement-fixture", for: identifier)

        let state = fixture.snapshot()
        XCTAssertEqual(state.data, Data("replacement-fixture".utf8))
        XCTAssertEqual(state.accessibility, "original-accessibility")
        XCTAssertEqual(state.operations, ["update"])
        XCTAssertEqual(state.keys, [kSecValueData as String])
        XCTAssertEqual(
            fixture.lastUpdateQueryKeys(),
            [kSecAttrAccount as String, kSecAttrService as String, kSecClass as String].sorted())
    }

    func testDuplicateFirstWriterConvergesWithOneUpdateRetry() throws {
        let fixture = SecurityFixture(contender: Data("contender-fixture".utf8))
        let store = KeychainSecretStore(security: fixture.client)
        try store.set("replacement-fixture", for: identifier)

        let state = fixture.snapshot()
        XCTAssertEqual(state.data, Data("replacement-fixture".utf8))
        XCTAssertEqual(state.accessibility, "contender-accessibility")
        XCTAssertEqual(state.operations, ["update", "add", "update"])
    }

    func testFailedDuplicateRetryPreservesTheContenderAndStops() throws {
        let original = Data("contender-fixture".utf8)
        let fixture = SecurityFixture(
            updateStatuses: [errSecItemNotFound, errSecAuthFailed], contender: original)
        let store = KeychainSecretStore(security: fixture.client)

        XCTAssertThrowsError(try store.set("replacement-fixture", for: identifier))
        let state = fixture.snapshot()
        XCTAssertEqual(state.data, original)
        XCTAssertEqual(state.accessibility, "contender-accessibility")
        XCTAssertEqual(state.operations, ["update", "add", "update"])
    }

    func testFailedCreationDoesNotDeleteAnything() throws {
        let fixture = SecurityFixture(addStatus: errSecNotAvailable)
        let store = KeychainSecretStore(security: fixture.client)

        XCTAssertThrowsError(try store.set("created-fixture", for: identifier))
        XCTAssertEqual(fixture.snapshot().operations, ["update", "add"])
        XCTAssertNil(fixture.snapshot().data)
    }

    func testMalformedStoredDataFailsClosedWithoutMutation() throws {
        let malformed = Data([0xFF, 0xFE])
        let fixture = SecurityFixture(data: malformed)
        let store = KeychainSecretStore(security: fixture.client)

        XCTAssertThrowsError(try store.value(for: identifier)) { error in
            guard let secretError = error as? KeychainSecretStore.SecretError,
                  case .invalidData = secretError else {
                return XCTFail("Expected a content-free invalid-data error")
            }
        }
        XCTAssertEqual(fixture.snapshot().data, malformed)
        XCTAssertTrue(fixture.snapshot().operations.isEmpty)
    }

    func testMissingItemReadsNilWithOneDataValueQuery() throws {
        let fixture = SecurityFixture()
        let store = KeychainSecretStore(security: fixture.client)

        XCTAssertNil(try store.value(for: identifier))
        XCTAssertEqual(
            fixture.lastCopyQueryKeys(),
            [kSecAttrAccount, kSecAttrService, kSecClass, kSecMatchLimit, kSecReturnData]
                .map { $0 as String }
                .sorted())
        XCTAssertTrue(fixture.snapshot().operations.isEmpty)
    }

    func testSuccessWithoutReturnedDataFailsClosed() throws {
        let client = KeychainSecretStore.SecurityClient(
            update: { _, _ in errSecParam },
            add: { _ in errSecParam },
            copyMatching: { _ in (errSecSuccess, nil) },
            delete: { _ in errSecParam })
        let store = KeychainSecretStore(security: client)

        XCTAssertThrowsError(try store.value(for: identifier)) { error in
            guard case .invalidData? = error as? KeychainSecretStore.SecretError else {
                return XCTFail("Expected a content-free invalid-data error")
            }
        }
    }

    // MARK: - Data Protection Keychain (macOS)

    private struct RecordedCall: Equatable {
        let operation: String
        let dataProtection: Bool?
        let keys: [String]
    }

    /// Separate DPK and legacy buckets keyed strictly by kSecUseDataProtectionKeychain.
    private final class DualKeychainFixture: @unchecked Sendable {
        private let lock = NSLock()
        private var dpkData: Data?
        private var dpkAccessibility: String?
        private var legacyData: Data?
        private var legacyAccessibility: String?
        private var calls: [RecordedCall] = []
        private var lastUpdateAttributes: [String] = []
        private var updateStatuses: [OSStatus]
        private var addStatuses: [OSStatus]
        private var dpkReadStatuses: [OSStatus]
        private var legacyReadStatuses: [OSStatus]
        private var dpkDeleteStatuses: [OSStatus]
        private var legacyDeleteStatuses: [OSStatus]
        private var dpkReadOverrides: [(status: OSStatus, data: Data?)?]
        private var onDPKAdd: (@Sendable (DualKeychainFixture) -> OSStatus?)?
        private var onLegacyRead: (@Sendable (DualKeychainFixture) -> Void)?

        init(
            dpkData: Data? = nil,
            dpkAccessibility: String? = nil,
            legacyData: Data? = nil,
            legacyAccessibility: String? = nil,
            updateStatuses: [OSStatus] = [],
            addStatuses: [OSStatus] = [],
            dpkReadStatuses: [OSStatus] = [],
            legacyReadStatuses: [OSStatus] = [],
            dpkDeleteStatuses: [OSStatus] = [],
            legacyDeleteStatuses: [OSStatus] = [],
            dpkReadOverrides: [(status: OSStatus, data: Data?)?] = [],
            onDPKAdd: (@Sendable (DualKeychainFixture) -> OSStatus?)? = nil,
            onLegacyRead: (@Sendable (DualKeychainFixture) -> Void)? = nil
        ) {
            self.dpkData = dpkData
            self.dpkAccessibility = dpkAccessibility
            self.legacyData = legacyData
            self.legacyAccessibility = legacyAccessibility
            self.updateStatuses = updateStatuses
            self.addStatuses = addStatuses
            self.dpkReadStatuses = dpkReadStatuses
            self.legacyReadStatuses = legacyReadStatuses
            self.dpkDeleteStatuses = dpkDeleteStatuses
            self.legacyDeleteStatuses = legacyDeleteStatuses
            self.dpkReadOverrides = dpkReadOverrides
            self.onDPKAdd = onDPKAdd
            self.onLegacyRead = onLegacyRead
        }

        var client: KeychainSecretStore.SecurityClient {
            .init(
                update: { self.update($0, attributes: $1) },
                add: { self.add($0) },
                copyMatching: { self.read($0) },
                delete: { self.delete($0) })
        }

        func snapshot() -> (
            dpkData: Data?,
            dpkAccessibility: String?,
            legacyData: Data?,
            calls: [RecordedCall],
            lastUpdateAttributes: [String]
        ) {
            lock.withLock {
                (dpkData, dpkAccessibility, legacyData, calls, lastUpdateAttributes)
            }
        }

        func injectConcurrentSet(dpkData: Data, accessibility: String = "contender") {
            lock.withLock {
                self.dpkData = dpkData
                dpkAccessibility = accessibility
            }
        }

        func injectConcurrentMigration(to value: Data, accessibility: String = "migrated") {
            lock.withLock {
                dpkData = value
                dpkAccessibility = accessibility
                legacyData = nil
            }
        }

        func injectConcurrentDelete() {
            lock.withLock {
                dpkData = nil
                dpkAccessibility = nil
            }
        }

        private func record(_ operation: String, query: CFDictionary) -> Bool? {
            let dictionary = query as NSDictionary
            let dataProtection = dictionary[kSecUseDataProtectionKeychain as String] as? Bool
            let keys = dictionary.allKeys.compactMap { $0 as? String }.sorted()
            calls.append(RecordedCall(operation: operation, dataProtection: dataProtection, keys: keys))
            return dataProtection
        }

        private func update(_ query: CFDictionary, attributes: CFDictionary) -> OSStatus {
            lock.withLock {
                let isDPK = record("update", query: query)
                lastUpdateAttributes = (attributes as NSDictionary).allKeys.compactMap { $0 as? String }.sorted()
                guard isDPK == true else { return errSecParam }
                if !updateStatuses.isEmpty {
                    let status = updateStatuses.removeFirst()
                    if status != errSecSuccess { return status }
                }
                guard dpkData != nil else { return errSecItemNotFound }
                dpkData = (attributes as NSDictionary)[kSecValueData as String] as? Data
                return errSecSuccess
            }
        }

        private func add(_ query: CFDictionary) -> OSStatus {
            let hook = lock.withLock { () -> (@Sendable (DualKeychainFixture) -> OSStatus?)? in
                let isDPK = record("add", query: query)
                guard isDPK == true else { return nil }
                return onDPKAdd
            }
            if let hook, let overrideStatus = hook(self) {
                return overrideStatus
            }
            return lock.withLock {
                let dictionary = query as NSDictionary
                let isDPK = dictionary[kSecUseDataProtectionKeychain as String] as? Bool
                guard isDPK == true else { return errSecParam }
                if !addStatuses.isEmpty {
                    let status = addStatuses.removeFirst()
                    if status != errSecSuccess { return status }
                }
                guard dpkData == nil else { return errSecDuplicateItem }
                dpkData = dictionary[kSecValueData as String] as? Data
                dpkAccessibility = dictionary[kSecAttrAccessible as String] as? String
                return errSecSuccess
            }
        }

        private func read(_ query: CFDictionary) -> (status: OSStatus, data: Data?) {
            let (isDPK, legacyHook) = lock.withLock { () -> (Bool?, (@Sendable (DualKeychainFixture) -> Void)?) in
                let flag = record("copyMatching", query: query)
                let hook = flag == false ? onLegacyRead : nil
                if hook != nil { onLegacyRead = nil }
                return (flag, hook)
            }
            legacyHook?(self)
            return lock.withLock {
                if isDPK == true {
                    if !dpkReadOverrides.isEmpty, let override = dpkReadOverrides.removeFirst() {
                        return override
                    }
                    if !dpkReadStatuses.isEmpty {
                        let status = dpkReadStatuses.removeFirst()
                        if status != errSecSuccess { return (status, nil) }
                    }
                    return (dpkData == nil ? errSecItemNotFound : errSecSuccess, dpkData)
                }
                if isDPK == false {
                    if !legacyReadStatuses.isEmpty {
                        let status = legacyReadStatuses.removeFirst()
                        if status != errSecSuccess { return (status, nil) }
                    }
                    return (legacyData == nil ? errSecItemNotFound : errSecSuccess, legacyData)
                }
                return (errSecParam, nil)
            }
        }

        private func delete(_ query: CFDictionary) -> OSStatus {
            lock.withLock {
                let isDPK = record("delete", query: query)
                if isDPK == true {
                    if !dpkDeleteStatuses.isEmpty {
                        let status = dpkDeleteStatuses.removeFirst()
                        if status != errSecSuccess { return status }
                    }
                    guard dpkData != nil else { return errSecItemNotFound }
                    dpkData = nil
                    dpkAccessibility = nil
                    return errSecSuccess
                }
                if isDPK == false {
                    if !legacyDeleteStatuses.isEmpty {
                        let status = legacyDeleteStatuses.removeFirst()
                        if status != errSecSuccess { return status }
                    }
                    guard legacyData != nil else { return errSecItemNotFound }
                    legacyData = nil
                    legacyAccessibility = nil
                    return errSecSuccess
                }
                return errSecParam
            }
        }
    }

    private func assertExplicitDataProtection(
        _ calls: [RecordedCall],
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        XCTAssertTrue(
            calls.allSatisfy { $0.dataProtection != nil },
            "Every DPK-mode SecItem call must explicitly set kSecUseDataProtectionKeychain: \(calls)",
            file: file,
            line: line)
    }

    func testDPKReadReturnsDPKItemWithoutQueryingLegacy() throws {
        let fixture = DualKeychainFixture(
            dpkData: Data("dpk-secret".utf8),
            legacyData: Data("stale-legacy".utf8))
        let store = KeychainSecretStore(security: fixture.client, useDataProtectionKeychain: true)

        XCTAssertEqual(try store.value(for: identifier), "dpk-secret")
        let state = fixture.snapshot()
        assertExplicitDataProtection(state.calls)
        XCTAssertEqual(state.calls.map { "\($0.operation):\($0.dataProtection!)" }, ["copyMatching:true"])
        XCTAssertEqual(state.legacyData, Data("stale-legacy".utf8))
    }

    func testDPKSetUpdatesOnlyValueFallsBackToAddAndCleansLegacy() throws {
        let updateFixture = DualKeychainFixture(
            dpkData: Data("old-dpk".utf8),
            dpkAccessibility: "existing-accessibility",
            legacyData: Data("stale-legacy".utf8))
        let updateStore = KeychainSecretStore(security: updateFixture.client, useDataProtectionKeychain: true)

        try updateStore.set("new-dpk", for: identifier)
        let updateState = updateFixture.snapshot()
        assertExplicitDataProtection(updateState.calls)
        XCTAssertEqual(updateState.dpkData, Data("new-dpk".utf8))
        XCTAssertEqual(updateState.dpkAccessibility, "existing-accessibility")
        XCTAssertNil(updateState.legacyData)
        XCTAssertEqual(updateState.lastUpdateAttributes, [kSecValueData as String])
        XCTAssertFalse(updateState.calls[0].keys.contains(kSecReturnData as String))
        XCTAssertFalse(updateState.calls[0].keys.contains(kSecMatchLimit as String))
        XCTAssertEqual(
            updateState.calls.map { "\($0.operation):\($0.dataProtection!)" },
            ["update:true", "delete:false"])

        let addFixture = DualKeychainFixture(
            legacyData: Data("stale-legacy".utf8),
            legacyDeleteStatuses: [errSecAuthFailed])
        let addStore = KeychainSecretStore(security: addFixture.client, useDataProtectionKeychain: true)

        try addStore.set("created-dpk", for: identifier)
        let addState = addFixture.snapshot()
        assertExplicitDataProtection(addState.calls)
        XCTAssertEqual(addState.dpkData, Data("created-dpk".utf8))
        XCTAssertEqual(addState.dpkAccessibility, kSecAttrAccessibleWhenUnlockedThisDeviceOnly as String)
        XCTAssertEqual(addState.legacyData, Data("stale-legacy".utf8))
        XCTAssertEqual(
            addState.calls.map { "\($0.operation):\($0.dataProtection!)" },
            ["update:true", "add:true", "delete:false"])
    }

    func testLegacyMigrationAddsReadsBackThenDeletesLegacy() throws {
        let fixture = DualKeychainFixture(legacyData: Data("legacy-secret".utf8))
        let store = KeychainSecretStore(security: fixture.client, useDataProtectionKeychain: true)

        XCTAssertEqual(try store.value(for: identifier), "legacy-secret")
        let state = fixture.snapshot()
        assertExplicitDataProtection(state.calls)
        XCTAssertEqual(state.dpkData, Data("legacy-secret".utf8))
        XCTAssertEqual(state.dpkAccessibility, kSecAttrAccessibleWhenUnlockedThisDeviceOnly as String)
        XCTAssertNil(state.legacyData)
        XCTAssertEqual(
            state.calls.map { "\($0.operation):\($0.dataProtection!)" },
            ["copyMatching:true", "copyMatching:false", "add:true", "copyMatching:true", "delete:false"])
    }

    func testFailedDPKAddReturnsLegacyValueAndKeepsLegacy() throws {
        let fixture = DualKeychainFixture(
            legacyData: Data("legacy-secret".utf8),
            addStatuses: [errSecNotAvailable])
        let store = KeychainSecretStore(security: fixture.client, useDataProtectionKeychain: true)

        XCTAssertEqual(try store.value(for: identifier), "legacy-secret")
        let state = fixture.snapshot()
        assertExplicitDataProtection(state.calls)
        XCTAssertNil(state.dpkData)
        XCTAssertEqual(state.legacyData, Data("legacy-secret".utf8))
        XCTAssertEqual(
            state.calls.map { "\($0.operation):\($0.dataProtection!)" },
            ["copyMatching:true", "copyMatching:false", "add:true"])
    }

    func testDPKAddMissingEntitlementFailsClosedAndKeepsLegacy() throws {
        let fixture = DualKeychainFixture(
            legacyData: Data("legacy-secret".utf8),
            addStatuses: [errSecMissingEntitlement])
        let store = KeychainSecretStore(security: fixture.client, useDataProtectionKeychain: true)

        XCTAssertThrowsError(try store.value(for: identifier)) { error in
            guard case .keychain(errSecMissingEntitlement)? = error as? KeychainSecretStore.SecretError else {
                return XCTFail("Expected keychain(errSecMissingEntitlement)")
            }
        }
        let state = fixture.snapshot()
        assertExplicitDataProtection(state.calls)
        XCTAssertNil(state.dpkData)
        XCTAssertEqual(state.legacyData, Data("legacy-secret".utf8))
        XCTAssertEqual(
            state.calls.map { "\($0.operation):\($0.dataProtection!)" },
            ["copyMatching:true", "copyMatching:false", "add:true"])
    }

    func testMigrationReadBackWinnerReturnsNewerDPKValueWithoutDeletingLegacy() throws {
        let fixture = DualKeychainFixture(
            legacyData: Data("legacy-secret".utf8),
            dpkReadOverrides: [nil, (errSecSuccess, Data("newer-dpk".utf8))])
        let store = KeychainSecretStore(security: fixture.client, useDataProtectionKeychain: true)

        XCTAssertEqual(try store.value(for: identifier), "newer-dpk")
        let state = fixture.snapshot()
        assertExplicitDataProtection(state.calls)
        XCTAssertEqual(state.legacyData, Data("legacy-secret".utf8))
        XCTAssertEqual(
            state.calls.map { "\($0.operation):\($0.dataProtection!)" },
            ["copyMatching:true", "copyMatching:false", "add:true", "copyMatching:true"])
    }

    func testMigrationReadBackFailureOrMalformedReturnsLegacyWithoutDeletingLegacy() throws {
        let failureFixture = DualKeychainFixture(
            legacyData: Data("legacy-secret".utf8),
            dpkReadOverrides: [nil, (errSecIO, nil)])
        let failureStore = KeychainSecretStore(security: failureFixture.client, useDataProtectionKeychain: true)
        XCTAssertEqual(try failureStore.value(for: identifier), "legacy-secret")
        assertExplicitDataProtection(failureFixture.snapshot().calls)
        XCTAssertEqual(failureFixture.snapshot().legacyData, Data("legacy-secret".utf8))
        XCTAssertFalse(failureFixture.snapshot().calls.contains { $0.operation == "delete" })

        let malformedFixture = DualKeychainFixture(
            legacyData: Data("legacy-secret".utf8),
            dpkReadOverrides: [nil, (errSecSuccess, Data([0xFF, 0xFE]))])
        let malformedStore = KeychainSecretStore(security: malformedFixture.client, useDataProtectionKeychain: true)
        XCTAssertEqual(try malformedStore.value(for: identifier), "legacy-secret")
        assertExplicitDataProtection(malformedFixture.snapshot().calls)
        XCTAssertEqual(malformedFixture.snapshot().legacyData, Data("legacy-secret".utf8))
        XCTAssertFalse(malformedFixture.snapshot().calls.contains { $0.operation == "delete" })
    }

    func testMigrationDuplicateContenderOutcomes() throws {
        let winnerFixture = DualKeychainFixture(
            legacyData: Data("legacy-secret".utf8),
            onDPKAdd: { target in
                target.injectConcurrentSet(dpkData: Data("winner-dpk".utf8))
                return errSecDuplicateItem
            })
        let winnerStore = KeychainSecretStore(security: winnerFixture.client, useDataProtectionKeychain: true)
        XCTAssertEqual(try winnerStore.value(for: identifier), "winner-dpk")
        let winnerState = winnerFixture.snapshot()
        assertExplicitDataProtection(winnerState.calls)
        XCTAssertEqual(winnerState.dpkData, Data("winner-dpk".utf8))
        XCTAssertNil(winnerState.legacyData)
        XCTAssertFalse(winnerState.calls.contains { $0.operation == "update" })

        let deletedFixture = DualKeychainFixture(
            legacyData: Data("legacy-secret".utf8),
            onDPKAdd: { target in
                target.injectConcurrentDelete()
                return errSecDuplicateItem
            })
        let deletedStore = KeychainSecretStore(security: deletedFixture.client, useDataProtectionKeychain: true)
        XCTAssertNil(try deletedStore.value(for: identifier))
        let deletedState = deletedFixture.snapshot()
        assertExplicitDataProtection(deletedState.calls)
        XCTAssertEqual(deletedState.legacyData, Data("legacy-secret".utf8))
        XCTAssertFalse(deletedState.calls.contains { $0.operation == "delete" })

        let invalidFixture = DualKeychainFixture(
            legacyData: Data("legacy-secret".utf8),
            onDPKAdd: { target in
                target.injectConcurrentSet(dpkData: Data([0xFF, 0xFE]))
                return errSecDuplicateItem
            })
        let invalidStore = KeychainSecretStore(security: invalidFixture.client, useDataProtectionKeychain: true)
        XCTAssertThrowsError(try invalidStore.value(for: identifier)) { error in
            guard case .invalidData? = error as? KeychainSecretStore.SecretError else {
                return XCTFail("Expected a content-free invalid-data error")
            }
        }
        assertExplicitDataProtection(invalidFixture.snapshot().calls)
        XCTAssertEqual(invalidFixture.snapshot().legacyData, Data("legacy-secret".utf8))
        XCTAssertFalse(invalidFixture.snapshot().calls.contains { $0.operation == "delete" })

        let errorFixture = DualKeychainFixture(
            legacyData: Data("legacy-secret".utf8),
            dpkReadStatuses: [errSecItemNotFound, errSecAuthFailed],
            onDPKAdd: { target in
                target.injectConcurrentSet(dpkData: Data("winner-dpk".utf8))
                return errSecDuplicateItem
            })
        let errorStore = KeychainSecretStore(security: errorFixture.client, useDataProtectionKeychain: true)
        XCTAssertThrowsError(try errorStore.value(for: identifier)) { error in
            guard case .keychain(errSecAuthFailed)? = error as? KeychainSecretStore.SecretError else {
                return XCTFail("Expected keychain(errSecAuthFailed)")
            }
        }
        assertExplicitDataProtection(errorFixture.snapshot().calls)
        XCTAssertEqual(errorFixture.snapshot().legacyData, Data("legacy-secret".utf8))
        XCTAssertFalse(errorFixture.snapshot().calls.contains { $0.operation == "delete" })
    }

    func testConcurrentFirstReadMigrationRereadsDPKOnce() throws {
        let fixture = DualKeychainFixture(
            legacyData: Data("legacy-secret".utf8),
            onLegacyRead: { target in
                target.injectConcurrentMigration(to: Data("migrated-secret".utf8))
            })
        let store = KeychainSecretStore(security: fixture.client, useDataProtectionKeychain: true)

        XCTAssertEqual(try store.value(for: identifier), "migrated-secret")
        let state = fixture.snapshot()
        assertExplicitDataProtection(state.calls)
        XCTAssertEqual(
            state.calls.map { "\($0.operation):\($0.dataProtection!)" },
            ["copyMatching:true", "copyMatching:false", "copyMatching:true"])
    }

    func testMalformedLegacyDataFailsClosedWithoutAddOrDelete() throws {
        let malformed = Data([0xFF, 0xFE])
        let fixture = DualKeychainFixture(legacyData: malformed)
        let store = KeychainSecretStore(security: fixture.client, useDataProtectionKeychain: true)

        XCTAssertThrowsError(try store.value(for: identifier)) { error in
            guard case .invalidData? = error as? KeychainSecretStore.SecretError else {
                return XCTFail("Expected a content-free invalid-data error")
            }
        }
        let state = fixture.snapshot()
        assertExplicitDataProtection(state.calls)
        XCTAssertNil(state.dpkData)
        XCTAssertEqual(state.legacyData, malformed)
        XCTAssertEqual(
            state.calls.map { "\($0.operation):\($0.dataProtection!)" },
            ["copyMatching:true", "copyMatching:false"])
    }

    func testDPKReadErrorFailsClosedWithoutLegacyFallback() throws {
        for status in [errSecAuthFailed, errSecMissingEntitlement] {
            let fixture = DualKeychainFixture(
                legacyData: Data("legacy-secret".utf8),
                dpkReadStatuses: [status])
            let store = KeychainSecretStore(security: fixture.client, useDataProtectionKeychain: true)

            XCTAssertThrowsError(try store.value(for: identifier)) { error in
                guard case .keychain(let observed)? = error as? KeychainSecretStore.SecretError else {
                    return XCTFail("Expected keychain error")
                }
                XCTAssertEqual(observed, status)
            }
            let state = fixture.snapshot()
            assertExplicitDataProtection(state.calls)
            XCTAssertEqual(state.calls.map { "\($0.operation):\($0.dataProtection!)" }, ["copyMatching:true"])
        }
    }

    func testDPKDeleteRemovesLegacyFirstAndGuardsAgainstResurrection() throws {
        let okFixture = DualKeychainFixture(
            dpkData: Data("dpk-secret".utf8),
            legacyData: Data("legacy-secret".utf8))
        let okStore = KeychainSecretStore(security: okFixture.client, useDataProtectionKeychain: true)
        try okStore.delete(identifier)
        let okState = okFixture.snapshot()
        assertExplicitDataProtection(okState.calls)
        XCTAssertNil(okState.legacyData)
        XCTAssertNil(okState.dpkData)
        XCTAssertEqual(
            okState.calls.map { "\($0.operation):\($0.dataProtection!)" },
            ["delete:false", "delete:true"])

        let legacyFailFixture = DualKeychainFixture(
            dpkData: Data("dpk-secret".utf8),
            legacyData: Data("legacy-secret".utf8),
            legacyDeleteStatuses: [errSecAuthFailed])
        let legacyFailStore = KeychainSecretStore(security: legacyFailFixture.client, useDataProtectionKeychain: true)
        XCTAssertThrowsError(try legacyFailStore.delete(identifier)) { error in
            guard case .keychain(errSecAuthFailed)? = error as? KeychainSecretStore.SecretError else {
                return XCTFail("Expected keychain(errSecAuthFailed)")
            }
        }
        let legacyFailState = legacyFailFixture.snapshot()
        assertExplicitDataProtection(legacyFailState.calls)
        XCTAssertEqual(legacyFailState.dpkData, Data("dpk-secret".utf8))
        XCTAssertEqual(legacyFailState.calls.map { "\($0.operation):\($0.dataProtection!)" }, ["delete:false"])

        let dpkFailFixture = DualKeychainFixture(
            dpkData: Data("dpk-secret".utf8),
            legacyData: Data("legacy-secret".utf8),
            dpkDeleteStatuses: [errSecAuthFailed])
        let dpkFailStore = KeychainSecretStore(security: dpkFailFixture.client, useDataProtectionKeychain: true)
        XCTAssertThrowsError(try dpkFailStore.delete(identifier)) { error in
            guard case .keychain(errSecAuthFailed)? = error as? KeychainSecretStore.SecretError else {
                return XCTFail("Expected keychain(errSecAuthFailed)")
            }
        }
        let dpkFailState = dpkFailFixture.snapshot()
        assertExplicitDataProtection(dpkFailState.calls)
        XCTAssertNil(dpkFailState.legacyData)
        XCTAssertEqual(dpkFailState.dpkData, Data("dpk-secret".utf8))
        XCTAssertEqual(
            dpkFailState.calls.map { "\($0.operation):\($0.dataProtection!)" },
            ["delete:false", "delete:true"])
    }

    func testDataProtectionEntitlementAndBundlePathGating() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("dpk-entitlement-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let appContents = root.appendingPathComponent("Portavoz.app/Contents", isDirectory: true)
        let macOSDir = appContents.appendingPathComponent("MacOS", isDirectory: true)
        let helpersDir = appContents.appendingPathComponent("Helpers", isDirectory: true)
        let binDir = root.appendingPathComponent("bin", isDirectory: true)
        try FileManager.default.createDirectory(at: macOSDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: helpersDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: binDir, withIntermediateDirectories: true)

        let executable = macOSDir.appendingPathComponent("portavoz-app")
        try Data("exe".utf8).write(to: executable)
        let helperLink = helpersDir.appendingPathComponent("portavoz-cli")
        try FileManager.default.createSymbolicLink(
            atPath: helperLink.path, withDestinationPath: "../MacOS/portavoz-app")
        let externalLink = binDir.appendingPathComponent("portavoz-cli")
        try FileManager.default.createSymbolicLink(
            atPath: externalLink.path, withDestinationPath: helperLink.path)
        let standalone = binDir.appendingPathComponent("standalone")
        try Data("exe".utf8).write(to: standalone)
        let profile = appContents.appendingPathComponent("embedded.provisionprofile")

        let validEntitlements: [String: Any] = [
            "com.apple.application-identifier": "TEAMID1234.app.portavoz.mac",
            "com.apple.developer.team-identifier": "TEAMID1234"
        ]
        let fallbackEntitlements: [String: Any] = [
            "application-identifier": "TEAMID1234.app.portavoz.mac",
            "com.apple.developer.team-identifier": "TEAMID1234"
        ]

        // Missing profile returns false even with valid entitlements.
        XCTAssertFalse(
            KeychainSecretStore.isDataProtectionKeychainEntitled(
                executableURL: executable,
                entitlementValue: { validEntitlements[$0] }))

        // Directory at embedded.provisionprofile returns false.
        try FileManager.default.createDirectory(at: profile, withIntermediateDirectories: true)
        XCTAssertFalse(
            KeychainSecretStore.isDataProtectionKeychainEntitled(
                executableURL: executable,
                entitlementValue: { validEntitlements[$0] }))
        try FileManager.default.removeItem(at: profile)

        // Symlinked embedded.provisionprofile returns false (must be a regular file).
        let externalProfile = binDir.appendingPathComponent("real.provisionprofile")
        try Data("profile".utf8).write(to: externalProfile)
        try FileManager.default.createSymbolicLink(
            atPath: profile.path, withDestinationPath: externalProfile.path)
        XCTAssertFalse(
            KeychainSecretStore.isDataProtectionKeychainEntitled(
                executableURL: executable,
                entitlementValue: { validEntitlements[$0] }))
        try FileManager.default.removeItem(at: profile)

        // Regular profile enables direct exe, helper symlink, and double external symlink.
        try Data("profile".utf8).write(to: profile)
        for url in [executable, helperLink, externalLink] {
            XCTAssertTrue(
                KeychainSecretStore.isDataProtectionKeychainEntitled(
                    executableURL: url,
                    entitlementValue: { validEntitlements[$0] }))
        }
        XCTAssertTrue(
            KeychainSecretStore.isDataProtectionKeychainEntitled(
                executableURL: externalLink,
                entitlementValue: { fallbackEntitlements[$0] }))

        // Standalone executable outside .app/Contents/MacOS/ returns false.
        XCTAssertFalse(
            KeychainSecretStore.isDataProtectionKeychainEntitled(
                executableURL: standalone,
                entitlementValue: { validEntitlements[$0] }))

        // Missing, empty, whitespace-only, or non-string entitlements return false.
        let invalidCases: [[String: Any]] = [
            [:],
            ["com.apple.application-identifier": "TEAMID1234.app.portavoz.mac"],
            ["com.apple.developer.team-identifier": "TEAMID1234"],
            ["com.apple.application-identifier": "", "com.apple.developer.team-identifier": "TEAMID1234"],
            ["com.apple.application-identifier": "   ", "com.apple.developer.team-identifier": "TEAMID1234"],
            ["com.apple.application-identifier": 123, "com.apple.developer.team-identifier": "TEAMID1234"],
            ["com.apple.application-identifier": "TEAMID1234.app.portavoz.mac",
             "com.apple.developer.team-identifier": "  "],
            ["com.apple.application-identifier": "TEAMID1234.app.portavoz.mac",
             "com.apple.developer.team-identifier": true],
            ["com.apple.application-identifier": "",
             "application-identifier": "TEAMID1234.app.portavoz.mac",
             "com.apple.developer.team-identifier": "TEAMID1234"],
            ["com.apple.application-identifier": "TEAMID1234.app.portavoz.mac",
             "application-identifier": "TEAMID1234.app.portavoz.other",
             "com.apple.developer.team-identifier": "TEAMID1234"],
            ["com.apple.application-identifier": "OTHERTEAM1.app.portavoz.mac",
             "com.apple.developer.team-identifier": "TEAMID1234"],
            ["com.apple.application-identifier": "TEAMID1234",
             "com.apple.developer.team-identifier": "TEAMID1234"],
            ["com.apple.application-identifier": "TEAMID1234.",
             "com.apple.developer.team-identifier": "TEAMID1234"]
        ]
        for entitlements in invalidCases {
            XCTAssertFalse(
                KeychainSecretStore.isDataProtectionKeychainEntitled(
                    executableURL: executable,
                    entitlementValue: { entitlements[$0] }))
        }
    }
}
