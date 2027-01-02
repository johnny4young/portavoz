import Foundation
import PortavozCore
import Security
import XCTest

@testable import DiarizationKit
@testable import PlatformKit

/// Two process-local keychains behind one Security boundary; the host Keychain is never used.
private final class FakeKeychains: @unchecked Sendable {
    enum Operation: Hashable {
        case read, update, add, delete
    }

    struct Call: Hashable {
        let operation: Operation
        let dataProtection: Bool
    }

    struct Item {
        var value: String
        var date: Date?
        var generic: Data?
        var accessibility: String?
    }

    private let lock = NSRecursiveLock()
    private var items: [Bool: [String: Item]] = [true: [:], false: [:]]
    private var refusals: [Call: OSStatus] = [:]
    private var hooks: [Call: [@Sendable (FakeKeychains) -> Void]] = [:]
    private var callCount = 0
    private var crashPoint = Int.max
    private var clock = Date(timeIntervalSinceReferenceDate: 800_000_000)

    var store: KeychainSecretStore {
        KeychainSecretStore(security: client, useDataProtectionKeychain: true)
    }

    /// An older release, a Dev build or an unprovisioned CLI.
    var loginOnlyStore: KeychainSecretStore {
        KeychainSecretStore(security: client, useDataProtectionKeychain: false)
    }

    var now: Date { lock.withLock { clock } }
    var calls: Int { lock.withLock { callCount } }

    func advance(by seconds: TimeInterval) {
        lock.withLock { clock += seconds }
    }

    func refuse(_ operation: Operation, dataProtection: Bool, with status: OSStatus?) {
        lock.withLock { refusals[Call(operation: operation, dataProtection: dataProtection)] = status }
    }

    /// Runs just before the next matching call; repeated registrations run one call each.
    func before(_ operation: Operation, dataProtection: Bool, _ body: @escaping @Sendable (FakeKeychains) -> Void) {
        lock.withLock { hooks[Call(operation: operation, dataProtection: dataProtection), default: []].append(body) }
    }

    /// From that call on, nothing reaches either keychain.
    func crash(afterCalls count: Int) {
        lock.withLock { crashPoint = callCount + count }
    }

    func restart() {
        lock.withLock { crashPoint = .max }
    }

    func item(_ identifier: SecretIdentifier, dataProtection: Bool) -> Item? {
        lock.withLock { items[dataProtection]?[identifier.rawValue] }
    }

    func put(_ item: Item?, _ identifier: SecretIdentifier, dataProtection: Bool) {
        lock.withLock { items[dataProtection]?[identifier.rawValue] = item }
    }

    private var client: KeychainSecretStore.SecurityClient {
        .init(
            update: { query, attributes in
                self.perform(.update, query) { bucket, service in
                    guard var item = bucket[service] else { return errSecItemNotFound }
                    let expected = (query as NSDictionary)[kSecAttrGeneric as String] as? Data
                    guard expected == nil || expected == item.generic else { return errSecItemNotFound }
                    self.apply(attributes, to: &item)
                    bucket[service] = item
                    return errSecSuccess
                }
            },
            add: { query in
                self.perform(.add, query) { bucket, service in
                    guard bucket[service] == nil else { return errSecDuplicateItem }
                    var item = Item(value: "")
                    self.apply(query, to: &item)
                    bucket[service] = item
                    return errSecSuccess
                }
            },
            copyMatching: { query in
                var found: KeychainSecretStore.StoredItem?
                let status = self.perform(.read, query) { bucket, service in
                    guard let item = bucket[service] else { return errSecItemNotFound }
                    let wantsValue = (query as NSDictionary)[kSecReturnData as String] as? Bool == true
                    found = .init(
                        data: wantsValue ? Data(item.value.utf8) : nil,
                        modificationDate: item.date,
                        generic: item.generic)
                    return errSecSuccess
                }
                return (status, found)
            },
            delete: { query in
                self.perform(.delete, query) { bucket, service in
                    bucket.removeValue(forKey: service) == nil ? errSecItemNotFound : errSecSuccess
                }
            })
    }

    private func apply(_ attributes: CFDictionary, to item: inout Item) {
        let values = attributes as NSDictionary
        if let data = values[kSecValueData as String] as? Data {
            item.value = String(bytes: data, encoding: .utf8) ?? ""
        }
        if let generic = values[kSecAttrGeneric as String] as? Data { item.generic = generic }
        if let accessibility = values[kSecAttrAccessible as String] as? String { item.accessibility = accessibility }
        clock += 1
        item.date = clock
    }

    private func perform(
        _ operation: Operation, _ query: CFDictionary, _ body: (inout [String: Item], String) -> OSStatus
    ) -> OSStatus {
        lock.withLock {
            let values = query as NSDictionary
            let dataProtection = values[kSecUseDataProtectionKeychain as String] as? Bool ?? false
            let call = Call(operation: operation, dataProtection: dataProtection)
            guard callCount < crashPoint else { return errSecIO }
            callCount += 1
            if hooks[call]?.isEmpty == false, let hook = hooks[call]?.removeFirst() { hook(self) }
            if let status = refusals[call] { return status }
            guard let service = values[kSecAttrService as String] as? String else { return errSecParam }
            return body(&items[dataProtection, default: [:]], service)
        }
    }
}

final class KeychainDataProtectionTests: XCTestCase {
    private let token = SecretIdentifier(rawValue: "app.portavoz.tests.injected")
    private let keychains = FakeKeychains()
    private var store: KeychainSecretStore { keychains.store }

    private func assertRefused(_ status: OSStatus, _ body: () throws -> Void, line: UInt = #line) {
        XCTAssertThrowsError(try body(), line: line) { error in
            guard case .keychain(status)? = error as? KeychainSecretStore.SecretError else {
                return XCTFail("Expected keychain(\(status)), got \(error)", line: line)
            }
        }
    }

    // MARK: - Accessibility

    func testEverySavedOrMigratedSecretIsReadableWithTheScreenLocked() throws {
        let expected = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly as String

        try store.set("new", for: token)
        XCTAssertEqual(keychains.item(token, dataProtection: true)?.accessibility, expected)

        keychains.put(
            .init(value: "old", date: keychains.now, accessibility: "older-class"), token, dataProtection: true)
        try store.set("rewritten", for: token)
        XCTAssertEqual(keychains.item(token, dataProtection: true)?.accessibility, expected)

        keychains.put(nil, token, dataProtection: true)
        try keychains.loginOnlyStore.set("legacy", for: token)
        XCTAssertEqual(try store.value(for: token), "legacy")
        XCTAssertEqual(keychains.item(token, dataProtection: true)?.accessibility, expected)
    }

    // MARK: - Migration

    func testMigrationRemovesTheOldCopyOnlyAfterReadingTheNewOneBack() throws {
        try keychains.loginOnlyStore.set("legacy", for: token)
        keychains.before(.delete, dataProtection: false) { [token] keychains in
            XCTAssertEqual(keychains.item(token, dataProtection: true)?.value, "legacy")
        }

        XCTAssertEqual(try store.value(for: token), "legacy")
        XCTAssertNil(keychains.item(token, dataProtection: false))
        XCTAssertEqual(try store.value(for: token), "legacy")
    }

    func testAFailedCopyOrReadBackKeepsTheOldCopy() throws {
        try keychains.loginOnlyStore.set("legacy", for: token)

        keychains.refuse(.add, dataProtection: true, with: errSecNotAvailable)
        XCTAssertEqual(try store.value(for: token), "legacy")
        XCTAssertEqual(keychains.item(token, dataProtection: false)?.value, "legacy")
        keychains.refuse(.add, dataProtection: true, with: nil)

        keychains.before(.read, dataProtection: true) { _ in }
        keychains.before(.read, dataProtection: true) { $0.refuse(.read, dataProtection: true, with: errSecIO) }
        XCTAssertEqual(try store.value(for: token), "legacy")
        XCTAssertEqual(keychains.item(token, dataProtection: false)?.value, "legacy")
    }

    func testAnItemMovedByAnotherProcessMidReadIsFound() throws {
        keychains.before(.read, dataProtection: false) { [token] in
            $0.put(.init(value: "moved", date: $0.now), token, dataProtection: true)
        }
        XCTAssertEqual(try store.value(for: token), "moved")
    }

    /// A crash between any two Keychain calls, then a fresh read.
    func testEveryInterruptedStepCanBeRepeatedWithoutLosingTheSecret() throws {
        for step in 0..<12 {
            let keychains = FakeKeychains()
            try keychains.loginOnlyStore.set("legacy", for: token)
            keychains.crash(afterCalls: step)
            _ = try? keychains.store.value(for: token)
            keychains.restart()
            XCTAssertEqual(try keychains.store.value(for: token), "legacy", "read, step \(step)")
            XCTAssertNil(keychains.item(token, dataProtection: false), "cleanup retried, step \(step)")

            try keychains.loginOnlyStore.set("newer", for: token)
            keychains.crash(afterCalls: step)
            _ = try? keychains.store.value(for: token)
            keychains.restart()
            XCTAssertEqual(try keychains.store.value(for: token), "newer", "replace, step \(step)")

            try keychains.loginOnlyStore.set("before", for: token)
            keychains.crash(afterCalls: step)
            let saved = (try? keychains.store.set("after", for: token)) != nil
            keychains.restart()
            let value = try keychains.store.value(for: token)
            XCTAssertTrue(value == "after" || (!saved && value == "before"), "save, step \(step)")

            try keychains.loginOnlyStore.set("doomed", for: token)
            keychains.crash(afterCalls: step)
            let deleted = (try? keychains.store.delete(token)) != nil
            keychains.restart()
            let survivor = try keychains.store.value(for: token)
            XCTAssertTrue(survivor == nil || (!deleted && survivor == "doomed"), "delete, step \(step)")
        }
    }

    // MARK: - Newest wins

    func testANewerLoginCopyReplacesTheStoredValue() throws {
        try store.set("before-rollback", for: token)
        try keychains.loginOnlyStore.set("after-rollback", for: token)

        XCTAssertEqual(try store.value(for: token), "after-rollback")
        XCTAssertEqual(keychains.item(token, dataProtection: true)?.value, "after-rollback")
        XCTAssertNil(keychains.item(token, dataProtection: false))
    }

    func testAnOlderLoginCopyLosesAndIsRemoved() throws {
        try keychains.loginOnlyStore.set("old", for: token)
        keychains.put(.init(value: "new", date: keychains.now + 1), token, dataProtection: true)

        XCTAssertEqual(try store.value(for: token), "new")
        XCTAssertNil(keychains.item(token, dataProtection: false))
    }

    func testAnEqualOrMissingDateKeepsTheStoredValueAndBothCopies() throws {
        let date = keychains.now
        for (active, legacy) in [(date, date), (nil, date), (date, nil), (nil, nil)] as [(Date?, Date?)] {
            keychains.put(.init(value: "stored", date: active), token, dataProtection: true)
            keychains.put(.init(value: "login", date: legacy), token, dataProtection: false)
            XCTAssertEqual(try store.value(for: token), "stored")
            XCTAssertEqual(keychains.item(token, dataProtection: false)?.value, "login")
        }
    }

    func testAClockSetBackCannotReviveAReplacedOrDeletedValue() throws {
        keychains.refuse(.delete, dataProtection: false, with: errSecAuthFailed)
        try keychains.loginOnlyStore.set("old", for: token)
        keychains.advance(by: -86_400)

        try store.set("new", for: token)
        XCTAssertEqual(try store.value(for: token), "new")
        try store.delete(token)
        XCTAssertNil(try store.value(for: token))
    }

    func testAnUnreadableNewerLoginCopyIsNotReplacedByTheOlderValue() throws {
        try store.set("old", for: token)
        try keychains.loginOnlyStore.set("newer", for: token)
        keychains.before(.read, dataProtection: false) { _ in }
        keychains.before(.read, dataProtection: false) {
            $0.refuse(.read, dataProtection: false, with: errSecUserCanceled)
        }
        assertRefused(errSecUserCanceled) { _ = try store.value(for: token) }
    }

    // MARK: - Deletion

    func testARefusedLoginDeleteDoesNotBlockDeletionAndIsRetried() throws {
        try store.set("secret", for: token)
        try keychains.loginOnlyStore.set("login", for: token)
        keychains.refuse(.delete, dataProtection: false, with: errSecAuthFailed)

        try store.delete(token)
        XCTAssertNil(try store.value(for: token))
        XCTAssertNotEqual(keychains.item(token, dataProtection: true)?.value, "secret")

        keychains.refuse(.delete, dataProtection: false, with: nil)
        XCTAssertNil(try store.value(for: token))
        XCTAssertNil(keychains.item(token, dataProtection: false))
    }

    func testARefusedDeleteThrowsAndChangesNothing() throws {
        try store.set("secret", for: token)
        keychains.refuse(.update, dataProtection: true, with: errSecInteractionNotAllowed)
        assertRefused(errSecInteractionNotAllowed) { try store.delete(token) }
        XCTAssertEqual(try store.value(for: token), "secret")
    }

    func testAReadRacingADeleteCannotReviveTheSecret() throws {
        try keychains.loginOnlyStore.set("first-migration", for: token)
        keychains.before(.add, dataProtection: true) { [token] in try? $0.store.delete(token) }
        XCTAssertNil(try store.value(for: token))
        XCTAssertNil(try store.value(for: token))

        try store.set("stored", for: token)
        try keychains.loginOnlyStore.set("newer", for: token)
        keychains.before(.update, dataProtection: true) { [token] in try? $0.store.delete(token) }
        XCTAssertNil(try store.value(for: token))
        XCTAssertNil(try store.value(for: token))
    }

    func testASecretSavedAfterADeletionIsKept() throws {
        try store.set("first", for: token)
        try store.delete(token)
        try keychains.loginOnlyStore.set("from-older-release", for: token)
        XCTAssertEqual(try store.value(for: token), "from-older-release")

        try store.delete(token)
        try store.set("again", for: token)
        XCTAssertEqual(try store.value(for: token), "again")
    }

    // MARK: - Cleanup

    func testALoginCopyChangedDuringMigrationSurvivesAndWins() throws {
        try keychains.loginOnlyStore.set("first", for: token)
        // The third login read is the check just before the delete.
        keychains.before(.read, dataProtection: false) { _ in }
        keychains.before(.read, dataProtection: false) { _ in }
        keychains.before(.read, dataProtection: false) { [token] in
            try? $0.loginOnlyStore.set("second", for: token)
        }

        XCTAssertEqual(try store.value(for: token), "first")
        XCTAssertEqual(keychains.item(token, dataProtection: false)?.value, "second")
        XCTAssertEqual(try store.value(for: token), "second")
    }

    func testARefusedCleanupIsRetriedByTheNextRead() throws {
        try keychains.loginOnlyStore.set("legacy", for: token)
        keychains.refuse(.delete, dataProtection: false, with: errSecAuthFailed)
        XCTAssertEqual(try store.value(for: token), "legacy")
        XCTAssertNotNil(keychains.item(token, dataProtection: false))

        keychains.refuse(.delete, dataProtection: false, with: nil)
        XCTAssertEqual(try store.value(for: token), "legacy")
        XCTAssertNil(keychains.item(token, dataProtection: false))
    }

    // MARK: - Refused access

    func testARefusedDataProtectionKeychainFallsBackToTheLoginCopyUntouched() throws {
        try keychains.loginOnlyStore.set("legacy", for: token)
        for status in [errSecInteractionNotAllowed, errSecNotAvailable, errSecMissingEntitlement] {
            keychains.refuse(.read, dataProtection: true, with: status)
            XCTAssertEqual(try store.value(for: token), "legacy")
            XCTAssertEqual(keychains.item(token, dataProtection: false)?.value, "legacy")
            XCTAssertNil(keychains.item(token, dataProtection: true))
        }
    }

    func testRefusedAccessIsNeverReportedAsAMissingSecret() throws {
        keychains.refuse(.read, dataProtection: true, with: errSecInteractionNotAllowed)
        assertRefused(errSecInteractionNotAllowed) { _ = try store.value(for: token) }
        keychains.refuse(.read, dataProtection: true, with: nil)

        keychains.refuse(.read, dataProtection: false, with: errSecAuthFailed)
        assertRefused(errSecAuthFailed) { _ = try store.value(for: token) }
        assertRefused(errSecAuthFailed) { _ = try keychains.loginOnlyStore.value(for: token) }
        try store.delete(token)
        assertRefused(errSecAuthFailed) { _ = try store.value(for: token) }

        try store.set("stored", for: token)
        XCTAssertEqual(try store.value(for: token), "stored")
    }

    func testRefusedAccessCannotReplaceAVoiceKey() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("portavoz-voice-key-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let voices = VoiceprintStore(secrets: store, directory: directory)
        keychains.refuse(.read, dataProtection: true, with: errSecInteractionNotAllowed)

        XCTAssertThrowsError(try voices.save(Voiceprint(embedding: [1, 2])))
        XCTAssertFalse(voices.exists)
        XCTAssertNil(keychains.item(.voiceprintKey, dataProtection: true))
        XCTAssertNil(keychains.item(.voiceprintKey, dataProtection: false))
    }

    // MARK: - Dev and Stable

    func testADevResetLeavesTheReleaseVoicesReadable() throws {
        let support = FileManager.default.temporaryDirectory
            .appendingPathComponent("portavoz-voice-homes-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: support) }
        let release = VoiceIdentityLocation(bundleIdentifier: "app.portavoz.mac", applicationSupport: support)
        let development = VoiceIdentityLocation(bundleIdentifier: "app.portavoz.mac.dev", applicationSupport: support)
        XCTAssertEqual(release.directory.lastPathComponent, "Portavoz")
        XCTAssertEqual(release, VoiceIdentityLocation(bundleIdentifier: nil, applicationSupport: support))

        // The release app has not migrated yet: both builds use the login keychain.
        let login = keychains.loginOnlyStore
        try VoiceprintStore(secrets: login, location: release).save(Voiceprint(embedding: [1, 2]))
        try VoiceGallery(secrets: login, location: release)
            .remember(RememberedVoice(name: "Ana", embedding: [3, 4]))

        let devVoice = VoiceprintStore(secrets: login, location: development)
        let devGallery = VoiceGallery(secrets: login, location: development)
        XCTAssertFalse(devVoice.exists)
        try devVoice.save(Voiceprint(embedding: [9, 9]))
        try devGallery.remember(RememberedVoice(name: "Dev", embedding: [9, 9]))
        try devVoice.delete()
        try devGallery.deleteAll()

        XCTAssertEqual(try VoiceprintStore(secrets: store, location: release).load()?.embedding, [1, 2])
        XCTAssertEqual(try VoiceGallery(secrets: store, location: release).voices().map(\.name), ["Ana"])
    }

    func testTheBundledToolUsesItsOwnAppsVoiceFolder() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("portavoz-bundle-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let contents = root.appendingPathComponent("Portavoz Dev.app/Contents", isDirectory: true)
        let files = FileManager.default
        for name in ["MacOS", "Helpers"] {
            try files.createDirectory(at: contents.appendingPathComponent(name), withIntermediateDirectories: true)
        }
        try PropertyListSerialization.data(
            fromPropertyList: ["CFBundleIdentifier": "app.portavoz.mac.dev"], format: .xml, options: 0
        ).write(to: contents.appendingPathComponent("Info.plist"))
        try Data().write(to: contents.appendingPathComponent("MacOS/portavoz-app"))
        let helper = contents.appendingPathComponent("Helpers/portavoz-cli")
        try files.createSymbolicLink(atPath: helper.path, withDestinationPath: "../MacOS/portavoz-app")
        let external = root.appendingPathComponent("portavoz-cli")
        try files.createSymbolicLink(at: external, withDestinationURL: helper)

        for executable in [helper, external] {
            XCTAssertEqual(VoiceIdentityLocation.bundleIdentifier(ofExecutable: executable), "app.portavoz.mac.dev")
        }
        XCTAssertNil(VoiceIdentityLocation.bundleIdentifier(ofExecutable: root.appendingPathComponent("tool")))
    }
}
