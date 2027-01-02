import Foundation
import PlatformKit
import PortavozCore
import XCTest

private final class StubLicenseAuthority: LicenseAuthority, @unchecked Sendable {
    var activateResult: Result<LicenseActivationRecord, Error> = .failure(LicenseAuthorityError.invalidKey)
    var validateOutcome: LicenseValidationOutcome = .transientFailure(reason: "offline")
    var deactivateOutcome: LicenseDeactivationOutcome = .deactivated
    private(set) var activateCallCount = 0
    private(set) var validateCallCount = 0
    private(set) var deactivatedActivationIDs: [String] = []

    func activate(key: String, instanceLabel: String) async throws -> LicenseActivationRecord {
        activateCallCount += 1
        return try activateResult.get()
    }

    /// Answers from the record sent, the way Polar does for an expired key.
    var validateHandler: ((LicenseActivationRecord) -> LicenseValidationOutcome)?

    func validate(record: LicenseActivationRecord) async -> LicenseValidationOutcome {
        validateCallCount += 1
        return validateHandler?(record) ?? validateOutcome
    }

    func deactivate(record: LicenseActivationRecord) async -> LicenseDeactivationOutcome {
        deactivatedActivationIDs.append(record.activationID)
        return deactivateOutcome
    }
}

private final class FailingSecretStore: SecretStoring, @unchecked Sendable {
    enum Operation { case read, write, delete }
    struct Failure: Error {}
    var failing: Operation?
    private let backing = VolatileSecretStore()

    func value(for identifier: SecretIdentifier) throws -> String? {
        if failing == .read { throw Failure() }
        return try backing.value(for: identifier)
    }

    func set(_ value: String, for identifier: SecretIdentifier) throws {
        if failing == .write { throw Failure() }
        try backing.set(value, for: identifier)
    }

    func delete(_ identifier: SecretIdentifier) throws {
        if failing == .delete { throw Failure() }
        try backing.delete(identifier)
    }
}

private final class TestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var current: Date

    init(_ initial: Date) {
        self.current = initial
    }

    var now: Date {
        get { lock.withLock { current } }
        set { lock.withLock { current = newValue } }
    }
}

final class ProEntitlementTests: XCTestCase {
    private static let baseDate = Date(timeIntervalSince1970: 1_760_000_000)

    private func makeRecord(
        activationID: String = "act-1",
        lastValidatedAt: Date = baseDate,
        expiresAt: Date? = nil
    ) -> LicenseActivationRecord {
        LicenseActivationRecord(
            provider: .polar,
            licenseKey: "PORTAVOZ-PRO-9999",
            activationID: activationID,
            instanceLabel: "Portavoz Mac · ABCD",
            benefitID: "aaaaaaaa-bbbb-4ccc-8ddd-eeeeeeeeeeee",
            organizationID: "11111111-2222-4333-8444-555555555555",
            activatedAt: Self.baseDate,
            lastValidatedAt: lastValidatedAt,
            expiresAt: expiresAt)
    }

    func testFiveMeetingTasteIsIdempotentPerMeetingAndExhaustsAtLimit() async throws {
        let authority = StubLicenseAuthority()
        let secrets = VolatileSecretStore()
        let tasteStore = InMemoryProTasteStore()
        let service = ProEntitlementService(
            authority: authority,
            activationStore: LicenseActivationStore(secrets: secrets),
            tasteStore: tasteStore,
            now: { Self.baseDate })

        let limit = ProEntitlementPolicy.tasteMeetingLimit
        XCTAssertEqual(service.currentStatus(), .unread)
        XCTAssertEqual(
            service.consumeAccessIfNeeded(for: .liveTranslation, meetingID: MeetingID()),
            .allowedTaste(remaining: limit),
            "an unread Keychain must not spend a meeting a license would not need")
        XCTAssertTrue(tasteStore.usedMeetingIDs().isEmpty)
        try await service.reload()

        var tastedMeetings: [MeetingID] = []
        for index in 0..<limit {
            let meetingID = MeetingID()
            tastedMeetings.append(meetingID)
            let expectedRemaining = limit - (index + 1)

            let firstUse = service.consumeAccessIfNeeded(for: .liveApuntador, meetingID: meetingID)
            XCTAssertEqual(firstUse, .allowedTaste(remaining: expectedRemaining))

            // Using another Pro feature in the SAME meeting must never count twice.
            let secondUse = service.consumeAccessIfNeeded(for: .liveTranslation, meetingID: meetingID)
            XCTAssertEqual(secondUse, .allowedTaste(remaining: expectedRemaining))
            XCTAssertEqual(tasteStore.usedMeetingIDs().count, index + 1)
        }

        // Re-using an already tasted meeting stays allowed.
        XCTAssertEqual(
            service.consumeAccessIfNeeded(for: .crossMeetingAsk, meetingID: tastedMeetings[0]),
            .allowedTaste(remaining: 0))

        // A 6th distinct meeting and workspace-wide Pro features require upgrade.
        let sixthMeeting = MeetingID()
        XCTAssertEqual(
            service.consumeAccessIfNeeded(for: .liveTranslation, meetingID: sixthMeeting),
            .requiresUpgrade(.liveTranslation))
        XCTAssertEqual(
            service.consumeAccessIfNeeded(for: .crossMacSync, meetingID: nil),
            .requiresUpgrade(.crossMacSync))
        XCTAssertEqual(tasteStore.usedMeetingIDs().count, limit)
    }

    func testProLicenseBypassesTasteAccountingCompletely() async throws {
        let authority = StubLicenseAuthority()
        let secrets = VolatileSecretStore()
        let activationStore = LicenseActivationStore(secrets: secrets)
        try activationStore.save(makeRecord())
        let tasteStore = InMemoryProTasteStore()
        let service = ProEntitlementService(
            authority: authority,
            activationStore: activationStore,
            tasteStore: tasteStore,
            now: { Self.baseDate })
        try await service.reload()

        for feature in ProFeature.allCases {
            XCTAssertEqual(
                service.consumeAccessIfNeeded(for: feature, meetingID: MeetingID()),
                .allowedPro)
        }
        XCTAssertTrue(tasteStore.usedMeetingIDs().isEmpty)
    }

    func testAnEarlyUserHasProWithoutSpendingTasteUntilTheCutoffThenTheWholeTaste() async throws {
        let authority = StubLicenseAuthority()
        let tasteStore = InMemoryProTasteStore()
        let clock = TestClock(Self.baseDate)
        let service = ProEntitlementService(
            authority: authority,
            activationStore: LicenseActivationStore(secrets: VolatileSecretStore()),
            tasteStore: tasteStore,
            now: { clock.now },
            isEarlyUser: true)
        try await service.reload()

        let cutoff = ProEntitlementPolicy.earlyAdopterEnds
        XCTAssertEqual(service.currentStatus(), .earlyUserGrant(until: cutoff))
        for feature in ProFeature.allCases {
            XCTAssertEqual(service.consumeAccessIfNeeded(for: feature, meetingID: MeetingID()), .allowedPro)
            XCTAssertEqual(service.consumeAccessIfNeeded(for: feature), .allowedPro)
        }
        XCTAssertTrue(tasteStore.usedMeetingIDs().isEmpty, "the grant never spends the taste")
        let outcome = try await service.revalidateIfNeeded(force: true)
        XCTAssertNil(outcome)
        XCTAssertEqual(authority.validateCallCount, 0, "a grant without a key never contacts Polar")

        clock.now = cutoff.addingTimeInterval(-1)
        XCTAssertTrue(service.currentStatus().isPro)
        clock.now = cutoff
        let limit = ProEntitlementPolicy.tasteMeetingLimit
        XCTAssertEqual(service.currentStatus(), .free(tasteUsed: 0, tasteLimit: limit))
        XCTAssertEqual(
            service.consumeAccessIfNeeded(for: .liveApuntador, meetingID: MeetingID()),
            .allowedTaste(remaining: limit - 1))
    }

    func testALicensedEarlyUserKeepsTheirLicense() async throws {
        let record = makeRecord()
        let activationStore = LicenseActivationStore(secrets: VolatileSecretStore())
        try activationStore.save(record)
        let service = ProEntitlementService(
            authority: StubLicenseAuthority(),
            activationStore: activationStore,
            tasteStore: InMemoryProTasteStore(),
            now: { Self.baseDate },
            isEarlyUser: true)
        try await service.reload()

        XCTAssertEqual(service.currentStatus(), .pro(record, needsRevalidation: false))
    }

    func testALicensedEarlyUserKeepsProAccessUntilTheCutoffWhileTheLicenseNeedsAttention() async throws {
        let cutoff = ProEntitlementPolicy.earlyAdopterEnds
        let clock = TestClock(cutoff.addingTimeInterval(-86400))
        let overdue = makeRecord(lastValidatedAt: clock.now.addingTimeInterval(-31 * 86400))
        let activationStore = LicenseActivationStore(secrets: VolatileSecretStore())
        try activationStore.save(overdue)
        let authority = StubLicenseAuthority()
        let tasteStore = InMemoryProTasteStore()
        let service = ProEntitlementService(
            authority: authority,
            activationStore: activationStore,
            tasteStore: tasteStore,
            now: { clock.now },
            isEarlyUser: true)
        try await service.reload()

        XCTAssertEqual(service.currentStatus(), .offlineGraceExpired(overdue), "the license UI still sees its state")
        XCTAssertTrue(service.earlyUserGrantIsActive)
        XCTAssertEqual(service.accessDecision(for: .crossMacSync), .allowedPro)
        XCTAssertEqual(service.consumeAccessIfNeeded(for: .liveApuntador, meetingID: MeetingID()), .allowedPro)
        XCTAssertTrue(tasteStore.usedMeetingIDs().isEmpty)
        _ = try await service.revalidateIfNeeded()
        XCTAssertEqual(authority.validateCallCount, 1, "revalidation is still due")

        clock.now = cutoff
        XCTAssertEqual(service.accessDecision(for: .crossMacSync), .requiresUpgrade(.crossMacSync))
    }

    func testAnEarlyUserWhoseUpdatesEndedKeepsProAccessUntilTheCutoff() async throws {
        let cutoff = ProEntitlementPolicy.earlyAdopterEnds
        let clock = TestClock(cutoff.addingTimeInterval(-86400))
        let ended = makeRecord(lastValidatedAt: clock.now, expiresAt: Self.baseDate)
        let activationStore = LicenseActivationStore(secrets: VolatileSecretStore())
        try activationStore.save(ended)
        let service = ProEntitlementService(
            authority: StubLicenseAuthority(),
            activationStore: activationStore,
            tasteStore: InMemoryProTasteStore(),
            now: { clock.now },
            buildReleaseDate: Self.baseDate.addingTimeInterval(86400),
            isEarlyUser: true)
        try await service.reload()

        guard case .renewalRequired = service.currentStatus() else {
            return XCTFail("the renewal notice still follows the license")
        }
        XCTAssertEqual(service.accessDecision(for: .liveTranslation), .allowedPro)
        clock.now = cutoff
        XCTAssertEqual(
            service.accessDecision(for: .liveTranslation),
            .allowedTaste(remaining: ProEntitlementPolicy.tasteMeetingLimit))
    }

    func testOnlyALibraryOlderThanTheFirstLicensedReleaseQualifiesAsAnEarlyUser() {
        let formatter = ISO8601DateFormatter()
        let first = ProEntitlementPolicy.proFirstReleased
        XCTAssertEqual(first, formatter.date(from: "2026-12-17T19:21:57Z"))
        XCTAssertTrue(ProEntitlementPolicy.qualifiesAsEarlyUser(libraryCreatedAt: first.addingTimeInterval(-1)))
        XCTAssertTrue(ProEntitlementPolicy.qualifiesAsEarlyUser(
            libraryCreatedAt: formatter.date(from: "2026-12-16T12:00:00Z")))
        XCTAssertFalse(ProEntitlementPolicy.qualifiesAsEarlyUser(libraryCreatedAt: first))
        XCTAssertFalse(ProEntitlementPolicy.qualifiesAsEarlyUser(
            libraryCreatedAt: formatter.date(from: "2026-12-18T00:00:00Z")))
        XCTAssertFalse(ProEntitlementPolicy.qualifiesAsEarlyUser(libraryCreatedAt: first.addingTimeInterval(60)))
        XCTAssertFalse(ProEntitlementPolicy.qualifiesAsEarlyUser(libraryCreatedAt: nil))
    }

    func testOfflineGrace30DaysAndRevalidation7Days() async throws {
        let authority = StubLicenseAuthority()
        let secrets = VolatileSecretStore()
        let activationStore = LicenseActivationStore(secrets: secrets)
        let initialRecord = makeRecord(lastValidatedAt: Self.baseDate)
        try activationStore.save(initialRecord)

        let clock = TestClock(Self.baseDate.addingTimeInterval(6 * 24 * 60 * 60))
        let service = ProEntitlementService(
            authority: authority,
            activationStore: activationStore,
            tasteStore: InMemoryProTasteStore(),
            now: { clock.now })

        try await service.reload()
        // Day 6: within 7-day revalidation window — no network call needed.
        XCTAssertEqual(
            service.currentStatus(),
            .pro(initialRecord, needsRevalidation: false))
        try await service.revalidateIfNeeded(force: false)
        XCTAssertEqual(authority.validateCallCount, 0)

        // Day 10: needs revalidation, but transient failure preserves Pro within 30-day grace.
        clock.now = Self.baseDate.addingTimeInterval(10 * 24 * 60 * 60)
        XCTAssertEqual(
            service.currentStatus(),
            .pro(initialRecord, needsRevalidation: true))
        authority.validateOutcome = .transientFailure(reason: "http_422")
        try await service.revalidateIfNeeded(force: false)
        XCTAssertEqual(authority.validateCallCount, 1)
        XCTAssertTrue(service.currentStatus().isPro)
        XCTAssertNotNil(try activationStore.load())

        // Day 31: past 30-day offline grace -> requires revalidation before Pro features work.
        clock.now = Self.baseDate.addingTimeInterval(31 * 24 * 60 * 60)
        XCTAssertEqual(service.currentStatus(), .offlineGraceExpired(initialRecord))
        XCTAssertEqual(
            service.accessDecision(for: .liveApuntador),
            .requiresUpgrade(.liveApuntador))

        // Successful online revalidation restores Pro and updates lastValidatedAt.
        let refreshed = initialRecord.validated(at: clock.now, expiresAt: nil)
        authority.validateOutcome = .valid(refreshed)
        try await service.revalidateIfNeeded(force: false)
        XCTAssertEqual(service.currentStatus(), .pro(refreshed, needsRevalidation: false))
        XCTAssertEqual(try activationStore.load()?.lastValidatedAt, clock.now)
    }

    func testDeactivateClearsRecordOnlyOnConclusiveOutcome() async throws {
        let authority = StubLicenseAuthority()
        let secrets = VolatileSecretStore()
        let activationStore = LicenseActivationStore(secrets: secrets)
        try activationStore.save(makeRecord())
        let service = ProEntitlementService(
            authority: authority,
            activationStore: activationStore,
            tasteStore: InMemoryProTasteStore(),
            now: { Self.baseDate })

        authority.deactivateOutcome = .transientFailure(reason: "http_404_bodyless")
        let transient = try await service.deactivateCurrentDevice()
        XCTAssertEqual(transient, .transientFailure(reason: "http_404_bodyless"))
        XCTAssertNotNil(try activationStore.load())

        authority.deactivateOutcome = .deactivated
        let deactivated = try await service.deactivateCurrentDevice()
        XCTAssertEqual(deactivated, .deactivated)
        XCTAssertNil(try activationStore.load())
    }

    func testActivationReleasesASeatThatCannotBeSaved() async {
        let authority = StubLicenseAuthority()
        authority.activateResult = .success(makeRecord())
        let secrets = FailingSecretStore()
        secrets.failing = .write
        let service = ProEntitlementService(
            authority: authority,
            activationStore: LicenseActivationStore(secrets: secrets),
            tasteStore: InMemoryProTasteStore())

        do {
            _ = try await service.activate(licenseKey: "PORTAVOZ-PRO-9999")
            XCTFail("an unsaved activation must not report success")
        } catch {
            XCTAssertTrue(error is FailingSecretStore.Failure)
        }
        XCTAssertEqual(authority.deactivatedActivationIDs, ["act-1"])
    }

    func testReactivationReleasesThePreviousSeat() async throws {
        let authority = StubLicenseAuthority()
        let activationStore = LicenseActivationStore(secrets: VolatileSecretStore())
        try activationStore.save(makeRecord())
        authority.activateResult = .success(makeRecord(activationID: "act-2"))
        let service = ProEntitlementService(
            authority: authority,
            activationStore: activationStore,
            tasteStore: InMemoryProTasteStore())

        _ = try await service.activate(licenseKey: "PORTAVOZ-PRO-9999")

        XCTAssertEqual(try activationStore.load()?.activationID, "act-2")
        XCTAssertEqual(authority.deactivatedActivationIDs, ["act-1"])
    }

    func testRevokedKeyKeepsItsActivationSoARotatedKeyReusesTheSeat() async throws {
        let authority = StubLicenseAuthority()
        let activationStore = LicenseActivationStore(secrets: VolatileSecretStore())
        try activationStore.save(makeRecord())
        authority.validateOutcome = .revoked(reason: "not_found")
        let service = ProEntitlementService(
            authority: authority,
            activationStore: activationStore,
            tasteStore: InMemoryProTasteStore(),
            now: { Self.baseDate })

        try await service.revalidateIfNeeded(force: true)
        XCTAssertFalse(service.currentStatus().isPro)
        XCTAssertNil(service.currentStatus().activationRecord)
        XCTAssertEqual(try activationStore.load()?.revokedAt, Self.baseDate)
        XCTAssertEqual(authority.deactivatedActivationIDs, ["act-1"])

        let rotated = makeRecord().replacing(key: "PORTAVOZ-PRO-ROTATED", validatedAt: Self.baseDate, expiresAt: nil)
        authority.validateOutcome = .valid(rotated)
        let reused = try await service.activate(licenseKey: " PORTAVOZ-PRO-ROTATED ")
        XCTAssertEqual(reused, rotated)
        XCTAssertEqual(authority.activateCallCount, 0, "a rotated key keeps the activation it already has")
        XCTAssertTrue(service.currentStatus().isPro)
        XCTAssertEqual(try activationStore.load()?.licenseKey, "PORTAVOZ-PRO-ROTATED")
    }

    func testANewKeyReleasesTheRevokedActivationItCannotReuse() async throws {
        let authority = StubLicenseAuthority()
        let activationStore = LicenseActivationStore(secrets: VolatileSecretStore())
        try activationStore.save(makeRecord().revoked(at: Self.baseDate))
        authority.validateOutcome = .revoked(reason: "not_found")
        authority.activateResult = .success(makeRecord(activationID: "act-2"))
        let service = ProEntitlementService(
            authority: authority,
            activationStore: activationStore,
            tasteStore: InMemoryProTasteStore(),
            now: { Self.baseDate })

        _ = try await service.activate(licenseKey: "PORTAVOZ-PRO-NEW")
        XCTAssertEqual(authority.deactivatedActivationIDs, ["act-1"])
        XCTAssertEqual(try activationStore.load()?.activationID, "act-2")
        XCTAssertNil(try activationStore.load()?.revokedAt)
    }

    func testExpiredKeyStaysProOnABuildReleasedBeforeItExpired() async throws {
        let authority = StubLicenseAuthority()
        let activationStore = LicenseActivationStore(secrets: VolatileSecretStore())
        let expiry = Self.baseDate.addingTimeInterval(-24 * 60 * 60)
        let expired = makeRecord(expiresAt: expiry)
        try activationStore.save(expired)
        let service = ProEntitlementService(
            authority: authority,
            activationStore: activationStore,
            tasteStore: InMemoryProTasteStore(),
            now: { Self.baseDate },
            buildReleaseDate: expiry)

        try await service.reload()
        XCTAssertEqual(service.currentStatus(), .pro(expired, needsRevalidation: false))

        let confirmed = expired.validated(at: Self.baseDate, expiresAt: expiry)
        authority.validateOutcome = .expired(confirmed)
        try await service.revalidateIfNeeded(force: true)
        XCTAssertEqual(service.currentStatus(), .pro(confirmed, needsRevalidation: false))
        XCTAssertEqual(try activationStore.load(), confirmed)
        XCTAssertTrue(authority.deactivatedActivationIDs.isEmpty, "an expired key still covers this build")
    }

    func testABuildReleasedAfterExpiryIsFreeUntilTheKeyIsRenewed() async throws {
        let authority = StubLicenseAuthority()
        let activationStore = LicenseActivationStore(secrets: VolatileSecretStore())
        let expired = makeRecord(expiresAt: Self.baseDate.addingTimeInterval(-1))
        try activationStore.save(expired)
        let taste = InMemoryProTasteStore()
        let service = ProEntitlementService(
            authority: authority,
            activationStore: activationStore,
            tasteStore: taste,
            now: { Self.baseDate },
            buildReleaseDate: Self.baseDate)

        try await service.reload()
        XCTAssertEqual(
            service.currentStatus(),
            .renewalRequired(expired, tasteUsed: 0, tasteLimit: ProEntitlementPolicy.tasteMeetingLimit))
        XCTAssertEqual(service.consumeAccessIfNeeded(for: .liveApuntador, meetingID: MeetingID()),
                       .allowedTaste(remaining: ProEntitlementPolicy.tasteMeetingLimit - 1))

        authority.validateOutcome = .expired(expired)
        try await service.revalidateIfNeeded(force: true)
        XCTAssertNotNil(try activationStore.load(), "renewing later must reuse this activation")

        let renewed = expired.validated(at: Self.baseDate, expiresAt: Self.baseDate.addingTimeInterval(365 * 24 * 60 * 60))
        authority.validateOutcome = .valid(renewed)
        try await service.revalidateIfNeeded(force: true)
        XCTAssertEqual(service.currentStatus(), .pro(renewed, needsRevalidation: false))
    }

    func testAnUnknownBuildDateCountsAsReleasedNow() async throws {
        let activationStore = LicenseActivationStore(secrets: VolatileSecretStore())
        try activationStore.save(makeRecord(expiresAt: Self.baseDate.addingTimeInterval(-1)))
        let service = ProEntitlementService(
            authority: StubLicenseAuthority(),
            activationStore: activationStore,
            tasteStore: InMemoryProTasteStore(),
            now: { Self.baseDate })

        try await service.reload()
        XCTAssertFalse(service.currentStatus().isPro)
    }

    func testABuildWithoutLicensePinsUnlocksEveryProFeature() async throws {
        let authority = StubLicenseAuthority()
        let taste = InMemoryProTasteStore()
        let service = ProEntitlementService(
            authority: authority,
            activationStore: LicenseActivationStore(secrets: VolatileSecretStore()),
            tasteStore: taste,
            requiresLicense: false)

        XCTAssertEqual(service.currentStatus(), .unlockedBuild)
        for feature in ProFeature.allCases {
            XCTAssertEqual(service.consumeAccessIfNeeded(for: feature, meetingID: MeetingID()), .allowedPro)
        }
        XCTAssertTrue(taste.usedMeetingIDs().isEmpty)
        let outcome = try await service.revalidateIfNeeded(force: true)
        XCTAssertNil(outcome)
        XCTAssertEqual(authority.validateCallCount, 0)
    }

    func testUseOutsideAMeetingSpendsOneTasteSlotPerDay() async throws {
        let taste = InMemoryProTasteStore()
        let clock = TestClock(Self.baseDate)
        let service = ProEntitlementService(
            authority: StubLicenseAuthority(),
            activationStore: LicenseActivationStore(secrets: VolatileSecretStore()),
            tasteStore: taste,
            now: { clock.now },
            tasteLimit: 2)
        try await service.reload()

        XCTAssertEqual(service.consumeAccessIfNeeded(for: .crossMeetingAsk), .allowedTaste(remaining: 1))
        XCTAssertEqual(service.consumeAccessIfNeeded(for: .developerIntegrations), .allowedTaste(remaining: 1))
        XCTAssertEqual(taste.usedMeetingIDs().count, 1, "the same day is one slot")

        clock.now = Self.baseDate.addingTimeInterval(24 * 60 * 60)
        XCTAssertEqual(service.consumeAccessIfNeeded(for: .crossMeetingAsk), .allowedTaste(remaining: 0))
        clock.now = Self.baseDate.addingTimeInterval(2 * 24 * 60 * 60)
        XCTAssertEqual(service.consumeAccessIfNeeded(for: .crossMeetingAsk), .requiresUpgrade(.crossMeetingAsk))
        XCTAssertEqual(taste.usedMeetingIDs().count, 2)
    }

    func testReenteringAnExpiredKeyKeepsItsRealExpiry() async throws {
        let authority = StubLicenseAuthority()
        authority.validateHandler = { sent in
            .expired(sent.validated(at: Self.baseDate, expiresAt: sent.expiresAt ?? LicenseActivationRecord.unknownExpiry))
        }
        authority.activateResult = .failure(LicenseAuthorityError.keyExpired)
        let activationStore = LicenseActivationStore(secrets: VolatileSecretStore())
        let expiry = Self.baseDate.addingTimeInterval(-24 * 60 * 60)
        try activationStore.save(makeRecord(expiresAt: expiry).revoked(at: Self.baseDate))
        let service = ProEntitlementService(
            authority: authority,
            activationStore: activationStore,
            tasteStore: InMemoryProTasteStore(),
            now: { Self.baseDate },
            buildReleaseDate: Self.baseDate)

        let reused = try await service.activate(licenseKey: "PORTAVOZ-PRO-9999")
        XCTAssertEqual(reused.expiresAt, expiry, "Polar's expired answer must not move the expiry to now")
        guard case .renewalRequired = service.currentStatus() else {
            return XCTFail("a build released after the expiry is not covered: \(service.currentStatus())")
        }

        // Another key with no known expiry is not reclaimed; Polar then refuses to activate it.
        do {
            _ = try await service.activate(licenseKey: "PORTAVOZ-PRO-OTHER")
            XCTFail("an expired key with no known expiry must not be accepted")
        } catch {
            XCTAssertEqual(error as? LicenseAuthorityError, .keyExpired)
        }
        XCTAssertEqual(authority.activateCallCount, 1)
    }

    func testAnUnreadKeychainKeepsAccessOpenWithoutSpendingTaste() async throws {
        let secrets = FailingSecretStore()
        let activationStore = LicenseActivationStore(secrets: secrets)
        try activationStore.save(makeRecord())
        let taste = InMemoryProTasteStore()
        let service = ProEntitlementService(
            authority: StubLicenseAuthority(),
            activationStore: activationStore,
            tasteStore: taste,
            now: { Self.baseDate })
        secrets.failing = .read

        await assertKeychainFailure { try await service.reload() }
        XCTAssertEqual(service.currentStatus(), .unread)
        XCTAssertTrue(service.consumeAccessIfNeeded(for: .liveApuntador, meetingID: MeetingID()).isAllowed)
        XCTAssertTrue(taste.usedMeetingIDs().isEmpty)

        secrets.failing = nil
        try await service.reload()
        XCTAssertTrue(service.currentStatus().isPro)
    }

    func testAClockSetFarBackEndsTheOfflineGrace() async throws {
        let activationStore = LicenseActivationStore(secrets: VolatileSecretStore())
        let record = makeRecord()
        try activationStore.save(record)
        let service = ProEntitlementService(
            authority: StubLicenseAuthority(),
            activationStore: activationStore,
            tasteStore: InMemoryProTasteStore(),
            now: { Self.baseDate.addingTimeInterval(-2 * 24 * 60 * 60) })

        try await service.reload()
        XCTAssertEqual(service.currentStatus(), .offlineGraceExpired(record))
    }

    func testClockMovedBackStillAsksForAValidation() async throws {
        let authority = StubLicenseAuthority()
        let activationStore = LicenseActivationStore(secrets: VolatileSecretStore())
        let record = makeRecord()
        try activationStore.save(record)
        let service = ProEntitlementService(
            authority: authority,
            activationStore: activationStore,
            tasteStore: InMemoryProTasteStore(),
            now: { Self.baseDate.addingTimeInterval(-24 * 60 * 60) })

        try await service.revalidateIfNeeded()

        XCTAssertEqual(service.currentStatus(), .pro(record, needsRevalidation: true))
        XCTAssertEqual(authority.validateCallCount, 1)
    }

    func testUnreadableKeychainIsNotReportedAsNoLicense() async throws {
        let authority = StubLicenseAuthority()
        authority.activateResult = .success(makeRecord(activationID: "act-2"))
        let secrets = FailingSecretStore()
        let activationStore = LicenseActivationStore(secrets: secrets)
        try activationStore.save(makeRecord())
        let service = ProEntitlementService(
            authority: authority,
            activationStore: activationStore,
            tasteStore: InMemoryProTasteStore(),
            now: { Self.baseDate })
        secrets.failing = .read

        await assertKeychainFailure { try await service.revalidateIfNeeded() }
        await assertKeychainFailure { try await service.deactivateCurrentDevice() }
        await assertKeychainFailure { try await service.activate(licenseKey: "PORTAVOZ-PRO-9999") }
        XCTAssertEqual(authority.activateCallCount, 0, "a second seat must not be taken over an unread one")
        XCTAssertTrue(authority.deactivatedActivationIDs.isEmpty)
    }

    func testFailedDeleteIsReportedAndStillEndsPro() async throws {
        let authority = StubLicenseAuthority()
        let secrets = FailingSecretStore()
        let activationStore = LicenseActivationStore(secrets: secrets)
        try activationStore.save(makeRecord())
        let service = ProEntitlementService(
            authority: authority,
            activationStore: activationStore,
            tasteStore: InMemoryProTasteStore(),
            now: { Self.baseDate })
        try await service.reload()
        secrets.failing = .delete

        await assertKeychainFailure { try await service.deactivateCurrentDevice() }
        XCTAssertFalse(service.currentStatus().isPro)

        try await service.reload()
        secrets.failing = .write
        authority.validateOutcome = .revoked(reason: "not_found")
        await assertKeychainFailure { try await service.revalidateIfNeeded(force: true) }
        XCTAssertFalse(service.currentStatus().isPro)
    }

    private func assertKeychainFailure<T>(
        line: UInt = #line,
        _ operation: () async throws -> T
    ) async {
        do {
            _ = try await operation()
            XCTFail("a Keychain failure must surface", line: line)
        } catch {
            XCTAssertTrue(error is FailingSecretStore.Failure, line: line)
        }
    }
}
