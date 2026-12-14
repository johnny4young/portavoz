import Foundation
import PlatformKit
import PortavozCore
import XCTest

private final class StubLicenseAuthority: LicenseAuthority, @unchecked Sendable {
    var activateResult: Result<LicenseActivationRecord, Error> = .failure(LicenseAuthorityError.invalidKey)
    var validateOutcome: LicenseValidationOutcome = .transientFailure(reason: "offline")
    var deactivateOutcome: LicenseDeactivationOutcome = .deactivated
    private(set) var validateCallCount = 0
    private(set) var deactivateCallCount = 0

    func activate(key: String, instanceLabel: String) async throws -> LicenseActivationRecord {
        try activateResult.get()
    }

    func validate(record: LicenseActivationRecord) async -> LicenseValidationOutcome {
        validateCallCount += 1
        return validateOutcome
    }

    func deactivate(record: LicenseActivationRecord) async -> LicenseDeactivationOutcome {
        deactivateCallCount += 1
        return deactivateOutcome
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
        lastValidatedAt: Date = baseDate,
        expiresAt: Date? = nil
    ) -> LicenseActivationRecord {
        LicenseActivationRecord(
            provider: .polar,
            licenseKey: "PORTAVOZ-PRO-9999",
            activationID: "act-1",
            instanceLabel: "Portavoz Mac · ABCD",
            benefitID: "aaaaaaaa-bbbb-4ccc-8ddd-eeeeeeeeeeee",
            organizationID: "11111111-2222-4333-8444-555555555555",
            activatedAt: Self.baseDate,
            lastValidatedAt: lastValidatedAt,
            expiresAt: expiresAt)
    }

    func testFiveMeetingTasteIsIdempotentPerMeetingAndExhaustsAtLimit() {
        let authority = StubLicenseAuthority()
        let secrets = VolatileSecretStore()
        let tasteStore = InMemoryProTasteStore()
        let service = ProEntitlementService(
            authority: authority,
            activationStore: LicenseActivationStore(secrets: secrets),
            tasteStore: tasteStore,
            now: { Self.baseDate })

        let limit = ProEntitlementPolicy.tasteMeetingLimit
        XCTAssertEqual(service.currentStatus(), .free(tasteUsed: 0, tasteLimit: limit))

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

    func testProLicenseBypassesTasteAccountingCompletely() throws {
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

        for feature in ProFeature.allCases {
            XCTAssertEqual(
                service.consumeAccessIfNeeded(for: feature, meetingID: MeetingID()),
                .allowedPro)
        }
        XCTAssertTrue(tasteStore.usedMeetingIDs().isEmpty)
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

        // Day 6: within 7-day revalidation window — no network call needed.
        XCTAssertEqual(
            service.currentStatus(),
            .pro(initialRecord, needsRevalidation: false))
        _ = await service.revalidateIfNeeded(force: false)
        XCTAssertEqual(authority.validateCallCount, 0)

        // Day 10: needs revalidation, but transient failure preserves Pro within 30-day grace.
        clock.now = Self.baseDate.addingTimeInterval(10 * 24 * 60 * 60)
        XCTAssertEqual(
            service.currentStatus(),
            .pro(initialRecord, needsRevalidation: true))
        authority.validateOutcome = .transientFailure(reason: "http_422")
        let afterTransient = await service.revalidateIfNeeded(force: false)
        XCTAssertEqual(authority.validateCallCount, 1)
        XCTAssertTrue(afterTransient.isPro)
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
        let afterRefresh = await service.revalidateIfNeeded(force: false)
        XCTAssertEqual(afterRefresh, .pro(refreshed, needsRevalidation: false))
        XCTAssertEqual(try activationStore.load()?.lastValidatedAt, clock.now)
    }

    func testConclusiveRevocationClearsStoredRecord() async throws {
        let authority = StubLicenseAuthority()
        let secrets = VolatileSecretStore()
        let activationStore = LicenseActivationStore(secrets: secrets)
        try activationStore.save(makeRecord())
        authority.validateOutcome = .revoked(reason: "revoked")

        let service = ProEntitlementService(
            authority: authority,
            activationStore: activationStore,
            tasteStore: InMemoryProTasteStore(),
            now: { Self.baseDate })

        let updated = await service.revalidateIfNeeded(force: true)
        XCTAssertFalse(updated.isPro)
        XCTAssertNil(try activationStore.load())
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
        let transient = await service.deactivateCurrentDevice()
        XCTAssertEqual(transient, .transientFailure(reason: "http_404_bodyless"))
        XCTAssertNotNil(try activationStore.load())

        authority.deactivateOutcome = .deactivated
        let deactivated = await service.deactivateCurrentDevice()
        XCTAssertEqual(deactivated, .deactivated)
        XCTAssertNil(try activationStore.load())
    }
}
