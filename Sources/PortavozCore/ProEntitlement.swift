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
}

/// Persistent store of distinct meetings that have used a Pro feature during the taste window.
public protocol ProTasteStoring: Sendable {
    func usedMeetingIDs() -> [MeetingID]
    func recordMeetingID(_ meetingID: MeetingID)
    func clear()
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

    public func recordMeetingID(_ meetingID: MeetingID) {
        lock.withLock {
            guard !meetingIDs.contains(meetingID) else { return }
            meetingIDs.append(meetingID)
        }
    }

    public func clear() {
        lock.withLock { meetingIDs.removeAll() }
    }
}

/// Snapshot of the user's current plan and taste allowance.
public enum ProPlanStatus: Equatable, Sendable {
    case pro(LicenseActivationRecord, needsRevalidation: Bool)
    case offlineGraceExpired(LicenseActivationRecord)
    case free(tasteUsed: Int, tasteLimit: Int)

    public var isPro: Bool {
        if case .pro = self { return true }
        return false
    }

    public var activationRecord: LicenseActivationRecord? {
        switch self {
        case .pro(let record, _), .offlineGraceExpired(let record):
            record
        case .free:
            nil
        }
    }

    public var tasteUsed: Int {
        switch self {
        case .free(let used, _): used
        case .pro, .offlineGraceExpired: 0
        }
    }

    public var tasteLimit: Int {
        switch self {
        case .free(_, let limit): limit
        case .pro, .offlineGraceExpired: ProEntitlementPolicy.tasteMeetingLimit
        }
    }

    public var tasteRemaining: Int {
        switch self {
        case .free(let used, let limit): max(0, limit - used)
        case .pro, .offlineGraceExpired: 0
        }
    }

    public var isTasteExhausted: Bool {
        switch self {
        case .free(let used, let limit): used >= limit
        case .pro: false
        case .offlineGraceExpired: true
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
public final class ProEntitlementService: Sendable {
    private let authority: any LicenseAuthority
    private let activationStore: LicenseActivationStore
    private let tasteStore: any ProTasteStoring
    private let instanceLabelProvider: @Sendable () -> String
    private let now: @Sendable () -> Date
    private let tasteLimit: Int
    private let lock = NSLock()

    public init(
        authority: any LicenseAuthority,
        activationStore: LicenseActivationStore,
        tasteStore: any ProTasteStoring,
        instanceLabelProvider: @escaping @Sendable () -> String = AnonymousInstanceLabel.generate,
        now: @escaping @Sendable () -> Date = Date.init,
        tasteLimit: Int = ProEntitlementPolicy.tasteMeetingLimit
    ) {
        self.authority = authority
        self.activationStore = activationStore
        self.tasteStore = tasteStore
        self.instanceLabelProvider = instanceLabelProvider
        self.now = now
        self.tasteLimit = max(0, tasteLimit)
    }

    public func currentStatus() -> ProPlanStatus {
        let timestamp = now()
        if let record = try? activationStore.load() {
            if let expiresAt = record.expiresAt, expiresAt <= timestamp {
                return freeStatus()
            }
            let elapsed = timestamp.timeIntervalSince(record.lastValidatedAt)
            if elapsed > ProEntitlementPolicy.offlineGracePeriod {
                return .offlineGraceExpired(record)
            }
            let needsRevalidation = elapsed >= ProEntitlementPolicy.revalidationInterval
            return .pro(record, needsRevalidation: needsRevalidation)
        }
        return freeStatus()
    }

    /// Read-only access check without mutating the 5-meeting taste ledger.
    public func accessDecision(
        for feature: ProFeature,
        meetingID: MeetingID? = nil
    ) -> ProAccessDecision {
        switch currentStatus() {
        case .pro:
            return .allowedPro
        case .offlineGraceExpired:
            return .requiresUpgrade(feature)
        case .free:
            let used = tasteStore.usedMeetingIDs()
            if let meetingID, used.contains(meetingID) {
                return .allowedTaste(remaining: max(0, tasteLimit - used.count))
            }
            if used.count < tasteLimit {
                return .allowedTaste(remaining: max(0, tasteLimit - used.count))
            }
            return .requiresUpgrade(feature)
        }
    }

    /// Evaluates access and, for Free users, records a distinct `meetingID` toward the 5-meeting taste.
    /// Pro users bypass taste tracking completely; repeated calls for the same meeting are idempotent.
    @discardableResult
    public func consumeAccessIfNeeded(
        for feature: ProFeature,
        meetingID: MeetingID? = nil
    ) -> ProAccessDecision {
        lock.withLock {
            switch currentStatus() {
            case .pro:
                return .allowedPro
            case .offlineGraceExpired:
                return .requiresUpgrade(feature)
            case .free:
                let used = tasteStore.usedMeetingIDs()
                if let meetingID {
                    if used.contains(meetingID) {
                        return .allowedTaste(remaining: max(0, tasteLimit - used.count))
                    }
                    guard used.count < tasteLimit else {
                        return .requiresUpgrade(feature)
                    }
                    tasteStore.recordMeetingID(meetingID)
                    let updatedCount = tasteStore.usedMeetingIDs().count
                    return .allowedTaste(remaining: max(0, tasteLimit - updatedCount))
                }
                guard used.count < tasteLimit else {
                    return .requiresUpgrade(feature)
                }
                return .allowedTaste(remaining: max(0, tasteLimit - used.count))
            }
        }
    }

    public func activate(licenseKey: String) async throws -> LicenseActivationRecord {
        let previous = try? activationStore.load()
        let label = instanceLabelProvider()
        let record = try await authority.activate(key: licenseKey, instanceLabel: label)
        do {
            try activationStore.save(record)
        } catch {
            // An unsaved activation would hold a seat this Mac can never release.
            _ = await authority.deactivate(record: record)
            throw error
        }
        if let previous, previous.activationID != record.activationID {
            _ = await authority.deactivate(record: previous)
        }
        return record
    }

    /// Returns `nil` when there is no license to check or it is not due yet.
    @discardableResult
    public func revalidateIfNeeded(force: Bool = false) async -> LicenseValidationOutcome? {
        let record: LicenseActivationRecord
        switch currentStatus() {
        case .pro(let existing, let needsRevalidation):
            guard force || needsRevalidation else { return nil }
            record = existing
        case .offlineGraceExpired(let existing):
            record = existing
        case .free:
            return nil
        }

        let outcome = await authority.validate(record: record)
        switch outcome {
        case .valid(let updated):
            try? activationStore.save(updated)
        case .revoked:
            try? activationStore.clear()
        case .transientFailure:
            // Preserve the local record and its offline grace window on transient errors.
            break
        }
        return outcome
    }

    public func deactivateCurrentDevice() async -> LicenseDeactivationOutcome {
        guard let record = try? activationStore.load() else {
            return .alreadyInactive
        }
        let outcome = await authority.deactivate(record: record)
        switch outcome {
        case .deactivated, .alreadyInactive:
            try? activationStore.clear()
        case .transientFailure:
            break
        }
        return outcome
    }

    private func freeStatus() -> ProPlanStatus {
        let used = tasteStore.usedMeetingIDs().count
        return .free(tasteUsed: used, tasteLimit: tasteLimit)
    }
}
