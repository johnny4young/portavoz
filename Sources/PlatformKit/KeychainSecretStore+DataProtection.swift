#if os(macOS)
import Foundation
import OSLog
import PortavozCore
import Security

/// Data Protection Keychain path. The login keychain may still hold a copy from
/// an older release or an unprovisioned build, and the newest of the two wins.
extension KeychainSecretStore {
    /// Content-free state kept in `kSecAttrGeneric` beside each secret.
    struct Stamp: Codable, Equatable {
        /// New on every write, so a migration replaces only the item it read.
        let revision: UUID
        /// A deleted secret stays as a marker: an older copy cannot come back.
        let isDeleted: Bool
        /// The login-keychain copy this write replaced, stale whatever the clock says.
        let supersededLegacyDate: Date?
    }

    private enum ReadPass {
        case settled(String?)
        /// Another process moved or replaced an item mid-read.
        case contended
    }

    private enum Keychain {
        case dataProtection, login
    }

    private static let maximumReadPasses = 4
    private static let deletedPayload = Data([0])
    private static let logger = Logger(subsystem: "app.portavoz", category: "KeychainSecretStore")

    // MARK: - Operations

    func dataProtectionValue(for identifier: SecretIdentifier) throws -> String? {
        for _ in 0..<Self.maximumReadPasses {
            if case .settled(let value) = try readPass(identifier) { return value }
        }
        throw SecretError.contended
    }

    func setDataProtectionValue(_ secret: String, for identifier: SecretIdentifier) throws {
        let legacy = read(identifier, from: .login, includingValue: false)
        let data = Data(secret.utf8)
        let stamp = try encodedStamp(isDeleted: false, superseding: legacy.item)
        try write(attributes(data, stamp: stamp), query: query(identifier, in: .dataProtection))

        guard let replaced = legacy.item else { return }
        let stored = read(identifier, from: .dataProtection, includingValue: true).item
        if stored?.data == data, stored?.generic == stamp {
            deleteLegacy(identifier, ifUnchangedFrom: replaced)
        }
    }

    /// The marker is written first: from then on the secret is gone for every
    /// reader, even if the login keychain refuses to drop its copy.
    func deleteDataProtectionValue(for identifier: SecretIdentifier) throws {
        let legacy = read(identifier, from: .login, includingValue: false)
        let stamp = try encodedStamp(isDeleted: true, superseding: legacy.item)
        try write(attributes(Self.deletedPayload, stamp: stamp), query: query(identifier, in: .dataProtection))
        deleteLegacy(identifier)
    }

    // MARK: - Reading

    private func readPass(_ identifier: SecretIdentifier) throws -> ReadPass {
        let active = read(identifier, from: .dataProtection, includingValue: true)
        guard active.status == errSecSuccess || active.status == errSecItemNotFound else {
            return .settled(try legacyFallback(identifier, refusal: active.status))
        }

        // Attributes alone never raise an access prompt.
        let legacy = read(identifier, from: .login, includingValue: false)
        switch legacy.status {
        case errSecSuccess:
            break
        case errSecItemNotFound:
            if let item = active.item { return .settled(try activeValue(item)) }
            // Another process may have moved the item between the two reads.
            let moved = read(identifier, from: .dataProtection, includingValue: false)
            switch moved.status {
            case errSecItemNotFound: return .settled(nil)
            case errSecSuccess: return .contended
            default: throw SecretError.keychain(moved.status)
            }
        default:
            // A broken login keychain must not hide a working secret, but it
            // may hold a newer one than "missing" or "deleted".
            guard let item = active.item, stamp(of: item)?.isDeleted != true else {
                throw SecretError.keychain(legacy.status)
            }
            return .settled(try activeValue(item))
        }

        guard let legacyItem = legacy.item else { throw SecretError.invalidData }
        if let item = active.item, !isNewer(legacyItem, than: item) {
            let value = try activeValue(item)
            if isStale(legacyItem, comparedTo: item) { deleteLegacy(identifier) }
            return .settled(value)
        }
        return try migrate(identifier, replacing: active.item)
    }

    /// Only reading falls back. "Missing" here would let a caller create a new
    /// encryption key, so without a login copy the refusal itself is thrown.
    private func legacyFallback(_ identifier: SecretIdentifier, refusal: OSStatus) throws -> String {
        let legacy = read(identifier, from: .login, includingValue: true)
        guard legacy.status == errSecSuccess else { throw SecretError.keychain(refusal) }
        return try decodeStrictUTF8(legacy.item?.data)
    }

    private func migrate(_ identifier: SecretIdentifier, replacing item: StoredItem?) throws -> ReadPass {
        let legacy = read(identifier, from: .login, includingValue: true)
        if legacy.status == errSecItemNotFound { return .contended }
        guard legacy.status == errSecSuccess, let legacyItem = legacy.item else {
            throw SecretError.keychain(legacy.status)
        }
        let value = try decodeStrictUTF8(legacyItem.data)
        let data = Data(value.utf8)
        let stamp = try encodedStamp(isDeleted: false, superseding: legacyItem)

        var target = query(identifier, in: .dataProtection)
        let values = attributes(data, stamp: stamp)
        let status: OSStatus
        if let item {
            target[kSecAttrGeneric as String] = item.generic
            status = security.update(target as CFDictionary, values as CFDictionary)
        } else {
            status = security.add(target.merging(values) { _, new in new } as CFDictionary)
        }
        switch status {
        case errSecSuccess: break
        case errSecItemNotFound, errSecDuplicateItem: return .contended
        default: return .settled(value)
        }

        let stored = read(identifier, from: .dataProtection, includingValue: true)
        switch stored.status {
        case errSecSuccess where stored.item?.data == data && stored.item?.generic == stamp:
            deleteLegacy(identifier, ifUnchangedFrom: legacyItem)
            return .settled(value)
        case errSecSuccess, errSecItemNotFound:
            return .contended
        default:
            return .settled(value)
        }
    }

    // MARK: - Which copy wins

    private func activeValue(_ item: StoredItem) throws -> String? {
        stamp(of: item)?.isDeleted == true ? nil : try decodeStrictUTF8(item.data)
    }

    /// An equal or missing date keeps the Data Protection item.
    private func isNewer(_ legacy: StoredItem, than item: StoredItem) -> Bool {
        guard let legacyDate = legacy.modificationDate, let itemDate = item.modificationDate,
            legacyDate != stamp(of: item)?.supersededLegacyDate
        else { return false }
        return legacyDate > itemDate
    }

    /// A losing copy is removed only when it is known to be old, never on a guess.
    private func isStale(_ legacy: StoredItem, comparedTo item: StoredItem) -> Bool {
        let stamp = stamp(of: item)
        if stamp?.isDeleted == true { return true }
        guard let legacyDate = legacy.modificationDate else { return false }
        if legacyDate == stamp?.supersededLegacyDate { return true }
        return item.modificationDate.map { legacyDate < $0 } ?? false
    }

    // MARK: - Login-keychain cleanup

    /// Another build may have saved a newer value since `item` was read.
    private func deleteLegacy(_ identifier: SecretIdentifier, ifUnchangedFrom item: StoredItem) {
        let current = read(identifier, from: .login, includingValue: false)
        guard let currentItem = current.item, currentItem.modificationDate == item.modificationDate else { return }
        deleteLegacy(identifier)
    }

    /// Best effort: every later read finds the stale copy and tries again.
    private func deleteLegacy(_ identifier: SecretIdentifier) {
        let status = security.delete(query(identifier, in: .login) as CFDictionary)
        if status != errSecSuccess, status != errSecItemNotFound {
            Self.logger.error("A stale login-keychain copy was not removed: \(status, privacy: .public)")
        }
    }

    // MARK: - Items

    private func query(_ identifier: SecretIdentifier, in keychain: Keychain) -> [String: Any] {
        var query = matchingQuery(for: identifier)
        query[kSecUseDataProtectionKeychain as String] = keychain == .dataProtection
        return query
    }

    private func read(
        _ identifier: SecretIdentifier, from keychain: Keychain, includingValue: Bool
    ) -> (status: OSStatus, item: StoredItem?) {
        var query = query(identifier, in: keychain)
        query[kSecReturnAttributes as String] = true
        if includingValue { query[kSecReturnData as String] = true }
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        return security.copyMatching(query as CFDictionary)
    }

    private func attributes(_ data: Data, stamp: Data) -> [String: Any] {
        [
            kSecValueData as String: data,
            kSecAttrGeneric as String: stamp,
            kSecAttrAccessible as String: Self.accessibility
        ]
    }

    private func encodedStamp(isDeleted: Bool, superseding legacy: StoredItem?) throws -> Data {
        try JSONEncoder().encode(
            Stamp(revision: UUID(), isDeleted: isDeleted, supersededLegacyDate: legacy?.modificationDate))
    }

    private func stamp(of item: StoredItem) -> Stamp? {
        item.generic.flatMap { try? JSONDecoder().decode(Stamp.self, from: $0) }
    }
}
#endif
