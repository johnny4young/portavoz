import Foundation
import Security
import XCTest

@testable import ApplicationKit
@testable import DiarizationKit
@testable import PlatformKit
@testable import PortavozCLIKit
@testable import PortavozCore

/// Process-local stand-in for both macOS keychains, modeled on what signed
/// builds observed on macOS 15.6. The host Keychain is never used.
private final class FakeKeychains: @unchecked Sendable {
    enum Operation: Hashable { case read, update, add, delete }

    enum Target: Hashable { case dataProtection, login, unflagged }

    struct Call: Hashable {
        let operation: Operation
        let target: Target
    }

    struct Process {
        /// Login items can be deleted only by the build that created them.
        var build = "new"
        var isEntitled = true
    }

    struct Item {
        var value: Data
        var generic: Data?
        var accessibility: String?
        var creator: String
    }

    static let release26 = Process(build: "2.6.0")

    private let lock = NSRecursiveLock()
    private var protected: [String: Item] = [:]
    private var login: [String: Item] = [:]
    private var hooks: [Call: [@Sendable (FakeKeychains) -> Void]] = [:]
    private var callCount = 0
    private var crashPoint = Int.max
    private var loginIsLocked = false
    private var refusals: [Call: OSStatus] = [:]

    var store: KeychainSecretStore { store() }

    func store(
        _ process: Process = Process(), installation: PortavozInstallation = .release
    ) -> KeychainSecretStore {
        KeychainSecretStore(security: client(process), installation: installation)
    }

    func lockLogin(_ locked: Bool) { lock.withLock { loginIsLocked = locked } }

    func refuse(_ operation: Operation, _ target: Target, with status: OSStatus?) {
        lock.withLock { refusals[Call(operation: operation, target: target)] = status }
    }

    /// Runs just before the next matching call; repeated registrations run one call each.
    func before(_ operation: Operation, _ target: Target, _ body: @escaping @Sendable (FakeKeychains) -> Void) {
        lock.withLock { hooks[Call(operation: operation, target: target), default: []].append(body) }
    }

    /// From that call on, nothing reaches either keychain.
    func crash(afterCalls count: Int) { lock.withLock { crashPoint = callCount + count } }

    func restart() { lock.withLock { crashPoint = .max } }

    func protectedItem(_ identifier: SecretIdentifier) -> Item? { lock.withLock { protected[identifier.rawValue] } }

    func loginItem(_ identifier: SecretIdentifier) -> Item? { lock.withLock { login[identifier.rawValue] } }

    func client(_ process: Process) -> KeychainSecretStore.SecurityClient {
        .init(
            update: { query, attributes in
                self.perform(.update, query) { target, service in
                    self.update(target, service, query as NSDictionary, attributes as NSDictionary, process)
                }
            },
            add: { query in
                self.perform(.add, query) { target, service in
                    self.add(target, service, query as NSDictionary, process)
                }
            },
            copyMatching: { query in
                var found: KeychainSecretStore.StoredItem?
                let status = self.perform(.read, query) { target, service in
                    // Without the entitlement a flagged read only says "not found".
                    if target != .login, process.isEntitled, let item = self.protected[service] {
                        found = .init(data: item.value, generic: item.generic)
                        return errSecSuccess
                    }
                    guard target != .dataProtection, let item = self.login[service] else { return errSecItemNotFound }
                    guard !self.loginIsLocked else { return errSecInteractionNotAllowed }
                    found = .init(data: item.value, generic: item.generic)
                    return errSecSuccess
                }
                return (status, found)
            },
            delete: { query in
                self.perform(.delete, query) { target, service in
                    self.delete(target, service, query as NSDictionary, process)
                }
            })
    }

    private func update(
        _ target: Target, _ service: String, _ query: NSDictionary, _ attributes: NSDictionary, _ process: Process
    ) -> OSStatus {
        if target == .dataProtection, !process.isEntitled { return errSecMissingEntitlement }
        var status = errSecItemNotFound
        if target != .login, process.isEntitled, matches(protected[service], query) {
            apply(attributes, to: &protected[service])
            status = errSecSuccess
        }
        if target != .dataProtection, login[service] != nil {
            guard !loginIsLocked else { return errSecInteractionNotAllowed }
            apply(attributes, to: &login[service])
            status = errSecSuccess
        }
        return status
    }

    private func add(_ target: Target, _ service: String, _ query: NSDictionary, _ process: Process) -> OSStatus {
        if target == .dataProtection {
            guard process.isEntitled else { return errSecMissingEntitlement }
            guard protected[service] == nil else { return errSecDuplicateItem }
            protected[service] = Item(value: Data(), creator: process.build)
            apply(query, to: &protected[service])
            return errSecSuccess
        }
        guard !loginIsLocked else { return errSecInteractionNotAllowed }
        guard login[service] == nil else { return errSecDuplicateItem }
        login[service] = Item(value: Data(), creator: process.build)
        apply(query, to: &login[service])
        return errSecSuccess
    }

    private func delete(_ target: Target, _ service: String, _ query: NSDictionary, _ process: Process) -> OSStatus {
        if target == .dataProtection, !process.isEntitled { return errSecMissingEntitlement }
        var status = errSecItemNotFound
        if target != .login, process.isEntitled, matches(protected[service], query) {
            protected[service] = nil
            status = errSecSuccess
        }
        if target != .dataProtection, let item = login[service] {
            if item.creator == process.build {
                login[service] = nil
                status = errSecSuccess
            } else if status != errSecSuccess {
                status = errSecInvalidOwnerEdit
            }
        }
        return status
    }

    private func matches(_ item: Item?, _ query: NSDictionary) -> Bool {
        guard let item else { return false }
        guard let generic = query[kSecAttrGeneric as String] as? Data else { return true }
        return item.generic == generic
    }

    private func apply(_ attributes: NSDictionary, to item: inout Item?) {
        // macOS reports success for an empty value and keeps the old one.
        if let data = attributes[kSecValueData as String] as? Data, !data.isEmpty { item?.value = data }
        if let generic = attributes[kSecAttrGeneric as String] as? Data { item?.generic = generic }
        if let accessibility = attributes[kSecAttrAccessible as String] as? String {
            item?.accessibility = accessibility
        }
    }

    private func perform(
        _ operation: Operation, _ query: CFDictionary, _ body: (Target, String) -> OSStatus
    ) -> OSStatus {
        lock.withLock {
            let values = query as NSDictionary
            let target: Target = switch values[kSecUseDataProtectionKeychain as String] as? Bool {
            case true?: .dataProtection
            case false?: .login
            case nil: .unflagged
            }
            let call = Call(operation: operation, target: target)
            guard callCount < crashPoint else { return errSecIO }
            callCount += 1
            if hooks[call]?.isEmpty == false, let hook = hooks[call]?.removeFirst() { hook(self) }
            if let status = refusals[call] { return status }
            guard let service = values[kSecAttrService as String] as? String else { return errSecParam }
            return body(target, service)
        }
    }
}

/// The unflagged calls that Portavoz 2.6.0 makes.
private struct Release26 {
    let client: KeychainSecretStore.SecurityClient

    init(_ keychains: FakeKeychains) { client = keychains.client(FakeKeychains.release26) }

    private func query(_ identifier: SecretIdentifier) -> [String: Any] {
        [kSecAttrService as String: identifier.rawValue]
    }

    func set(_ secret: String, for identifier: SecretIdentifier) {
        let value = [kSecValueData as String: Data(secret.utf8)]
        if client.update(query(identifier) as CFDictionary, value as CFDictionary) == errSecItemNotFound {
            XCTAssertEqual(client.add(query(identifier).merging(value) { $1 } as CFDictionary), errSecSuccess)
        }
    }

    /// It rejects a value that is not UTF-8 instead of showing or sending it.
    func value(for identifier: SecretIdentifier) -> String? {
        client.copyMatching(query(identifier) as CFDictionary).item?.data.flatMap { String(data: $0, encoding: .utf8) }
    }

    func delete(_ identifier: SecretIdentifier) { _ = client.delete(query(identifier) as CFDictionary) }
}

final class KeychainDataProtectionTests: XCTestCase {
    private let token = SecretIdentifier(rawValue: "app.portavoz.tests.injected")
    private let keychains = FakeKeychains()
    private var store: KeychainSecretStore { keychains.store }
    private var old: Release26 { Release26(keychains) }

    private func assertRefused(_ status: OSStatus, _ body: () throws -> Void, line: UInt = #line) {
        XCTAssertThrowsError(try body(), line: line) { error in
            guard case .keychain(status)? = error as? KeychainSecretStore.SecretError else {
                return XCTFail("Expected keychain(\(status)), got \(error)", line: line)
            }
        }
    }

    private func temporaryDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("portavoz-keychain-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        return directory
    }

    // MARK: - Migration

    func testSavedAndMigratedSecretsAreReadableWithTheScreenLocked() throws {
        let expected = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly as String
        try store.set("new", for: token)
        XCTAssertEqual(keychains.protectedItem(token)?.accessibility, expected)

        old.set("legacy", for: .gitHubToken)
        XCTAssertEqual(try store.value(for: .gitHubToken), "legacy")
        XCTAssertEqual(keychains.protectedItem(.gitHubToken)?.accessibility, expected)
    }

    func testMigrationErasesAnUndeletableOldCopyOnlyAfterTheNewOneIsStored() throws {
        old.set("legacy", for: token)
        keychains.before(.delete, .login) { [token] in
            XCTAssertEqual($0.protectedItem(token)?.value, Data("legacy".utf8))
        }

        XCTAssertEqual(try store.value(for: token), "legacy")
        XCTAssertEqual(keychains.loginItem(token)?.value, Data([0xFF]))
        XCTAssertEqual(try store.value(for: token), "legacy")
    }

    func testAFailedCopyOrReadBackKeepsTheOldCopy() throws {
        old.set("legacy", for: token)
        keychains.refuse(.add, .dataProtection, with: errSecNotAvailable)
        XCTAssertEqual(try store.value(for: token), "legacy")
        XCTAssertEqual(old.value(for: token), "legacy")
        keychains.refuse(.add, .dataProtection, with: nil)

        keychains.before(.read, .dataProtection) { _ in }
        keychains.before(.read, .dataProtection) { $0.refuse(.read, .dataProtection, with: errSecIO) }
        XCTAssertEqual(try store.value(for: token), "legacy")
        XCTAssertEqual(keychains.loginItem(token)?.value, Data("legacy".utf8))
    }

    func testARefusedCleanupIsRetriedByTheNextRead() throws {
        old.set("legacy", for: token)
        keychains.before(.delete, .login) { $0.lockLogin(true) }
        XCTAssertEqual(try store.value(for: token), "legacy")
        XCTAssertEqual(keychains.loginItem(token)?.value, Data("legacy".utf8))

        keychains.lockLogin(false)
        XCTAssertEqual(try store.value(for: token), "legacy")
        XCTAssertEqual(keychains.loginItem(token)?.value, Data([0xFF]))
    }

    func testAnItemMovedByAnotherProcessMidReadIsFound() throws {
        old.set("legacy", for: token)
        keychains.before(.read, .login) { [token] in _ = try? $0.store.value(for: token) }
        XCTAssertEqual(try store.value(for: token), "legacy")
    }

    /// A crash between any two Keychain calls, then a fresh read.
    func testEveryInterruptedStepCanBeRepeatedWithoutLosingTheSecret() throws {
        for step in 0..<14 {
            let keychains = FakeKeychains()
            let old = Release26(keychains)
            old.set("legacy", for: token)
            keychains.crash(afterCalls: step)
            _ = try? keychains.store.value(for: token)
            keychains.restart()
            XCTAssertEqual(try keychains.store.value(for: token), "legacy", "read, step \(step)")
            XCTAssertEqual(keychains.loginItem(token)?.value, Data([0xFF]), "cleanup, step \(step)")

            keychains.crash(afterCalls: step)
            let saved = (try? keychains.store.set("after", for: token)) != nil
            keychains.restart()
            let value = try keychains.store.value(for: token)
            XCTAssertTrue(value == "after" || (!saved && value == "legacy"), "save, step \(step)")

            keychains.crash(afterCalls: step)
            let deleted = (try? keychains.store.delete(token)) != nil
            keychains.restart()
            XCTAssertEqual(try keychains.store.value(for: token) == nil, deleted, "delete, step \(step)")
        }
    }

    // MARK: - Data Protection always wins

    func testTheDataProtectionValueWinsOverAnyLoginCopy() throws {
        try store.set("stored", for: token)
        let planted = [kSecAttrService as String: token.rawValue, kSecValueData as String: Data("planted".utf8)]
            as [String: Any]
        let flagged = planted.merging([kSecUseDataProtectionKeychain as String: false]) { $1 }
        XCTAssertEqual(keychains.client(.init(build: "other")).add(flagged as CFDictionary), errSecSuccess)
        XCTAssertEqual(try store.value(for: token), "stored")
        XCTAssertEqual(try store.value(for: token), "stored")
    }

    func testAMovedSecretLeavesTheLoginKeychainAlone() throws {
        try store.set("stored", for: token)
        keychains.before(.delete, .login) { _ in XCTFail("The login keychain was changed") }
        keychains.before(.read, .login) { _ in XCTFail("The login keychain was read") }
        XCTAssertEqual(try store.value(for: token), "stored")
    }

    // MARK: - Deletion and downgrade

    func testADeletedSecretStaysDeletedWhenItsOldCopyCannotBeDeleted() throws {
        for migratesFirst in [true, false] {
            old.set("legacy", for: token)
            if migratesFirst { _ = try store.value(for: token) }
            try store.delete(token)
            XCTAssertNil(try store.value(for: token))
            XCTAssertNil(keychains.protectedItem(token))
            XCTAssertEqual(keychains.loginItem(token)?.value, Data([0xFF]))
            XCTAssertNil(old.value(for: token), "2.6.0 must not take the erased copy for a token")
        }
    }

    func testAnErasedLicenseLooksAbsentToOlderReleases() throws {
        old.set("license", for: .proLicenseActivation)
        try store.delete(.proLicenseActivation)
        XCTAssertNil(try store.value(for: .proLicenseActivation))

        // 2.6.0 stops activating when the stored bytes cannot be read at all.
        let storage = TestSecretStorage()
        try storage.set(try XCTUnwrap(old.value(for: .proLicenseActivation)), for: .proLicenseActivation)
        XCTAssertNil(try LicenseActivationStore(secrets: storage).load())
    }

    func testASecretSavedByAnOlderReleaseAfterADeletionIsKept() throws {
        old.set("legacy", for: token)
        try store.delete(token)
        old.set("after-downgrade", for: token)
        XCTAssertEqual(old.value(for: token), "after-downgrade")
        XCTAssertEqual(try store.value(for: token), "after-downgrade")

        // With both items present 2.6.0 writes both; the next deletion erases both.
        old.set("again", for: token)
        XCTAssertEqual(try store.value(for: token), "again")
        try store.delete(token)
        XCTAssertNil(try store.value(for: token))
        XCTAssertNil(old.value(for: token))
    }

    func testADeleteThatLeavesAReadableSecretThrowsAndCanBeRepeated() throws {
        old.set("legacy", for: token)
        keychains.lockLogin(true)
        assertRefused(errSecInteractionNotAllowed) { try store.delete(token) }
        keychains.lockLogin(false)
        XCTAssertEqual(try store.value(for: token), "legacy")

        keychains.refuse(.delete, .dataProtection, with: errSecInteractionNotAllowed)
        assertRefused(errSecInteractionNotAllowed) { try store.delete(token) }
        keychains.refuse(.delete, .dataProtection, with: nil)
        try store.delete(token)
        XCTAssertNil(try store.value(for: token))
    }

    func testAReadRacingADeleteCannotReviveTheSecret() throws {
        for creator in [FakeKeychains.release26, .init()] {
            let keychains = FakeKeychains()
            let item = [kSecAttrService as String: token.rawValue, kSecValueData as String: Data("legacy".utf8)]
                as [String: Any]
            let flagged = item.merging([kSecUseDataProtectionKeychain as String: false]) { $1 }
            XCTAssertEqual(keychains.client(creator).add(flagged as CFDictionary), errSecSuccess)
            keychains.before(.add, .dataProtection) { [token] in try? $0.store.delete(token) }
            XCTAssertNil(try keychains.store.value(for: token))
            XCTAssertNil(try keychains.store.value(for: token))
        }
    }

    func testAnOldValueReplacedDuringMigrationIsReadAgain() throws {
        old.set("first", for: token)
        keychains.before(.add, .dataProtection) { [token] in Release26($0).set("second", for: token) }
        XCTAssertEqual(try store.value(for: token), "second")
        XCTAssertEqual(try store.value(for: token), "second")
    }

    // MARK: - Refused access

    func testAReleaseWithoutKeychainAccessReportsItAndKeepsTheLoginCopy() throws {
        old.set("legacy", for: token)
        let unentitled = keychains.store(.init(build: "2.6.0", isEntitled: false))
        assertRefused(errSecMissingEntitlement) { _ = try unentitled.value(for: token) }
        assertRefused(errSecMissingEntitlement) { try unentitled.set("new", for: token) }
        assertRefused(errSecMissingEntitlement) { try unentitled.delete(token) }
        XCTAssertEqual(old.value(for: token), "legacy")
    }

    func testRefusedAccessIsNeverReportedAsAMissingSecretOrReplacesAVoiceKey() throws {
        let voices = VoiceprintStore(secrets: store, directory: try temporaryDirectory())
        keychains.refuse(.read, .dataProtection, with: errSecInteractionNotAllowed)
        assertRefused(errSecInteractionNotAllowed) { try voices.save(Voiceprint(embedding: [1, 2])) }
        keychains.refuse(.read, .dataProtection, with: nil)

        old.set("legacy", for: .voiceprintKey)
        keychains.before(.read, .dataProtection) { $0.refuse(.read, .dataProtection, with: errSecIO) }
        assertRefused(errSecIO) { _ = try store.value(for: .voiceprintKey) }
        keychains.refuse(.read, .dataProtection, with: nil)
        keychains.lockLogin(true)
        assertRefused(errSecInteractionNotAllowed) { try voices.save(Voiceprint(embedding: [1, 2])) }
        XCTAssertFalse(voices.exists)
        XCTAssertNil(keychains.protectedItem(.voiceprintKey))
        XCTAssertEqual(keychains.loginItem(.voiceprintKey)?.value, Data("legacy".utf8))
    }

    func testTheCommandLineReportsARefusalInsteadOfAMissingToken() async throws {
        keychains.refuse(.read, .dataProtection, with: errSecInteractionNotAllowed)
        let secrets = ManageSecrets(storage: store)
        func resolve(_ environment: [String: String]) async throws -> String? {
            try await CLICredentialResolver.resolve(
                secrets: secrets, identifier: .gitHubToken, environmentVariable: "TOKEN", environment: environment)
        }
        let fallback = try await resolve(["TOKEN": "from-environment"])
        XCTAssertEqual(fallback, "from-environment")
        do {
            _ = try await resolve(["TOKEN": ""])
            XCTFail("Expected the refusal")
        } catch {
            XCTAssertTrue(error is KeychainSecretStore.SecretError)
        }
    }

    // MARK: - Local builds

    func testLocalBuildsCannotReachAnyReleaseSecretOrVoice() throws {
        let identifiers: [SecretIdentifier] = [
            .gitHubToken, .linearToken, .byokAPIKey, .voiceprintKey, .voiceGalleryKey, .proLicenseActivation
        ]
        // The same build creates both, so ownership alone would allow every change.
        let local = keychains.store(.init(build: "2.6.0", isEntitled: false), installation: .development)
        for identifier in identifiers {
            old.set("release", for: identifier)
            XCTAssertNil(try local.value(for: identifier))
            try local.set("local", for: identifier)
            XCTAssertEqual(try local.value(for: identifier), "local")
            try local.delete(identifier)
            XCTAssertEqual(old.value(for: identifier), "release")
            XCTAssertEqual(try store.value(for: identifier), "release")
        }

        let support = try temporaryDirectory()
        XCTAssertEqual(
            VoiceprintStore.defaultDirectory(for: .release, in: support).lastPathComponent, "Portavoz")
        XCTAssertEqual(
            VoiceprintStore.defaultDirectory(for: .development, in: support).lastPathComponent, "Portavoz Dev")
    }

    func testOnlyAReleaseBundleAndLinksToItUseTheReleaseSecrets() throws {
        let files = FileManager.default
        func executable(bundle identifier: String, hasProfile: Bool) throws -> [URL] {
            let root = try temporaryDirectory()
            let contents = root.appendingPathComponent("Any.app/Contents", isDirectory: true)
            for name in ["MacOS", "Helpers"] {
                try files.createDirectory(at: contents.appendingPathComponent(name), withIntermediateDirectories: true)
            }
            try PropertyListSerialization.data(
                fromPropertyList: ["CFBundleIdentifier": identifier], format: .xml, options: 0
            ).write(to: contents.appendingPathComponent("Info.plist"))
            if hasProfile { try Data().write(to: contents.appendingPathComponent("embedded.provisionprofile")) }
            let app = contents.appendingPathComponent("MacOS/portavoz-app")
            try Data().write(to: app)
            let helper = contents.appendingPathComponent("Helpers/portavoz-cli")
            try files.createSymbolicLink(atPath: helper.path, withDestinationPath: "../MacOS/portavoz-app")
            let external = root.appendingPathComponent("portavoz-cli")
            try files.createSymbolicLink(at: external, withDestinationURL: helper)
            return [app, helper, external]
        }

        for url in try executable(bundle: "app.portavoz.mac", hasProfile: true) {
            XCTAssertEqual(PortavozInstallation(executable: url), .release, url.path)
        }
        let local = try executable(bundle: "app.portavoz.mac", hasProfile: false)
            + executable(bundle: "app.portavoz.mac.dev", hasProfile: true)
            + [URL(fileURLWithPath: "/tmp/.build/debug/portavoz-cli")]
        for url in local {
            XCTAssertEqual(PortavozInstallation(executable: url), .development, url.path)
        }
        XCTAssertEqual(PortavozInstallation(executable: nil), .development)
        XCTAssertEqual(PortavozInstallation.current, .development)
    }
}
