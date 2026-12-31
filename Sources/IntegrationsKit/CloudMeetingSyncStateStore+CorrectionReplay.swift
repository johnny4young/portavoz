import CloudKit
import Foundation
import PortavozCore
import StorageKit

extension CloudMeetingSyncStateStore {
    public func deferredReplayBlocksOutgoing(for meetingID: MeetingID) -> Bool {
        hasBlockingDeferredReplay(for: meetingID)
    }

    /// Keeps the protected remote payload until the merged local generation
    /// reaches CloudKit, while removing only the fail-closed send fence after
    /// StorageKit proves the correction histories are compatible again.
    public func releaseDeferredReplayBlock(for meetingID: MeetingID) throws {
        let indexes = snapshot.deferredReplays.indices.filter {
            snapshot.deferredReplays[$0].meetingID == meetingID
                && snapshot.deferredReplays[$0].blocksOutgoing
        }
        guard !indexes.isEmpty else { return }
        let obsoleteAttemptFiles = snapshot.attempts
            .filter {
                $0.meetingID == meetingID
                    && $0.phase == .blocked
                    && $0.lastFailure == .serverConflict
            }
            .map(\.payloadFileName)
        try commitSnapshot {
            for index in indexes {
                let replay = snapshot.deferredReplays[index]
                snapshot.deferredReplays[index] = replay.withBlocksOutgoing(false)
            }
            snapshot.attempts.removeAll {
                $0.meetingID == meetingID
                    && $0.phase == .blocked
                    && $0.lastFailure == .serverConflict
            }
        }
        removePayloadFiles(obsoleteAttemptFiles)
    }

    func resolvedExistingAttempt(
        _ prior: CloudSyncAttempt?,
        for envelope: MeetingSyncEnvelope,
        payloadDigest: String,
        at date: Date
    ) throws -> CloudSyncAttempt? {
        guard let prior else { return nil }
        guard prior.sourceDeviceID == envelope.sourceDeviceID else {
            throw CloudMeetingTransportError.generationCollision
        }
        guard envelope.generation >= prior.generation else {
            throw CloudMeetingTransportError.staleGeneration
        }
        guard envelope.generation == prior.generation else { return nil }
        guard prior.payloadSHA256 == payloadDigest else {
            throw CloudMeetingTransportError.generationCollision
        }
        guard prior.phase == .blocked,
              prior.lastFailure == .serverConflict,
              !hasBlockingDeferredReplay(for: envelope.meetingID)
        else { return prior }
        return try reopenAttempt(for: envelope.meetingID, at: date)
    }

    func refreshMatchingDeferredReplay(
        _ prior: CloudSyncDeferredReplay?,
        envelope: MeetingSyncEnvelope,
        payloadDigest: String,
        record: CKRecord,
        blocksOutgoing: Bool,
        encryption: MeetingSyncRecordEncryption = .unknown
    ) throws -> Bool {
        guard let prior else { return false }
        guard envelope.generation >= prior.generation else {
            throw CloudMeetingTransportError.staleGeneration
        }
        guard envelope.generation == prior.generation else { return false }
        guard payloadDigest == prior.payloadSHA256 else {
            throw CloudMeetingTransportError.generationCollision
        }
        try commitSnapshot {
            if let index = matchingDeferredReplayIndex(for: envelope) {
                let nextBlocks = prior.blocksOutgoing || blocksOutgoing
                let nextEncryption = encryption != .unknown ? encryption : prior.encryption
                if nextBlocks != prior.blocksOutgoing || nextEncryption != prior.encryption {
                    snapshot.deferredReplays[index] = prior.updating(
                        blocksOutgoing: nextBlocks,
                        encryption: nextEncryption)
                }
                if blocksOutgoing, !prior.blocksOutgoing {
                    blockOutgoingAttempt(for: envelope.meetingID)
                }
            }
            try storeRecordMetadata(record, meetingID: envelope.meetingID)
        }
        return true
    }
}

extension CloudMeetingSyncStateStore {
    func hasBlockingDeferredReplay(for meetingID: MeetingID) -> Bool {
        snapshot.deferredReplays.contains {
            $0.meetingID == meetingID && $0.blocksOutgoing
        }
    }

    func reopenAttempt(
        for meetingID: MeetingID,
        at date: Date
    ) throws -> CloudSyncAttempt {
        var reopened: CloudSyncAttempt?
        try commitSnapshot {
            guard let index = snapshot.attempts.firstIndex(where: {
                $0.meetingID == meetingID
            }) else { return }
            snapshot.attempts[index].phase = .ready
            snapshot.attempts[index].attemptCount = 0
            snapshot.attempts[index].nextRetryAt = date
            snapshot.attempts[index].lastFailure = nil
            reopened = snapshot.attempts[index]
        }
        guard let reopened else {
            throw CloudMeetingTransportError.invalidState(
                "staged attempt disappeared while reopening")
        }
        return reopened
    }

    func matchingDeferredReplayIndex(
        for envelope: MeetingSyncEnvelope
    ) -> Int? {
        snapshot.deferredReplays.firstIndex {
            $0.meetingID == envelope.meetingID
                && $0.sourceDeviceID == envelope.sourceDeviceID
        }
    }

    /// Releases a conflict fence whose blocking replay no longer exists. The
    /// staged payload is untouched: only the send fence is lifted, exactly as
    /// `releaseDeferredReplayBlock` does once StorageKit proves compatibility.
    func unblockOutgoingAttempt(for meetingID: MeetingID, at date: Date) {
        guard let index = snapshot.attempts.firstIndex(where: {
            $0.meetingID == meetingID
                && $0.phase == .blocked
                && $0.lastFailure == .serverConflict
        }) else { return }
        snapshot.attempts[index] = snapshot.attempts[index].reopened(at: date)
    }

    /// Every conflict fence is justified by a blocking replay. When those
    /// replays are cleared wholesale — an account switch — the attempts they
    /// fenced are reopened so the snapshot stays valid and the user's unsent
    /// work is preserved rather than dropped.
    func reopenAttemptsFencedByClearedReplays(at date: Date) {
        for index in snapshot.attempts.indices where
            snapshot.attempts[index].phase == .blocked
                && snapshot.attempts[index].lastFailure == .serverConflict
                && !hasBlockingDeferredReplay(
                    for: snapshot.attempts[index].meetingID) {
            snapshot.attempts[index] = snapshot.attempts[index].reopened(at: date)
        }
    }

    func blockOutgoingAttempt(for meetingID: MeetingID) {
        guard let index = snapshot.attempts.firstIndex(where: {
            $0.meetingID == meetingID
        }) else { return }
        snapshot.attempts[index].phase = .blocked
        snapshot.attempts[index].attemptCount = max(
            1,
            snapshot.attempts[index].attemptCount)
        snapshot.attempts[index].nextRetryAt = nil
        snapshot.attempts[index].lastFailure = .serverConflict
    }
}

private extension CloudSyncAttempt {
    /// The exact shape `validateAttempts` accepts for a ready attempt: no
    /// failure, no accumulated count, and an explicit eligibility date.
    func reopened(at date: Date) -> Self {
        var reopened = self
        reopened.phase = .ready
        reopened.attemptCount = 0
        reopened.nextRetryAt = date
        reopened.lastFailure = nil
        return reopened
    }
}

private extension CloudSyncDeferredReplay {
    func withBlocksOutgoing(_ blocksOutgoing: Bool) -> Self {
        updating(blocksOutgoing: blocksOutgoing, encryption: encryption)
    }

    func updating(
        blocksOutgoing: Bool,
        encryption: MeetingSyncRecordEncryption
    ) -> Self {
        CloudSyncDeferredReplay(
            meetingID: meetingID,
            sourceDeviceID: sourceDeviceID,
            generation: generation,
            changedAt: changedAt,
            payloadFileName: payloadFileName,
            payloadSHA256: payloadSHA256,
            payloadByteCount: payloadByteCount,
            blocksOutgoing: blocksOutgoing,
            encryption: encryption)
    }
}
