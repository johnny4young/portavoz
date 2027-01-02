#if os(macOS)
import Foundation
import OSLog
import PortavozCore
import Security

/// The release app's path: the Data Protection Keychain always wins. The login
/// keychain is read only to move a secret that an older release left there.
extension KeychainSecretStore {
    private enum Keychain {
        case dataProtection, login
    }

    private static let maximumReadPasses = 4
    /// `kSecAttrGeneric` of an item whose login copy is gone. Until then it holds
    /// the revision of the write, and the next read tries the cleanup again.
    private static let settled = Data("settled".utf8)
    private static let logger = Logger(subsystem: "app.portavoz", category: "KeychainSecretStore")

    /// Replaces a login copy that macOS lets us overwrite but not delete.
    /// Releases up to 2.6.0 must not take it for a secret: they reject invalid
    /// UTF-8, and they ignore a license they cannot decode but stop at a read error.
    static func erasedPayload(for identifier: SecretIdentifier) -> Data {
        identifier == .proLicenseActivation ? Data("{}".utf8) : Data([0xFF])
    }

    func dataProtectionValue(for identifier: SecretIdentifier) throws -> String? {
        for _ in 0..<Self.maximumReadPasses {
            let active = read(identifier, from: .dataProtection)
            if active.status == errSecSuccess, let item = active.item {
                let value = try decodeStrictUTF8(item.data)
                if item.generic != Self.settled { eraseReplacedLoginCopy(of: item, identifier) }
                return value
            }
            guard active.status == errSecItemNotFound else { throw SecretError.keychain(active.status) }
            try requireDataProtectionAccess()

            let login = read(identifier, from: .login)
            switch login.status {
            case errSecSuccess where login.item?.data != Self.erasedPayload(for: identifier):
                let value = try decodeStrictUTF8(login.item?.data)
                if migrate(value, identifier) { return value }
            case errSecSuccess, errSecItemNotFound:
                // Another process may have moved the secret between the two reads.
                let moved = read(identifier, from: .dataProtection).status
                if moved == errSecItemNotFound { return nil }
                guard moved == errSecSuccess else { throw SecretError.keychain(moved) }
            default:
                throw SecretError.keychain(login.status)
            }
        }
        throw SecretError.contended
    }

    func setDataProtectionValue(_ secret: String, for identifier: SecretIdentifier) throws {
        let item = newItem(secret)
        try write(attributes(item), query: query(identifier, in: .dataProtection))
        eraseReplacedLoginCopy(of: item, identifier)
    }

    /// The login copy goes first: if it stays readable this throws with the
    /// secret still in place, instead of a later read bringing it back.
    func deleteDataProtectionValue(for identifier: SecretIdentifier) throws {
        try requireDataProtectionAccess()
        let erased = eraseLoginCopy(identifier)
        guard erased == errSecSuccess else { throw SecretError.keychain(erased) }
        let status = security.delete(query(identifier, in: .dataProtection) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw SecretError.keychain(status) }
    }

    /// Without the entitlement a read answers "not found", which would look like
    /// a missing secret. Only a write or delete is refused, so delete an item
    /// that never exists.
    private func requireDataProtectionAccess() throws {
        let probe = query(SecretIdentifier(rawValue: "app.portavoz.access-check"), in: .dataProtection)
        let status = security.delete(probe as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw SecretError.keychain(status) }
    }

    // MARK: - Login copy

    /// False when another process changed the secret meanwhile and it must be read again.
    private func migrate(_ value: String, _ identifier: SecretIdentifier) -> Bool {
        let item = newItem(value)
        let target = query(identifier, in: .dataProtection)
        let status = security.add(target.merging(attributes(item)) { _, new in new } as CFDictionary)
        if status == errSecDuplicateItem { return false }
        guard status == errSecSuccess else { return true }

        let login = read(identifier, from: .login)
        switch login.status {
        case errSecSuccess where login.item?.data == item.data:
            eraseReplacedLoginCopy(of: item, identifier)
            return true
        case errSecSuccess, errSecItemNotFound:
            // Deleted or replaced after we read it: take back only what we added.
            var added = target
            added[kSecAttrGeneric as String] = item.generic
            _ = security.delete(added as CFDictionary)
            return false
        default:
            return true
        }
    }

    /// Runs only once the new item reads back as written. A refusal is not an
    /// error: the secret is saved, and the item stays marked for the next read.
    private func eraseReplacedLoginCopy(of item: StoredItem, _ identifier: SecretIdentifier) {
        let stored = read(identifier, from: .dataProtection).item
        guard let stored, stored.data == item.data, stored.generic == item.generic else { return }
        let status = eraseLoginCopy(identifier)
        guard status == errSecSuccess else {
            Self.logger.error("A replaced login-keychain copy remains: \(status, privacy: .public)")
            return
        }
        var target = query(identifier, in: .dataProtection)
        target[kSecAttrGeneric as String] = item.generic
        _ = security.update(target as CFDictionary, [kSecAttrGeneric as String: Self.settled] as CFDictionary)
    }

    /// macOS refuses to delete an item another build created, but lets us overwrite it.
    private func eraseLoginCopy(_ identifier: SecretIdentifier) -> OSStatus {
        let target = query(identifier, in: .login) as CFDictionary
        var status = security.delete(target)
        if status != errSecSuccess, status != errSecItemNotFound {
            let erased = [kSecValueData as String: Self.erasedPayload(for: identifier)]
            status = security.update(target, erased as CFDictionary)
        }
        return status == errSecItemNotFound ? errSecSuccess : status
    }

    // MARK: - Items

    private func newItem(_ value: String) -> StoredItem {
        StoredItem(data: Data(value.utf8), generic: Data(UUID().uuidString.utf8))
    }

    private func attributes(_ item: StoredItem) -> [String: Any] {
        var values: [String: Any] = [kSecAttrAccessible as String: Self.accessibility]
        values[kSecValueData as String] = item.data
        values[kSecAttrGeneric as String] = item.generic
        return values
    }

    private func query(_ identifier: SecretIdentifier, in keychain: Keychain) -> [String: Any] {
        var query = matchingQuery(for: identifier)
        query[kSecUseDataProtectionKeychain as String] = keychain == .dataProtection
        return query
    }

    private func read(
        _ identifier: SecretIdentifier, from keychain: Keychain
    ) -> (status: OSStatus, item: StoredItem?) {
        var query = query(identifier, in: keychain)
        query[kSecReturnAttributes as String] = true
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        return security.copyMatching(query as CFDictionary)
    }
}
#endif
