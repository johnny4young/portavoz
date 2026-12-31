import CloudKit
import Foundation
import PortavozCore
import StorageKit

/// Crash-safe local transport state. Meeting content lives only in protected
/// payload files; the JSON snapshot contains account policy, generations,
/// digests, retry clocks, replay cursors, and CKRecord/CKSyncEngine metadata.
public actor CloudMeetingSyncStateStore {
    private static let stateFileName = "transport-state.json"
    private static let payloadDirectoryName = "payloads"

    private let payloadDirectory: URL
    private let stateFileURL: URL
    private let codec: CloudMeetingRecordCodec
    private let retryPolicy: CloudSyncRetryPolicy
    var snapshot: CloudMeetingSyncSnapshot
    /// Ciphertext handed to CloudKit and not yet settled, oldest first. Files
    /// from an earlier process are removed as orphans at launch.
    private var outgoingAssets: [MeetingID: [URL]] = [:]
    private var activeSendCycles = 0

    public init(
        rootDirectory: URL,
        codec: CloudMeetingRecordCodec = CloudMeetingRecordCodec(),
        retryPolicy: CloudSyncRetryPolicy = CloudSyncRetryPolicy()
    ) throws {
        let rootDirectory = rootDirectory.standardizedFileURL
        payloadDirectory = rootDirectory
            .appendingPathComponent(Self.payloadDirectoryName, isDirectory: true)
        stateFileURL = rootDirectory.appendingPathComponent(Self.stateFileName)
        self.codec = codec
        self.retryPolicy = retryPolicy

        try Self.prepareDirectory(rootDirectory)
        try Self.prepareDirectory(payloadDirectory)
        snapshot = try Self.loadSnapshot(from: stateFileURL)
        try Self.validate(snapshot, payloadDirectory: payloadDirectory)
        try Self.removeOrphanedPayloads(
            in: payloadDirectory,
            referencedBy: snapshot.attempts.map(\.payloadFileName)
                + snapshot.deferredReplays.map(\.payloadFileName))
    }

    public func currentSnapshot() -> CloudMeetingSyncSnapshot {
        snapshot
    }

    public static func accountFingerprint(forCloudRecordName recordName: String) -> String {
        MeetingSyncEnvelopeCodec.sha256(Data(recordName.utf8))
    }

    public func updateAccount(
        status: CloudSyncAccountStatus,
        fingerprint: String?
    ) throws {
        if status == .available, fingerprint?.isEmpty != false {
            throw CloudMeetingTransportError.invalidState(
                "available account requires a fingerprint")
        }
        let availableFingerprint = status == .available ? fingerprint : nil
        let switchesAccount = availableFingerprint != nil
            && snapshot.accountScopeFingerprint != nil
            && snapshot.accountScopeFingerprint != availableFingerprint
        let deferredFiles = switchesAccount
            ? snapshot.deferredReplays.map(\.payloadFileName)
            : []
        try commitSnapshot {
            if switchesAccount {
                snapshot.engineStateData = nil
                snapshot.recordMetadata = []
                snapshot.replayCursors = []
                snapshot.deferredReplays = []
                // Local unsent work survives an account switch, but a fence
                // held by a replay that was just cleared cannot. Leaving it
                // would make the snapshot fail its own validator on this and
                // every later commit; the conflict belonged to the old
                // account's remote state, so the attempt is simply reopened.
                reopenAttemptsFencedByClearedReplays(at: Date())
                snapshot.consentedAccountFingerprint = nil
                snapshot.consentGrantedAt = nil
                snapshot.initialSeedRequestedAt = nil
                snapshot.initialSeedPreparedAt = nil
                snapshot.initialSeedCompletedAt = nil
                snapshot.initialSeedAccountFingerprint = nil
                snapshot.initialSeedCursorMeetingID = nil
                snapshot.zonePurgedAt = nil
                snapshot.awaitingZoneRecreation = false
            }
            snapshot.accountStatus = status
            snapshot.currentAccountFingerprint = availableFingerprint
            if let availableFingerprint {
                snapshot.accountScopeFingerprint = availableFingerprint
            }
        }
        removePayloadFiles(deferredFiles)
    }

    /// Consent is account-scoped. A switch to another iCloud account pauses
    /// transport until the user explicitly grants consent for that account.
    public func grantConsent(forAccountFingerprint fingerprint: String, at date: Date) throws {
        guard snapshot.accountStatus == .available,
              snapshot.currentAccountFingerprint == fingerprint
        else {
            throw CloudMeetingTransportError.accountUnavailable
        }
        try commitSnapshot {
            snapshot.consentedAccountFingerprint = fingerprint
            snapshot.consentGrantedAt = date
            if snapshot.zonePurgedAt != nil {
                snapshot.zonePurgedAt = nil
                snapshot.awaitingZoneRecreation = true
            }
        }
    }

    public func revokeConsent() throws {
        try commitSnapshot {
            snapshot.consentedAccountFingerprint = nil
            snapshot.consentGrantedAt = nil
        }
    }

    @discardableResult
    public func requestInitialSeed(at date: Date) throws -> Bool {
        try requireReadyTransport()
        if snapshot.initialSeedAccountFingerprint == snapshot.currentAccountFingerprint,
           snapshot.initialSeedRequestedAt != nil {
            return false
        }
        try commitSnapshot {
            snapshot.initialSeedRequestedAt = date
            snapshot.initialSeedPreparedAt = nil
            snapshot.initialSeedCompletedAt = nil
            snapshot.initialSeedAccountFingerprint = snapshot.currentAccountFingerprint
            snapshot.initialSeedCursorMeetingID = nil
        }
        return true
    }

    public func recordInitialSeedProgress(
        through meetingID: MeetingID
    ) throws {
        try requireRequestedInitialSeed()
        guard snapshot.initialSeedPreparedAt == nil else {
            throw CloudMeetingTransportError.invalidState(
                "prepared initial seed cannot advance its cursor")
        }
        if let cursor = snapshot.initialSeedCursorMeetingID {
            let current = cursor.rawValue.uuidString
            let proposed = meetingID.rawValue.uuidString
            guard proposed >= current else {
                throw CloudMeetingTransportError.invalidState(
                    "initial seed cursor cannot move backwards")
            }
            if proposed == current { return }
        }
        try commitSnapshot {
            snapshot.initialSeedCursorMeetingID = meetingID
        }
    }

    public func markInitialSeedPrepared(at date: Date) throws {
        try requireRequestedInitialSeed()
        guard snapshot.initialSeedPreparedAt == nil else { return }
        try commitSnapshot {
            snapshot.initialSeedPreparedAt = date
        }
    }

    public func markInitialSeedComplete(at date: Date) throws {
        try requireReadyTransport()
        guard snapshot.initialSeedState == .requested else {
            throw CloudMeetingTransportError.invalidState(
                "initial seed must be explicitly requested")
        }
        try commitSnapshot {
            snapshot.initialSeedCompletedAt = date
        }
    }

    @discardableResult
    public func stage(
        _ envelope: MeetingSyncEnvelope,
        at date: Date
    ) throws -> CloudSyncAttempt {
        try requireReadyTransport()
        guard envelope.generation > 0 else {
            throw CloudMeetingTransportError.invalidState(
                "outgoing generation must be positive")
        }
        let payload = try MeetingSyncEnvelopeCodec.encode(envelope)
        let digest = MeetingSyncEnvelopeCodec.sha256(payload)
        let prior = snapshot.attempts.first { $0.meetingID == envelope.meetingID }
        if let existing = try resolvedExistingAttempt(
            prior,
            for: envelope,
            payloadDigest: digest,
            at: date
        ) {
            return existing
        }

        let fileName = Self.payloadFileName(for: envelope)
        let fileURL = payloadDirectory.appendingPathComponent(fileName)
        try CloudSyncProtectedFile.write(payload, to: fileURL)
        let isCorrectionConflict = hasBlockingDeferredReplay(for: envelope.meetingID)
        let attempt = CloudSyncAttempt(
            meetingID: envelope.meetingID,
            sourceDeviceID: envelope.sourceDeviceID,
            generation: envelope.generation,
            changedAt: envelope.changedAt,
            payloadFileName: fileName,
            payloadSHA256: digest,
            payloadByteCount: payload.count,
            phase: isCorrectionConflict ? .blocked : .ready,
            attemptCount: isCorrectionConflict ? 1 : 0,
            nextRetryAt: isCorrectionConflict ? nil : date,
            lastFailure: isCorrectionConflict ? .serverConflict : nil)
        let previousSnapshot = snapshot
        snapshot.attempts.removeAll { $0.meetingID == envelope.meetingID }
        snapshot.attempts.append(attempt)
        sortSnapshotCollections()
        do {
            try persistSnapshot()
        } catch {
            snapshot = previousSnapshot
            try? FileManager.default.removeItem(at: fileURL)
            throw error
        }
        if let prior, prior.payloadFileName != fileName {
            removePayloadFiles([prior.payloadFileName])
        }
        return attempt
    }

    public func readyRecordIDs(at date: Date) -> [CKRecord.ID] {
        guard snapshot.isTransportReady else { return [] }
        return snapshot.attempts
            .filter { attempt in
                attempt.phase != .blocked && (attempt.nextRetryAt ?? .distantPast) <= date
            }
            .map { CloudMeetingRecordCodec.recordID(for: $0.meetingID) }
    }

    public func hasOutgoingAttempt(for meetingID: MeetingID) -> Bool {
        snapshot.attempts.contains { $0.meetingID == meetingID }
    }

    public func encodedRecord(
        for recordID: CKRecord.ID,
        at date: Date
    ) throws -> CloudMeetingEncodedRecord? {
        try requireReadyTransport()
        guard let meetingID = Self.meetingID(for: recordID),
              let attempt = snapshot.attempts.first(where: { $0.meetingID == meetingID })
        else { return nil }
        guard attempt.phase != .blocked,
              (attempt.nextRetryAt ?? .distantPast) <= date
        else { return nil }
        let existingRecord = try existingRecord(for: meetingID)
        let encoded = try codec.encodeStagedPayload(
            at: payloadDirectory.appendingPathComponent(attempt.payloadFileName),
            expectedSHA256: attempt.payloadSHA256,
            existingRecord: existingRecord)
        if let assetURL = encoded.assetURL {
            outgoingAssets[meetingID, default: []].append(assetURL)
        }
        return encoded
    }

    /// Removes the ciphertext behind a settled send and any older one for the
    /// same meeting. A newer file stays: CloudKit may still be reading it.
    func settleOutgoingAsset(of record: CKRecord) {
        guard let meetingID = Self.meetingID(for: record.recordID),
              let fileName = CloudMeetingRecordCodec.assetFileName(of: record),
              let assets = outgoingAssets[meetingID],
              let index = assets.firstIndex(where: { $0.lastPathComponent == fileName })
        else { return }
        assets[...index].forEach { try? FileManager.default.removeItem(at: $0) }
        let remaining = Array(assets[(index + 1)...])
        outgoingAssets[meetingID] = remaining.isEmpty ? nil : remaining
    }

    func beginSendCycle() {
        activeSendCycles += 1
    }

    /// The engine only sends inside a cycle, so once the last one ends no
    /// upload is reading these files, even if CloudKit reported no outcome.
    func endSendCycle() {
        activeSendCycles -= 1
        guard activeSendCycles == 0 else { return }
        outgoingAssets.values.joined().forEach { try? FileManager.default.removeItem(at: $0) }
        outgoingAssets = [:]
    }

    public func envelope(from record: CKRecord) throws -> MeetingSyncEnvelope {
        try codec.decode(record)
    }

    /// Removes only the exact generation CloudKit returned. A newer staged
    /// generation survives a late success for its predecessor.
    @discardableResult
    public func completeSend(
        of envelope: MeetingSyncEnvelope,
        savedRecord: CKRecord
    ) throws -> Bool {
        let index = matchingAttemptIndex(for: envelope)
        let preservesConflict = hasBlockingDeferredReplay(for: envelope.meetingID)
        let payloadFileName = preservesConflict
            ? nil
            : index.map { snapshot.attempts[$0].payloadFileName }
        let deferredFiles = index == nil || preservesConflict
            ? []
            : snapshot.deferredReplays
                .filter { $0.meetingID == envelope.meetingID }
                .map(\.payloadFileName)
        try commitSnapshot {
            if !preservesConflict {
                try storeRecordMetadata(savedRecord, meetingID: envelope.meetingID)
            }
            if let currentIndex = matchingAttemptIndex(for: envelope) {
                if preservesConflict {
                    snapshot.attempts[currentIndex].phase = .blocked
                    snapshot.attempts[currentIndex].attemptCount = max(
                        1,
                        snapshot.attempts[currentIndex].attemptCount)
                    snapshot.attempts[currentIndex].nextRetryAt = nil
                    snapshot.attempts[currentIndex].lastFailure = .serverConflict
                } else {
                    snapshot.attempts.remove(at: currentIndex)
                    snapshot.deferredReplays.removeAll {
                        $0.meetingID == envelope.meetingID
                    }
                }
            }
        }
        if let payloadFileName {
            removePayloadFiles([payloadFileName])
        }
        removePayloadFiles(deferredFiles)
        return index != nil
    }

    public func markFailure(
        for envelope: MeetingSyncEnvelope,
        category: CloudSyncFailureCategory,
        serverRetryAfter: TimeInterval?,
        at date: Date
    ) throws {
        guard let index = matchingAttemptIndex(for: envelope) else { return }
        try commitSnapshot {
            snapshot.attempts[index].attemptCount += 1
            snapshot.attempts[index].lastFailure = category
            if category == .terminal {
                snapshot.attempts[index].phase = .blocked
                snapshot.attempts[index].nextRetryAt = nil
            } else {
                snapshot.attempts[index].phase = .retryWaiting
                let delay = retryPolicy.delay(
                    afterAttempt: snapshot.attempts[index].attemptCount,
                    serverRetryAfter: serverRetryAfter)
                snapshot.attempts[index].nextRetryAt = date.addingTimeInterval(delay)
            }
        }
    }

    public func discardAttempt(for meetingID: MeetingID) throws {
        guard let index = snapshot.attempts.firstIndex(where: { $0.meetingID == meetingID }) else {
            return
        }
        let fileName = snapshot.attempts[index].payloadFileName
        try commitSnapshot {
            snapshot.attempts.remove(at: index)
        }
        removePayloadFiles([fileName])
    }

    /// One explicit user retry makes delayed and terminal attempts eligible
    /// now without discarding their exact generation or audit counters.
    @discardableResult
    public func retryPendingAttempts(at date: Date) throws -> Int {
        let indexes = snapshot.attempts.indices.filter {
            snapshot.attempts[$0].phase != .ready
                && !hasBlockingDeferredReplay(
                    for: snapshot.attempts[$0].meetingID)
        }
        guard !indexes.isEmpty else { return 0 }
        try commitSnapshot {
            for index in indexes {
                snapshot.attempts[index].phase = .ready
                snapshot.attempts[index].nextRetryAt = date
                snapshot.attempts[index].lastFailure = nil
            }
        }
        return indexes.count
    }

    /// Removes only this Mac's CloudKit transport state. It does not touch
    /// StorageKit meetings or any encrypted records already present in iCloud.
    public func removeThisDeviceState() throws {
        let payloadFiles = snapshot.attempts.map(\.payloadFileName)
            + snapshot.deferredReplays.map(\.payloadFileName)
        try commitSnapshot {
            snapshot = CloudMeetingSyncSnapshot()
        }
        removePayloadFiles(payloadFiles)
    }
}

extension CloudMeetingSyncStateStore {
    /// Commits transport-side reset for a non-user zone deletion or encrypted
    /// data reset while preserving consent, existing attempts, and engine state.
    public func handleZoneDisappeared(at date: Date = Date()) throws {
        let deferredFiles = snapshot.deferredReplays.map(\.payloadFileName)
        try commitSnapshot {
            snapshot.recordMetadata = []
            snapshot.replayCursors = []
            snapshot.deferredReplays = []
            reopenAttemptsFencedByClearedReplays(at: date)
            if snapshot.pendingZoneReset != .purged {
                snapshot.pendingZoneReset = .deleted
            }
        }
        removePayloadFiles(deferredFiles)
    }

    /// Fails closed after an intentional user purge or unknown deletion reason:
    /// revokes consent, drops remote/engine state and queued uploads, and marks
    /// a durable reset so StorageKit receipts converge even across crashes.
    public func handleZonePurged(at date: Date = Date()) throws {
        let payloadFiles = snapshot.attempts.map(\.payloadFileName)
            + snapshot.deferredReplays.map(\.payloadFileName)
        try commitSnapshot {
            snapshot.consentedAccountFingerprint = nil
            snapshot.consentGrantedAt = nil
            snapshot.initialSeedRequestedAt = nil
            snapshot.initialSeedPreparedAt = nil
            snapshot.initialSeedCompletedAt = nil
            snapshot.initialSeedAccountFingerprint = nil
            snapshot.initialSeedCursorMeetingID = nil
            snapshot.recordMetadata = []
            snapshot.replayCursors = []
            snapshot.deferredReplays = []
            snapshot.attempts = []
            snapshot.engineStateData = nil
            snapshot.awaitingZoneRecreation = false
            snapshot.zonePurgedAt = date
            snapshot.pendingZoneReset = .purged
        }
        removePayloadFiles(payloadFiles)
    }

    public func clearPendingZoneReset() throws {
        guard snapshot.pendingZoneReset != nil else { return }
        try commitSnapshot {
            snapshot.pendingZoneReset = nil
        }
    }

    public func markZoneRecreated() throws {
        guard snapshot.awaitingZoneRecreation else { return }
        try commitSnapshot {
            snapshot.awaitingZoneRecreation = false
        }
    }

    public func replayDecision(
        for envelope: MeetingSyncEnvelope,
        localDeviceID: UUID
    ) throws -> CloudSyncReplayDecision {
        if envelope.sourceDeviceID == localDeviceID { return .ignoreOwnDevice }
        let digest = MeetingSyncEnvelopeCodec.sha256(
            try MeetingSyncEnvelopeCodec.encode(envelope))
        var latestGeneration = 0
        var latestDigest: String?
        if let cursor = replayCursor(for: envelope) {
            latestGeneration = cursor.generation
            latestDigest = cursor.payloadSHA256
        }
        if let deferred = snapshot.deferredReplays.first(where: {
            $0.meetingID == envelope.meetingID
                && $0.sourceDeviceID == envelope.sourceDeviceID
        }) {
            if deferred.generation == latestGeneration,
               let latestDigest,
               deferred.payloadSHA256 != latestDigest {
                throw CloudMeetingTransportError.generationCollision
            }
            if deferred.generation > latestGeneration {
                latestGeneration = deferred.generation
                latestDigest = deferred.payloadSHA256
            }
        }
        guard latestGeneration > 0 else { return .apply }
        if envelope.generation < latestGeneration { return .ignoreStale }
        if envelope.generation == latestGeneration {
            guard digest == latestDigest else {
                throw CloudMeetingTransportError.generationCollision
            }
            return .ignoreDuplicate
        }
        return .apply
    }

    /// Persists a fetched live envelope that StorageKit deferred behind local
    /// unsent work. CKSyncEngine may checkpoint the fetch event immediately;
    /// this protected copy prevents that remote state from disappearing on a
    /// crash before the local attempt reaches a terminal outcome.
    public func stageDeferredReplay(
        _ envelope: MeetingSyncEnvelope,
        from record: CKRecord,
        blocksOutgoing: Bool = false
    ) throws {
        let decoded = try codec.decode(record)
        let decodedPayload = try MeetingSyncEnvelopeCodec.encode(decoded)
        let payload = try MeetingSyncEnvelopeCodec.encode(envelope)
        guard decodedPayload == payload else {
            throw CloudMeetingTransportError.payloadCorrupted
        }
        let digest = MeetingSyncEnvelopeCodec.sha256(payload)
        let prior = snapshot.deferredReplays.first(where: {
            $0.meetingID == envelope.meetingID
                && $0.sourceDeviceID == envelope.sourceDeviceID
        })
        if try refreshMatchingDeferredReplay(
            prior,
            envelope: envelope,
            payloadDigest: digest,
            record: record,
            blocksOutgoing: blocksOutgoing
        ) {
            return
        }
        let fileName = Self.deferredPayloadFileName(for: envelope)
        let fileURL = payloadDirectory.appendingPathComponent(fileName)
        let priorFiles = snapshot.deferredReplays
            .filter { $0.meetingID == envelope.meetingID }
            .map(\.payloadFileName)
        try CloudSyncProtectedFile.write(payload, to: fileURL)
        do {
            try commitSnapshot {
                let wasBlocking = snapshot.deferredReplays.contains {
                    $0.meetingID == envelope.meetingID && $0.blocksOutgoing
                }
                snapshot.deferredReplays.removeAll {
                    $0.meetingID == envelope.meetingID
                }
                snapshot.deferredReplays.append(CloudSyncDeferredReplay(
                    meetingID: envelope.meetingID,
                    sourceDeviceID: envelope.sourceDeviceID,
                    generation: envelope.generation,
                    changedAt: envelope.changedAt,
                    payloadFileName: fileName,
                    payloadSHA256: digest,
                    payloadByteCount: payload.count,
                    blocksOutgoing: blocksOutgoing))
                if blocksOutgoing {
                    blockOutgoingAttempt(for: envelope.meetingID)
                } else if wasBlocking {
                    // Eligible from this envelope's own instant.
                    // The newer generation no longer fences the local send, so
                    // the attempt it fenced must be released with its blocker.
                    // Keeping it blocked leaves no replay to justify the fence.
                    unblockOutgoingAttempt(for: envelope.meetingID, at: envelope.changedAt)
                }
                try storeRecordMetadata(record, meetingID: envelope.meetingID)
            }
        } catch {
            try? FileManager.default.removeItem(at: fileURL)
            throw error
        }
        removePayloadFiles(priorFiles.filter { $0 != fileName })
    }

    public func deferredEnvelope(for meetingID: MeetingID) throws -> MeetingSyncEnvelope? {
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
        return try MeetingSyncEnvelopeCodec.decode(payload)
    }

    public func discardDeferredReplay(for meetingID: MeetingID) throws {
        let files = snapshot.deferredReplays
            .filter { $0.meetingID == meetingID }
            .map(\.payloadFileName)
        guard !files.isEmpty else { return }
        try commitSnapshot {
            snapshot.deferredReplays.removeAll { $0.meetingID == meetingID }
        }
        removePayloadFiles(files)
    }

    public func markReplayApplied(_ envelope: MeetingSyncEnvelope) throws {
        try commitSnapshot {
            try setReplayCursor(envelope)
        }
    }

    public func completeReplay(
        of envelope: MeetingSyncEnvelope,
        from record: CKRecord,
        discardOutgoing: Bool
    ) throws {
        let discardedFileName = discardOutgoing
            ? snapshot.attempts.first(where: { $0.meetingID == envelope.meetingID })?
                .payloadFileName
            : nil
        let deferredFiles = snapshot.deferredReplays
            .filter { $0.meetingID == envelope.meetingID }
            .map(\.payloadFileName)
        try commitSnapshot {
            try setReplayCursor(envelope)
            try storeRecordMetadata(record, meetingID: envelope.meetingID)
            snapshot.deferredReplays.removeAll {
                $0.meetingID == envelope.meetingID
            }
            if discardOutgoing {
                snapshot.attempts.removeAll { $0.meetingID == envelope.meetingID }
            }
        }
        if let discardedFileName {
            removePayloadFiles([discardedFileName])
        }
        removePayloadFiles(deferredFiles)
    }

    public func rememberRecord(_ record: CKRecord) throws {
        guard let meetingID = Self.meetingID(for: record.recordID) else { return }
        try commitSnapshot {
            try storeRecordMetadata(record, meetingID: meetingID)
        }
    }

    public func forgetRecord(_ recordID: CKRecord.ID) throws {
        guard let meetingID = Self.meetingID(for: recordID) else { return }
        try commitSnapshot {
            snapshot.recordMetadata.removeAll { $0.meetingID == meetingID }
        }
    }

    public func persistEngineState(_ state: CKSyncEngine.State.Serialization) throws {
        let encoded = try Self.encoder().encode(state)
        try persistEngineStateData(encoded)
    }

    func persistEngineStateData(_ data: Data) throws {
        try commitSnapshot {
            snapshot.engineStateData = data
        }
    }

    public func restoredEngineState() throws -> CKSyncEngine.State.Serialization? {
        guard let data = snapshot.engineStateData else { return nil }
        return try Self.decoder().decode(CKSyncEngine.State.Serialization.self, from: data)
    }
}

extension CloudMeetingSyncStateStore {
    func commitSnapshot(_ mutation: () throws -> Void) throws {
        let previous = snapshot
        do {
            try mutation()
            try persistSnapshot()
        } catch {
            snapshot = previous
            throw error
        }
    }

    func removePayloadFiles(_ fileNames: [String]) {
        for fileName in fileNames {
            try? FileManager.default.removeItem(
                at: payloadDirectory.appendingPathComponent(fileName))
        }
    }

    func requireReadyTransport() throws {
        guard snapshot.consentedAccountFingerprint != nil else {
            throw CloudMeetingTransportError.consentRequired
        }
        guard snapshot.isTransportReady else {
            throw CloudMeetingTransportError.accountUnavailable
        }
    }

    func requireRequestedInitialSeed() throws {
        try requireReadyTransport()
        guard snapshot.initialSeedState == .requested else {
            throw CloudMeetingTransportError.invalidState(
                "initial seed must be explicitly requested")
        }
    }

    func matchingAttemptIndex(for envelope: MeetingSyncEnvelope) -> Int? {
        snapshot.attempts.firstIndex {
            $0.meetingID == envelope.meetingID
                && $0.sourceDeviceID == envelope.sourceDeviceID
                && $0.generation == envelope.generation
        }
    }

    func replayCursor(for envelope: MeetingSyncEnvelope) -> CloudSyncReplayCursor? {
        snapshot.replayCursors.first {
            $0.meetingID == envelope.meetingID
                && $0.sourceDeviceID == envelope.sourceDeviceID
        }
    }

    func setReplayCursor(_ envelope: MeetingSyncEnvelope) throws {
        let digest = MeetingSyncEnvelopeCodec.sha256(
            try MeetingSyncEnvelopeCodec.encode(envelope))
        snapshot.replayCursors.removeAll {
            $0.meetingID == envelope.meetingID
                && $0.sourceDeviceID == envelope.sourceDeviceID
        }
        snapshot.replayCursors.append(CloudSyncReplayCursor(
            meetingID: envelope.meetingID,
            sourceDeviceID: envelope.sourceDeviceID,
            generation: envelope.generation,
            payloadSHA256: digest))
    }

    func existingRecord(for meetingID: MeetingID) throws -> CKRecord? {
        guard let metadata = snapshot.recordMetadata.first(where: {
            $0.meetingID == meetingID
        }) else { return nil }
        let record = try CloudRecordSystemFieldsCodec.decode(metadata.systemFields)
        guard record.recordType == CloudMeetingRecordCodec.recordType,
              record.recordID == CloudMeetingRecordCodec.recordID(for: meetingID)
        else {
            throw CloudMeetingTransportError.invalidState(
                "record metadata has the wrong identity")
        }
        return record
    }

    func storeRecordMetadata(_ record: CKRecord, meetingID: MeetingID) throws {
        guard record.recordType == CloudMeetingRecordCodec.recordType,
              record.recordID == CloudMeetingRecordCodec.recordID(for: meetingID)
        else {
            throw CloudMeetingTransportError.invalidState(
                "saved record has the wrong identity")
        }
        snapshot.recordMetadata.removeAll { $0.meetingID == meetingID }
        snapshot.recordMetadata.append(CloudSyncRecordMetadata(
            meetingID: meetingID,
            systemFields: CloudRecordSystemFieldsCodec.encode(record)))
        sortSnapshotCollections()
    }

    func persistSnapshot() throws {
        sortSnapshotCollections()
        try Self.validateForCommit(snapshot)
        try CloudSyncProtectedFile.write(Self.encoder().encode(snapshot), to: stateFileURL)
    }

    func sortSnapshotCollections() {
        snapshot.attempts.sort { $0.meetingID.rawValue.uuidString < $1.meetingID.rawValue.uuidString }
        snapshot.deferredReplays.sort {
            $0.meetingID.rawValue.uuidString < $1.meetingID.rawValue.uuidString
        }
        snapshot.replayCursors.sort {
            let left = "\($0.meetingID.rawValue.uuidString).\($0.sourceDeviceID.uuidString)"
            let right = "\($1.meetingID.rawValue.uuidString).\($1.sourceDeviceID.uuidString)"
            return left < right
        }
        snapshot.recordMetadata.sort {
            $0.meetingID.rawValue.uuidString < $1.meetingID.rawValue.uuidString
        }
    }

}
