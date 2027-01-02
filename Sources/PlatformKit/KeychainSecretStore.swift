import Foundation
import PortavozCore
import Security

/// Device-only Keychain adapter. API keys and encryption keys never live in
/// SQLite, UserDefaults, iCloud Keychain backups, sync payloads, or logs.
public struct KeychainSecretStore: SecretStoring, Sendable {
    private static let account = "portavoz"
    let security: SecurityClient
    private let useDataProtectionKeychain: Bool

    /// Readable while the screen is locked, so a recording or job keeps its secrets.
    static var accessibility: CFString { kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly }

    struct StoredItem: Sendable {
        var data: Data?
        var modificationDate: Date?
        var generic: Data?
    }

    /// Synchronous injected Security boundary. Tests use process-local values only.
    struct SecurityClient: Sendable {
        var update: @Sendable (CFDictionary, CFDictionary) -> OSStatus
        var add: @Sendable (CFDictionary) -> OSStatus
        var copyMatching: @Sendable (CFDictionary) -> (status: OSStatus, item: StoredItem?)
        var delete: @Sendable (CFDictionary) -> OSStatus

        static let live = SecurityClient(
            update: { SecItemUpdate($0, $1) },
            add: { SecItemAdd($0, nil) },
            copyMatching: { query in
                var result: AnyObject?
                let status = SecItemCopyMatching(query, &result)
                guard status == errSecSuccess else { return (status, nil) }
                if let data = result as? Data { return (status, StoredItem(data: data)) }
                let values = result as? [String: Any] ?? [:]
                return (
                    status,
                    StoredItem(
                        data: values[kSecValueData as String] as? Data,
                        modificationDate: values[kSecAttrModificationDate as String] as? Date,
                        generic: values[kSecAttrGeneric as String] as? Data))
            },
            delete: { SecItemDelete($0) })
    }

    public enum SecretError: Error, LocalizedError {
        case keychain(OSStatus)
        case invalidData
        /// Other processes kept replacing the item while it was being read.
        case contended

        public var errorDescription: String? {
            switch self {
            case .keychain(let status):
                let message = SecCopyErrorMessageString(status, nil) as String? ?? "unknown"
                return "keychain error \(status): \(message)"
            case .invalidData:
                return "keychain value has an invalid encoding"
            case .contended:
                return "keychain value kept changing while it was read; try again"
            }
        }
    }

    public init() {
        security = .live
        useDataProtectionKeychain = Self.isDataProtectionKeychainEntitled()
    }

    init(security: SecurityClient, useDataProtectionKeychain: Bool = false) {
        self.security = security
        self.useDataProtectionKeychain = useDataProtectionKeychain
    }

    /// The application identifier is what gives a macOS process a default
    /// Data Protection access group. macOS refuses to launch a binary that
    /// claims it without an authorizing profile, so its presence is enough.
    static func isDataProtectionKeychainEntitled(
        entitlementValue: (String) -> Any? = Self.liveEntitlementValue
    ) -> Bool {
        #if os(macOS)
        guard let applicationIdentifier = entitlementValue("com.apple.application-identifier") as? String else {
            return false
        }
        return !applicationIdentifier.isEmpty
        #else
        return false
        #endif
    }

    private static func liveEntitlementValue(_ key: String) -> Any? {
        #if os(macOS)
        guard let task = SecTaskCreateFromSelf(nil) else { return nil }
        return SecTaskCopyValueForEntitlement(task, key as CFString, nil)
        #else
        return nil
        #endif
    }

    public func set(_ secret: String, for identifier: SecretIdentifier) throws {
        #if os(macOS)
        if useDataProtectionKeychain {
            return try setDataProtectionValue(secret, for: identifier)
        }
        // The login keychain has no accessibility classes, so only the value changes.
        let attributes: [String: Any] = [kSecValueData as String: Data(secret.utf8)]
        #else
        let attributes: [String: Any] = [
            kSecValueData as String: Data(secret.utf8),
            kSecAttrAccessible as String: Self.accessibility
        ]
        #endif
        try write(attributes, query: matchingQuery(for: identifier))
    }

    func write(_ attributes: [String: Any], query: [String: Any]) throws {
        var status = security.update(query as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            var addition = query.merging(attributes) { _, new in new }
            addition[kSecAttrAccessible as String] = Self.accessibility
            status = security.add(addition as CFDictionary)
            if status == errSecDuplicateItem {
                // Another first writer won after our missing-item check. One atomic update
                // resolves that contender; there is no destructive delete or unbounded loop.
                status = security.update(query as CFDictionary, attributes as CFDictionary)
            }
        }
        guard status == errSecSuccess else { throw SecretError.keychain(status) }
    }

    func matchingQuery(for identifier: SecretIdentifier) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: identifier.rawValue,
            kSecAttrAccount as String: Self.account
        ]
    }

    func decodeStrictUTF8(_ data: Data?) throws -> String {
        // Reject malformed authority rather than returning a replacement-character value.
        guard let data, let value = String(data: data, encoding: .utf8) else {
            throw SecretError.invalidData
        }
        return value
    }

    public func value(for identifier: SecretIdentifier) throws -> String? {
        #if os(macOS)
        if useDataProtectionKeychain {
            return try dataProtectionValue(for: identifier)
        }
        #endif
        // Return/limit keys stay on this copy only: SecItemUpdate rejects them.
        var query = matchingQuery(for: identifier)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        let result = security.copyMatching(query as CFDictionary)
        switch result.status {
        case errSecSuccess:
            return try decodeStrictUTF8(result.item?.data)
        case errSecItemNotFound:
            return nil
        default:
            throw SecretError.keychain(result.status)
        }
    }

    public func delete(_ identifier: SecretIdentifier) throws {
        #if os(macOS)
        if useDataProtectionKeychain {
            return try deleteDataProtectionValue(for: identifier)
        }
        #endif
        let status = security.delete(matchingQuery(for: identifier) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw SecretError.keychain(status)
        }
    }
}
