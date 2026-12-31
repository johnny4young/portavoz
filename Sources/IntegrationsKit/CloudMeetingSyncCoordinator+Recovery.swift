import CloudKit
import Foundation
import PortavozCore
import StorageKit

extension CloudMeetingSyncCoordinator {
    func canContinueRecoveryPage(expectedAccountFingerprint: String) async -> Bool {
        let snapshot = await transportStore.currentSnapshot()
        guard snapshot.isTransportReady,
              snapshot.currentAccountFingerprint == expectedAccountFingerprint
        else { return false }
        return shouldProceed(at: .admission)
    }

    func drainLegacyAssetRewrites(
        batchSize: Int = 5
    ) async throws -> CloudLegacyAssetRewriteDrainResult {
        guard shouldProceed(at: .admission) else { return .paused }
        let batch = await transportStore.peekLegacyAssetRewriteBatch(limit: batchSize)
        guard !batch.isEmpty else { return .drained(examined: 0, queued: 0) }
        let queued = try await meetingStore.queueMeetingSyncRewrite(meetingIDs: batch)
        // Remove all examined IDs only after StorageKit commits so missing,
        // deleted, or unacknowledged rows cannot stick pending forever.
        try await transportStore.removeLegacyAssetRewrites(batch)
        return .drained(examined: batch.count, queued: queued.count)
    }

    func recordRecoveredRecordFailure(
        _ recordID: CKRecord.ID,
        onlyIfExistingOther: Bool,
        at date: Date = Date()
    ) async throws {
        guard let meetingID = CloudMeetingRecordCodec.meetingID(from: recordID) else { return }
        if onlyIfExistingOther {
            try await transportStore.bumpUndecodableRetryIfOther(meetingID: meetingID, at: date)
        } else {
            try await transportStore.recordUndecodableRecord(
                meetingID: meetingID,
                reason: .other,
                remoteFormatVersion: nil,
                observedAppVersion: currentAppVersion,
                observedCodecVersion: CloudMeetingRecordCodec.maxSupportedFormatVersion,
                at: date)
        }
    }

    func updateLegacyRewriteQueue(
        for meetingID: MeetingID,
        encryption: MeetingSyncRecordEncryption
    ) async throws {
        switch encryption {
        case .unencryptedAsset:
            try await transportStore.enqueueLegacyAssetRewrites([meetingID])
        case .clientEncrypted:
            try await transportStore.removeLegacyAssetRewrites([meetingID])
        case .unknown:
            break
        }
    }

    static func recordEncryption(of record: CKRecord) -> MeetingSyncRecordEncryption {
        switch CloudMeetingRecordCodec.payloadProtection(of: record) {
        case .clientEncryptedInline, .clientEncryptedAsset:
            .clientEncrypted
        case .unencryptedAsset:
            .unencryptedAsset
        case .unsupportedFormat:
            .unknown
        }
    }

    func validatedMeetingID(for record: CKRecord) throws -> MeetingID {
        guard record.recordType == CloudMeetingRecordCodec.recordType else {
            throw CloudMeetingRecordCodecError.invalidRecordType
        }
        guard record.recordID.zoneID == CloudMeetingRecordCodec.zoneID,
              let meetingID = CloudMeetingRecordCodec.meetingID(from: record.recordID)
        else {
            throw CloudMeetingRecordCodecError.invalidRecordIdentity
        }
        return meetingID
    }

    func recordUndecodable(
        meetingID: MeetingID,
        record: CKRecord,
        error: Error,
        at date: Date
    ) async throws -> CloudMeetingFetchResult {
        let isUnsupported = error is MeetingSyncUnsupportedVersionError
            || (error as? CloudMeetingRecordCodecError) == .unsupportedFormat
        let reason: CloudSyncUndecodableReason = isUnsupported ? .unsupportedVersion : .other
        let remoteFormatVersion = (error as? MeetingSyncUnsupportedVersionError)?.formatVersion
            ?? CloudMeetingRecordCodec.formatVersion(of: record)
        try await transportStore.recordUndecodableRecord(
            meetingID: meetingID,
            reason: reason,
            remoteFormatVersion: remoteFormatVersion,
            observedAppVersion: currentAppVersion,
            observedCodecVersion: CloudMeetingRecordCodec.maxSupportedFormatVersion,
            at: date)
        return .undecodable(reason)
    }

    func finalizeAppliedFetch(
        envelope: MeetingSyncEnvelope,
        encryption: MeetingSyncRecordEncryption,
        result: MeetingSyncRemoteApplyResult,
        record: CKRecord,
        at date: Date
    ) async throws -> CloudMeetingFetchResult {
        switch result {
        case .localChangePending(let generation):
            try await transportStore.stageDeferredReplay(
                envelope,
                from: record,
                encryption: encryption)
            if encryption == .clientEncrypted {
                try await transportStore.removeLegacyAssetRewrites([envelope.meetingID])
            }
            try await transportStore.clearUndecodableRecord(for: envelope.meetingID)
            return .deferred(localGeneration: generation)
        case .correctionConflict:
            try await transportStore.clearUndecodableRecord(for: envelope.meetingID)
            return try await handleCorrectionConflict(
                envelope: envelope,
                record: record,
                encryption: encryption,
                at: date)
        case .applied, .deletionWon, .rewriteSuperseded:
            let discardOutgoing = result != .applied
            try await transportStore.completeReplay(
                of: envelope,
                from: record,
                discardOutgoing: discardOutgoing)
            if case .deletionWon = result {
                try await transportStore.removeLegacyAssetRewrites([envelope.meetingID])
            } else {
                try await updateLegacyRewriteQueue(for: envelope.meetingID, encryption: encryption)
            }
            try await transportStore.clearUndecodableRecord(for: envelope.meetingID)
            return .applied(result)
        }
    }

    func finishDecodedFetch(
        _ outcome: DecodedFetchOutcome,
        meetingID: MeetingID,
        record: CKRecord,
        at date: Date
    ) async throws -> CloudMeetingFetchResult {
        switch outcome {
        case .ignoredOwnDevice(let envelope, let encryption):
            try await transportStore.rememberRecord(record)
            let match = try await transportStore.activeRecordMatch(for: envelope)
            if match != .mismatch {
                let updated = try await meetingStore.recordMeetingSyncEncryption(
                    envelope.meetingID,
                    encryption: encryption,
                    expectedOwnGeneration: envelope.generation,
                    onlyIfUnknown: match == .unknown)
                if updated {
                    try await updateLegacyRewriteQueue(
                        for: envelope.meetingID,
                        encryption: encryption)
                }
            }
            try await transportStore.clearUndecodableRecord(for: envelope.meetingID)
            return .ignoredOwnDevice
        case .ignoredDuplicate(let envelope, let encryption):
            try await transportStore.rememberRecord(record)
            let match = try await transportStore.activeRecordMatch(for: envelope)
            let cursorMatches = try await transportStore.matchesAppliedReplayCursor(for: envelope)
            if match == .matches || (match == .unknown && cursorMatches) {
                let updated = try await meetingStore.recordMeetingSyncEncryption(
                    envelope.meetingID,
                    encryption: encryption,
                    expectedOwnGeneration: nil,
                    onlyIfUnknown: match == .unknown)
                if updated {
                    try await updateLegacyRewriteQueue(
                        for: envelope.meetingID,
                        encryption: encryption)
                }
            }
            try await transportStore.clearUndecodableRecord(for: envelope.meetingID)
            return .ignoredDuplicate
        case .ignoredStale:
            try await transportStore.clearUndecodableRecord(for: meetingID)
            return .ignoredDuplicate
        case .applied(let envelope, let encryption, let result):
            return try await finalizeAppliedFetch(
                envelope: envelope,
                encryption: encryption,
                result: result,
                record: record,
                at: date)
        }
    }

    func handleCorrectionConflict(
        envelope: MeetingSyncEnvelope,
        record: CKRecord,
        encryption: MeetingSyncRecordEncryption,
        at date: Date
    ) async throws -> CloudMeetingFetchResult {
        try await transportStore.stageDeferredReplay(
            envelope,
            from: record,
            blocksOutgoing: true,
            encryption: encryption)
        if let generation = try await blockCurrentLocalGeneration(
            for: envelope.meetingID,
            at: date) {
            return .blockedCorrectionConflict(localGeneration: generation)
        }
        // The pending local change cleared between apply and stage; retry once
        // now that the stale blocking replay has been removed.
        let retry = try await meetingStore.applyRemoteMeetingSyncEnvelope(
            envelope,
            encryption: encryption)
        switch retry {
        case .applied:
            try await transportStore.completeReplay(
                of: envelope, from: record, discardOutgoing: false)
            try await updateLegacyRewriteQueue(for: envelope.meetingID, encryption: encryption)
            return .applied(retry)
        case .deletionWon:
            try await transportStore.completeReplay(
                of: envelope, from: record, discardOutgoing: true)
            try await transportStore.removeLegacyAssetRewrites([envelope.meetingID])
            return .applied(retry)
        case .rewriteSuperseded:
            try await transportStore.completeReplay(
                of: envelope, from: record, discardOutgoing: true)
            try await updateLegacyRewriteQueue(for: envelope.meetingID, encryption: encryption)
            return .applied(retry)
        case .localChangePending(let generation):
            try await transportStore.stageDeferredReplay(
                envelope,
                from: record,
                encryption: encryption)
            return .deferred(localGeneration: generation)
        case .correctionConflict:
            throw CloudMeetingTransportError.invalidState(
                "correction conflict has no pending local generation")
        }
    }
}
