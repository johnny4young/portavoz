#if os(macOS)
import Darwin
#endif
import Foundation
import PortavozCore
import Security

/// Device-only Keychain adapter. API keys and encryption keys never live in
/// SQLite, UserDefaults, iCloud Keychain backups, sync payloads, or logs.
public struct KeychainSecretStore: SecretStoring, Sendable {
    private static let account = "portavoz"
    private let security: SecurityClient
    private let useDataProtectionKeychain: Bool

    /// Synchronous injected Security boundary. Tests use process-local values only.
    struct SecurityClient: Sendable {
        var update: @Sendable (CFDictionary, CFDictionary) -> OSStatus
        var add: @Sendable (CFDictionary) -> OSStatus
        var copyMatching: @Sendable (CFDictionary) -> (status: OSStatus, data: Data?)
        var delete: @Sendable (CFDictionary) -> OSStatus

        static let live = SecurityClient(
            update: { SecItemUpdate($0, $1) },
            add: { SecItemAdd($0, nil) },
            copyMatching: { query in
                var result: AnyObject?
                let status = SecItemCopyMatching(query, &result)
                return (status, result as? Data)
            },
            delete: { SecItemDelete($0) })
    }

    public enum SecretError: Error, LocalizedError {
        case keychain(OSStatus)
        case invalidData

        public var errorDescription: String? {
            switch self {
            case .keychain(let status):
                let message = SecCopyErrorMessageString(status, nil) as String? ?? "unknown"
                return "keychain error \(status): \(message)"
            case .invalidData:
                return "keychain value has an invalid encoding"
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

    private static func liveEntitlementValue(_ key: String) -> Any? {
        #if os(macOS)
        guard let task = SecTaskCreateFromSelf(nil) else { return nil }
        // SecTaskCopyValueForEntitlement is CF_RETURNS_RETAINED; Swift manages the returned reference.
        return SecTaskCopyValueForEntitlement(task, key as CFString, nil)
        #else
        return nil
        #endif
    }

    static func isDataProtectionKeychainEntitled(
        executableURL: URL? = Bundle.main.executableURL,
        entitlementValue: (String) -> Any? = Self.liveEntitlementValue
    ) -> Bool {
        #if os(macOS)
        guard let appID = resolvedApplicationIdentifier(entitlementValue: entitlementValue),
              let teamID = nonEmptyEntitlementString(entitlementValue("com.apple.developer.team-identifier")),
              appID.hasPrefix("\(teamID)."),
              appID.count > teamID.count + 1,
              let profileURL = embeddedProvisioningProfileURL(forExecutableURL: executableURL) else {
            return false
        }
        return isRegularFile(atPath: profileURL.path)
        #else
        return false
        #endif
    }

    #if os(macOS)
    private static func resolvedApplicationIdentifier(entitlementValue: (String) -> Any?) -> String? {
        var resolved: String?
        for key in ["com.apple.application-identifier", "application-identifier"] {
            guard let raw = entitlementValue(key) else { continue }
            guard let value = nonEmptyEntitlementString(raw) else { return nil }
            if let existing = resolved, existing != value {
                return nil
            }
            resolved = value
        }
        return resolved
    }

    private static func nonEmptyEntitlementString(_ value: Any?) -> String? {
        guard let text = value as? String else { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func isRegularFile(atPath path: String) -> Bool {
        var info = stat()
        // Use lstat so a symlinked embedded.provisionprofile is rejected.
        guard Darwin.lstat(path, &info) == 0 else { return false }
        return (info.st_mode & S_IFMT) == S_IFREG
    }

    private static func embeddedProvisioningProfileURL(forExecutableURL executableURL: URL?) -> URL? {
        guard let executableURL else { return nil }
        let resolved = executableURL.resolvingSymlinksInPath().standardizedFileURL
        let macOSURL = resolved.deletingLastPathComponent()
        guard macOSURL.lastPathComponent == "MacOS" else { return nil }
        let contentsURL = macOSURL.deletingLastPathComponent()
        guard contentsURL.lastPathComponent == "Contents" else { return nil }
        return contentsURL.appendingPathComponent("embedded.provisionprofile", isDirectory: false)
    }
    #endif

    private var activeDataProtectionMode: Bool? {
        #if os(macOS)
        useDataProtectionKeychain ? true : nil
        #else
        nil
        #endif
    }

    public func set(_ secret: String, for identifier: SecretIdentifier) throws {
        let query = matchingQuery(for: identifier, dataProtection: activeDataProtectionMode)
        let value = Data(secret.utf8)
        let attributes: [String: Any] = [kSecValueData as String: value]
        var status = security.update(query as CFDictionary, attributes as CFDictionary)
        switch status {
        case errSecSuccess:
            deleteLegacyBestEffort(for: identifier)
            return
        case errSecItemNotFound:
            break
        default:
            throw SecretError.keychain(status)
        }

        var addition = query
        addition[kSecValueData as String] = value
        addition[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        status = security.add(addition as CFDictionary)
        if status == errSecDuplicateItem {
            // Another first writer won after our missing-item check. One atomic update
            // resolves that contender; there is no destructive delete or unbounded loop.
            status = security.update(query as CFDictionary, attributes as CFDictionary)
        }
        guard status == errSecSuccess else { throw SecretError.keychain(status) }
        deleteLegacyBestEffort(for: identifier)
    }

    private func matchingQuery(for identifier: SecretIdentifier, dataProtection: Bool?) -> [String: Any] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: identifier.rawValue,
            kSecAttrAccount as String: Self.account
        ]
        #if os(macOS)
        if let dataProtection {
            query[kSecUseDataProtectionKeychain as String] = dataProtection
        }
        #endif
        return query
    }

    private func readRaw(_ identifier: SecretIdentifier, dataProtection: Bool?) -> (status: OSStatus, data: Data?) {
        // Return/limit keys stay on this copy only: SecItemUpdate rejects them.
        var query = matchingQuery(for: identifier, dataProtection: dataProtection)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        return security.copyMatching(query as CFDictionary)
    }

    private func decodeStrictUTF8(_ data: Data?) throws -> String {
        // Reject malformed authority rather than returning a replacement-character value.
        guard let data, let value = String(data: data, encoding: .utf8) else {
            throw SecretError.invalidData
        }
        return value
    }

    private func deleteLegacyBestEffort(for identifier: SecretIdentifier) {
        #if os(macOS)
        guard useDataProtectionKeychain else { return }
        _ = security.delete(matchingQuery(for: identifier, dataProtection: false) as CFDictionary)
        #endif
    }

    public func value(for identifier: SecretIdentifier) throws -> String? {
        #if os(macOS)
        if useDataProtectionKeychain {
            return try dataProtectionValue(for: identifier)
        }
        #endif
        let result = readRaw(identifier, dataProtection: nil)
        switch result.status {
        case errSecSuccess:
            return try decodeStrictUTF8(result.data)
        case errSecItemNotFound:
            return nil
        default:
            throw SecretError.keychain(result.status)
        }
    }

    #if os(macOS)
    private func dataProtectionValue(for identifier: SecretIdentifier) throws -> String? {
        let primary = readRaw(identifier, dataProtection: true)
        switch primary.status {
        case errSecSuccess:
            return try decodeStrictUTF8(primary.data)
        case errSecItemNotFound:
            break
        default:
            throw SecretError.keychain(primary.status)
        }

        let legacy = readRaw(identifier, dataProtection: false)
        switch legacy.status {
        case errSecSuccess:
            let legacyValue = try decodeStrictUTF8(legacy.data)
            guard let legacyData = legacy.data else { throw SecretError.invalidData }
            return try migrateFromLegacy(identifier, legacyData: legacyData, legacyValue: legacyValue)
        case errSecItemNotFound:
            // A concurrent migrator may have moved and deleted legacy after our first DPK miss.
            let retry = readRaw(identifier, dataProtection: true)
            switch retry.status {
            case errSecSuccess:
                return try decodeStrictUTF8(retry.data)
            case errSecItemNotFound:
                return nil
            default:
                throw SecretError.keychain(retry.status)
            }
        default:
            throw SecretError.keychain(legacy.status)
        }
    }

    private func migrateFromLegacy(
        _ identifier: SecretIdentifier,
        legacyData: Data,
        legacyValue: String
    ) throws -> String? {
        var addition = matchingQuery(for: identifier, dataProtection: true)
        addition[kSecValueData as String] = legacyData
        addition[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        let status = security.add(addition as CFDictionary)
        switch status {
        case errSecSuccess:
            let verify = readRaw(identifier, dataProtection: true)
            guard verify.status == errSecSuccess, let verifiedData = verify.data else {
                return legacyValue
            }
            if verifiedData == legacyData {
                deleteLegacyBestEffort(for: identifier)
                return legacyValue
            }
            return String(data: verifiedData, encoding: .utf8) ?? legacyValue
        case errSecDuplicateItem:
            return try resolveDuplicateContender(for: identifier)
        case errSecMissingEntitlement:
            throw SecretError.keychain(status)
        default:
            return legacyValue
        }
    }

    private func resolveDuplicateContender(for identifier: SecretIdentifier) throws -> String? {
        let winner = readRaw(identifier, dataProtection: true)
        switch winner.status {
        case errSecSuccess:
            let value = try decodeStrictUTF8(winner.data)
            deleteLegacyBestEffort(for: identifier)
            return value
        case errSecItemNotFound:
            return nil
        default:
            throw SecretError.keychain(winner.status)
        }
    }
    #endif

    public func delete(_ identifier: SecretIdentifier) throws {
        #if os(macOS)
        if useDataProtectionKeychain {
            let legacyStatus = security.delete(matchingQuery(for: identifier, dataProtection: false) as CFDictionary)
            guard legacyStatus == errSecSuccess || legacyStatus == errSecItemNotFound else {
                throw SecretError.keychain(legacyStatus)
            }
            let dpkStatus = security.delete(matchingQuery(for: identifier, dataProtection: true) as CFDictionary)
            guard dpkStatus == errSecSuccess || dpkStatus == errSecItemNotFound else {
                throw SecretError.keychain(dpkStatus)
            }
            return
        }
        #endif
        let status = security.delete(matchingQuery(for: identifier, dataProtection: nil) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw SecretError.keychain(status)
        }
    }
}
