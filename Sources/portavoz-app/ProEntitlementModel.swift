import Foundation
import Observation
import PlatformKit
import PortavozCore

/// Dedicated UserDefaults-backed store for distinct meetings that used a Pro taste feature.
/// Receives an injected `UserDefaults` so tests and disposable launches stay isolated.
final class UserDefaultsProTasteStore: ProTasteStoring, @unchecked Sendable {
    static let storageKey = "portavoz.proTasteMeetingIDs"

    private let defaults: UserDefaults
    private let lock = NSLock()

    init(defaults: UserDefaults) {
        self.defaults = defaults
    }

    func usedMeetingIDs() -> [MeetingID] {
        lock.withLock {
            loadUnlocked()
        }
    }

    func recordMeetingID(_ meetingID: MeetingID) {
        lock.withLock {
            var ids = loadUnlocked()
            guard !ids.contains(meetingID) else { return }
            ids.append(meetingID)
            defaults.set(ids.map { $0.rawValue.uuidString }, forKey: Self.storageKey)
        }
    }

    func clear() {
        lock.withLock {
            defaults.removeObject(forKey: Self.storageKey)
        }
    }

    private func loadUnlocked() -> [MeetingID] {
        let raw = defaults.stringArray(forKey: Self.storageKey) ?? []
        var deduplicated: [MeetingID] = []
        for entry in raw {
            guard let uuid = UUID(uuidString: entry) else { continue }
            let id = MeetingID(rawValue: uuid)
            if !deduplicated.contains(id) {
                deduplicated.append(id)
            }
        }
        return deduplicated
    }
}

/// Persists one anonymous device label ("Portavoz Mac · XXXX") without reading host names.
final class UserDefaultsInstanceLabelStore: @unchecked Sendable {
    static let storageKey = "portavoz.proLicenseInstanceLabel"

    private let defaults: UserDefaults
    private let lock = NSLock()

    init(defaults: UserDefaults) {
        self.defaults = defaults
    }

    func currentLabel() -> String {
        lock.withLock {
            if let existing = defaults.string(forKey: Self.storageKey),
               AnonymousInstanceLabel.isValid(existing) {
                return existing
            }
            let generated = AnonymousInstanceLabel.generate()
            defaults.set(generated, forKey: Self.storageKey)
            return generated
        }
    }
}

/// Observable presentation owner for Portavoz Pro licensing and the 5-meeting Pro taste.
@MainActor
@Observable
final class ProEntitlementModel {
    enum PaywallHost: Equatable, Sendable {
        case mainWindow
        case settings
    }

    struct PaywallRequest: Identifiable, Equatable, Sendable {
        let id = UUID()
        let feature: ProFeature?
        let host: PaywallHost
    }

    private let service: ProEntitlementService
    let checkoutURL: URL

    private(set) var status: ProPlanStatus
    private(set) var isBusy = false
    private(set) var errorMessage: String?
    private(set) var infoMessage: String?
    var paywallRequest: PaywallRequest?

    init(
        service: ProEntitlementService,
        checkoutURL: URL = PolarLicenseConfiguration.resolvedCheckoutURL()
    ) {
        self.service = service
        self.checkoutURL = checkoutURL
        self.status = service.currentStatus()
    }

    var isPro: Bool { status.isPro }

    var planSummaryText: String {
        switch status {
        case .pro:
            L10n.text("Pro")
        case .offlineGraceExpired:
            L10n.text("Pro · Revalidation needed")
        case .free(let used, let limit):
            L10n.format(
                "Free · %d of %d Pro taste meetings left",
                max(0, limit - used),
                limit)
        }
    }

    /// Keeps the license checked while the app stays open; the service decides when a check is due.
    func keepValidated(every interval: Duration = .seconds(6 * 60 * 60)) async {
        while !Task.isCancelled {
            await revalidate()
            try? await Task.sleep(for: interval)
        }
    }

    func canUse(_ feature: ProFeature, meetingID: MeetingID? = nil) -> Bool {
        service.accessDecision(for: feature, meetingID: meetingID).isAllowed
    }

    /// Checks access for a Pro feature, consuming a meeting taste slot when Free.
    /// Presents the paywall when taste is exhausted without locking recording or local data.
    @discardableResult
    func requestAccess(
        to feature: ProFeature,
        meetingID: MeetingID? = nil,
        host: PaywallHost = .mainWindow
    ) -> Bool {
        let decision = service.consumeAccessIfNeeded(for: feature, meetingID: meetingID)
        status = service.currentStatus()
        switch decision {
        case .allowedPro, .allowedTaste:
            return true
        case .requiresUpgrade(let blocked):
            openPaywall(for: blocked, host: host)
            return false
        }
    }

    func openPaywall(for feature: ProFeature? = nil, host: PaywallHost = .mainWindow) {
        errorMessage = nil
        paywallRequest = PaywallRequest(feature: feature, host: host)
    }

    func dismissPaywall() {
        paywallRequest = nil
    }

    func clearMessages() {
        errorMessage = nil
        infoMessage = nil
    }

    @discardableResult
    func activate(licenseKey: String) async -> Bool {
        guard !isBusy else { return false }
        isBusy = true
        errorMessage = nil
        infoMessage = nil
        defer { isBusy = false }

        do {
            _ = try await service.activate(licenseKey: licenseKey)
            status = service.currentStatus()
            infoMessage = L10n.text("Portavoz Pro activated on this Mac.")
            return true
        } catch let error as LicenseAuthorityError {
            errorMessage = Self.localizedError(for: error)
            return false
        } catch {
            errorMessage = Self.keychainErrorText
            return false
        }
    }

    func revalidate(force: Bool = false) async {
        guard !isBusy else { return }
        isBusy = true
        defer {
            isBusy = false
            status = service.currentStatus()
        }

        let outcome: LicenseValidationOutcome?
        do {
            outcome = try await service.revalidateIfNeeded(force: force)
        } catch {
            infoMessage = nil
            errorMessage = Self.keychainErrorText
            return
        }
        if outcome != nil { clearMessages() }
        switch outcome {
        case .valid where force:
            infoMessage = L10n.text("License verified.")
        case .transientFailure where force:
            errorMessage = Self.localizedError(for: .networkUnavailable)
        case .revoked:
            errorMessage = Self.localizedError(for: .revokedOrExpired)
        case .valid, .transientFailure, nil:
            break
        }
    }

    @discardableResult
    func deactivateCurrentDevice() async -> Bool {
        guard !isBusy else { return false }
        isBusy = true
        errorMessage = nil
        infoMessage = nil
        defer {
            isBusy = false
            status = service.currentStatus()
        }

        let outcome: LicenseDeactivationOutcome
        do {
            outcome = try await service.deactivateCurrentDevice()
        } catch {
            errorMessage = Self.keychainErrorText
            return false
        }
        switch outcome {
        case .deactivated, .alreadyInactive:
            infoMessage = L10n.text("This Mac was deactivated.")
            return true
        case .transientFailure:
            errorMessage = L10n.text(
                "Could not reach Polar to deactivate this Mac. Check your connection and try again.")
            return false
        }
    }

    private static var keychainErrorText: String {
        L10n.text("Could not access the license in Keychain. Try again.")
    }

    static func featureTitle(_ feature: ProFeature) -> String {
        switch feature {
        case .liveApuntador:
            L10n.text("Live Apuntador")
        case .liveTranslation:
            L10n.text("Live ES↔EN translation")
        case .crossMeetingAsk:
            L10n.text("Cross-meeting Ask & Memory Graph")
        case .automaticRecipes:
            L10n.text("Automatic & custom Recipes")
        case .developerIntegrations:
            L10n.text("Developer integrations")
        case .crossMacSync:
            L10n.text("Cross-Mac iCloud sync")
        }
    }

    static func localizedError(for error: LicenseAuthorityError) -> String {
        switch error {
        case .unconfigured:
            L10n.text("License activation is not configured in this build.")
        case .invalidKey:
            L10n.text("That license key is not valid for Portavoz Pro.")
        case .activationLimitReached:
            L10n.text("This license key reached its Mac activation limit. Deactivate another Mac first.")
        case .benefitMismatch:
            L10n.text("This license key belongs to a different product.")
        case .revokedOrExpired:
            L10n.text("This license key is no longer active.")
        case .networkUnavailable:
            L10n.text("Could not connect to Polar. Check your internet connection and try again.")
        case .serverError, .unexpectedResponse:
            L10n.text("Polar did not accept the request right now. Try again in a moment.")
        }
    }
}

extension ProEntitlementModel {
    static func live(
        secrets: any SecretStoring,
        defaults: UserDefaults,
        usesTemporaryStore: Bool,
        arguments: [String] = ProcessInfo.processInfo.arguments
    ) -> ProEntitlementModel {
        let info = Bundle.main.infoDictionary
        let activationStore = LicenseActivationStore(secrets: secrets)
        if usesTemporaryStore, arguments.contains("-seed-overdue-license") {
            try? activationStore.save(overdueLicenseFixture)
        }
        let labelStore = UserDefaultsInstanceLabelStore(defaults: defaults)
        let service = ProEntitlementService(
            authority: PolarValidator(
                configuration: PolarLicenseConfiguration.fromInfoDictionary(info),
                transport: URLSessionLicenseHTTPTransport()),
            activationStore: activationStore,
            // `defaults` is the user's real domain even in a disposable launch.
            tasteStore: usesTemporaryStore
                ? InMemoryProTasteStore() : UserDefaultsProTasteStore(defaults: defaults),
            instanceLabelProvider: { labelStore.currentLabel() })
        return ProEntitlementModel(
            service: service,
            checkoutURL: PolarLicenseConfiguration.resolvedCheckoutURL(from: info))
    }

    private static var overdueLicenseFixture: LicenseActivationRecord {
        let lastValidated = Date().addingTimeInterval(-2 * ProEntitlementPolicy.offlineGracePeriod)
        return LicenseActivationRecord(
            licenseKey: "PORTAVOZ-UI-TEST",
            activationID: "ui-test",
            instanceLabel: AnonymousInstanceLabel.prefix + "0000",
            benefitID: "",
            organizationID: "",
            activatedAt: lastValidated,
            lastValidatedAt: lastValidated)
    }
}
