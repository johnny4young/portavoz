import CloudKit
import Foundation
@testable import IntegrationsKit
import PortavozCore
import StorageKit
import XCTest

/// Conflict recovery and file ownership for oversized, client-encrypted sends.
final class CloudMeetingSyncEncryptedAssetTests: XCTestCase {
    func testUndecodableServerConflictBacksOffAndKeepsTheLocalEdit() async throws {
        for defect in ServerRecordDefect.allCases {
            let fixture = try await makeFixture()
            defer { fixture.cleanup() }
            let outgoing = try await fixture.encode(at: now)
            let remote = fixture.remoteEnvelope(changedAt: now.addingTimeInterval(1))
            let serverRecord = try fixture.codec.encode(
                remote,
                assetDirectory: fixture.remoteAssets).record
            defect.apply(to: serverRecord)

            let resolution = try await fixture.coordinator.handleFailedRecord(
                outgoing.record,
                error: conflict(with: serverRecord),
                at: now)

            XCTAssertEqual(resolution.category, .serverConflict, "\(defect)")
            XCTAssertTrue(resolution.shouldRetry, "\(defect)")
            let attempts = await fixture.transportStore.currentSnapshot().attempts
            XCTAssertEqual(attempts.map(\.phase), [.retryWaiting], "\(defect)")
            XCTAssertEqual(attempts.map(\.lastFailure), [.serverConflict], "\(defect)")
            XCTAssertEqual(attempts.map(\.nextRetryAt), [now.addingTimeInterval(5)], "\(defect)")
            let readyDuringBackoff = await fixture.transportStore.readyRecordIDs(at: now)
            XCTAssertTrue(readyDuringBackoff.isEmpty, "\(defect)")
            let pending = try await fixture.meetingStore.pendingMeetingSyncChanges()
            XCTAssertEqual(pending.map(\.meetingID), [fixture.meeting.id], "\(defect)")

            // The complete record arrives through fetchChanges and resolves the conflict.
            let fetched = try fixture.codec.encode(
                remote,
                assetDirectory: fixture.remoteAssets).record
            let result = try await fixture.coordinator.handleFetchedRecord(fetched, at: now)
            XCTAssertEqual(
                result,
                .deferred(localGeneration: try XCTUnwrap(pending.first).generation),
                "\(defect)")
            let retried = try await fixture.encode(at: now.addingTimeInterval(5))
            let retriedEnvelope = try await fixture.transportStore.envelope(from: retried.record)
            XCTAssertEqual(retriedEnvelope.sourceDeviceID, localDeviceID, "\(defect)")
        }
    }

    func testEveryFailureOutcomeRemovesItsEncryptedAsset() async throws {
        let codes: [CKError.Code] = [.networkFailure, .permissionFailure, .serverRecordChanged]
        for code in codes {
            let fixture = try await makeFixture()
            defer { fixture.cleanup() }
            let outgoing = try await fixture.encode(at: now)
            XCTAssertEqual(try fixture.encryptedAssets(), [try outgoing.assetName()])

            _ = try await fixture.coordinator.handleFailedRecord(
                outgoing.record,
                error: CKError(code),
                at: now)

            XCTAssertEqual(try fixture.encryptedAssets(), [], "\(code)")
            let attempts = await fixture.transportStore.currentSnapshot().attempts
            XCTAssertEqual(attempts.count, 1, "\(code)")
        }
    }

    func testBlockedCompletionRemovesItsEncryptedAssetAndKeepsTheAttempt() async throws {
        let fixture = try await makeFixture()
        defer { fixture.cleanup() }
        let outgoing = try await fixture.encode(at: now)
        let remote = fixture.remoteEnvelope(changedAt: now.addingTimeInterval(1))
        try await fixture.transportStore.stageDeferredReplay(
            remote,
            from: try fixture.codec.encode(remote, assetDirectory: fixture.remoteAssets).record,
            blocksOutgoing: true)

        try await fixture.coordinator.handleSavedRecord(outgoing.record, at: now)

        XCTAssertEqual(try fixture.encryptedAssets(), [])
        let attempts = await fixture.transportStore.currentSnapshot().attempts
        XCTAssertEqual(attempts.map(\.phase), [.blocked])
    }

    func testSupersededSendKeepsItsFileUntilItsOwnOutcome() async throws {
        let fixture = try await makeFixture()
        defer { fixture.cleanup() }
        let first = try await fixture.encode(at: now)

        var edited = fixture.meeting
        edited.title = "Edited while the first send is uploading"
        try await fixture.meetingStore.save(edited)
        _ = try await fixture.coordinator.stagePendingChanges(at: now)
        XCTAssertEqual(
            try fixture.encryptedAssets(),
            [try first.assetName()],
            "CloudKit may still be reading the superseded send")

        let second = try await fixture.encode(at: now)
        let remainsPending = try await fixture.coordinator.handleSavedRecord(first.record, at: now)
        XCTAssertTrue(remainsPending)
        XCTAssertEqual(try fixture.encryptedAssets(), [try second.assetName()])

        try await fixture.coordinator.handleSavedRecord(second.record, at: now)
        XCTAssertEqual(try fixture.encryptedAssets(), [])
    }

    func testAccountSwitchKeepsAnInFlightAssetUntilTheCycleEnds() async throws {
        let fixture = try await makeFixture()
        defer { fixture.cleanup() }
        await fixture.transportStore.beginSendCycle()
        let outgoing = try await fixture.encode(at: now)

        try await fixture.transportStore.updateAccount(
            status: .available,
            fingerprint: CloudMeetingSyncStateStore.accountFingerprint(
                forCloudRecordName: "icloud-user-b"))
        XCTAssertEqual(try fixture.encryptedAssets(), [try outgoing.assetName()])

        await fixture.transportStore.endSendCycle()
        XCTAssertEqual(try fixture.encryptedAssets(), [])
    }

    func testCycleWithoutRecordOutcomesLeavesNoEncryptedAssets() async throws {
        let fixture = try await makeFixture()
        defer { fixture.cleanup() }
        let recordID = CloudMeetingRecordCodec.recordID(for: fixture.meeting.id)
        let driver = OfflineDriver(
            coordinator: fixture.coordinator,
            recordID: recordID,
            date: now)
        let lifecycle = CloudMeetingSyncLifecycle(
            meetingStore: fixture.meetingStore,
            transportStore: fixture.transportStore,
            localDeviceID: localDeviceID,
            platform: OfflinePlatform(driver: driver))

        let status = await lifecycle.synchronizeNow()

        XCTAssertEqual(status.failure, .synchronizationFailed)
        let encodedCount = await driver.encodedCount
        XCTAssertEqual(encodedCount, 1)
        XCTAssertEqual(try fixture.encryptedAssets(), [])
        let attempts = await fixture.transportStore.currentSnapshot().attempts
        XCTAssertEqual(attempts.map(\.phase), [.ready])
    }

    private let now = Date(timeIntervalSince1970: 1_784_600_000)

    private func conflict(with serverRecord: CKRecord) -> CKError {
        CKError(
            .serverRecordChanged,
            userInfo: [CKRecordChangedErrorServerRecordKey: serverRecord])
    }

    private func makeFixture() async throws -> EncryptedAssetFixture {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("portavoz-cloud-encrypted-asset-tests")
            .appendingPathComponent(UUID().uuidString)
        let codec = CloudMeetingRecordCodec(inlinePayloadLimit: 1)
        let transportStore = try CloudMeetingSyncStateStore(
            rootDirectory: root.appendingPathComponent("transport"),
            codec: codec)
        let fingerprint = CloudMeetingSyncStateStore.accountFingerprint(
            forCloudRecordName: "icloud-user-a")
        try await transportStore.updateAccount(status: .available, fingerprint: fingerprint)
        try await transportStore.grantConsent(forAccountFingerprint: fingerprint, at: now)
        let meetingStore = try MeetingStore.inMemory()
        let meeting = Meeting(title: "Oversized local edit", startedAt: now)
        try await meetingStore.save(meeting)
        let coordinator = CloudMeetingSyncCoordinator(
            meetingStore: meetingStore,
            transportStore: transportStore,
            localDeviceID: localDeviceID)
        _ = try await coordinator.stagePendingChanges(at: now)
        return EncryptedAssetFixture(
            root: root,
            codec: codec,
            meeting: meeting,
            meetingStore: meetingStore,
            transportStore: transportStore,
            coordinator: coordinator)
    }
}

private let localDeviceID = UUID(uuidString: "60000000-0000-0000-0000-000000000001")!

private enum ServerRecordDefect: CaseIterable {
    case assetNotDownloaded
    case unknownFormat

    func apply(to record: CKRecord) {
        switch self {
        case .assetNotDownloaded: record["payloadAsset"] = nil as CKAsset?
        case .unknownFormat: record["formatVersion"] = 99
        }
    }
}

private struct EncryptedAssetFixture {
    let root: URL
    let codec: CloudMeetingRecordCodec
    let meeting: Meeting
    let meetingStore: MeetingStore
    let transportStore: CloudMeetingSyncStateStore
    let coordinator: CloudMeetingSyncCoordinator

    var remoteAssets: URL { root.appendingPathComponent("remote") }

    func encode(at date: Date) async throws -> CloudMeetingEncodedRecord {
        let encoded = try await coordinator.encodedRecord(
            for: CloudMeetingRecordCodec.recordID(for: meeting.id),
            at: date)
        return try XCTUnwrap(encoded)
    }

    func encryptedAssets() throws -> [String] {
        try FileManager.default.contentsOfDirectory(
            atPath: root.appendingPathComponent("transport/payloads").path)
            .filter { $0.hasSuffix(".enc") }
            .sorted()
    }

    func remoteEnvelope(changedAt: Date) -> MeetingSyncEnvelope {
        var remoteMeeting = meeting
        remoteMeeting.title = "Remote edit"
        return MeetingSyncEnvelope(
            meetingID: meeting.id,
            sourceDeviceID: UUID(uuidString: "60000000-0000-0000-0000-000000000002")!,
            generation: 1,
            changedAt: changedAt,
            mutation: .upsert(MeetingSyncAggregate(
                meeting: MeetingSyncTimed(
                    value: remoteMeeting,
                    createdAt: meeting.startedAt,
                    updatedAt: changedAt),
                speakers: [],
                segments: [],
                summaries: [],
                contextItems: [],
                companionCards: [])))
    }

    func cleanup() {
        try? FileManager.default.removeItem(at: root)
    }
}

private extension CloudMeetingEncodedRecord {
    func assetName() throws -> String {
        try XCTUnwrap(assetURL).lastPathComponent
    }
}

/// Hands one record to CloudKit, then fails the whole cycle with no per-record result.
private actor OfflineDriver: CloudMeetingSyncEngineDriving {
    private let coordinator: CloudMeetingSyncCoordinator
    private let recordID: CKRecord.ID
    private let date: Date
    private(set) var encodedCount = 0

    init(coordinator: CloudMeetingSyncCoordinator, recordID: CKRecord.ID, date: Date) {
        self.coordinator = coordinator
        self.recordID = recordID
        self.date = date
    }

    func synchronize() async throws {
        if try await coordinator.encodedRecord(for: recordID, at: date)?.assetURL != nil {
            encodedCount += 1
        }
        throw CloudMeetingSyncPlatformError.synchronizationFailed
    }

    func recoverAllRecords(
        expectedAccountFingerprint: String
    ) async throws -> CloudMeetingRecoveryFetchOutcome {
        _ = expectedAccountFingerprint
        return .completed
    }

    func recoverRecords(for _: [MeetingID], expectedAccountFingerprint _: String) async throws {}

    func cancel() async {}
}

private struct OfflinePlatform: CloudMeetingSyncPlatform {
    let driver: OfflineDriver

    func accountIdentity() async throws -> CloudMeetingSyncAccountIdentity {
        throw CloudMeetingSyncPlatformError.accountCheckFailed
    }

    func makeDriver(
        delegate: CloudMeetingSyncEngineDelegate
    ) async throws -> any CloudMeetingSyncEngineDriving {
        driver
    }
}
