import Foundation
import PortavozCore
import StorageKit

extension CloudMeetingSyncStateStore {
    public static let maxUndecodableRetries = 5

    /// A new app version may read what the old one could not, so it always gets
    /// one attempt. Otherwise only failures that time can fix are retried.
    public func eligibleUndecodableMeetingIDs(
        currentAppVersion: String,
        at date: Date
    ) -> [MeetingID] {
        snapshot.undecodableRecords.filter { entry in
            guard Self.hasRetriesLeft(entry, currentAppVersion: currentAppVersion) else { return false }
            return entry.observedAppVersion != currentAppVersion
                || (entry.nextRetryAt ?? .distantPast) <= date
        }
        .map(\.meetingID)
    }

    static func hasRetriesLeft(
        _ entry: CloudSyncUndecodableRecord,
        currentAppVersion: String
    ) -> Bool {
        entry.observedAppVersion != currentAppVersion
            || (entry.reason == .other && entry.retryCount < maxUndecodableRetries)
    }

    public func recordUndecodableRecord(
        meetingID: MeetingID,
        reason: CloudSyncUndecodableReason,
        observedAppVersion: String,
        at date: Date
    ) throws {
        let prior = snapshot.undecodableRecords.first { $0.meetingID == meetingID }
        var entry = CloudSyncUndecodableRecord(
            meetingID: meetingID,
            reason: reason,
            observedAppVersion: observedAppVersion)
        if reason == .other {
            let priorCount = prior?.reason == .other ? prior?.retryCount ?? 0 : 0
            entry.retryCount = min(priorCount + 1, Self.maxUndecodableRetries)
            if entry.retryCount < Self.maxUndecodableRetries {
                entry.nextRetryAt = date.addingTimeInterval(retryPolicy.delay(
                    afterAttempt: entry.retryCount,
                    serverRetryAfter: nil))
            }
        }
        guard entry != prior else { return }
        try commitSnapshot {
            snapshot.undecodableRecords.removeAll { $0.meetingID == meetingID }
            snapshot.undecodableRecords.append(entry)
        }
    }

    public func clearUndecodableRecord(for meetingID: MeetingID) throws {
        guard snapshot.undecodableRecords.contains(where: { $0.meetingID == meetingID }) else {
            return
        }
        try commitSnapshot {
            snapshot.undecodableRecords.removeAll { $0.meetingID == meetingID }
        }
    }

    public func resetOtherUndecodableRetries() throws {
        guard snapshot.undecodableRecords.contains(where: { $0.reason == .other }) else { return }
        try commitSnapshot {
            for index in snapshot.undecodableRecords.indices
            where snapshot.undecodableRecords[index].reason == .other {
                snapshot.undecodableRecords[index].retryCount = 0
                snapshot.undecodableRecords[index].nextRetryAt = nil
            }
        }
    }

    public func markFullFetchCompleted(version: Int) throws {
        guard version > snapshot.fullFetchCompletedVersion ?? 0 else { return }
        try commitSnapshot {
            snapshot.fullFetchCompletedVersion = version
        }
    }

    func hasAppliedExactly(_ envelope: MeetingSyncEnvelope) throws -> Bool {
        guard let cursor = replayCursor(for: envelope),
              cursor.generation == envelope.generation
        else { return false }
        return cursor.payloadSHA256 == MeetingSyncEnvelopeCodec.sha256(
            try MeetingSyncEnvelopeCodec.encode(envelope))
    }
}
