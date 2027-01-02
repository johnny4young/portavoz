import Foundation

/// A reset spans this store and the meeting journal. It is recorded here first,
/// with the list of meetings the zone held, and that list is dropped only once
/// the journal has settled, so a crash at any point repeats the rest.
extension CloudMeetingSyncStateStore {
    func markZoneDeleted() throws {
        guard snapshot.zoneReset != .deleted else { return }
        try commitSnapshot {
            snapshot.zoneReset = .deleted
        }
    }

    /// Withdraws consent in the same commit, so nothing can be sent again even
    /// if the journal cannot be written.
    func markZonePurged() throws {
        let payloadFiles = snapshot.attempts.map(\.payloadFileName)
        try commitSnapshot {
            snapshot.zoneReset = .purging
            snapshot.consentedAccountFingerprint = nil
            snapshot.consentGrantedAt = nil
            snapshot.initialSeedRequestedAt = nil
            snapshot.initialSeedPreparedAt = nil
            snapshot.initialSeedCompletedAt = nil
            snapshot.initialSeedAccountFingerprint = nil
            snapshot.initialSeedCursorMeetingID = nil
            snapshot.engineStateData = nil
            snapshot.attempts = []
        }
        removePayloadFiles(payloadFiles)
    }

    func finishZoneReset(at date: Date) throws {
        guard let reset = snapshot.zoneReset, reset.isPending else { return }
        let deferredFiles = snapshot.deferredReplays.map(\.payloadFileName)
        try commitSnapshot {
            snapshot.recordMetadata = []
            snapshot.replayCursors = []
            snapshot.deferredReplays = []
            snapshot.undecodableRecords = []
            snapshot.fullFetchCompletedVersion = nil
            reopenAttemptsFencedByClearedReplays(at: date)
            snapshot.zoneReset = reset == .purging ? .purged : nil
        }
        removePayloadFiles(deferredFiles)
    }

    func markZoneRecreated() throws {
        guard snapshot.zoneReset == .recreating else { return }
        try commitSnapshot {
            snapshot.zoneReset = nil
        }
    }
}
