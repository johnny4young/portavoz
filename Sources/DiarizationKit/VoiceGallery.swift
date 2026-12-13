import CryptoKit
import Foundation
import PortavozCore

/// A voice the user explicitly asked Portavoz to remember, so future
/// meetings can recognize the participant's name from their voice.
public struct RememberedVoice: Codable, Sendable, Identifiable {
    public let id: UUID
    public let name: String
    public let embedding: [Float]
    public let createdAt: Date
    /// When the user confirmed the participant knows their voice is saved.
    /// `nil` for legacy entries saved before consent tracking existed.
    public let consentedAt: Date?
    /// Optional free-text note describing consent context.
    public let consentNote: String?
    /// Optional expiry date after which the voiceprint is purged on load.
    public let expiresAt: Date?

    public init(
        id: UUID = UUID(),
        name: String,
        embedding: [Float],
        createdAt: Date = Date(),
        consentedAt: Date? = nil,
        consentNote: String? = nil,
        expiresAt: Date? = nil
    ) {
        self.id = id
        self.name = name
        self.embedding = embedding
        self.createdAt = createdAt
        self.consentedAt = consentedAt
        self.consentNote = consentNote
        self.expiresAt = expiresAt
    }

    public var hasRecordedConsent: Bool {
        consentedAt != nil
    }

    public func isExpired(at now: Date = Date()) -> Bool {
        guard let expiresAt else { return false }
        return expiresAt <= now
    }

    public func isExpiringSoon(
        at now: Date = Date(),
        within window: TimeInterval = 30 * 24 * 60 * 60
    ) -> Bool {
        guard let expiresAt, expiresAt > now else { return false }
        return expiresAt.timeIntervalSince(now) <= window
    }
}

/// Persists the voices of OTHER participants the user chose to remember.
/// Third-party voice embeddings are more sensitive than the user's own
/// (D8), so the rules are stricter than `VoiceprintStore`'s:
/// - a voice enters the gallery ONLY through an explicit user gesture
///   ("Remember this voice") with consent confirmation and optional expiry;
/// - encrypted at rest (AES-GCM, key only in the Keychain), never synced;
/// - expired voices are purged automatically when the gallery is opened;
/// - each voice is individually removable, and `deleteAll()` destroys the
///   file and the key in one action;
/// - matches appear as suggestions in the UI by default, and are applied
///   automatically before summary only when the user opts into automatic
///   voice naming in Settings.
public struct VoiceGallery: Sendable {
    private let secrets: any SecretStoring
    private let keyIdentifier: SecretIdentifier
    private let fileURL: URL

    /// `~/Library/Application Support/Portavoz/voice-gallery.enc`
    public init(
        secrets: any SecretStoring,
        directory: URL = VoiceprintStore.defaultDirectory,
        keyIdentifier: SecretIdentifier = .voiceGalleryKey
    ) {
        self.secrets = secrets
        self.fileURL = directory.appendingPathComponent("voice-gallery.enc")
        self.keyIdentifier = keyIdentifier
    }

    /// A momentary presence snapshot. Authoritative operations re-check while
    /// holding the cross-process storage transaction.
    public var exists: Bool {
        fileExists
    }

    /// Reads all active remembered voices and purges any whose `expiresAt`
    /// has passed at `now`.
    public func voices(now: Date = Date()) throws -> [RememberedVoice] {
        guard fileExists else { return [] }
        return try VoiceIdentityStorageTransaction.withExclusiveAccess(to: fileURL) {
            let all = try readWithoutLock()
            let active = all.filter { !$0.isExpired(at: now) }
            if active.count != all.count {
                // Keep returning valid non-expired entries even if persisting
                // the purge fails; the next read will retry the rewrite.
                do {
                    if active.isEmpty {
                        try deleteAllWithoutLock()
                    } else {
                        try writeWithoutLock(active)
                    }
                } catch {}
            }
            return active
        }
    }

    private func readWithoutLock() throws -> [RememberedVoice] {
        guard fileExists else { return [] }
        let key = try VoiceIdentityStorage.key(
            secrets: secrets,
            identifier: keyIdentifier,
            allowCreation: false)
        let combined = try Data(contentsOf: fileURL)
        let box = try AES.GCM.SealedBox(combined: combined)
        let plaintext = try AES.GCM.open(box, using: key)
        return try JSONDecoder().decode([RememberedVoice].self, from: plaintext)
    }

    /// Adds (or replaces, matching by name case-insensitively) a voice.
    /// Replacing keeps the gallery one-embedding-per-person: re-remembering
    /// someone refreshes their voice rather than accumulating stale ones.
    public func remember(_ voice: RememberedVoice, now: Date = Date()) throws {
        try VoiceIdentityStorageTransaction.withExclusiveAccess(to: fileURL) {
            var all = try readWithoutLock()
            all.removeAll {
                $0.isExpired(at: now)
                    || $0.name.compare(voice.name, options: .caseInsensitive) == .orderedSame
            }
            all.append(voice)
            try writeWithoutLock(all)
        }
    }

    /// Records explicit consent and retention expiry for an existing legacy
    /// voice entry without re-extracting its embedding.
    public func confirmConsent(
        id: UUID,
        consentedAt: Date = Date(),
        consentNote: String? = nil,
        expiresAt: Date? = nil,
        now: Date = Date()
    ) throws {
        try VoiceIdentityStorageTransaction.withExclusiveAccess(to: fileURL) {
            var all = try readWithoutLock().filter { !$0.isExpired(at: now) }
            guard let index = all.firstIndex(where: { $0.id == id }) else { return }
            let current = all[index]
            all[index] = RememberedVoice(
                id: current.id,
                name: current.name,
                embedding: current.embedding,
                createdAt: current.createdAt,
                consentedAt: consentedAt,
                consentNote: consentNote ?? current.consentNote,
                expiresAt: expiresAt)
            try writeWithoutLock(all)
        }
    }

    public func remove(id: UUID) throws {
        try VoiceIdentityStorageTransaction.withExclusiveAccess(to: fileURL) {
            let remaining = try readWithoutLock().filter { $0.id != id }
            if remaining.isEmpty {
                try deleteAllWithoutLock()
            } else {
                try writeWithoutLock(remaining)
            }
        }
    }

    /// One action, both halves gone (D8).
    public func deleteAll() throws {
        try VoiceIdentityStorageTransaction.withExclusiveAccess(to: fileURL) {
            try deleteAllWithoutLock()
        }
    }

    private var fileExists: Bool {
        FileManager.default.fileExists(atPath: fileURL.path)
    }

    private func deleteAllWithoutLock() throws {
        if fileExists {
            try FileManager.default.removeItem(at: fileURL)
        }
        try secrets.delete(keyIdentifier)
    }

    private func writeWithoutLock(_ voices: [RememberedVoice]) throws {
        let key = try VoiceIdentityStorage.key(
            secrets: secrets,
            identifier: keyIdentifier,
            allowCreation: !fileExists)
        let plaintext = try JSONEncoder().encode(voices)
        let sealed = try AES.GCM.seal(plaintext, using: key)
        let combined = try VoiceIdentityStorage.combinedData(from: sealed)
        try combined.write(to: fileURL, options: .atomic)
    }
}
