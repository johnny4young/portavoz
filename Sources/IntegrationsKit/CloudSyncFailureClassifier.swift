import CloudKit
import Foundation

public enum CloudSyncFailureRecovery: String, Codable, Equatable, Sendable {
    case retry
    case resolveConflict
    case forgetRecordAndRetry
    case pauseForUserDeletedZone
    case block
}

public struct CloudSyncClassifiedFailure: Equatable, Sendable {
    public let category: CloudSyncFailureCategory
    public let retryAfter: TimeInterval?
    public let recovery: CloudSyncFailureRecovery

    public init(
        category: CloudSyncFailureCategory,
        retryAfter: TimeInterval?,
        recovery: CloudSyncFailureRecovery? = nil
    ) {
        self.category = category
        self.retryAfter = retryAfter
        self.recovery = recovery ?? Self.defaultRecovery(for: category)
    }

    private static func defaultRecovery(
        for category: CloudSyncFailureCategory
    ) -> CloudSyncFailureRecovery {
        switch category {
        case .transient: .retry
        case .serverConflict: .resolveConflict
        case .terminal: .block
        }
    }
}

public enum CloudSyncFailureClassifier {
    public static func classify(_ error: Error) -> CloudSyncClassifiedFailure {
        let error = error as NSError
        guard error.domain == CKError.errorDomain,
              let code = CKError.Code(rawValue: error.code)
        else {
            return CloudSyncClassifiedFailure(category: .terminal, retryAfter: nil)
        }
        if code == .serverRecordChanged {
            return CloudSyncClassifiedFailure(
                category: .serverConflict,
                retryAfter: nil,
                recovery: .resolveConflict)
        }
        let retryAfter = (error as? CKError)?.retryAfterSeconds
            ?? error.userInfo[CKErrorRetryAfterKey] as? TimeInterval
        if code == .userDeletedZone {
            return CloudSyncClassifiedFailure(
                category: .terminal,
                retryAfter: nil,
                recovery: .pauseForUserDeletedZone)
        }
        if code == .unknownItem || code == .zoneNotFound {
            return CloudSyncClassifiedFailure(
                category: .transient,
                retryAfter: retryAfter,
                recovery: .forgetRecordAndRetry)
        }
        let transientCodes: Set<CKError.Code> = [
            .networkUnavailable,
            .networkFailure,
            .serviceUnavailable,
            .requestRateLimited,
            .zoneBusy,
            .serverResponseLost,
            .partialFailure
        ]
        let category: CloudSyncFailureCategory = transientCodes.contains(code)
            ? .transient
            : .terminal
        return CloudSyncClassifiedFailure(
            category: category,
            retryAfter: retryAfter)
    }

    public static func serverRecord(from error: Error) -> CKRecord? {
        let error = error as NSError
        return (error as? CKError)?.serverRecord
            ?? error.userInfo[CKRecordChangedErrorServerRecordKey] as? CKRecord
    }
}
