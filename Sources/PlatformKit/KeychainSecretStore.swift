import Foundation
import PortavozCore
import Security

/// Device-only Keychain adapter. API keys and encryption keys never live in
/// SQLite, UserDefaults, iCloud Keychain backups, sync payloads, or logs.
public struct KeychainSecretStore: SecretStoring, Sendable {
    private static let account = "portavoz"
    let security: SecurityClient
    private let installation: PortavozInstallation

    /// Readable while the screen is locked, so a recording or job keeps its secrets.
    static var accessibility: CFString { kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly }

    struct StoredItem: Sendable {
        var data: Data?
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
        self.init(security: .live, installation: .current)
    }

    init(security: SecurityClient, installation: PortavozInstallation) {
        self.security = security
        self.installation = installation
    }

    public func set(_ secret: String, for identifier: SecretIdentifier) throws {
        #if os(macOS)
        if installation == .release {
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
        let prefix = "app.portavoz."
        let service = installation == .release
            ? identifier.rawValue
            : prefix + "dev." + identifier.rawValue.replacingOccurrences(of: prefix, with: "", options: .anchored)
        return [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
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
        if installation == .release {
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
        if installation == .release {
            return try deleteDataProtectionValue(for: identifier)
        }
        #endif
        let status = security.delete(matchingQuery(for: identifier) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw SecretError.keychain(status)
        }
    }
}
