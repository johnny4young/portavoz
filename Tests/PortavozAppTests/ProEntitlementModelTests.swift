import Foundation
import PlatformKit
import PortavozCore
@testable import PortavozTestSupport
import XCTest
@testable import portavoz_app

private final class StubAppLicenseAuthority: LicenseAuthority, @unchecked Sendable {
    var activateResult: Result<LicenseActivationRecord, Error>
    var validateOutcome: LicenseValidationOutcome?
    private(set) var validateCallCount = 0
    var deactivateOutcome: LicenseDeactivationOutcome = .deactivated

    init(activateResult: Result<LicenseActivationRecord, Error>) {
        self.activateResult = activateResult
    }

    func activate(key: String, instanceLabel: String) async throws -> LicenseActivationRecord {
        try activateResult.get()
    }

    func validate(record: LicenseActivationRecord) async -> LicenseValidationOutcome {
        validateCallCount += 1
        return validateOutcome ?? .valid(record)
    }

    func deactivate(record: LicenseActivationRecord) async -> LicenseDeactivationOutcome {
        deactivateOutcome
    }
}

private final class ThreadRecordingSecretStore: SecretStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var mainThreadReads: [Bool] = []
    private let backing = VolatileSecretStore()

    var reads: [Bool] { lock.withLock { mainThreadReads } }

    func value(for identifier: SecretIdentifier) throws -> String? {
        let isMain = Thread.isMainThread
        lock.withLock { mainThreadReads.append(isMain) }
        return try backing.value(for: identifier)
    }

    func set(_ value: String, for identifier: SecretIdentifier) throws { try backing.set(value, for: identifier) }
    func delete(_ identifier: SecretIdentifier) throws { try backing.delete(identifier) }
}

final class ProEntitlementModelTests: XCTestCase {
    func testUserDefaultsTasteStoreDeduplicatesAndPersists() {
        let isolated = makeIsolatedDefaults()
        let store = UserDefaultsProTasteStore(defaults: isolated.defaults)
        let first = MeetingID()
        let second = MeetingID()

        store.recordMeetingID(first)
        store.recordMeetingID(first)
        store.recordMeetingID(second)

        let reopened = UserDefaultsProTasteStore(defaults: isolated.reopen())
        XCTAssertEqual(reopened.usedMeetingIDs(), [first, second])

        reopened.clear()
        XCTAssertTrue(store.usedMeetingIDs().isEmpty)
    }

    func testUserDefaultsInstanceLabelStorePersistsAnonymousLabel() {
        let isolated = makeIsolatedDefaults()
        let store = UserDefaultsInstanceLabelStore(defaults: isolated.defaults)
        let first = store.currentLabel()
        let second = UserDefaultsInstanceLabelStore(defaults: isolated.reopen()).currentLabel()

        XCTAssertTrue(AnonymousInstanceLabel.isValid(first))
        XCTAssertEqual(first, second)
        XCTAssertFalse(first.contains(ProcessInfo.processInfo.hostName))
    }

    func testSettingsProCategoryMatchesSearchQueries() {
        XCTAssertEqual(SettingsCategory.pro.rawValue, "pro")
        XCTAssertEqual(SettingsCategory.pro.titleKey, "Pro")
        for query in ["pro", "license", "polar", "activate", "upgrade", "pricing"] {
            XCTAssertTrue(SettingsCategory.pro.matches(query, language: .english), query)
        }
    }

    @MainActor
    func testModelRequestAccessOpensPaywallAfterFiveDistinctMeetings() async throws {
        let isolated = makeIsolatedDefaults()
        let authority = StubAppLicenseAuthority(activateResult: .success(makeRecord()))
        let service = ProEntitlementService(
            authority: authority,
            activationStore: LicenseActivationStore(secrets: VolatileSecretStore()),
            tasteStore: UserDefaultsProTasteStore(defaults: isolated.defaults))
        let model = ProEntitlementModel(service: service)

        await model.revalidate()
        XCTAssertFalse(model.isPro)
        XCTAssertNil(model.paywallRequest)

        for _ in 0..<ProEntitlementPolicy.tasteMeetingLimit {
            XCTAssertTrue(model.requestAccess(to: .liveTranslation, meetingID: MeetingID()))
        }
        XCTAssertNil(model.paywallRequest)

        XCTAssertFalse(model.requestAccess(to: .crossMeetingAsk, meetingID: MeetingID(), host: .mainWindow))
        let request = try XCTUnwrap(model.paywallRequest)
        XCTAssertEqual(request.feature, .crossMeetingAsk)
        XCTAssertEqual(request.host, .mainWindow)

        let activated = await model.activate(licenseKey: "PORTAVOZ-TEST-1234")
        XCTAssertTrue(activated)
        XCTAssertTrue(model.isPro)
        XCTAssertTrue(model.requestAccess(to: .crossMacSync, host: .settings))

        let deactivated = await model.deactivateCurrentDevice()
        XCTAssertTrue(deactivated)
        XCTAssertFalse(model.isPro)
    }

    @MainActor
    func testModelActivationFailurePreservesFreeStateAndShowsError() async {
        let isolated = makeIsolatedDefaults()
        let authority = StubAppLicenseAuthority(activateResult: .failure(LicenseAuthorityError.benefitMismatch))
        let service = ProEntitlementService(
            authority: authority,
            activationStore: LicenseActivationStore(secrets: VolatileSecretStore()),
            tasteStore: UserDefaultsProTasteStore(defaults: isolated.defaults))
        let model = ProEntitlementModel(service: service)

        let activated = await model.activate(licenseKey: "WRONG-PRODUCT-KEY")
        XCTAssertFalse(activated)
        XCTAssertFalse(model.isPro)
        XCTAssertNotNil(model.errorMessage)
    }

    @MainActor
    func testVerifyNowReportsWhatPolarAnswered() async throws {
        let authority = StubAppLicenseAuthority(activateResult: .success(makeRecord()))
        let activationStore = LicenseActivationStore(secrets: VolatileSecretStore())
        try activationStore.save(makeRecord())
        let model = ProEntitlementModel(service: ProEntitlementService(
            authority: authority,
            activationStore: activationStore,
            tasteStore: InMemoryProTasteStore()))

        await model.revalidate(force: true)
        XCTAssertNotNil(model.infoMessage)
        XCTAssertNil(model.errorMessage)

        authority.validateOutcome = .transientFailure(reason: "network_unavailable")
        await model.revalidate(force: true)
        XCTAssertTrue(model.isPro, "offline grace keeps Pro")
        XCTAssertNil(model.infoMessage, "an unanswered check must not read as verified")
        XCTAssertNotNil(model.errorMessage)

        authority.validateOutcome = .revoked(reason: "revoked")
        await model.revalidate(force: true)
        XCTAssertFalse(model.isPro)
        XCTAssertNotNil(model.errorMessage, "a revoked license must say why Pro went away")
    }

    @MainActor
    func testAccessChecksNeverReadTheKeychainOnTheMainThread() async {
        let secrets = ThreadRecordingSecretStore()
        let model = ProEntitlementModel(service: ProEntitlementService(
            authority: StubAppLicenseAuthority(activateResult: .success(makeRecord())),
            activationStore: LicenseActivationStore(secrets: secrets),
            tasteStore: InMemoryProTasteStore()))

        model.requestAccess(to: .liveTranslation, meetingID: MeetingID())
        XCTAssertEqual(secrets.reads, [])

        await model.revalidate()
        XCTAssertEqual(secrets.reads, [false])
        model.requestAccess(to: .liveTranslation, meetingID: MeetingID())
        XCTAssertEqual(secrets.reads, [false])
    }

    @MainActor
    func testAnOpenAppKeepsCheckingADueLicense() async throws {
        let authority = StubAppLicenseAuthority(activateResult: .success(makeRecord()))
        authority.validateOutcome = .transientFailure(reason: "offline")
        let activationStore = LicenseActivationStore(secrets: VolatileSecretStore())
        try activationStore.save(makeRecord(lastValidatedAt: Date(timeIntervalSinceNow: -10 * 24 * 60 * 60)))
        let model = ProEntitlementModel(service: ProEntitlementService(
            authority: authority,
            activationStore: activationStore,
            tasteStore: InMemoryProTasteStore()))

        let loop = Task { await model.keepValidated(every: .milliseconds(1)) }
        defer { loop.cancel() }
        let deadline = ContinuousClock.now + .seconds(10)
        while authority.validateCallCount < 2, ContinuousClock.now < deadline { await Task.yield() }
        XCTAssertGreaterThanOrEqual(authority.validateCallCount, 2)
    }

    @MainActor
    func testDisposableLaunchesDoNotSpendTheUsersTaste() async {
        for usesTemporaryStore in [true, false] {
            let isolated = makeIsolatedDefaults()
            let model = ProEntitlementModel.live(
                secrets: VolatileSecretStore(),
                defaults: isolated.defaults,
                usesTemporaryStore: usesTemporaryStore)
            await model.revalidate()

            XCTAssertTrue(model.requestAccess(to: .liveTranslation, meetingID: MeetingID()))

            let spent = isolated.defaults.stringArray(forKey: UserDefaultsProTasteStore.storageKey)
            XCTAssertEqual(spent?.count ?? 0, usesTemporaryStore ? 0 : 1)
        }
    }

    private func makeRecord(lastValidatedAt: Date = Date()) -> LicenseActivationRecord {
        LicenseActivationRecord(
            licenseKey: "PORTAVOZ-TEST-1234",
            activationID: "act-ui",
            instanceLabel: "Portavoz Mac · 7A1C",
            benefitID: "aaaaaaaa-bbbb-4ccc-8ddd-eeeeeeeeeeee",
            organizationID: "11111111-2222-4333-8444-555555555555",
            activatedAt: lastValidatedAt,
            lastValidatedAt: lastValidatedAt)
    }
}
