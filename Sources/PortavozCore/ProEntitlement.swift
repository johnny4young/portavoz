import Foundation

/// Capabilities gated behind Portavoz Pro (or the 5-meeting Pro taste).
/// Recording, transcription, speaker separation, playback, exact search,
/// basic local/BYOK summaries, and full export are free forever and never appear here.
public enum ProFeature: String, CaseIterable, Codable, Hashable, Sendable {
    case liveApuntador
    case liveTranslation
    case crossMeetingAsk
    case automaticRecipes
    case developerIntegrations
    case crossMacSync
}

/// Constants governing the 5-meeting Pro taste and offline license validation grace.
public enum ProEntitlementPolicy {
    public static let tasteMeetingLimit = 5
    public static let offlineGracePeriod: TimeInterval = 30 * 24 * 60 * 60
    public static let revalidationInterval: TimeInterval = 7 * 24 * 60 * 60
    /// A clock set back further than this ends the offline grace instead of extending it.
    public static let clockRollbackTolerance: TimeInterval = 24 * 60 * 60
    /// End of March 15, 2027 everywhere on Earth: the Early Adopter price and the early-user grant end here.
    public static let earlyAdopterEnds = Date(timeIntervalSince1970: 1_805_198_400)

    /// The first licensed release went out on December 15, 2026; a library older than this predates Pro.
    public static let proFirstReleased = Date(timeIntervalSince1970: 1_797_292_800)

    /// Someone whose library predates the first licensed release used Portavoz before Pro existed (D712).
    public static func qualifiesAsEarlyUser(libraryCreatedAt: Date?) -> Bool {
        guard let libraryCreatedAt else { return false }
        return libraryCreatedAt < proFirstReleased
    }

    /// Use outside a meeting spends one taste slot per calendar day, keyed by that day.
    public static func dailyTasteKey(for date: Date, calendar: Calendar = .current) -> MeetingID {
        let day = calendar.dateComponents([.year, .month, .day], from: date)
        let digits = String(format: "%04d%02d%02d0000", day.year ?? 0, day.month ?? 0, day.day ?? 0)
        return MeetingID(rawValue: UUID(uuidString: "50524F00-7441-4573-8000-\(digits)") ?? UUID())
    }
}

/// Result of reading persisted Pro taste usage. Distinguishes an empty store
/// (`.loaded([])`) from an unreadable store (`.unavailable`, e.g., locked Keychain).
public enum ProTasteReadResult: Equatable, Sendable {
    case loaded([MeetingID])
    case unavailable
}

/// Persistent store of distinct meetings that have used a Pro feature during the taste window.
public protocol ProTasteStoring: Sendable {
    func readUsedMeetingIDs() -> ProTasteReadResult
    func usedMeetingIDs() -> [MeetingID]
    @discardableResult
    func recordMeetingID(_ meetingID: MeetingID) -> Bool
    func clear()
}

public extension ProTasteStoring {
    func readUsedMeetingIDs() -> ProTasteReadResult {
        .loaded(usedMeetingIDs())
    }
}

/// Process-local taste store for tests and headless compositions.
public final class InMemoryProTasteStore: ProTasteStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var meetingIDs: [MeetingID]

    public init(initialMeetingIDs: [MeetingID] = []) {
        var deduplicated: [MeetingID] = []
        for id in initialMeetingIDs where !deduplicated.contains(id) {
            deduplicated.append(id)
        }
        self.meetingIDs = deduplicated
    }

    public func usedMeetingIDs() -> [MeetingID] {
        lock.withLock { meetingIDs }
    }

    @discardableResult
    public func recordMeetingID(_ meetingID: MeetingID) -> Bool {
        lock.withLock {
            guard !meetingIDs.contains(meetingID) else { return true }
            meetingIDs.append(meetingID)
            return true
        }
    }

    public func clear() {
        lock.withLock { meetingIDs.removeAll() }
    }
}

/// Snapshot of the user's current plan and taste allowance.
public enum ProPlanStatus: Equatable, Sendable {
    /// A build without license pins, such as one built from source (D9).
    case unlockedBuild
    /// The Keychain has not been read yet, or could not be: access is allowed without spending taste.
    case unread
    case pro(LicenseActivationRecord, needsRevalidation: Bool)
    /// Someone who used Portavoz before Pro has every Pro feature, with no license, until `until` (D712).
    case earlyUserGrant(until: Date)
    case offlineGraceExpired(LicenseActivationRecord)
    /// This build was released after the key's year of updates ended: Free until the key is renewed.
    case renewalRequired(LicenseActivationRecord, tasteUsed: Int, tasteLimit: Int)
    case free(tasteUsed: Int, tasteLimit: Int)

    public var isPro: Bool {
        switch self {
        case .pro, .unlockedBuild, .earlyUserGrant: true
        case .unread, .offlineGraceExpired, .renewalRequired, .free: false
        }
    }

    public var activationRecord: LicenseActivationRecord? {
        switch self {
        case .pro(let record, _), .offlineGraceExpired(let record), .renewalRequired(let record, _, _):
            record
        case .free, .unlockedBuild, .unread, .earlyUserGrant:
            nil
        }
    }
}

/// Outcome of checking or consuming access to a Pro feature.
public enum ProAccessDecision: Equatable, Sendable {
    case allowedPro
    case allowedTaste(remaining: Int)
    case requiresUpgrade(ProFeature)

    public var isAllowed: Bool {
        switch self {
        case .allowedPro, .allowedTaste: true
        case .requiresUpgrade: false
        }
    }
}

/// Coordinates license activation, periodic revalidation, offline grace, and 5-meeting Pro taste.
/// Access checks run on the main actor, so they read a snapshot; only async methods touch the Keychain.
public final class ProEntitlementService: @unchecked Sendable {
    private let authority: any LicenseAuthority
    private let activationStore: LicenseActivationStore
    private let tasteStore: any ProTasteStoring
    private let instanceLabelProvider: @Sendable () -> String
    private let now: @Sendable () -> Date
    private let tasteLimit: Int
    private let lock = NSLock()
    private let snapshotLock = NSLock()
    private var snapshot: LicenseActivationRecord?
    private var hasReadStore = false
    private let requiresLicense: Bool
    private let buildReleaseDate: Date?
    private let isEarlyUser: Bool

    /// `requiresLicense` is false for a build without license pins: every Pro feature is on (D9).
    /// `buildReleaseDate` decides whether an expired key still covers this build; unknown counts as now.
    /// `isEarlyUser` grants Pro without a license until `ProEntitlementPolicy.earlyAdopterEnds` (D712).
    public init(
        authority: any LicenseAuthority,
        activationStore: LicenseActivationStore,
        tasteStore: any ProTasteStoring,
        instanceLabelProvider: @escaping @Sendable () -> String = AnonymousInstanceLabel.generate,
        now: @escaping @Sendable () -> Date = Date.init,
        tasteLimit: Int = ProEntitlementPolicy.tasteMeetingLimit,
        requiresLicense: Bool = true,
        buildReleaseDate: Date? = nil,
        isEarlyUser: Bool = false
    ) {
        self.requiresLicense = requiresLicense
        self.isEarlyUser = isEarlyUser
        self.buildReleaseDate = buildReleaseDate
        self.authority = authority
        self.activationStore = activationStore
        self.tasteStore = tasteStore
        self.instanceLabelProvider = instanceLabelProvider
        self.now = now
        self.tasteLimit = max(0, tasteLimit)
    }

    /// Reads the stored license. A Keychain failure throws instead of reading as "no license".
    /// A failed first read leaves the plan `.unread`, so a paying user never reads as Free.
    public func reload() async throws {
        let record = try activationStore.load()
        _ = tasteStore.readUsedMeetingIDs()
        publish(record)
    }

    public func currentStatus() -> ProPlanStatus {
        guard requiresLicense else { return .unlockedBuild }
        guard snapshotLock.withLock({ hasReadStore }) else { return .unread }
        let timestamp = now()
        if let record = snapshotLock.withLock({ snapshot }), record.revokedAt == nil {
            if let expiresAt = record.expiresAt, (buildReleaseDate ?? timestamp) > expiresAt {
                let used = reportedTasteUsedCount()
                return .renewalRequired(record, tasteUsed: used, tasteLimit: tasteLimit)
            }
            let elapsed = timestamp.timeIntervalSince(record.lastValidatedAt)
            if elapsed > ProEntitlementPolicy.offlineGracePeriod
                || elapsed < -ProEntitlementPolicy.clockRollbackTolerance {
                return .offlineGraceExpired(record)
            }
            // A negative interval means the clock moved back, which would postpone the check indefinitely.
            let needsRevalidation = elapsed < 0 || elapsed >= ProEntitlementPolicy.revalidationInterval
            return .pro(record, needsRevalidation: needsRevalidation)
        }
        if isEarlyUser, timestamp < ProEntitlementPolicy.earlyAdopterEnds {
            return .earlyUserGrant(until: ProEntitlementPolicy.earlyAdopterEnds)
        }
        return freeStatus()
    }

    /// Until the cutoff an early user keeps Pro access even while a license needs attention (D712).
    public var earlyUserGrantIsActive: Bool { isEarlyUser && now() < ProEntitlementPolicy.earlyAdopterEnds }

    /// The grant has run out; features it kept on are turned off once (D712).
    public var earlyUserGrantEnded: Bool { isEarlyUser && now() >= ProEntitlementPolicy.earlyAdopterEnds }

    /// Read-only check: whether the feature would be allowed now, without spending a taste slot.
    public func accessDecision(for feature: ProFeature, meetingID: MeetingID? = nil) -> ProAccessDecision {
        if let pending = decisionBeforeFirstRead(for: feature) { return pending }
        switch currentStatus() {
        case .pro, .unlockedBuild, .earlyUserGrant:
            return .allowedPro
        case .unread:
            return .allowedTaste(remaining: tasteLimit)
        case .offlineGraceExpired where earlyUserGrantIsActive, .renewalRequired where earlyUserGrantIsActive:
            return .allowedPro
        case .offlineGraceExpired:
            return .requiresUpgrade(feature)
        case .free, .renewalRequired:
            switch tasteStore.readUsedMeetingIDs() {
            case .unavailable:
                return .requiresUpgrade(feature)
            case .loaded(let used):
                if used.contains(tasteKey(for: meetingID)) {
                    return .allowedTaste(remaining: max(0, tasteLimit - used.count))
                }
                return used.count < tasteLimit
                    ? .allowedTaste(remaining: tasteLimit - used.count)
                    : .requiresUpgrade(feature)
            }
        }
    }

    /// Evaluates access and, for Free users, spends one taste slot: the meeting, or the calendar day
    /// when there is no meeting. Pro users never spend one; repeating a meeting or a day is free.
    @discardableResult
    public func consumeAccessIfNeeded(
        for feature: ProFeature,
        meetingID: MeetingID? = nil
    ) -> ProAccessDecision {
        if let pending = decisionBeforeFirstRead(for: feature) { return pending }
        return lock.withLock {
            switch currentStatus() {
            case .pro, .unlockedBuild, .earlyUserGrant:
                return .allowedPro
            case .unread:
                return .allowedTaste(remaining: tasteLimit)
            case .offlineGraceExpired where earlyUserGrantIsActive, .renewalRequired where earlyUserGrantIsActive:
                return .allowedPro
            case .offlineGraceExpired:
                return .requiresUpgrade(feature)
            case .free, .renewalRequired:
                switch tasteStore.readUsedMeetingIDs() {
                case .unavailable:
                    return .requiresUpgrade(feature)
                case .loaded(let used):
                    let key = tasteKey(for: meetingID)
                    if used.contains(key) {
                        return .allowedTaste(remaining: max(0, tasteLimit - used.count))
                    }
                    guard used.count < tasteLimit else {
                        return .requiresUpgrade(feature)
                    }
                    guard tasteStore.recordMeetingID(key) else {
                        return .requiresUpgrade(feature)
                    }
                    return .allowedTaste(remaining: max(0, tasteLimit - used.count - 1))
                }
            }
        }
    }

    public func activate(licenseKey: String) async throws -> LicenseActivationRecord {
        // Without the previous record its seat could never be released, so a failed read stops here.
        let previous = try activationStore.load()
        let key = licenseKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if let previous, let reused = await reclaim(previous, with: key) {
            try activationStore.save(reused)
            publish(reused)
            return reused
        }
        let record = try await authority.activate(key: key, instanceLabel: instanceLabelProvider())
        do {
            try activationStore.save(record)
        } catch {
            // An unsaved activation would hold a seat this Mac can never release.
            _ = await authority.deactivate(record: record)
            throw error
        }
        publish(record)
        if let previous, previous.activationID != record.activationID {
            _ = await authority.deactivate(record: previous)
        }
        return record
    }

    /// Returns `nil` when there is no license to check or it is not due yet.
    @discardableResult
    public func revalidateIfNeeded(force: Bool = false) async throws -> LicenseValidationOutcome? {
        try await reload()
        let record: LicenseActivationRecord
        switch currentStatus() {
        case .pro(let existing, let needsRevalidation):
            guard force || needsRevalidation else { return nil }
            record = existing
        case .offlineGraceExpired(let existing):
            record = existing
        case .renewalRequired(let existing, _, _):
            let elapsed = now().timeIntervalSince(existing.lastValidatedAt)
            guard force || elapsed < 0 || elapsed >= ProEntitlementPolicy.revalidationInterval else { return nil }
            record = existing
        case .free, .unlockedBuild, .unread, .earlyUserGrant:
            return nil
        }

        let outcome = await authority.validate(record: record)
        switch outcome {
        case .valid(let updated), .expired(let updated):
            // An expired key keeps Pro on builds released before it expired, so it is never cleared.
            try save(updated)
        case .revoked:
            // Release what Polar still lets this key release, and keep the activation for a rotated key.
            _ = await authority.deactivate(record: record)
            try save(record.revoked(at: now()))
        case .transientFailure:
            // Preserve the local record and its offline grace window on transient errors.
            break
        }
        return outcome
    }

    public func deactivateCurrentDevice() async throws -> LicenseDeactivationOutcome {
        guard let record = try activationStore.load() else {
            return .alreadyInactive
        }
        let outcome = await authority.deactivate(record: record)
        switch outcome {
        case .deactivated, .alreadyInactive:
            publish(nil)
            try activationStore.clear()
        case .transientFailure:
            break
        }
        return outcome
    }

    /// A rotated or renewed key keeps the old activation, so it can reuse this Mac's seat.
    private func reclaim(_ previous: LicenseActivationRecord, with key: String) async -> LicenseActivationRecord? {
        // Only the same key keeps its known expiry; another key's expiry comes from Polar or not at all.
        let knownExpiry = key == previous.licenseKey ? previous.expiresAt : nil
        let candidate = previous.replacing(key: key, validatedAt: previous.lastValidatedAt, expiresAt: knownExpiry)
        switch await authority.validate(record: candidate) {
        case .valid(let validated):
            return validated
        case .expired(let validated):
            return validated.hasKnownExpiry ? validated : nil
        case .revoked, .transientFailure:
            return nil
        }
    }

    /// Publishes even when the Keychain write fails, so this session reflects what Polar answered.
    private func save(_ record: LicenseActivationRecord) throws {
        defer { publish(record) }
        try activationStore.save(record)
    }

    private func publish(_ record: LicenseActivationRecord?) {
        snapshotLock.withLock {
            snapshot = record
            hasReadStore = true
        }
    }

    /// Allows the feature without spending the taste until the first read says whether this device has a license.
    /// When the taste store itself is unreadable (locked iOS Keychain before first unlock, D733), fails closed.
    private func decisionBeforeFirstRead(for feature: ProFeature) -> ProAccessDecision? {
        guard requiresLicense, !snapshotLock.withLock({ hasReadStore }) else { return nil }
        switch tasteStore.readUsedMeetingIDs() {
        case .loaded(let used):
            return .allowedTaste(remaining: max(0, tasteLimit - used.count))
        case .unavailable:
            return .requiresUpgrade(feature)
        }
    }

    private func reportedTasteUsedCount() -> Int {
        switch tasteStore.readUsedMeetingIDs() {
        case .loaded(let used): used.count
        case .unavailable: tasteLimit
        }
    }

    private func tasteKey(for meetingID: MeetingID?) -> MeetingID {
        meetingID ?? ProEntitlementPolicy.dailyTasteKey(for: now())
    }

    private func freeStatus() -> ProPlanStatus {
        .free(tasteUsed: reportedTasteUsedCount(), tasteLimit: tasteLimit)
    }
}
