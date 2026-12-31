import Foundation
import PlatformKit
import PortavozCore
import StorageKit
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

private final class MovableClock: @unchecked Sendable {
    // Tests move it only from the main actor between checks.
    var now: Date
    init(_ now: Date) { self.now = now }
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
                usesTemporaryStore: usesTemporaryStore,
                info: [
                    PolarLicenseConfiguration.organizationIDKey: "11111111-2222-4333-8444-555555555555",
                    PolarLicenseConfiguration.benefitIDKey: "aaaaaaaa-bbbb-4ccc-8ddd-eeeeeeeeeeee"
                ])
            await model.revalidate()
            XCTAssertFalse(model.isPro)

            XCTAssertTrue(model.requestAccess(to: .liveTranslation, meetingID: MeetingID()))

            let spent = isolated.defaults.stringArray(forKey: UserDefaultsProTasteStore.storageKey)
            XCTAssertEqual(spent?.count ?? 0, usesTemporaryStore ? 0 : 1)
        }
    }

    @MainActor
    func testABuildWithoutLicensePinsNeverShowsThePaywall() async {
        let isolated = makeIsolatedDefaults()
        let model = ProEntitlementModel(service: ProEntitlementService(
            authority: StubAppLicenseAuthority(activateResult: .success(makeRecord())),
            activationStore: LicenseActivationStore(secrets: VolatileSecretStore()),
            tasteStore: UserDefaultsProTasteStore(defaults: isolated.defaults),
            requiresLicense: false))

        XCTAssertTrue(model.isPro)
        XCTAssertEqual(model.planSummaryText, "Pro · Built from source")
        XCTAssertTrue(model.checkAccess(to: .liveTranslation, meetingID: MeetingID()))
        XCTAssertTrue(model.checkChoice(of: .liveApuntador))
        XCTAssertNil(model.paywallRequest)
        XCTAssertNil(isolated.defaults.stringArray(forKey: UserDefaultsProTasteStore.storageKey))
    }

    @MainActor
    func testAPreferenceTurnedOnOutsideAMeetingDoesNotSpendTaste() async {
        let isolated = makeIsolatedDefaults()
        let service = ProEntitlementService(
            authority: StubAppLicenseAuthority(activateResult: .success(makeRecord())),
            activationStore: LicenseActivationStore(secrets: VolatileSecretStore()),
            tasteStore: UserDefaultsProTasteStore(defaults: isolated.defaults),
            tasteLimit: 1)
        let model = ProEntitlementModel(service: service)
        await model.revalidate()

        XCTAssertTrue(model.checkChoice(of: .liveApuntador, host: .settings))
        XCTAssertNil(isolated.defaults.stringArray(forKey: UserDefaultsProTasteStore.storageKey))
        XCTAssertTrue(model.checkAccess(to: .liveApuntador, meetingID: MeetingID()))
        XCTAssertFalse(model.checkChoice(of: .liveApuntador, host: .settings))
        XCTAssertEqual(model.paywallRequest?.host, .settings)
    }

    @MainActor
    func testOnlyABuildWithLicensePinsAsksForALicense() async {
        let isolated = makeIsolatedDefaults()
        func make(_ temporary: Bool, _ arguments: [String]) -> ProEntitlementModel {
            ProEntitlementModel.live(
                secrets: VolatileSecretStore(), defaults: isolated.defaults,
                usesTemporaryStore: temporary, arguments: arguments, info: [:])
        }
        XCTAssertEqual(make(false, []).status, .unlockedBuild)
        XCTAssertEqual(make(false, ["-require-pro-license"]).status, .unlockedBuild)
        XCTAssertNotEqual(make(true, ["-require-pro-license"]).status, .unlockedBuild)
    }

    @MainActor
    func testAnUnreadLicenseIsRetriedSoonAndFeaturesAreCheckedOnceItIsRead() async throws {
        let secrets = ToggleFailingSecretStore()
        try LicenseActivationStore(secrets: secrets).save(makeRecord())
        secrets.failsReads = true
        let model = ProEntitlementModel(service: ProEntitlementService(
            authority: StubAppLicenseAuthority(activateResult: .success(makeRecord())),
            activationStore: LicenseActivationStore(secrets: secrets),
            tasteStore: InMemoryProTasteStore()))
        var reads = 0
        model.onPlanChanged = { reads += 1 }

        XCTAssertEqual(model.status, .unread)
        XCTAssertTrue(model.holdsLicense, "an unread license is never offered a second purchase")
        let loop = Task { await model.keepValidated(every: .seconds(3600), retryingUnreadAfter: .milliseconds(20)) }
        defer { loop.cancel() }
        try await Task.sleep(for: .milliseconds(60))
        XCTAssertEqual(model.status, .unread)
        secrets.failsReads = false
        for _ in 0..<200 where !model.isPro {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(model.isPro)
        XCTAssertEqual(reads, 1)
    }

    @MainActor
    func testFeaturesLeftOnAreCheckedAgainWhenProEnds() async throws {
        let secrets = VolatileSecretStore()
        try LicenseActivationStore(secrets: secrets).save(makeRecord())
        let authority = StubAppLicenseAuthority(activateResult: .success(makeRecord()))
        let model = ProEntitlementModel(service: ProEntitlementService(
            authority: authority,
            activationStore: LicenseActivationStore(secrets: secrets),
            tasteStore: InMemoryProTasteStore()))
        var checks = 0
        model.onPlanChanged = { checks += 1 }

        await model.revalidate()
        XCTAssertTrue(model.isPro)
        XCTAssertEqual(checks, 1, "the first read checks features left on")
        await model.revalidate(force: true)
        XCTAssertEqual(checks, 1, "Pro that stays Pro checks nothing")

        authority.validateOutcome = .revoked(reason: "revoked")
        await model.revalidate(force: true)
        XCTAssertFalse(model.isPro)
        XCTAssertEqual(checks, 2, "losing Pro turns off what it covered")

        try LicenseActivationStore(secrets: secrets).save(makeRecord())
        authority.validateOutcome = nil
        await model.revalidate(force: true)
        let deactivated = await model.deactivateCurrentDevice()
        XCTAssertTrue(deactivated)
        XCTAssertEqual(checks, 3, "deactivating this Mac turns off what Pro covered")
    }

    @MainActor
    func testDeactivatingWarnsOnlyOnceTheUpdatesHaveEnded() async throws {
        func model(expiresAt: Date) async throws -> ProEntitlementModel {
            let secrets = VolatileSecretStore()
            let base = makeRecord()
            try LicenseActivationStore(secrets: secrets).save(base.validated(at: base.lastValidatedAt, expiresAt: expiresAt))
            let model = ProEntitlementModel(service: ProEntitlementService(
                authority: StubAppLicenseAuthority(activateResult: .success(base)),
                activationStore: LicenseActivationStore(secrets: secrets),
                tasteStore: InMemoryProTasteStore(),
                buildReleaseDate: Date(timeIntervalSince1970: 0)))
            await model.revalidate()
            return model
        }
        let ended = try await model(expiresAt: Date().addingTimeInterval(-60))
        XCTAssertTrue(ended.isPro, "a build released before the expiry keeps Pro")
        XCTAssertTrue(ended.updatesHaveEnded)
        let current = try await model(expiresAt: Date().addingTimeInterval(86_400))
        XCTAssertFalse(current.updatesHaveEnded)
    }

    @MainActor
    func testTheEarlyAdopterPriceDisappearsWhenItEnds() async {
        let cutoff = ProPricing.earlyAdopterEnds
        XCTAssertEqual(ISO8601DateFormatter().string(from: cutoff), "2027-03-16T12:00:00Z")
        XCTAssertEqual(ProPricing.currentPrice(at: cutoff.addingTimeInterval(-1)), "$49")
        XCTAssertTrue(ProPricing.isEarlyAdopter(at: cutoff.addingTimeInterval(-1)))
        XCTAssertEqual(ProPricing.currentPrice(at: cutoff), "$69")
        XCTAssertFalse(ProPricing.isEarlyAdopter(at: cutoff))
    }

    @MainActor
    func testTheBuildReleaseDateComesFromTheInfoPlist() async {
        XCTAssertNil(ProEntitlementModel.buildReleaseDate(from: nil))
        XCTAssertNil(ProEntitlementModel.buildReleaseDate(from: [ProEntitlementModel.buildReleaseDateKey: "2026-12-14"]))
        XCTAssertEqual(
            ProEntitlementModel.buildReleaseDate(from: [ProEntitlementModel.buildReleaseDateKey: "2026-12-14T00:00:00Z"]),
            Date(timeIntervalSince1970: 1_797_206_400))
    }

    @MainActor
    func testLiveProFeaturesAskTheSharedGateWhicheverControlTurnsThemOn() async {
        let isolated = makeIsolatedDefaults()
        let gate = RecordingProAccessGate()
        gate.allows = false
        let controller = RecordingController(defaults: isolated.defaults)
        controller.proAccess = gate

        controller.companionEnabled = true
        controller.translationTarget = "en"
        XCTAssertFalse(controller.companionEnabled)
        XCTAssertNil(controller.translationTarget)
        XCTAssertFalse(isolated.defaults.bool(forKey: "companionEnabled"))
        XCTAssertEqual(gate.requests, [
            .init(feature: .liveApuntador, meetingID: nil, spends: false),
            .init(feature: .liveTranslation, meetingID: nil, spends: false)
        ])

        gate.allows = true
        controller.companionEnabled = true
        controller.translationTarget = "en"
        XCTAssertTrue(controller.companionEnabled)
        XCTAssertEqual(controller.translationTarget, "en")

        // A meeting starting after the taste ran out turns both off again.
        gate.allows = false
        controller.enforceProFeaturesForNewMeeting()
        XCTAssertFalse(controller.companionEnabled)
        XCTAssertNil(controller.translationTarget)
    }

    @MainActor
    func testFeaturesLeftOnSpendTheNewMeetingsTaste() async {
        let isolated = makeIsolatedDefaults()
        let gate = RecordingProAccessGate()
        let controller = RecordingController(defaults: isolated.defaults)
        controller.proAccess = gate
        controller.companionEnabled = true
        controller.translationTarget = "en"

        controller.enforceProFeaturesForNewMeeting()
        XCTAssertEqual(Array(gate.requests.suffix(2)), [
            .init(feature: .liveApuntador, meetingID: controller.meetingID, spends: true),
            .init(feature: .liveTranslation, meetingID: controller.meetingID, spends: true)
        ])
    }

    @MainActor
    func testFeaturesRefusedAtRecordingStartAreNamedOnce() async {
        let gate = RecordingProAccessGate()
        let controller = RecordingController(defaults: makeIsolatedDefaults().defaults)
        controller.proAccess = gate
        controller.companionEnabled = true
        controller.translationTarget = "en"

        gate.allows = false
        controller.enforceProFeaturesForNewMeeting()
        XCTAssertEqual(controller.proFeaturesTurnedOffAtStart, [.liveApuntador, .liveTranslation])
        XCTAssertEqual(
            RecordingView.proFeaturesTurnedOffMessage(controller.proFeaturesTurnedOffAtStart),
            L10n.text("Apuntador and live translation were turned off: they need Portavoz Pro."))

        controller.dismissProFeaturesTurnedOffNotice()
        XCTAssertTrue(controller.proFeaturesTurnedOffAtStart.isEmpty)
        // Nothing is left on now, so the next recording has nothing to say.
        controller.enforceProFeaturesForNewMeeting()
        XCTAssertNil(RecordingView.proFeaturesTurnedOffMessage(controller.proFeaturesTurnedOffAtStart))
    }

    @MainActor
    func testFeatureLeftOnAtRecordingStartSpendsTasteWithoutPaywall() async {
        let limit = ProEntitlementPolicy.tasteMeetingLimit
        let tasteStore = InMemoryProTasteStore()
        for _ in 0..<(limit - 1) {
            tasteStore.recordMeetingID(MeetingID())
        }
        let model = ProEntitlementModel(
            service: ProEntitlementService(
                authority: StubAppLicenseAuthority(activateResult: .success(makeRecord())),
                activationStore: LicenseActivationStore(secrets: VolatileSecretStore()),
                tasteStore: tasteStore))
        await model.revalidate()

        XCTAssertTrue(model.admitsFeatureLeftOn(.liveApuntador, meetingID: MeetingID()))
        XCTAssertEqual(tasteStore.usedMeetingIDs().count, limit)
        XCTAssertFalse(model.admitsFeatureLeftOn(.liveTranslation, meetingID: MeetingID()))
        XCTAssertNil(model.paywallRequest, "a starting capture never gets a paywall over it")
    }

    // MARK: - Early-user grant (D712)

    private static let releaseDate = ProEntitlementPolicy.proFirstReleased
    private static let beforeCutoff: @Sendable () -> Date = { releaseDate.addingTimeInterval(3600) }

    private static func pinnedInfo(released: Date = releaseDate) -> [String: Any] {
        [
            PolarLicenseConfiguration.organizationIDKey: "11111111-2222-4333-8444-555555555555",
            PolarLicenseConfiguration.benefitIDKey: "aaaaaaaa-bbbb-4ccc-8ddd-eeeeeeeeeeee",
            "PortavozBuildReleaseDate": ISO8601DateFormatter().string(from: released)
        ]
    }

    @MainActor
    private func makeLiveModel(
        _ defaults: UserDefaults,
        libraryCreatedAt: Date?,
        released: Date = releaseDate,
        temporary: Bool = false,
        arguments: [String] = []
    ) async -> ProEntitlementModel {
        let model = ProEntitlementModel.live(
            secrets: VolatileSecretStore(), defaults: defaults, usesTemporaryStore: temporary,
            arguments: arguments, info: Self.pinnedInfo(released: released),
            libraryCreatedAt: { libraryCreatedAt }, now: Self.beforeCutoff)
        await model.revalidate()
        return model
    }

    @MainActor
    func testAPriorUserIsGrantedProAndKeepsItAfterDeletingTheirMeetings() async {
        let isolated = makeIsolatedDefaults()
        let cutoff = ProEntitlementPolicy.earlyAdopterEnds
        let prior = await makeLiveModel(
            isolated.defaults, libraryCreatedAt: Self.releaseDate.addingTimeInterval(-86400))
        XCTAssertEqual(prior.status, .earlyUserGrant(until: cutoff))
        XCTAssertTrue(prior.checkAccess(to: .liveApuntador, meetingID: MeetingID()))
        XCTAssertNil(isolated.defaults.stringArray(forKey: UserDefaultsProTasteStore.storageKey))
        XCTAssertNil(prior.paywallRequest)

        // An emptied or recreated library no longer predates the build; the recorded grant stands.
        let recreated = await makeLiveModel(
            isolated.reopen(), libraryCreatedAt: Self.releaseDate.addingTimeInterval(60))
        XCTAssertEqual(recreated.status, .earlyUserGrant(until: cutoff))
    }

    @MainActor
    func testAFreshInstallIsNotGrantedEvenByALaterBuild() async {
        let isolated = makeIsolatedDefaults()
        let installed = Self.releaseDate.addingTimeInterval(600)
        let fresh = await makeLiveModel(isolated.defaults, libraryCreatedAt: installed)
        XCTAssertEqual(fresh.status, .free(tasteUsed: 0, tasteLimit: ProEntitlementPolicy.tasteMeetingLimit))

        let later = await makeLiveModel(
            isolated.reopen(), libraryCreatedAt: installed, released: installed.addingTimeInterval(30 * 86400))
        XCTAssertFalse(later.isPro, "a library made by a licensed build never counts as a prior user")

        // Without a recorded answer a later build still compares with the first licensed release.
        let undecided = await makeLiveModel(
            makeIsolatedDefaults().defaults, libraryCreatedAt: installed,
            released: installed.addingTimeInterval(30 * 86400))
        XCTAssertFalse(undecided.isPro, "a later build does not move the early-user line")
    }

    @MainActor
    func testADisposableLaunchIsGrantedOnlyWhenAUITestAsks() async {
        let isolated = makeIsolatedDefaults()
        let old = Self.releaseDate.addingTimeInterval(-86400)
        let plain = await makeLiveModel(
            isolated.defaults, libraryCreatedAt: old, temporary: true, arguments: ["-require-pro-license"])
        XCTAssertFalse(plain.isPro)
        let seeded = await makeLiveModel(
            isolated.defaults, libraryCreatedAt: old, temporary: true,
            arguments: ["-require-pro-license", EarlyUserGrantRecord.seedArgument])
        XCTAssertEqual(seeded.status, .earlyUserGrant(until: ProEntitlementPolicy.earlyAdopterEnds))
        XCTAssertNil(isolated.defaults.object(forKey: EarlyUserGrantRecord.grantedKey))
        XCTAssertNil(isolated.defaults.object(forKey: EarlyUserGrantRecord.noticeShownKey))
    }

    @MainActor
    func testStoredFalseFromBeforeV250CutoffIsReevaluatedOnce() async {
        let formatter = ISO8601DateFormatter()
        let dec16 = formatter.date(from: "2026-12-16T12:00:00Z")!
        let dec18 = formatter.date(from: "2026-12-18T00:00:00Z")!
        let reevaluatedKey = EarlyUserGrantRecord.cutoffReevaluatedKey
        let cutoff = ProEntitlementPolicy.earlyAdopterEnds

        // Stored false + Dec 16 library upgrades to the early-user grant and marks re-evaluation complete.
        let qualifying = makeIsolatedDefaults()
        qualifying.defaults.set(false, forKey: EarlyUserGrantRecord.grantedKey)
        let granted = await makeLiveModel(qualifying.defaults, libraryCreatedAt: dec16)
        XCTAssertEqual(granted.status, .earlyUserGrant(until: cutoff))
        XCTAssertEqual(qualifying.reopen().object(forKey: EarlyUserGrantRecord.grantedKey) as? Bool, true)
        XCTAssertEqual(qualifying.reopen().object(forKey: reevaluatedKey) as? Bool, true)

        // Stored false + Dec 18 library stays Free and marks re-evaluation complete so later launches skip checking.
        let nonQualifying = makeIsolatedDefaults()
        nonQualifying.defaults.set(false, forKey: EarlyUserGrantRecord.grantedKey)
        let stayedFree = await makeLiveModel(nonQualifying.defaults, libraryCreatedAt: dec18)
        XCTAssertEqual(stayedFree.status, .free(tasteUsed: 0, tasteLimit: ProEntitlementPolicy.tasteMeetingLimit))
        XCTAssertEqual(nonQualifying.reopen().object(forKey: EarlyUserGrantRecord.grantedKey) as? Bool, false)
        XCTAssertEqual(nonQualifying.reopen().object(forKey: reevaluatedKey) as? Bool, true)

        var spyCalls = 0
        let skipped = ProEntitlementModel.live(
            secrets: VolatileSecretStore(), defaults: nonQualifying.reopen(), usesTemporaryStore: false,
            info: Self.pinnedInfo(),
            libraryCreatedAt: {
                spyCalls += 1
                return dec16
            },
            now: Self.beforeCutoff)
        await skipped.revalidate()
        XCTAssertFalse(skipped.isPro)
        XCTAssertEqual(spyCalls, 0)
    }

    @MainActor
    func testStoredTrueIsNeverReevaluated() async {
        let dec18 = ISO8601DateFormatter().date(from: "2026-12-18T00:00:00Z")!
        let reevaluatedKey = EarlyUserGrantRecord.cutoffReevaluatedKey
        let isolated = makeIsolatedDefaults()
        isolated.defaults.set(true, forKey: EarlyUserGrantRecord.grantedKey)
        var spyCalls = 0
        let model = ProEntitlementModel.live(
            secrets: VolatileSecretStore(), defaults: isolated.defaults, usesTemporaryStore: false,
            info: Self.pinnedInfo(),
            libraryCreatedAt: {
                spyCalls += 1
                return dec18
            },
            now: Self.beforeCutoff)
        await model.revalidate()
        XCTAssertEqual(model.status, .earlyUserGrant(until: ProEntitlementPolicy.earlyAdopterEnds))
        XCTAssertEqual(spyCalls, 0)
        XCTAssertNil(isolated.reopen().object(forKey: reevaluatedKey))
    }

    @MainActor
    func testStoredFalseWithMissingLibraryDateDefersReevaluation() async {
        let dec16 = ISO8601DateFormatter().date(from: "2026-12-16T12:00:00Z")!
        let reevaluatedKey = EarlyUserGrantRecord.cutoffReevaluatedKey
        let isolated = makeIsolatedDefaults()
        isolated.defaults.set(false, forKey: EarlyUserGrantRecord.grantedKey)

        let deferred = await makeLiveModel(isolated.defaults, libraryCreatedAt: nil)
        XCTAssertFalse(deferred.isPro)
        XCTAssertEqual(isolated.reopen().object(forKey: EarlyUserGrantRecord.grantedKey) as? Bool, false)
        XCTAssertNil(isolated.reopen().object(forKey: reevaluatedKey))

        let retried = await makeLiveModel(isolated.reopen(), libraryCreatedAt: dec16)
        XCTAssertEqual(retried.status, .earlyUserGrant(until: ProEntitlementPolicy.earlyAdopterEnds))
        XCTAssertEqual(isolated.reopen().object(forKey: reevaluatedKey) as? Bool, true)
    }

    @MainActor
    func testDisposableLaunchNeverWritesGrantOrReevaluationKeys() async {
        let dec16 = ISO8601DateFormatter().date(from: "2026-12-16T12:00:00Z")!
        let reevaluatedKey = EarlyUserGrantRecord.cutoffReevaluatedKey
        let isolated = makeIsolatedDefaults()
        isolated.defaults.set(false, forKey: EarlyUserGrantRecord.grantedKey)
        var spyCalls = 0
        let model = ProEntitlementModel.live(
            secrets: VolatileSecretStore(), defaults: isolated.defaults, usesTemporaryStore: true,
            arguments: ["-require-pro-license"], info: Self.pinnedInfo(),
            libraryCreatedAt: {
                spyCalls += 1
                return dec16
            },
            now: Self.beforeCutoff)
        await model.revalidate()
        XCTAssertFalse(model.isPro)
        XCTAssertEqual(spyCalls, 0)
        XCTAssertEqual(isolated.reopen().object(forKey: EarlyUserGrantRecord.grantedKey) as? Bool, false)
        XCTAssertNil(isolated.reopen().object(forKey: reevaluatedKey))
    }

    @MainActor
    func testStoredFalseIsNotReevaluatedAfterGrantCutoff() async {
        let dec16 = ISO8601DateFormatter().date(from: "2026-12-16T12:00:00Z")!
        let reevaluatedKey = EarlyUserGrantRecord.cutoffReevaluatedKey
        let isolated = makeIsolatedDefaults()
        isolated.defaults.set(false, forKey: EarlyUserGrantRecord.grantedKey)
        var spyCalls = 0
        let model = ProEntitlementModel.live(
            secrets: VolatileSecretStore(), defaults: isolated.defaults, usesTemporaryStore: false,
            info: Self.pinnedInfo(),
            libraryCreatedAt: {
                spyCalls += 1
                return dec16
            },
            now: { ProEntitlementPolicy.earlyAdopterEnds })
        await model.revalidate()
        XCTAssertFalse(model.isPro)
        XCTAssertEqual(spyCalls, 0)
        XCTAssertEqual(isolated.reopen().object(forKey: EarlyUserGrantRecord.grantedKey) as? Bool, false)
        XCTAssertNil(isolated.reopen().object(forKey: reevaluatedKey))
    }

    @MainActor
    func testTheEarlyUserNoticeShowsOnceAndNamesMarch15() async {
        let isolated = makeIsolatedDefaults()
        let old = Self.releaseDate.addingTimeInterval(-86400)
        let model = await makeLiveModel(isolated.defaults, libraryCreatedAt: old)
        let window = UUID()
        model.registerEarlyUserNoticeHost(window)
        XCTAssertFalse(model.showsEarlyUserNotice(in: window, deferred: true), "it waits for onboarding")
        XCTAssertTrue(model.showsEarlyUserNotice(in: window, deferred: false))
        model.earlyUserNoticeDidAppear()
        XCTAssertTrue(model.earlyUserNoticeIsOnScreen, "a launch notice claimed later waits for it")
        XCTAssertTrue(
            model.showsEarlyUserNotice(in: window, deferred: true), "a later notice cannot take it down")

        let quitWhileUp = await makeLiveModel(isolated.reopen(), libraryCreatedAt: old)
        quitWhileUp.registerEarlyUserNoticeHost(window)
        XCTAssertTrue(quitWhileUp.showsEarlyUserNotice(in: window, deferred: false), "only a dismissal counts")

        model.dismissEarlyUserNotice()
        XCTAssertFalse(model.showsEarlyUserNotice(in: window, deferred: false))
        XCTAssertFalse(model.earlyUserNoticeIsOnScreen)
        let relaunched = await makeLiveModel(isolated.reopen(), libraryCreatedAt: old)
        relaunched.registerEarlyUserNoticeHost(window)
        XCTAssertFalse(relaunched.showsEarlyUserNotice(in: window, deferred: false))
        XCTAssertNotNil(relaunched.earlyUserGrantText)

        let cutoff = ProEntitlementPolicy.earlyAdopterEnds
        XCTAssertEqual(ProPricing.earlyAdopterEnds, cutoff)
        XCTAssertEqual(
            ProEntitlementModel.lastDayText(before: cutoff, locale: Locale(identifier: "en_US")), "March 15, 2027")
        XCTAssertEqual(
            ProEntitlementModel.lastDayText(before: cutoff, locale: Locale(identifier: "es_CO")), "15 de marzo de 2027")
    }

    @MainActor
    func testTheGrantEndingIsCheckedEvenWhenAnAccessCheckNoticesItFirst() async {
        let clock = MovableClock(ProEntitlementPolicy.earlyAdopterEnds.addingTimeInterval(-60))
        let model = ProEntitlementModel(
            service: ProEntitlementService(
                authority: StubAppLicenseAuthority(activateResult: .success(makeRecord())),
                activationStore: LicenseActivationStore(secrets: VolatileSecretStore()),
                tasteStore: InMemoryProTasteStore(),
                now: { clock.now },
                isEarlyUser: true),
            now: { clock.now })
        var checks = 0
        model.onPlanChanged = { checks += 1 }
        await model.revalidate()
        XCTAssertTrue(model.isPro)
        XCTAssertEqual(checks, 1)

        clock.now = ProEntitlementPolicy.earlyAdopterEnds
        _ = model.checkChoice(of: .crossMacSync, host: .settings)
        await model.revalidate()
        for _ in 0..<100 where checks < 2 { await Task.yield() }
        XCTAssertFalse(model.isPro)
        XCTAssertEqual(checks, 2, "features left on are checked once when the grant ends")
    }

    @MainActor
    func testAnOpenAppWakesAtTheCutoffInsteadOfHoursLater() async throws {
        let offset = ProEntitlementPolicy.earlyAdopterEnds.timeIntervalSinceNow - 0.2
        let now: @Sendable () -> Date = { Date().addingTimeInterval(offset) }
        let model = ProEntitlementModel(
            service: ProEntitlementService(
                authority: StubAppLicenseAuthority(activateResult: .success(makeRecord())),
                activationStore: LicenseActivationStore(secrets: VolatileSecretStore()),
                tasteStore: InMemoryProTasteStore(),
                now: now,
                isEarlyUser: true),
            now: now)
        let loop = Task { await model.keepValidated(every: .seconds(3600)) }
        defer { loop.cancel() }
        for _ in 0..<300 where model.status != .free(tasteUsed: 0, tasteLimit: 5) {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(model.status, .free(tasteUsed: 0, tasteLimit: ProEntitlementPolicy.tasteMeetingLimit))
    }

    @MainActor
    func testVaultSyncLeftOnTurnsOffAtTheCutoffWithoutSpendingTheTaste() async throws {
        let clock = MovableClock(ProEntitlementPolicy.earlyAdopterEnds.addingTimeInterval(-60))
        let tasteStore = InMemoryProTasteStore()
        let model = ProEntitlementModel(
            service: ProEntitlementService(
                authority: StubAppLicenseAuthority(activateResult: .success(makeRecord())),
                activationStore: LicenseActivationStore(secrets: VolatileSecretStore()),
                tasteStore: tasteStore,
                now: { clock.now },
                isEarlyUser: true),
            now: { clock.now })
        let vault = MarkdownVaultAutoSyncModel(
            store: try MeetingStore.inMemory(), defaults: makeIsolatedDefaults().defaults)
        vault.proAccess = model
        model.onPlanChanged = { vault.enforcePro() }
        await model.revalidate()
        vault.isEnabled = true
        XCTAssertTrue(vault.isEnabled)

        clock.now = ProEntitlementPolicy.earlyAdopterEnds
        await model.revalidate()
        XCTAssertFalse(vault.isEnabled, "what the grant kept on is turned off")
        XCTAssertTrue(tasteStore.usedMeetingIDs().isEmpty, "turning it off spends nothing")
        XCTAssertNil(model.paywallRequest)

        vault.isEnabled = true
        XCTAssertTrue(vault.isEnabled)
        XCTAssertEqual(tasteStore.usedMeetingIDs().count, 1, "turning it back on spends the taste")
        vault.enforcePro()
        XCTAssertTrue(vault.isEnabled)
        XCTAssertEqual(tasteStore.usedMeetingIDs().count, 1, "a background check never spends it")
    }

    @MainActor
    func testTheGrantEndingIsToldOnceAndALicensedUserKeepsWhatProCovers() async throws {
        let ended = await makeLiveModel(
            makeIsolatedDefaults().defaults, libraryCreatedAt: nil, temporary: true,
            arguments: ["-require-pro-license", EarlyUserGrantRecord.endedSeedArgument])
        XCTAssertFalse(ended.isPro)
        let window = UUID()
        ended.registerEarlyUserNoticeHost(window)
        XCTAssertTrue(ended.showsEarlyUserNotice(in: window, deferred: false))
        XCTAssertEqual(ended.earlyUserNotice, .ended)
        XCTAssertTrue(ended.earlyUserGrantEndIsPending(for: .iCloudSync))
        XCTAssertTrue(ended.earlyUserGrantEndIsPending(for: .iCloudSync), "pending until confirmed off")
        ended.settleEarlyUserGrantEnd(for: .iCloudSync)
        XCTAssertFalse(ended.earlyUserGrantEndIsPending(for: .iCloudSync), "settled once")
        ended.dismissEarlyUserNotice()
        XCTAssertFalse(ended.showsEarlyUserNotice(in: window, deferred: false))

        let secrets = VolatileSecretStore()
        try LicenseActivationStore(secrets: secrets).save(
            makeRecord(lastValidatedAt: ProEntitlementPolicy.earlyAdopterEnds))
        let licensed = ProEntitlementModel(service: ProEntitlementService(
            authority: StubAppLicenseAuthority(activateResult: .success(makeRecord())),
            activationStore: LicenseActivationStore(secrets: secrets),
            tasteStore: InMemoryProTasteStore(),
            now: { ProEntitlementPolicy.earlyAdopterEnds },
            isEarlyUser: true))
        await licensed.revalidate()
        licensed.registerEarlyUserNoticeHost(window)
        XCTAssertTrue(licensed.isPro)
        XCTAssertFalse(licensed.showsEarlyUserNotice(in: window, deferred: false))
        XCTAssertFalse(licensed.earlyUserGrantEndIsPending(for: .vaultSync))
    }

    @MainActor
    func testALicensedEarlyUserOfflineTooLongKeepsProUntilTheCutoff() async throws {
        let clock = MovableClock(ProEntitlementPolicy.earlyAdopterEnds.addingTimeInterval(-60))
        let secrets = VolatileSecretStore()
        try LicenseActivationStore(secrets: secrets).save(
            makeRecord(lastValidatedAt: clock.now.addingTimeInterval(-31 * 86400)))
        let offline = StubAppLicenseAuthority(activateResult: .success(makeRecord()))
        offline.validateOutcome = .transientFailure(reason: "offline")
        let model = ProEntitlementModel(
            service: ProEntitlementService(
                authority: offline,
                activationStore: LicenseActivationStore(secrets: secrets),
                tasteStore: InMemoryProTasteStore(),
                now: { clock.now },
                isEarlyUser: true),
            now: { clock.now })
        var checks = 0
        model.onPlanChanged = { checks += 1 }
        await model.revalidate()
        XCTAssertTrue(model.isPro)
        XCTAssertNotNil(model.status.activationRecord, "Verify and Deactivate stay available")

        clock.now = ProEntitlementPolicy.earlyAdopterEnds
        await model.revalidate()
        XCTAssertFalse(model.isPro)
        XCTAssertEqual(checks, 2, "features left on are checked when the floor ends")
    }

    @MainActor
    func testALicensedEarlyUserUnderTheFloorWakesAtTheCutoff() async throws {
        let offset = ProEntitlementPolicy.earlyAdopterEnds.timeIntervalSinceNow - 0.3
        let now: @Sendable () -> Date = { Date().addingTimeInterval(offset) }
        let secrets = VolatileSecretStore()
        try LicenseActivationStore(secrets: secrets).save(
            makeRecord(lastValidatedAt: now().addingTimeInterval(-31 * 86400)))
        let offline = StubAppLicenseAuthority(activateResult: .success(makeRecord()))
        offline.validateOutcome = .transientFailure(reason: "offline")
        let model = ProEntitlementModel(
            service: ProEntitlementService(
                authority: offline,
                activationStore: LicenseActivationStore(secrets: secrets),
                tasteStore: InMemoryProTasteStore(),
                now: now,
                isEarlyUser: true),
            now: now)
        var checks = 0
        model.onPlanChanged = { checks += 1 }
        let loop = Task { await model.keepValidated(every: .seconds(3600)) }
        defer { loop.cancel() }
        for _ in 0..<300 where model.isPro || checks < 2 {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertFalse(model.isPro, "the floor ends at the cutoff, not hours later")
        XCTAssertEqual(checks, 2)
    }

    @MainActor
    func testTheFirstSurfaceToNoticeTheGrantEndHasTheOthersChecked() async throws {
        let clock = MovableClock(ProEntitlementPolicy.earlyAdopterEnds.addingTimeInterval(-60))
        let model = ProEntitlementModel(
            service: ProEntitlementService(
                authority: StubAppLicenseAuthority(activateResult: .success(makeRecord())),
                activationStore: LicenseActivationStore(secrets: VolatileSecretStore()),
                tasteStore: InMemoryProTasteStore(),
                now: { clock.now },
                isEarlyUser: true),
            now: { clock.now })
        var checks = 0
        model.onPlanChanged = { checks += 1 }
        await model.revalidate()
        XCTAssertEqual(checks, 1)

        // A recording finishing just after the cutoff reaches vault sync first.
        clock.now = ProEntitlementPolicy.earlyAdopterEnds
        XCTAssertTrue(model.earlyUserGrantEndIsPending(for: .vaultSync))
        for _ in 0..<200 where checks < 2 {
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertEqual(checks, 2, "iCloud sync and the MCP live window are checked as well")
    }

    @MainActor
    func testOnboardingAndLaunchNoticesWaitWhileTheEarlyUserNoticeIsOnScreen() async {
        let model = await makeLiveModel(
            makeIsolatedDefaults().defaults, libraryCreatedAt: nil, temporary: true,
            arguments: ["-require-pro-license", EarlyUserGrantRecord.seedArgument])
        let window = UUID()
        model.registerEarlyUserNoticeHost(window)
        XCTAssertTrue(model.showsEarlyUserNotice(in: window, deferred: false))
        model.earlyUserNoticeDidAppear()

        // Onboarding resolves late, while the notice is up.
        XCTAssertFalse(LaunchSheetOrder.showsOnboarding(
            requested: true, earlyUserNoticeOnScreen: model.earlyUserNoticeIsOnScreen))
        XCTAssertFalse(LaunchSheetOrder.showsLaunchNotice(
            requested: true, onboardingRequested: false, earlyUserNoticeOnScreen: model.earlyUserNoticeIsOnScreen))
        XCTAssertTrue(model.showsEarlyUserNotice(in: window, deferred: true), "the notice on screen stays")

        model.dismissEarlyUserNotice()
        XCTAssertTrue(LaunchSheetOrder.showsOnboarding(
            requested: true, earlyUserNoticeOnScreen: model.earlyUserNoticeIsOnScreen))
        XCTAssertFalse(LaunchSheetOrder.showsLaunchNotice(
            requested: true, onboardingRequested: true, earlyUserNoticeOnScreen: false))
    }

    @MainActor
    func testAllowsFeatureLeftOnNeverOpensPaywallOrSpendsTaste() async {
        let tasteStore = InMemoryProTasteStore()
        for _ in 0..<ProEntitlementPolicy.tasteMeetingLimit {
            tasteStore.recordMeetingID(MeetingID())
        }
        let model = ProEntitlementModel(
            service: ProEntitlementService(
                authority: StubAppLicenseAuthority(activateResult: .success(makeRecord())),
                activationStore: LicenseActivationStore(secrets: VolatileSecretStore()),
                tasteStore: tasteStore))
        await model.revalidate()

        XCTAssertFalse(model.allowsFeatureLeftOn(.developerIntegrations))
        XCTAssertNil(model.paywallRequest, "background enforcement must never pop the paywall")
        XCTAssertEqual(tasteStore.usedMeetingIDs().count, ProEntitlementPolicy.tasteMeetingLimit)
    }

    @MainActor
    func testActivatingExpiredKeyInRenewalRequiredDoesNotReportSuccess() async throws {
        let pastExpiry = Date(timeIntervalSince1970: 1_700_000_000)
        let buildDate = pastExpiry.addingTimeInterval(30 * 86_400)
        let expired = LicenseActivationRecord(
            licenseKey: "PORTAVOZ-EXPIRED-1234",
            activationID: "act-expired",
            instanceLabel: "Portavoz Mac · 7A1C",
            benefitID: "aaaaaaaa-bbbb-4ccc-8ddd-eeeeeeeeeeee",
            organizationID: "11111111-2222-4333-8444-555555555555",
            activatedAt: pastExpiry.addingTimeInterval(-365 * 86_400),
            lastValidatedAt: buildDate,
            expiresAt: pastExpiry)
        let secrets = VolatileSecretStore()
        try LicenseActivationStore(secrets: secrets).save(expired)
        let authority = StubAppLicenseAuthority(activateResult: .success(expired))
        authority.validateOutcome = .expired(expired)
        let model = ProEntitlementModel(
            service: ProEntitlementService(
                authority: authority,
                activationStore: LicenseActivationStore(secrets: secrets),
                tasteStore: InMemoryProTasteStore(),
                buildReleaseDate: buildDate))
        await model.revalidate()
        XCTAssertTrue(model.needsRenewal)

        let activated = await model.activate(licenseKey: expired.licenseKey)
        XCTAssertFalse(activated)
        XCTAssertNil(model.infoMessage)
        XCTAssertEqual(
            model.errorMessage,
            L10n.text("Your updates have ended and this version came out later. Renew to use Pro here."))
    }

    @MainActor
    func testPlanSummaryTextUsesSingularKeyWhenOneTasteMeetingRemains() async {
        let tasteStore = InMemoryProTasteStore()
        for _ in 0..<(ProEntitlementPolicy.tasteMeetingLimit - 1) {
            tasteStore.recordMeetingID(MeetingID())
        }
        let model = ProEntitlementModel(
            service: ProEntitlementService(
                authority: StubAppLicenseAuthority(activateResult: .success(makeRecord())),
                activationStore: LicenseActivationStore(secrets: VolatileSecretStore()),
                tasteStore: tasteStore))
        await model.revalidate()

        XCTAssertEqual(
            model.planSummaryText,
            L10n.format("Free · 1 of %d Pro taste meetings left", ProEntitlementPolicy.tasteMeetingLimit))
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

/// Records every entitlement question a model asks.
@MainActor
final class RecordingProAccessGate: ProAccessGate {
    struct Request: Equatable {
        let feature: ProFeature
        let meetingID: MeetingID?
        let spends: Bool
    }

    var allows = true
    private(set) var requests: [Request] = []

    func checkAccess(to feature: ProFeature, meetingID: MeetingID?) -> Bool {
        requests.append(Request(feature: feature, meetingID: meetingID, spends: true))
        return allows
    }

    func checkChoice(of feature: ProFeature) -> Bool {
        requests.append(Request(feature: feature, meetingID: nil, spends: false))
        return allows
    }

    func allowsFeatureLeftOn(_ feature: ProFeature) -> Bool {
        checkChoice(of: feature)
    }

    func admitsFeatureLeftOn(_ feature: ProFeature, meetingID: MeetingID) -> Bool {
        requests.append(Request(feature: feature, meetingID: meetingID, spends: true))
        return allows
    }

    var grantEndedSurfaces: Set<ProLeftOnSurface> = []
    private(set) var settledSurfaces: [ProLeftOnSurface] = []

    func earlyUserGrantEndIsPending(for surface: ProLeftOnSurface) -> Bool {
        grantEndedSurfaces.contains(surface)
    }

    func settleEarlyUserGrantEnd(for surface: ProLeftOnSurface) {
        settledSurfaces.append(surface)
        grantEndedSurfaces.remove(surface)
    }
}

private final class ToggleFailingSecretStore: SecretStoring, @unchecked Sendable {
    struct Failure: Error {}
    private let lock = NSLock()
    private var failing = false
    private let backing = VolatileSecretStore()
    var failsReads: Bool {
        get { lock.withLock { failing } }
        set { lock.withLock { failing = newValue } }
    }

    func value(for identifier: SecretIdentifier) throws -> String? {
        if failsReads { throw Failure() }
        return try backing.value(for: identifier)
    }
    func set(_ value: String, for identifier: SecretIdentifier) throws { try backing.set(value, for: identifier) }
    func delete(_ identifier: SecretIdentifier) throws { try backing.delete(identifier) }
}
