import Foundation
import PortavozCore
import StorageKit

extension CloudMeetingSyncStateStore {
    public static let maxUndecodableRetries = 5

    public func undecodableRecords() -> [CloudSyncUndecodableRecord] {
        snapshot.undecodableRecords
    }

    public func eligibleUndecodableMeetingIDs(
        currentAppVersion: String,
        currentCodecVersion: Int,
        at date: Date
    ) -> [MeetingID] {
        snapshot.undecodableRecords.compactMap { entry in
            switch entry.reason {
            case .unsupportedVersion:
                let versionChanged = entry.observedCodecVersion < currentCodecVersion
                    || entry.observedAppVersion != currentAppVersion
                return versionChanged ? entry.meetingID : nil
            case .other:
                guard entry.retryCount < Self.maxUndecodableRetries,
                      (entry.nextRetryAt ?? .distantPast) <= date
                else { return nil }
                return entry.meetingID
            }
        }
    }

    public func recordUndecodableRecord(
        meetingID: MeetingID,
        reason: CloudSyncUndecodableReason,
        remoteFormatVersion: Int?,
        observedAppVersion: String,
        observedCodecVersion: Int,
        at date: Date
    ) throws {
        let existingIndex = snapshot.undecodableRecords.firstIndex {
            $0.meetingID == meetingID
        }
        let nextEntry: CloudSyncUndecodableRecord
        switch reason {
        case .unsupportedVersion:
            nextEntry = CloudSyncUndecodableRecord(
                meetingID: meetingID,
                reason: .unsupportedVersion,
                remoteFormatVersion: remoteFormatVersion,
                observedAppVersion: observedAppVersion,
                observedCodecVersion: observedCodecVersion,
                retryCount: 0,
                nextRetryAt: nil)
            if let existingIndex, snapshot.undecodableRecords[existingIndex] == nextEntry {
                return
            }
        case .other:
            let previousCount = existingIndex.flatMap { index -> Int? in
                let existing = snapshot.undecodableRecords[index]
                return existing.reason == .other ? existing.retryCount : nil
            } ?? 0
            let nextCount = min(previousCount + 1, Self.maxUndecodableRetries)
            let nextRetryAt: Date? = nextCount < Self.maxUndecodableRetries
                ? date.addingTimeInterval(retryPolicy.delay(
                    afterAttempt: nextCount,
                    serverRetryAfter: nil))
                : nil
            nextEntry = CloudSyncUndecodableRecord(
                meetingID: meetingID,
                reason: .other,
                remoteFormatVersion: remoteFormatVersion,
                observedAppVersion: observedAppVersion,
                observedCodecVersion: observedCodecVersion,
                retryCount: nextCount,
                nextRetryAt: nextRetryAt)
        }
        try commitSnapshot {
            snapshot.undecodableRecords.removeAll { $0.meetingID == meetingID }
            snapshot.undecodableRecords.append(nextEntry)
        }
    }

    public func bumpUndecodableRetryIfOther(
        meetingID: MeetingID,
        at date: Date
    ) throws {
        guard let existing = snapshot.undecodableRecords.first(where: {
            $0.meetingID == meetingID && $0.reason == .other
        }) else { return }
        try recordUndecodableRecord(
            meetingID: meetingID,
            reason: .other,
            remoteFormatVersion: existing.remoteFormatVersion,
            observedAppVersion: existing.observedAppVersion,
            observedCodecVersion: existing.observedCodecVersion,
            at: date)
    }

    public func clearUndecodableRecord(for meetingID: MeetingID) throws {
        guard snapshot.undecodableRecords.contains(where: { $0.meetingID == meetingID }) else {
            return
        }
        try commitSnapshot {
            snapshot.undecodableRecords.removeAll { $0.meetingID == meetingID }
        }
    }

    @discardableResult
    public func resetOtherUndecodableRetries() throws -> Int {
        let indexes = snapshot.undecodableRecords.indices.filter {
            snapshot.undecodableRecords[$0].reason == .other
        }
        guard !indexes.isEmpty else { return 0 }
        try commitSnapshot {
            for index in indexes {
                snapshot.undecodableRecords[index].retryCount = 0
                snapshot.undecodableRecords[index].nextRetryAt = nil
            }
        }
        return indexes.count
    }

    public func markFullFetchCompleted(version: Int) throws {
        guard version >= 0 else {
            throw CloudMeetingTransportError.invalidState("full fetch version must be non-negative")
        }
        if let existing = snapshot.fullFetchCompletedVersion, existing >= version {
            return
        }
        try commitSnapshot {
            snapshot.fullFetchCompletedVersion = version
        }
    }

    public func enqueueLegacyAssetRewrites(_ meetingIDs: [MeetingID]) throws {
        let existing = Set(snapshot.pendingLegacyAssetRewriteIDs)
        let additions = meetingIDs.filter { !existing.contains($0) }
        guard !additions.isEmpty else { return }
        try commitSnapshot {
            snapshot.pendingLegacyAssetRewriteIDs.append(contentsOf: Set(additions))
        }
    }

    public func removeLegacyAssetRewrites(_ meetingIDs: [MeetingID]) throws {
        guard !meetingIDs.isEmpty else { return }
        let removed = Set(meetingIDs)
        guard snapshot.pendingLegacyAssetRewriteIDs.contains(where: removed.contains) else {
            return
        }
        try commitSnapshot {
            snapshot.pendingLegacyAssetRewriteIDs.removeAll { removed.contains($0) }
        }
    }

    public func peekLegacyAssetRewriteBatch(limit: Int) -> [MeetingID] {
        guard limit > 0 else { return [] }
        return Array(snapshot.pendingLegacyAssetRewriteIDs.prefix(limit))
    }

    public enum ActiveRecordMatch: Equatable, Sendable {
        case matches
        case mismatch
        case unknown
    }

    public func activeRecordMatch(
        for envelope: MeetingSyncEnvelope
    ) throws -> ActiveRecordMatch {
        guard let active = snapshot.activeRecords.first(where: {
            $0.meetingID == envelope.meetingID
        }) else { return .unknown }
        let digest = MeetingSyncEnvelopeCodec.sha256(
            try MeetingSyncEnvelopeCodec.encode(envelope))
        let isSame = active.sourceDeviceID == envelope.sourceDeviceID
            && active.generation == envelope.generation
            && active.payloadSHA256 == digest
        return isSame ? .matches : .mismatch
    }

    public func matchesAppliedReplayCursor(for envelope: MeetingSyncEnvelope) throws -> Bool {
        guard let cursor = replayCursor(for: envelope),
              cursor.generation == envelope.generation
        else { return false }
        let digest = MeetingSyncEnvelopeCodec.sha256(
            try MeetingSyncEnvelopeCodec.encode(envelope))
        return cursor.payloadSHA256 == digest
    }

    public func deferredReplayEntry(
        for meetingID: MeetingID
    ) throws -> (envelope: MeetingSyncEnvelope, encryption: MeetingSyncRecordEncryption)? {
        guard let replay = snapshot.deferredReplays.first(where: {
            $0.meetingID == meetingID
        }) else { return nil }
        let payload = try Data(
            contentsOf: payloadDirectory.appendingPathComponent(replay.payloadFileName),
            options: [.mappedIfSafe])
        guard payload.count == replay.payloadByteCount,
              MeetingSyncEnvelopeCodec.sha256(payload) == replay.payloadSHA256
        else {
            throw CloudMeetingTransportError.payloadCorrupted
        }
        return (try MeetingSyncEnvelopeCodec.decode(payload), replay.encryption)
    }
}
