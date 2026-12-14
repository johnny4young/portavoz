import CloudKit
import Foundation
@testable import IntegrationsKit
import PortavozCore
import StorageKit
import XCTest

final class CloudMeetingRecordCodecTests: XCTestCase {
    func testInlinePayloadUsesEncryptedValuesAndRoundTrips() throws {
        let envelope = makeEnvelope()
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let encoded = try CloudMeetingRecordCodec().encode(
            envelope,
            assetDirectory: directory)

        XCTAssertNil(encoded.assetURL)
        XCTAssertEqual(encoded.record.recordType, CloudMeetingRecordCodec.recordType)
        XCTAssertEqual(
            encoded.record.recordID,
            CloudMeetingRecordCodec.recordID(for: envelope.meetingID))
        XCTAssertTrue(encoded.record.encryptedValues.allKeys().contains("payload"))
        XCTAssertTrue(encoded.record.encryptedValues.allKeys().contains("payloadSHA256"))
        let decoded = try CloudMeetingRecordCodec().decode(encoded.record)
        assertEquivalent(decoded, envelope)
    }

    func testOversizedPayloadUsesProtectedAssetAndRoundTrips() throws {
        let envelope = makeEnvelope()
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let codec = CloudMeetingRecordCodec(inlinePayloadLimit: 1)

        let encoded = try codec.encode(envelope, assetDirectory: directory)

        let assetURL = try XCTUnwrap(encoded.assetURL)
        let capabilities = try CloudSyncProtectedFile.publicationCapabilities(in: directory)
        XCTAssertTrue(FileManager.default.fileExists(atPath: assetURL.path))
        let isExcludedFromBackup: Bool? = if capabilities.backupExclusion {
            try assetURL.resourceValues(
                forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup
        } else {
            nil
        }
        XCTAssertTrue(
            !capabilities.backupExclusion || isExcludedFromBackup == true)
        let permissions = try XCTUnwrap(
            FileManager.default.attributesOfItem(atPath: assetURL.path)[.posixPermissions]
                as? NSNumber)
        XCTAssertEqual(permissions.intValue & 0o777, 0o600)
        let protection = try FileManager.default.attributesOfItem(
            atPath: assetURL.path)[.protectionKey] as? FileProtectionType
        XCTAssertTrue(!capabilities.completeProtection || protection == .complete)
        XCTAssertTrue(encoded.record.allKeys().contains("payloadAsset"))
        XCTAssertEqual(encoded.record["formatVersion"] as? Int, 2)
        XCTAssertFalse(encoded.record.encryptedValues.allKeys().contains("payload"))
        let assetKey: Data = try XCTUnwrap(encoded.record.encryptedValues["payloadAssetKey"])
        XCTAssertEqual(assetKey.count, 32)
        let onDiskBytes = try Data(contentsOf: assetURL)
        XCTAssertFalse(
            String(decoding: onDiskBytes, as: UTF8.self).contains("Private roadmap"),
            "CKAsset file must hold AES-GCM ciphertext, never plaintext meeting text")
        XCTAssertThrowsError(try MeetingSyncEnvelopeCodec.decode(onDiskBytes))
        let decoded = try codec.decode(encoded.record)
        assertEquivalent(decoded, envelope)
    }

    func testSixHundredKilobytePayloadEncryptsAssetAndRejectsTampering() throws {
        let meetingID = MeetingID(rawValue: UUID(
            uuidString: "20000000-0000-0000-0000-000000000099")!)
        let largeText = String(repeating: "Confidential roadmap note. ", count: 24_000)
        let meeting = Meeting(
            id: meetingID,
            title: "Long Strategy Review",
            startedAt: Date(timeIntervalSince1970: 1_784_300_000),
            language: "en")
        let segment = TranscriptSegment(
            meetingID: meetingID,
            channel: .system,
            text: largeText,
            startTime: 0,
            endTime: 60,
            isFinal: true)
        let aggregate = MeetingSyncAggregate(
            meeting: MeetingSyncTimed(
                value: meeting,
                createdAt: meeting.startedAt,
                updatedAt: meeting.startedAt),
            speakers: [],
            segments: [MeetingSyncTimed(
                value: segment,
                createdAt: meeting.startedAt,
                updatedAt: meeting.startedAt)],
            summaries: [],
            contextItems: [],
            companionCards: [])
        let envelope = MeetingSyncEnvelope(
            meetingID: meetingID,
            sourceDeviceID: UUID(
                uuidString: "20000000-0000-0000-0000-000000000002")!,
            generation: 1,
            changedAt: meeting.startedAt,
            mutation: .upsert(aggregate))
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let codec = CloudMeetingRecordCodec()

        let encoded = try codec.encode(envelope, assetDirectory: directory)
        let assetURL = try XCTUnwrap(encoded.assetURL)
        XCTAssertEqual(encoded.record["payloadStorage"] as? String, "asset")
        let ciphertext = try Data(contentsOf: assetURL)
        XCTAssertGreaterThan(ciphertext.count, CloudMeetingRecordCodec.defaultInlinePayloadLimit)
        XCTAssertFalse(String(decoding: ciphertext, as: UTF8.self).contains("Confidential roadmap note"))

        let decoded = try codec.decode(encoded.record)
        assertEquivalent(decoded, envelope)

        // Tampering with ciphertext must fail decryption before decoding.
        var tampered = ciphertext
        tampered[tampered.count - 1] ^= 0xFF
        try tampered.write(to: assetURL, options: .atomic)
        XCTAssertThrowsError(try codec.decode(encoded.record)) { error in
            XCTAssertEqual(error as? CloudMeetingRecordCodecError, .decryptionFailed)
        }
    }

    func testStagedOversizedPayloadWritesEncryptedSiblingAndTransitionToInlineClearsKey() throws {
        let envelope = makeEnvelope()
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let payload = try MeetingSyncEnvelopeCodec.encode(envelope)
        let stagedURL = directory.appendingPathComponent("staged.payload")
        try CloudSyncProtectedFile.write(payload, to: stagedURL)
        let codec = CloudMeetingRecordCodec(inlinePayloadLimit: 1)

        let encoded = try codec.encodeStagedPayload(
            at: stagedURL,
            expectedSHA256: MeetingSyncEnvelopeCodec.sha256(payload))
        let assetURL = try XCTUnwrap(encoded.assetURL)
        XCTAssertNotEqual(assetURL, stagedURL)
        XCTAssertTrue(assetURL.lastPathComponent.hasPrefix("staged.payload."))
        XCTAssertEqual(assetURL.pathExtension, "enc")
        XCTAssertEqual(try Data(contentsOf: stagedURL), payload)
        XCTAssertNotEqual(try Data(contentsOf: assetURL), payload)

        // Re-encoding the same staged payload must write a distinct `.enc` file so
        // an earlier in-flight CKRecord still decodes with its own key.
        let secondEncoded = try codec.encodeStagedPayload(
            at: stagedURL,
            expectedSHA256: MeetingSyncEnvelopeCodec.sha256(payload))
        let secondAssetURL = try XCTUnwrap(secondEncoded.assetURL)
        XCTAssertNotEqual(secondAssetURL, assetURL)
        assertEquivalent(try codec.decode(encoded.record), envelope)
        assertEquivalent(try codec.decode(secondEncoded.record), envelope)

        // Switching back to inline (e.g., tombstone) must clear the encrypted asset key.
        let deletion = MeetingSyncEnvelope(
            meetingID: envelope.meetingID,
            sourceDeviceID: envelope.sourceDeviceID,
            generation: envelope.generation + 1,
            changedAt: envelope.changedAt.addingTimeInterval(1),
            mutation: .delete)
        let inlineEncoded = try CloudMeetingRecordCodec().encode(
            deletion,
            existingRecord: encoded.record,
            assetDirectory: directory)
        XCTAssertEqual(inlineEncoded.record["formatVersion"] as? Int, 1)
        XCTAssertFalse(inlineEncoded.record.encryptedValues.allKeys().contains("payloadAssetKey"))
        XCTAssertNil(inlineEncoded.record["payloadAsset"] as CKAsset?)

        // Transitioning inline -> asset must clear inline payload and write v2 key.
        let upgradedToAsset = try codec.encode(
            envelope,
            existingRecord: inlineEncoded.record,
            assetDirectory: directory)
        XCTAssertEqual(upgradedToAsset.record["formatVersion"] as? Int, 2)
        XCTAssertFalse(upgradedToAsset.record.encryptedValues.allKeys().contains("payload"))
        XCTAssertTrue(upgradedToAsset.record.encryptedValues.allKeys().contains("payloadAssetKey"))
        assertEquivalent(try codec.decode(upgradedToAsset.record), envelope)
    }

    func testEncryptedAssetRejectsStrippedWrongMalformedAndMismatchedRecordKeys() throws {
        let envelope = makeEnvelope()
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let codec = CloudMeetingRecordCodec(inlinePayloadLimit: 1)

        // 1. Stripped key on formatVersion 2 fails closed with .decryptionFailed.
        let stripped = try codec.encode(envelope, assetDirectory: directory)
        stripped.record.encryptedValues["payloadAssetKey"] = nil as Data?
        XCTAssertThrowsError(try codec.decode(stripped.record)) { error in
            XCTAssertEqual(error as? CloudMeetingRecordCodecError, .decryptionFailed)
        }

        // 2. Non-Data key fails closed, and relabeling ciphertext as v1 never admits it.
        let nonDataKey = try codec.encode(envelope, assetDirectory: directory)
        nonDataKey.record.encryptedValues["payloadAssetKey"] = "not-bytes"
        XCTAssertThrowsError(try codec.decode(nonDataKey.record)) { error in
            XCTAssertEqual(error as? CloudMeetingRecordCodecError, .decryptionFailed)
        }
        nonDataKey.record["formatVersion"] = 1
        XCTAssertThrowsError(try codec.decode(nonDataKey.record)) { error in
            XCTAssertEqual(error as? CloudMeetingRecordCodecError, .checksumMismatch)
        }

        // 3. Wrong key and wrong key length both fail with .decryptionFailed.
        let wrongKey = try codec.encode(envelope, assetDirectory: directory)
        wrongKey.record.encryptedValues["payloadAssetKey"] = Data(repeating: 0xAB, count: 32)
        XCTAssertThrowsError(try codec.decode(wrongKey.record)) { error in
            XCTAssertEqual(error as? CloudMeetingRecordCodecError, .decryptionFailed)
        }
        wrongKey.record.encryptedValues["payloadAssetKey"] = Data(repeating: 0xAB, count: 16)
        XCTAssertThrowsError(try codec.decode(wrongKey.record)) { error in
            XCTAssertEqual(error as? CloudMeetingRecordCodecError, .decryptionFailed)
        }

        // 4. Transplanting ciphertext + key onto a different recordID fails AAD verification.
        let source = try codec.encode(envelope, assetDirectory: directory)
        let otherMeetingID = MeetingID(rawValue: UUID(
            uuidString: "20000000-0000-0000-0000-000000000077")!)
        let transplanted = CKRecord(
            recordType: CloudMeetingRecordCodec.recordType,
            recordID: CloudMeetingRecordCodec.recordID(for: otherMeetingID))
        transplanted["formatVersion"] = source.record["formatVersion"]
        transplanted["payloadStorage"] = source.record["payloadStorage"]
        transplanted["payloadAsset"] = CKAsset(fileURL: try XCTUnwrap(source.assetURL))
        transplanted.encryptedValues["payloadAssetKey"] =
            source.record.encryptedValues["payloadAssetKey"] as Data?
        transplanted.encryptedValues["payloadSHA256"] =
            source.record.encryptedValues["payloadSHA256"] as String?
        XCTAssertThrowsError(try codec.decode(transplanted)) { error in
            XCTAssertEqual(error as? CloudMeetingRecordCodecError, .decryptionFailed)
        }
    }

    func testLegacyUnencryptedV1AssetStillDecodesWhenChecksumMatches() throws {
        let envelope = makeEnvelope()
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let plaintext = try MeetingSyncEnvelopeCodec.encode(envelope)
        let legacyURL = directory.appendingPathComponent("legacy.portavoz-sync")
        try CloudSyncProtectedFile.write(plaintext, to: legacyURL)
        let record = CKRecord(
            recordType: CloudMeetingRecordCodec.recordType,
            recordID: CloudMeetingRecordCodec.recordID(for: envelope.meetingID))
        record["formatVersion"] = 1
        record["payloadStorage"] = "asset"
        record.encryptedValues["payloadSHA256"] = MeetingSyncEnvelopeCodec.sha256(plaintext)
        record["payloadAsset"] = CKAsset(fileURL: legacyURL)

        let decoded = try CloudMeetingRecordCodec().decode(record)
        assertEquivalent(decoded, envelope)
    }

    func testV1RecordSavedOverV2IgnoresOnlyTheLeftoverAssetKey() throws {
        let envelope = makeEnvelope()
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let plaintext = try MeetingSyncEnvelopeCodec.encode(envelope)
        let sealed = try CloudMeetingRecordCodec(inlinePayloadLimit: 1).encode(
            envelope,
            assetDirectory: directory)
        let leftoverKey: Data = try XCTUnwrap(
            sealed.record.encryptedValues["payloadAssetKey"])
        let codec = CloudMeetingRecordCodec()

        let inline = try codec.encode(envelope, assetDirectory: directory).record
        inline.encryptedValues["payloadAssetKey"] = leftoverKey
        assertEquivalent(try codec.decode(inline), envelope)

        let plaintextURL = directory.appendingPathComponent("older-build.portavoz-sync")
        try CloudSyncProtectedFile.write(plaintext, to: plaintextURL)
        let asset = sealed.record
        asset["formatVersion"] = 1
        asset["payloadAsset"] = CKAsset(fileURL: plaintextURL)
        assertEquivalent(try codec.decode(asset), envelope)

        // Plaintext that the encrypted digest does not vouch for is rejected.
        try (plaintext + Data([0])).write(to: plaintextURL, options: .atomic)
        XCTAssertThrowsError(try codec.decode(asset)) { error in
            XCTAssertEqual(error as? CloudMeetingRecordCodecError, .checksumMismatch)
        }
        try plaintext.write(to: plaintextURL, options: .atomic)
        asset.encryptedValues["payloadSHA256"] = nil as String?
        XCTAssertThrowsError(try codec.decode(asset)) { error in
            XCTAssertEqual(error as? CloudMeetingRecordCodecError, .checksumMismatch)
        }

        // The same plaintext in a v2 record still fails closed.
        asset.encryptedValues["payloadSHA256"] = MeetingSyncEnvelopeCodec.sha256(plaintext)
        asset["formatVersion"] = 2
        XCTAssertThrowsError(try codec.decode(asset)) { error in
            XCTAssertEqual(error as? CloudMeetingRecordCodecError, .decryptionFailed)
        }
        inline["formatVersion"] = 2
        XCTAssertThrowsError(try codec.decode(inline)) { error in
            XCTAssertEqual(error as? CloudMeetingRecordCodecError, .missingPayload)
        }
    }

    func testProtectedPublicationDowngradesOnlyUnsupportedMetadataErrors() {
        let unsupported = NSError(domain: NSPOSIXErrorDomain, code: Int(EINVAL))
        let wrappedUnsupported = NSError(
            domain: NSCocoaErrorDomain,
            code: CocoaError.fileWriteUnknown.rawValue,
            userInfo: [
                NSUnderlyingErrorKey: NSError(
                    domain: NSPOSIXErrorDomain,
                    code: Int(ENOTSUP))
            ])
        let denied = NSError(domain: NSPOSIXErrorDomain, code: Int(EACCES))

        XCTAssertTrue(CloudSyncProtectedFile.isUnsupportedMetadataError(unsupported))
        XCTAssertTrue(CloudSyncProtectedFile.isUnsupportedMetadataError(wrappedUnsupported))
        XCTAssertFalse(CloudSyncProtectedFile.isUnsupportedMetadataError(denied))
        XCTAssertFalse(
            CloudSyncProtectedFile.isUnsupportedMetadataError(CocoaError(.fileWriteUnknown)))
    }

    func testChecksumRejectsTamperedInlinePayload() throws {
        let envelope = makeEnvelope()
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let codec = CloudMeetingRecordCodec()
        let encoded = try codec.encode(envelope, assetDirectory: directory)
        let payload: Data = try XCTUnwrap(encoded.record.encryptedValues["payload"])
        encoded.record.encryptedValues["payload"] = payload + Data([0])

        XCTAssertThrowsError(try codec.decode(encoded.record)) { error in
            XCTAssertEqual(error as? CloudMeetingRecordCodecError, .checksumMismatch)
        }
    }

    func testMixedInlineAndAssetStorageFailsClosed() throws {
        let envelope = makeEnvelope()
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let codec = CloudMeetingRecordCodec()
        let encoded = try codec.encode(envelope, assetDirectory: directory)
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true)
        let foreignAsset = directory.appendingPathComponent("foreign")
        try Data("not the payload".utf8).write(to: foreignAsset, options: .atomic)
        encoded.record["payloadAsset"] = CKAsset(fileURL: foreignAsset)

        XCTAssertThrowsError(try codec.decode(encoded.record)) { error in
            XCTAssertEqual(error as? CloudMeetingRecordCodecError, .missingPayload)
        }
    }

    func testRecordMetadataAndExistingRecordIdentityFailClosed() throws {
        let envelope = makeEnvelope()
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let codec = CloudMeetingRecordCodec()
        let wrongType = CKRecord(
            recordType: "Other",
            recordID: CloudMeetingRecordCodec.recordID(for: envelope.meetingID))
        XCTAssertThrowsError(try codec.encode(
            envelope,
            existingRecord: wrongType,
            assetDirectory: directory)) { error in
            XCTAssertEqual(error as? CloudMeetingRecordCodecError, .invalidRecordType)
        }

        let encoded = try codec.encode(envelope, assetDirectory: directory)
        encoded.record["formatVersion"] = 99
        XCTAssertThrowsError(try codec.decode(encoded.record)) { error in
            XCTAssertEqual(error as? CloudMeetingRecordCodecError, .unsupportedFormat)
        }
    }

    func testDeletionIsAnEncryptedTombstoneSaveNotARecordDelete() throws {
        let original = makeEnvelope()
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let codec = CloudMeetingRecordCodec()
        let first = try codec.encode(original, assetDirectory: directory)
        let deletion = MeetingSyncEnvelope(
            meetingID: original.meetingID,
            sourceDeviceID: original.sourceDeviceID,
            generation: original.generation + 1,
            changedAt: original.changedAt.addingTimeInterval(1),
            mutation: .delete)

        let encoded = try codec.encode(
            deletion,
            existingRecord: first.record,
            assetDirectory: directory)

        XCTAssertTrue(encoded.record === first.record)
        XCTAssertTrue(encoded.record.encryptedValues.allKeys().contains("payload"))
        let decoded = try codec.decode(encoded.record)
        guard case .delete = decoded.mutation else {
            return XCTFail("Deletion must remain a saved tombstone envelope")
        }
    }

    private func makeEnvelope() -> MeetingSyncEnvelope {
        let meetingID = MeetingID(rawValue: UUID(
            uuidString: "20000000-0000-0000-0000-000000000001")!)
        let meeting = Meeting(
            id: meetingID,
            title: "Private roadmap",
            startedAt: Date(timeIntervalSince1970: 1_784_300_000),
            language: "es")
        let aggregate = MeetingSyncAggregate(
            meeting: MeetingSyncTimed(
                value: meeting,
                createdAt: meeting.startedAt,
                updatedAt: meeting.startedAt),
            speakers: [],
            segments: [],
            summaries: [],
            contextItems: [],
            companionCards: [])
        return MeetingSyncEnvelope(
            meetingID: meetingID,
            sourceDeviceID: UUID(
                uuidString: "20000000-0000-0000-0000-000000000002")!,
            generation: 7,
            changedAt: meeting.startedAt,
            mutation: .upsert(aggregate))
    }

    private func temporaryDirectory() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("portavoz-cloud-codec-tests")
            .appendingPathComponent(UUID().uuidString)
    }

    private func assertEquivalent(
        _ actual: MeetingSyncEnvelope,
        _ expected: MeetingSyncEnvelope,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        XCTAssertEqual(actual.meetingID, expected.meetingID, file: file, line: line)
        XCTAssertEqual(actual.sourceDeviceID, expected.sourceDeviceID, file: file, line: line)
        XCTAssertEqual(actual.generation, expected.generation, file: file, line: line)
        guard case .upsert(let actualAggregate) = actual.mutation,
              case .upsert(let expectedAggregate) = expected.mutation
        else {
            return XCTFail("Expected upsert aggregates", file: file, line: line)
        }
        XCTAssertEqual(
            actualAggregate.meeting.value.title,
            expectedAggregate.meeting.value.title,
            file: file,
            line: line)
        XCTAssertEqual(
            actualAggregate.segments.map(\.value.text),
            expectedAggregate.segments.map(\.value.text),
            file: file,
            line: line)
    }
}
