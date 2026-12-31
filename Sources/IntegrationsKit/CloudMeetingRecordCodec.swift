import CloudKit
import CryptoKit
import Foundation
import PortavozCore
import StorageKit

public enum CloudMeetingRecordCodecError: Error, Equatable, Sendable {
    case invalidRecordType
    case invalidRecordIdentity
    case unsupportedFormat
    case invalidStorage
    case missingPayload
    case decryptionFailed
    case checksumMismatch
    case payloadIdentityMismatch
}

public enum CloudMeetingRecordProtection: Equatable, Sendable {
    case clientEncryptedInline
    case clientEncryptedAsset
    case unencryptedAsset
    case unsupportedFormat
}

/// One CKRecord plus the local file that backs a CKAsset until CloudKit has
/// finished saving it. Callers own that file's cleanup after a terminal send.
public struct CloudMeetingEncodedRecord: Sendable {
    public let record: CKRecord
    public let assetURL: URL?

    public init(record: CKRecord, assetURL: URL?) {
        self.record = record
        self.assetURL = assetURL
    }
}

/// Converts Portavoz's transport-neutral envelope into one private-zone
/// CloudKit record. Inline content uses `encryptedValues`; large content is
/// client-encrypted with AES-GCM using a random 256-bit per-record key stored
/// in `encryptedValues` before writing the `CKAsset`, so both paths share the
/// exact same CloudKit encrypted-field key chain. The local asset file receives
/// complete file protection and never contains audio.
public struct CloudMeetingRecordCodec: Sendable {
    public static let recordType = "MeetingReplica"
    public static let zoneID = CKRecordZone.ID(
        zoneName: "PortavozMeetings",
        ownerName: CKCurrentUserDefaultName)
    public static let defaultInlinePayloadLimit = 512 * 1_024
    public static let maxSupportedFormatVersion = 2
    public static let currentRecoveryVersion = 1

    private enum Field {
        static let formatVersion = "formatVersion"
        static let storage = "payloadStorage"
        static let inlinePayload = "payload"
        static let assetPayload = "payloadAsset"
        static let assetKey = "payloadAssetKey"
        static let payloadSHA256 = "payloadSHA256"
    }

    private enum Storage: String {
        case inline
        case asset
    }

    private static let inlineFormatVersion = 1
    private static let encryptedAssetFormatVersion = 2
    private static let assetKeyByteCount = 32
    private static let encryptedAssetSuffix = ".enc"

    public let inlinePayloadLimit: Int

    public init(inlinePayloadLimit: Int = Self.defaultInlinePayloadLimit) {
        precondition(inlinePayloadLimit > 0, "inline payload limit must be positive")
        self.inlinePayloadLimit = inlinePayloadLimit
    }

    public static func recordID(for meetingID: MeetingID) -> CKRecord.ID {
        CKRecord.ID(
            recordName: "meeting.\(meetingID.rawValue.uuidString.lowercased())",
            zoneID: zoneID)
    }

    public static func payloadSHA256(of record: CKRecord) -> String? {
        record.encryptedValues[Field.payloadSHA256]
    }

    public static func formatVersion(of record: CKRecord) -> Int? {
        record[Field.formatVersion]
    }

    public static func payloadProtection(of record: CKRecord) -> CloudMeetingRecordProtection {
        let formatVersion: Int? = record[Field.formatVersion]
        let storage = (record[Field.storage] as String?).flatMap(Storage.init(rawValue:))
        switch (formatVersion, storage) {
        case (inlineFormatVersion, .inline):
            return .clientEncryptedInline
        case (inlineFormatVersion, .asset):
            return .unencryptedAsset
        case (encryptedAssetFormatVersion, .asset):
            return .clientEncryptedAsset
        default:
            return .unsupportedFormat
        }
    }

    static func assetFileName(of record: CKRecord) -> String? {
        let asset: CKAsset? = record[Field.assetPayload]
        return asset?.fileURL?.lastPathComponent
    }

    /// Unique encrypted sibling name used when `encodeStagedPayload` upgrades
    /// an oversized staged envelope to an encrypted `CKAsset`, so concurrent or
    /// retried encodes never overwrite a live record's ciphertext with bytes
    /// encrypted under a different key.
    public static func makeEncryptedAssetFileName(for payloadFileName: String) -> String {
        "\(payloadFileName).\(UUID().uuidString.lowercased())\(encryptedAssetSuffix)"
    }

    public func encode(
        _ envelope: MeetingSyncEnvelope,
        existingRecord: CKRecord? = nil,
        assetDirectory: URL
    ) throws -> CloudMeetingEncodedRecord {
        let payload = try MeetingSyncEnvelopeCodec.encode(envelope)
        if payload.count <= inlinePayloadLimit {
            return try encodePayload(
                payload,
                envelope: envelope,
                existingRecord: existingRecord,
                asset: nil)
        }

        let recordID = Self.recordID(for: envelope.meetingID)
        let sealed = try encryptAssetPayload(payload, recordID: recordID)
        let assetURL = try writeProtectedAsset(sealed.ciphertext, to: assetDirectory)
        do {
            return try encodePayload(
                payload,
                envelope: envelope,
                existingRecord: existingRecord,
                asset: (url: assetURL, keyData: sealed.keyData))
        } catch {
            try? FileManager.default.removeItem(at: assetURL)
            throw error
        }
    }

    /// Encodes the exact protected bytes admitted by the durable transport
    /// store. An oversized `CKAsset` writes AES-GCM ciphertext to a unique
    /// `.enc` sibling so re-encodes never overwrite a live record's ciphertext
    /// and never expose plaintext outside `encryptedValues` key custody.
    public func encodeStagedPayload(
        at payloadURL: URL,
        expectedSHA256: String,
        existingRecord: CKRecord? = nil
    ) throws -> CloudMeetingEncodedRecord {
        let payload = try Data(contentsOf: payloadURL, options: [.mappedIfSafe])
        guard MeetingSyncEnvelopeCodec.sha256(payload) == expectedSHA256 else {
            throw CloudMeetingRecordCodecError.checksumMismatch
        }
        let envelope = try MeetingSyncEnvelopeCodec.decode(payload)
        guard payload.count > inlinePayloadLimit else {
            return try encodePayload(
                payload,
                envelope: envelope,
                existingRecord: existingRecord,
                asset: nil)
        }
        let recordID = Self.recordID(for: envelope.meetingID)
        let sealed = try encryptAssetPayload(payload, recordID: recordID)
        let encryptedURL = payloadURL
            .deletingLastPathComponent()
            .appendingPathComponent(
                Self.makeEncryptedAssetFileName(for: payloadURL.lastPathComponent))
        try CloudSyncProtectedFile.write(sealed.ciphertext, to: encryptedURL)
        do {
            return try encodePayload(
                payload,
                envelope: envelope,
                existingRecord: existingRecord,
                asset: (url: encryptedURL, keyData: sealed.keyData))
        } catch {
            try? FileManager.default.removeItem(at: encryptedURL)
            throw error
        }
    }

    public func decode(_ record: CKRecord) throws -> MeetingSyncEnvelope {
        guard record.recordType == Self.recordType else {
            throw CloudMeetingRecordCodecError.invalidRecordType
        }
        guard record.recordID.zoneID == Self.zoneID,
              let meetingID = Self.meetingID(from: record.recordID)
        else {
            throw CloudMeetingRecordCodecError.invalidRecordIdentity
        }
        let formatVersion: Int? = record[Field.formatVersion]
        guard let formatVersion,
              formatVersion == Self.inlineFormatVersion
                || formatVersion == Self.encryptedAssetFormatVersion
        else {
            throw CloudMeetingRecordCodecError.unsupportedFormat
        }
        let storageValue: String? = record[Field.storage]
        guard let storage = storageValue.flatMap(Storage.init(rawValue:)) else {
            throw CloudMeetingRecordCodecError.invalidStorage
        }

        let payload = try payload(from: record, storage: storage, formatVersion: formatVersion)
        let expectedDigest: String? = record.encryptedValues[Field.payloadSHA256]
        guard expectedDigest == MeetingSyncEnvelopeCodec.sha256(payload) else {
            throw CloudMeetingRecordCodecError.checksumMismatch
        }
        let envelope = try MeetingSyncEnvelopeCodec.decode(payload)
        guard envelope.meetingID == meetingID else {
            throw CloudMeetingRecordCodecError.invalidRecordIdentity
        }
        return envelope
    }

    private func encodePayload(
        _ payload: Data,
        envelope: MeetingSyncEnvelope,
        existingRecord: CKRecord?,
        asset: (url: URL, keyData: Data)?
    ) throws -> CloudMeetingEncodedRecord {
        let decoded = try MeetingSyncEnvelopeCodec.decode(payload)
        guard decoded.meetingID == envelope.meetingID,
              decoded.sourceDeviceID == envelope.sourceDeviceID,
              decoded.generation == envelope.generation
        else {
            throw CloudMeetingRecordCodecError.payloadIdentityMismatch
        }
        let recordID = Self.recordID(for: envelope.meetingID)
        let record = try reusableRecord(existingRecord, recordID: recordID)
        record[Field.formatVersion] = asset == nil
            ? Self.inlineFormatVersion
            : Self.encryptedAssetFormatVersion
        record.encryptedValues[Field.payloadSHA256] = MeetingSyncEnvelopeCodec.sha256(payload)

        if let asset {
            let assetURL = asset.url
            record[Field.storage] = Storage.asset.rawValue
            record.encryptedValues[Field.inlinePayload] = nil as Data?
            record.encryptedValues[Field.assetKey] = asset.keyData
            record[Field.assetPayload] = CKAsset(fileURL: assetURL)
            return CloudMeetingEncodedRecord(record: record, assetURL: assetURL)
        } else {
            record[Field.storage] = Storage.inline.rawValue
            record.encryptedValues[Field.inlinePayload] = payload
            record.encryptedValues[Field.assetKey] = nil as Data?
            record[Field.assetPayload] = nil as CKAsset?
            return CloudMeetingEncodedRecord(record: record, assetURL: nil)
        }
    }

    private func reusableRecord(
        _ existingRecord: CKRecord?,
        recordID: CKRecord.ID
    ) throws -> CKRecord {
        guard let existingRecord else {
            return CKRecord(recordType: Self.recordType, recordID: recordID)
        }
        guard existingRecord.recordType == Self.recordType else {
            throw CloudMeetingRecordCodecError.invalidRecordType
        }
        guard existingRecord.recordID == recordID else {
            throw CloudMeetingRecordCodecError.invalidRecordIdentity
        }
        return existingRecord
    }

    private func payload(
        from record: CKRecord,
        storage: Storage,
        formatVersion: Int
    ) throws -> Data {
        switch storage {
        case .inline:
            guard record[Field.assetPayload] as CKAsset? == nil,
                  formatVersion == Self.inlineFormatVersion,
                  let payload: Data = record.encryptedValues[Field.inlinePayload]
            else {
                throw CloudMeetingRecordCodecError.missingPayload
            }
            return payload
        case .asset:
            guard record.encryptedValues[Field.inlinePayload] as Data? == nil,
                  let asset: CKAsset = record[Field.assetPayload],
                  let fileURL = asset.fileURL
            else {
                throw CloudMeetingRecordCodecError.missingPayload
            }
            let rawData = try Data(contentsOf: fileURL, options: [.mappedIfSafe])
            // Format-1 assets predate client encryption; `decode` admits them
            // only when they match the digest in `encryptedValues`.
            guard formatVersion != Self.inlineFormatVersion else { return rawData }
            guard let keyData: Data = record.encryptedValues[Field.assetKey] else {
                throw CloudMeetingRecordCodecError.decryptionFailed
            }
            return try decryptAssetPayload(
                rawData,
                keyData: keyData,
                recordID: record.recordID)
        }
    }

    private func encryptAssetPayload(
        _ payload: Data,
        recordID: CKRecord.ID
    ) throws -> (ciphertext: Data, keyData: Data) {
        let key = SymmetricKey(size: .bits256)
        let sealed = try AES.GCM.seal(
            payload,
            using: key,
            authenticating: Data(recordID.recordName.utf8))
        guard let combined = sealed.combined else {
            throw CloudMeetingRecordCodecError.decryptionFailed
        }
        let keyData = key.withUnsafeBytes { Data($0) }
        return (combined, keyData)
    }

    private func decryptAssetPayload(
        _ ciphertext: Data,
        keyData: Data,
        recordID: CKRecord.ID
    ) throws -> Data {
        guard keyData.count == Self.assetKeyByteCount else {
            throw CloudMeetingRecordCodecError.decryptionFailed
        }
        do {
            let box = try AES.GCM.SealedBox(combined: ciphertext)
            let key = SymmetricKey(data: keyData)
            return try AES.GCM.open(
                box,
                using: key,
                authenticating: Data(recordID.recordName.utf8))
        } catch {
            throw CloudMeetingRecordCodecError.decryptionFailed
        }
    }

    private func writeProtectedAsset(_ payload: Data, to directory: URL) throws -> URL {
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o700],
            ofItemAtPath: directory.path)
        let assetURL = directory
            .appendingPathComponent(UUID().uuidString.lowercased())
            .appendingPathExtension("portavoz-sync")
        try CloudSyncProtectedFile.write(payload, to: assetURL)
        return assetURL
    }

    public static func meetingID(from recordID: CKRecord.ID) -> MeetingID? {
        let prefix = "meeting."
        guard recordID.recordName.hasPrefix(prefix),
              let uuid = UUID(uuidString: String(recordID.recordName.dropFirst(prefix.count)))
        else { return nil }
        return MeetingID(rawValue: uuid)
    }
}
