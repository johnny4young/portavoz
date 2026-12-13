import ApplicationKit
import CryptoKit
import DiarizationKit
import Foundation
import PortavozCore
import PortavozTestSupport
import StorageKit
import XCTest

final class VoiceConsentAndExpiryTests: XCTestCase {
    func testLegacyEncryptedGalleryDecodesWithoutConsentOrExpiryLoss() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("voice-legacy-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let secrets = TestSecretStorage()
        let gallery = VoiceGallery(secrets: secrets, directory: dir)
        let id = UUID()
        let created = Date(timeIntervalSince1970: 1_750_000_000)

        // Seed gallery first to establish encryption key, then overwrite with
        // legacy 4-field JSON payload (no consentedAt/consentNote/expiresAt).
        try gallery.remember(RememberedVoice(id: id, name: "Ana", embedding: [0.5, 0.5], createdAt: created))
        let legacyJSON = """
            [{"id":"\(id.uuidString)","name":"Ana","embedding":[0.5,0.5],"createdAt":\(created.timeIntervalSinceReferenceDate)}]
            """
        let keyString = try XCTUnwrap(try secrets.value(for: .voiceGalleryKey))
        let keyData = try XCTUnwrap(Data(base64Encoded: keyString))
        let sealed = try CryptoKitBox.seal(Data(legacyJSON.utf8), keyData: keyData)
        try sealed.write(to: dir.appendingPathComponent("voice-gallery.enc"), options: .atomic)

        let decoded = try gallery.voices(now: created.addingTimeInterval(3600))
        XCTAssertEqual(decoded.count, 1)
        XCTAssertEqual(decoded[0].id, id)
        XCTAssertEqual(decoded[0].name, "Ana")
        XCTAssertEqual(decoded[0].embedding, [0.5, 0.5])
        XCTAssertNil(decoded[0].consentedAt)
        XCTAssertNil(decoded[0].consentNote)
        XCTAssertNil(decoded[0].expiresAt)
        XCTAssertFalse(decoded[0].hasRecordedConsent)
    }

    func testExpiredVoicesArePurgedOnLoadWhileActiveVoicesRemain() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("voice-expiry-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let secrets = TestSecretStorage()
        let gallery = VoiceGallery(secrets: secrets, directory: dir)
        let now = Date(timeIntervalSince1970: 1_780_000_000)

        let expired = RememberedVoice(
            name: "Expired Guest",
            embedding: [1, 0, 0],
            createdAt: now.addingTimeInterval(-365 * 24 * 3600),
            consentedAt: now.addingTimeInterval(-365 * 24 * 3600),
            expiresAt: now.addingTimeInterval(-60))
        let active = RememberedVoice(
            name: "Active Colleague",
            embedding: [0, 1, 0],
            createdAt: now.addingTimeInterval(-10 * 24 * 3600),
            consentedAt: now.addingTimeInterval(-10 * 24 * 3600),
            expiresAt: now.addingTimeInterval(30 * 24 * 3600))
        try gallery.remember(expired, now: now.addingTimeInterval(-120))
        try gallery.remember(active, now: now.addingTimeInterval(-120))

        let remaining = try gallery.voices(now: now)
        XCTAssertEqual(remaining.map(\.name), ["Active Colleague"])
        XCTAssertTrue(remaining[0].hasRecordedConsent)
        XCTAssertTrue(remaining[0].isExpiringSoon(at: now))

        // Once the last voice expires too, both the encrypted gallery and its key are deleted.
        let afterAllExpired = try gallery.voices(now: now.addingTimeInterval(31 * 24 * 3600))
        XCTAssertTrue(afterAllExpired.isEmpty)
        XCTAssertFalse(gallery.exists)
        XCTAssertNil(try secrets.value(for: .voiceGalleryKey))
    }

    func testConfirmConsentUpdatesLegacyVoiceAndCanClearExpiry() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("voice-confirm-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let secrets = TestSecretStorage()
        let gallery = VoiceGallery(secrets: secrets, directory: dir)
        let voice = RememberedVoice(name: "Lucia", embedding: [0.2, 0.8])
        try gallery.remember(voice)

        let consentedAt = Date(timeIntervalSince1970: 1_780_000_000)
        let expiresAt = VoiceConsentRetention.sixMonths.expiryDate(from: consentedAt)
        try gallery.confirmConsent(id: voice.id, consentedAt: consentedAt, expiresAt: expiresAt, now: consentedAt)

        let updated = try XCTUnwrap(try gallery.voices(now: consentedAt).first)
        XCTAssertEqual(updated.embedding, [0.2, 0.8])
        XCTAssertEqual(updated.consentedAt, consentedAt)
        XCTAssertEqual(updated.expiresAt, expiresAt)

        try gallery.confirmConsent(id: voice.id, consentedAt: consentedAt, expiresAt: nil, now: consentedAt)
        let cleared = try XCTUnwrap(try gallery.voices(now: consentedAt).first)
        XCTAssertNil(cleared.expiresAt)
    }

    func testNameSpeakersBeforeSummarySkipsAutoNamingWhenSettingIsOff() async throws {
        let store = try MeetingStore.inMemory()
        let meeting = Meeting(title: "Design sync", startedAt: Date(timeIntervalSince1970: 1_780_000_000))
        try await store.save(meeting)
        let speaker = Speaker(meetingID: meeting.id, label: "Speaker 1")
        try await store.save([speaker])

        let strongMatch = MeetingVoiceSuggestion(
            speakerLabel: "Speaker 1",
            name: "Marta",
            distance: 0.12,
            runnerUpDistance: 0.65,
            speechSeconds: 18)
        XCTAssertTrue(strongMatch.isAutoAssignable)

        let voiceMatcher = StaticVoiceMatcher(matches: [strongMatch])
        let namingOff = NameSpeakersBeforeSummary(
            library: .local(store: store),
            voices: voiceMatcher,
            candidates: EmptyNameCandidates(),
            proposer: nil,
            proposals: store,
            ownerName: { nil },
            autoNameByVoiceEnabled: { false })
        let reportOff = await namingOff.execute(meeting.id)
        XCTAssertTrue(reportOff.applied.isEmpty)

        let detail = try await QueryMeetingLibrary.local(store: store).detail(meeting.id)
        let afterOff = try XCTUnwrap(detail)
        XCTAssertNil(afterOff.speakers.first?.displayName)
        // Suggestions remain available to Meeting Detail even when auto-naming is off.
        let availableSuggestions = try await voiceMatcher.voiceMatches(for: meeting.id)
        XCTAssertEqual(availableSuggestions.map(\.name), ["Marta"])
    }
}

private enum CryptoKitBox {
    static func seal(_ plaintext: Data, keyData: Data) throws -> Data {
        let key = SymmetricKey(data: keyData)
        let box = try AES.GCM.seal(plaintext, using: key)
        return try XCTUnwrap(box.combined)
    }
}

private struct StaticVoiceMatcher: MeetingVoiceMatching {
    let matches: [MeetingVoiceSuggestion]
    func voiceMatches(for meetingID: MeetingID) async throws -> [MeetingVoiceSuggestion] {
        _ = meetingID
        return matches
    }
}

private struct EmptyNameCandidates: MeetingNameCandidateProviding {
    func candidates(around date: Date) async -> MeetingNameCandidates {
        _ = date
        return MeetingNameCandidates(events: [])
    }
}
