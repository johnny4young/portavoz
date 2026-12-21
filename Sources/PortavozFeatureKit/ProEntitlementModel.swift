import Foundation
import Observation
import PlatformKit
import PortavozCore

/// Dedicated UserDefaults-backed store for distinct meetings that used a Pro taste feature.
/// Receives an injected `UserDefaults` so tests and disposable launches stay isolated.
public final class UserDefaultsProTasteStore: ProTasteStoring, @unchecked Sendable {
    public static let storageKey = "portavoz.proTasteMeetingIDs"

    private let defaults: UserDefaults
    private let lock = NSLock()

    public init(defaults: UserDefaults) {
        self.defaults = defaults
    }

    public func usedMeetingIDs() -> [MeetingID] {
        lock.withLock {
            loadUnlocked()
        }
    }

    @discardableResult
    public func recordMeetingID(_ meetingID: MeetingID) -> Bool {
        lock.withLock {
            var ids = loadUnlocked()
            guard !ids.contains(meetingID) else { return true }
            ids.append(meetingID)
            defaults.set(ids.map { $0.rawValue.uuidString }, forKey: Self.storageKey)
            return true
        }
    }

    public func clear() {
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
public final class UserDefaultsInstanceLabelStore: @unchecked Sendable {
    public static let storageKey = "portavoz.proLicenseInstanceLabel"

    private let defaults: UserDefaults
    private let lock = NSLock()

    public init(defaults: UserDefaults) {
        self.defaults = defaults
    }

    public func currentLabel() -> String {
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

/// Remembers whether this Mac used Portavoz before Pro, decided once, and whether its notice was shown.
/// A disposable launch keeps both in memory, so it never writes the user's real preferences.
@MainActor
public final class EarlyUserGrantRecord {
    public static let grantedKey = "portavoz.proEarlyUserGranted"
    public static let noticeShownKey = "portavoz.proEarlyUserNoticeShown"
    public static let endedNoticeShownKey = "portavoz.proEarlyUserEndedNoticeShown"
    public static let grantEndHandledKey = "portavoz.proEarlyUserGrantEndHandled"
    public static let seedArgument = "-seed-early-user"
    /// A disposable launch whose licensing clock starts at the cutoff, so the grant has just ended.
    public static let endedSeedArgument = "-seed-early-user-ended"

    private let defaults: UserDefaults?
    private var volatileFlags: Set<String> = []

    public init(defaults: UserDefaults?) {
        self.defaults = defaults
    }

    /// The first decision stands, so deleting meetings or a later build never changes it.
    public func resolve(libraryCreatedAt: () -> Date?) -> Bool {
        guard let defaults else { return false }
        if let decided = defaults.object(forKey: Self.grantedKey) as? Bool { return decided }
        // Without the library's date there is no evidence either way, so the next launch decides.
        guard let created = libraryCreatedAt() else { return false }
        let granted = ProEntitlementPolicy.qualifiesAsEarlyUser(libraryCreatedAt: created)
        defaults.set(granted, forKey: Self.grantedKey)
        return granted
    }

    public func noticeShown(_ notice: EarlyUserNotice) -> Bool { has(Self.key(for: notice)) }

    public func markNoticeShown(_ notice: EarlyUserNotice) { set(Self.key(for: notice)) }

    public func grantEndSettled(for surface: ProLeftOnSurface) -> Bool { has(Self.grantEndFlag(surface)) }

    public func settleGrantEnd(for surface: ProLeftOnSurface) { set(Self.grantEndFlag(surface)) }

    private static func grantEndFlag(_ surface: ProLeftOnSurface) -> String {
        grantEndHandledKey + "." + surface.rawValue
    }

    private static func key(for notice: EarlyUserNotice) -> String {
        switch notice {
        case .included: noticeShownKey
        case .ended: endedNoticeShownKey
        }
    }

    private func has(_ flag: String) -> Bool {
        defaults?.bool(forKey: flag) ?? volatileFlags.contains(flag)
    }

    private func set(_ flag: String) {
        if let defaults {
            defaults.set(true, forKey: flag)
        } else {
            volatileFlags.insert(flag)
        }
    }
}

/// The one entitlement check the models call before they run a Pro feature.
@MainActor
public protocol ProAccessGate: AnyObject {
    /// Spends the meeting's taste slot, or a slot of its own without a meeting; shows the paywall when refused.
    func checkAccess(to feature: ProFeature, meetingID: MeetingID?) -> Bool
    /// Read-only check for a preference turned on outside a meeting; shows the paywall when refused.
    func checkChoice(of feature: ProFeature) -> Bool
    /// Background check of a feature already on, at launch, after a recording or on a plan change.
    /// Never spends taste; the caller turns the feature off when it is refused (D708, D712).
    func allowsFeatureLeftOn(_ feature: ProFeature) -> Bool
    /// Spends the meeting's taste slot without the paywall, for use nobody just asked for: a
    /// preference left on when a recording starts (D712) or a regeneration after Refine.
    func admitsFeatureLeftOn(_ feature: ProFeature, meetingID: MeetingID) -> Bool
    /// True after the early-user grant ends until the surface is settled, so what it kept on is
    /// turned off without spending taste. Ask only once the surface's own state is known (D712).
    func earlyUserGrantEndIsPending(for surface: ProLeftOnSurface) -> Bool
    /// Records that the surface is confirmed off, or turned on again by the user, after the grant ended.
    func settleEarlyUserGrantEnd(for surface: ProLeftOnSurface)
}

/// The features left on in the background that the early-user grant's end turns off.
public enum ProLeftOnSurface: String, Sendable {
    case vaultSync
    case mcpLiveWindow
    case iCloudSync
}

/// The two one-time early-user notices: Pro is included until the cutoff, and it has ended.
public enum EarlyUserNotice: Equatable, Sendable {
    case included
    case ended
}

/// The Early Adopter price ends on a date, so a build installed today must not keep advertising it.
public enum ProPricing {
    public static let regularPrice = "$69"
    public static let earlyAdopterPrice = "$49"
    public static let earlyAdopterEnds = ProEntitlementPolicy.earlyAdopterEnds

    public static func isEarlyAdopter(at date: Date) -> Bool { date < earlyAdopterEnds }
    public static func currentPrice(at date: Date) -> String {
        isEarlyAdopter(at: date) ? earlyAdopterPrice : regularPrice
    }
}

/// Observable presentation owner for Portavoz Pro licensing and the 5-meeting Pro taste.
@MainActor
@Observable
public final class ProEntitlementModel: ProAccessGate {
    public enum PaywallHost: Equatable, Sendable {
        case mainWindow
        case settings
    }

    public struct PaywallRequest: Identifiable, Equatable, Sendable {
        public let id = UUID()
        public let feature: ProFeature?
        public let host: PaywallHost
    }

    private let service: ProEntitlementService
    public let checkoutURL: URL
    private let earlyUserRecord: EarlyUserGrantRecord

    public private(set) var status: ProPlanStatus {
        didSet { presentEarlyUserNoticeIfDue() }
    }
    /// A change any path noticed, such as an access check after the grant ended, runs `onPlanChanged` once.
    @ObservationIgnored private var planChangePending = false
    private let now: @Sendable () -> Date
    /// Until the cutoff a licensed early user keeps Pro access while the license needs attention.
    public private(set) var hasEarlyUserFloor = false
    public private(set) var earlyUserNoticeHostID: UUID?
    public private(set) var earlyUserNotice: EarlyUserNotice?
    /// Once on screen the notice stays until dismissed, and other launch notices wait for it.
    public private(set) var earlyUserNoticeIsOnScreen = false
    @ObservationIgnored private var earlyUserNoticeHosts: [UUID] = []
    public private(set) var isBusy = false
    public private(set) var errorMessage: String?
    public private(set) var infoMessage: String?
    public var paywallRequest: PaywallRequest?
    /// Runs when the Keychain is first read or Pro ends, so features left on are checked against the plan.
    @ObservationIgnored public var onPlanChanged: (@MainActor () async -> Void)?

    public init(
        service: ProEntitlementService,
        checkoutURL: URL = PolarLicenseConfiguration.resolvedCheckoutURL(),
        earlyUserRecord: EarlyUserGrantRecord? = nil,
        now: @escaping @Sendable () -> Date = Date.init
    ) {
        self.service = service
        self.checkoutURL = checkoutURL
        self.earlyUserRecord = earlyUserRecord ?? EarlyUserGrantRecord(defaults: nil)
        self.now = now
        self.status = service.currentStatus()
        self.hasEarlyUserFloor = service.earlyUserGrantIsActive
    }

    /// Pro access: the plan's, or the early-user floor under a license that needs attention.
    public var isPro: Bool { status.isPro || hasEarlyUserFloor }

    public var planSummaryText: String {
        switch status {
        case .unlockedBuild:
            L10n.text("Pro · Built from source")
        case .unread:
            L10n.text("Checking your license…")
        case .pro, .earlyUserGrant:
            L10n.text("Pro")
        case .offlineGraceExpired:
            L10n.text("Pro · Revalidation needed")
        case .renewalRequired:
            L10n.text("Free · Renew to use Pro in this version")
        case .free(let used, let limit):
            Self.freeTasteSummaryText(remaining: max(0, limit - used), limit: limit)
        }
    }

    private static func freeTasteSummaryText(remaining: Int, limit: Int) -> String {
        remaining == 1
            ? L10n.format("Free · 1 of %d Pro taste meetings left", limit)
            : L10n.format("Free · %d of %d Pro taste meetings left", remaining, limit)
    }

    /// Keeps the license checked while the app stays open; the service decides when a check is due.
    public func keepValidated(
        every interval: Duration = .seconds(6 * 60 * 60),
        retryingUnreadAfter retry: Duration = .seconds(30)
    ) async {
        while !Task.isCancelled {
            await revalidate()
            // A locked login keychain at launch is read again soon, not hours later.
            var wait = status == .unread ? retry : interval
            // The early-user grant and its floor end at a fixed instant; wake then, not up to 6 hours later.
            if case .earlyUserGrant = status { wait = min(wait, untilGrantEnds()) }
            if hasEarlyUserFloor { wait = min(wait, untilGrantEnds()) }
            try? await Task.sleep(for: wait)
        }
    }

    private func untilGrantEnds() -> Duration {
        let remaining = ProEntitlementPolicy.earlyAdopterEnds.timeIntervalSince(now())
        return .milliseconds(Int64(max(0, remaining) * 1000) + 1)
    }

    /// Reads the plan; a change from what features were allowed under, by any path, is checked once.
    private func refreshStatus() {
        let before = status
        let wasPro = isPro
        status = service.currentStatus()
        hasEarlyUserFloor = service.earlyUserGrantIsActive
        if Self.planChanged(from: before, to: status) || (wasPro && !isPro) { planChangePending = true }
    }

    /// The early-user line Settings and the one-time notice share; nil without the grant.
    public var earlyUserGrantText: String? {
        guard case .earlyUserGrant(let until) = status else { return nil }
        return L10n.format(
            "Pro is included free for early users until %@.",
            Self.lastDayText(before: until, locale: AppLanguage.current.locale))
    }

    /// The grant ends at noon UTC on March 16, the end of March 15 everywhere, so the last day reads March 15.
    public static func lastDayText(before end: Date, locale: Locale) -> String {
        var style = Date.FormatStyle(date: .long, time: .omitted, locale: locale)
        style.timeZone = TimeZone(secondsFromGMT: 0) ?? .gmt
        return end.addingTimeInterval(-24 * 60 * 60).formatted(style)
    }

    /// A main window that can show the early-user notice; one that closes hands it to the next.
    public func registerEarlyUserNoticeHost(_ hostID: UUID) {
        guard !earlyUserNoticeHosts.contains(hostID) else { return }
        earlyUserNoticeHosts.append(hostID)
        presentEarlyUserNoticeIfDue()
    }

    public func unregisterEarlyUserNoticeHost(_ hostID: UUID) {
        earlyUserNoticeHosts.removeAll { $0 == hostID }
        guard earlyUserNoticeHostID == hostID else { return }
        earlyUserNoticeHostID = nil
        earlyUserNoticeIsOnScreen = false
        presentEarlyUserNoticeIfDue()
    }

    /// Before it appears the notice waits while `deferred` holds (onboarding or another launch notice);
    /// once on screen a notice claimed later cannot take it down.
    public func showsEarlyUserNotice(in hostID: UUID, deferred: Bool) -> Bool {
        earlyUserNoticeHostID == hostID && (earlyUserNoticeIsOnScreen || !deferred)
    }

    public func earlyUserNoticeDidAppear() { earlyUserNoticeIsOnScreen = true }

    /// Recorded only when dismissed, so a quit while it is up shows it again.
    public func dismissEarlyUserNotice() {
        if let earlyUserNotice { earlyUserRecord.markNoticeShown(earlyUserNotice) }
        earlyUserNoticeHostID = nil
        earlyUserNotice = nil
        earlyUserNoticeIsOnScreen = false
        presentEarlyUserNoticeIfDue()
    }

    private func presentEarlyUserNoticeIfDue() {
        guard earlyUserNoticeHostID == nil, let due = dueEarlyUserNotice,
              !earlyUserRecord.noticeShown(due), let host = earlyUserNoticeHosts.first else { return }
        earlyUserNotice = due
        earlyUserNoticeHostID = host
    }

    private var dueEarlyUserNotice: EarlyUserNotice? {
        if case .earlyUserGrant = status { return .included }
        guard status != .unread, !status.isPro, service.earlyUserGrantEnded else { return nil }
        return .ended
    }

    /// The notice's first line, for the notice currently claimed.
    public var earlyUserNoticeTitle: String {
        switch earlyUserNotice {
        case .ended:
            L10n.format(
                "Early-user Pro ended on %@.",
                Self.lastDayText(before: ProEntitlementPolicy.earlyAdopterEnds, locale: AppLanguage.current.locale))
        case .included, nil:
            earlyUserGrantText ?? ""
        }
    }

    public var earlyUserNoticeDetail: String {
        switch earlyUserNotice {
        case .ended:
            L10n.text(
                "Vault sync, iCloud sync and the MCP live window are off. Turning one back on uses your Pro taste.")
        case .included, nil:
            L10n.text("After that, Pro needs a license.")
        }
    }

    /// Last day a new version is covered; versions released by then keep Pro after it.
    public var updatesCoveredUntil: Date? {
        guard let record = status.activationRecord, record.hasKnownExpiry else { return nil }
        return record.expiresAt
    }

    /// Polar may not activate an expired key again, so Settings warns before freeing its seat.
    public var updatesHaveEnded: Bool {
        guard let expiresAt = status.activationRecord?.expiresAt else { return false }
        return expiresAt <= Date()
    }

    /// Someone who already holds a key is offered Verify or Renew, never a second purchase.
    public var holdsLicense: Bool {
        status == .unread || status.activationRecord != nil
    }

    public var needsRenewal: Bool {
        if case .renewalRequired = status { return true }
        return false
    }

    public func checkAccess(to feature: ProFeature, meetingID: MeetingID?) -> Bool {
        requestAccess(to: feature, meetingID: meetingID)
    }

    public func checkChoice(of feature: ProFeature) -> Bool {
        checkChoice(of: feature, host: .mainWindow)
    }

    public func allowsFeatureLeftOn(_ feature: ProFeature) -> Bool {
        let decision = service.accessDecision(for: feature)
        refreshStatus()
        runPendingPlanChangeLater()
        return decision.isAllowed
    }

    public func admitsFeatureLeftOn(_ feature: ProFeature, meetingID: MeetingID) -> Bool {
        let decision = service.consumeAccessIfNeeded(for: feature, meetingID: meetingID)
        refreshStatus()
        runPendingPlanChangeLater()
        return decision.isAllowed
    }

    public func earlyUserGrantEndIsPending(for surface: ProLeftOnSurface) -> Bool {
        refreshStatus()
        // The other surfaces are checked too, whichever one noticed the end first.
        runPendingPlanChangeLater()
        guard status != .unread, service.earlyUserGrantEnded else { return false }
        if isPro {
            // A licensed early user keeps what Pro covers.
            earlyUserRecord.settleGrantEnd(for: surface)
            return false
        }
        return !earlyUserRecord.grantEndSettled(for: surface)
    }

    public func settleEarlyUserGrantEnd(for surface: ProLeftOnSurface) {
        guard service.earlyUserGrantEnded else { return }
        earlyUserRecord.settleGrantEnd(for: surface)
    }

    public func checkChoice(of feature: ProFeature, host: PaywallHost) -> Bool {
        let decision = service.accessDecision(for: feature)
        refreshStatus()
        runPendingPlanChangeLater()
        guard decision.isAllowed else {
            openPaywall(for: feature, host: host)
            return false
        }
        return true
    }

    /// Checks access for a Pro feature, consuming a meeting taste slot when Free.
    /// Presents the paywall when taste is exhausted without locking recording or local data.
    @discardableResult
    public func requestAccess(
        to feature: ProFeature,
        meetingID: MeetingID? = nil,
        host: PaywallHost = .mainWindow
    ) -> Bool {
        let decision = service.consumeAccessIfNeeded(for: feature, meetingID: meetingID)
        refreshStatus()
        runPendingPlanChangeLater()
        switch decision {
        case .allowedPro, .allowedTaste:
            return true
        case .requiresUpgrade(let blocked):
            openPaywall(for: blocked, host: host)
            return false
        }
    }

    public func openPaywall(for feature: ProFeature? = nil, host: PaywallHost = .mainWindow) {
        errorMessage = nil
        paywallRequest = PaywallRequest(feature: feature, host: host)
    }

    public func dismissPaywall() {
        paywallRequest = nil
    }

    public func clearMessages() {
        errorMessage = nil
        infoMessage = nil
    }

    @discardableResult
    public func activate(licenseKey: String) async -> Bool {
        guard !isBusy else { return false }
        isBusy = true
        errorMessage = nil
        infoMessage = nil
        defer { isBusy = false }

        do {
            _ = try await service.activate(licenseKey: licenseKey)
            refreshStatus()
            guard isPro else {
                errorMessage = needsRenewal
                    ? L10n.text("Your updates have ended and this version came out later. Renew to use Pro here.")
                    : Self.localizedError(for: .revokedOrExpired)
                return false
            }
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

    public func revalidate(force: Bool = false) async {
        guard !isBusy else { return }
        await performRevalidation(force: force)
        await runPendingPlanChange()
    }

    private func runPendingPlanChange() async {
        guard planChangePending else { return }
        planChangePending = false
        await onPlanChanged?()
    }

    /// A synchronous check cannot await the features it may turn off, so it hands them to a task.
    private func runPendingPlanChangeLater() {
        guard planChangePending else { return }
        Task { await runPendingPlanChange() }
    }

    private static func planChanged(from before: ProPlanStatus, to after: ProPlanStatus) -> Bool {
        (before == .unread && after != .unread) || (before.isPro && !after.isPro)
    }

    private func performRevalidation(force: Bool) async {
        isBusy = true
        defer {
            isBusy = false
            refreshStatus()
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
        case .valid where force, .expired where force:
            infoMessage = L10n.text("License verified.")
        case .transientFailure where force:
            errorMessage = Self.localizedError(for: .networkUnavailable)
        case .revoked:
            errorMessage = Self.localizedError(for: .revokedOrExpired)
        case .valid, .expired, .transientFailure, nil:
            break
        }
    }

    @discardableResult
    public func deactivateCurrentDevice() async -> Bool {
        guard !isBusy else { return false }
        isBusy = true
        errorMessage = nil
        infoMessage = nil
        defer {
            isBusy = false
            refreshStatus()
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
            refreshStatus()
            planChangePending = false
            await onPlanChanged?()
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

    public static func featureTitle(_ feature: ProFeature) -> String {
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
            L10n.text("MCP live window & vault sync")
        case .crossMacSync:
            L10n.text("Cross-Mac iCloud sync")
        }
    }

    public static func localizedError(for error: LicenseAuthorityError) -> String {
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
        case .keyExpired:
            L10n.text("This key's year of updates has ended, and Polar no longer activates it. Renew to activate it.")
        case .activationOutcomeUnknown:
            // swiftlint:disable:next line_length
            L10n.text("Polar may have used one of your Mac activations before the connection dropped. If the next try says the limit is reached, free that activation in your Polar customer portal.")
        case .networkUnavailable:
            L10n.text("Could not connect to Polar. Check your internet connection and try again.")
        case .serverError, .unexpectedResponse:
            L10n.text("Polar did not accept the request right now. Try again in a moment.")
        }
    }
}

extension ProEntitlementModel {
    public static func live(
        secrets: any SecretStoring,
        defaults: UserDefaults,
        usesTemporaryStore: Bool,
        arguments: [String] = ProcessInfo.processInfo.arguments,
        info: [String: Any]? = Bundle.main.infoDictionary,
        libraryCreatedAt: () -> Date? = { nil },
        now: @escaping @Sendable () -> Date = Date.init
    ) -> ProEntitlementModel {
        let activationStore = LicenseActivationStore(secrets: secrets)
        if usesTemporaryStore, arguments.contains("-seed-overdue-license") {
            try? activationStore.save(overdueLicenseFixture)
        }
        if usesTemporaryStore, arguments.contains("-seed-renewal-license") {
            try? activationStore.save(renewalLicenseFixture)
        }
        let labelStore = UserDefaultsInstanceLabelStore(defaults: defaults)
        let configuration = PolarLicenseConfiguration.fromInfoDictionary(info)
        // A disposable launch can stand in for a licensed build to exercise the paywall.
        let requiresLicense = configuration != nil
            || (usesTemporaryStore && arguments.contains("-require-pro-license"))
        let releaseDate = buildReleaseDate(from: info)
        let earlyUserRecord = EarlyUserGrantRecord(defaults: usesTemporaryStore ? nil : defaults)
        let endedSeed = usesTemporaryStore && arguments.contains(EarlyUserGrantRecord.endedSeedArgument)
        let clock: @Sendable () -> Date
        if endedSeed {
            clock = { max(now(), ProEntitlementPolicy.earlyAdopterEnds) }
        } else {
            clock = now
        }
        // Only a licensed build decides, so a source build never records an answer for a later release.
        // iOS never evaluates D712's pre-licensing macOS early-user grant (D733).
        #if os(iOS)
        let isEarlyUser = false
        let persistentTasteStore: any ProTasteStoring = KeychainProTasteStore(secrets: secrets)
        #else
        let isEarlyUser: Bool = if !requiresLicense {
            false
        } else if usesTemporaryStore {
            endedSeed || arguments.contains(EarlyUserGrantRecord.seedArgument)
        } else {
            earlyUserRecord.resolve(libraryCreatedAt: libraryCreatedAt)
        }
        let persistentTasteStore: any ProTasteStoring = UserDefaultsProTasteStore(defaults: defaults)
        #endif
        let service = ProEntitlementService(
            authority: PolarValidator(
                configuration: configuration,
                transport: URLSessionLicenseHTTPTransport()),
            activationStore: activationStore,
            // `defaults` is the user's real domain even in a disposable launch.
            tasteStore: usesTemporaryStore
                ? disposableTasteStore(arguments: arguments) : persistentTasteStore,
            instanceLabelProvider: { labelStore.currentLabel() },
            now: clock,
            requiresLicense: requiresLicense,
            buildReleaseDate: releaseDate,
            isEarlyUser: isEarlyUser)
        return ProEntitlementModel(
            service: service,
            checkoutURL: PolarLicenseConfiguration.resolvedCheckoutURL(from: info),
            earlyUserRecord: earlyUserRecord,
            now: clock)
    }

    public static let buildReleaseDateKey = "PortavozBuildReleaseDate"

    public static func buildReleaseDate(from info: [String: Any]?) -> Date? {
        guard let raw = info?[buildReleaseDateKey] as? String else { return nil }
        return ISO8601DateFormatter().date(from: raw)
    }

    /// A key whose updates ended in 2001, so every build of this app is newer.
    /// A disposable launch can start with the taste already used, to exercise what Free refuses.
    private static func disposableTasteStore(arguments: [String]) -> InMemoryProTasteStore {
        let store = InMemoryProTasteStore()
        if arguments.contains("-seed-pro-taste-used") {
            for _ in 0..<ProEntitlementPolicy.tasteMeetingLimit {
                store.recordMeetingID(MeetingID())
            }
        }
        return store
    }

    private static var renewalLicenseFixture: LicenseActivationRecord {
        let ended = Date(timeIntervalSince1970: 978_307_200)
        return LicenseActivationRecord(
            licenseKey: "PORTAVOZ-UI-RENEW",
            activationID: "ui-test-renew",
            instanceLabel: AnonymousInstanceLabel.prefix + "0001",
            benefitID: "",
            organizationID: "",
            activatedAt: ended.addingTimeInterval(-365 * 24 * 60 * 60),
            lastValidatedAt: Date(),
            expiresAt: ended)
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
