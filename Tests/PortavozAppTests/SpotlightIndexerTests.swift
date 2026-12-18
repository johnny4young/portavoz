import Foundation
import PortavozCore
import Synchronization
import XCTest

@testable import StorageKit
@testable import portavoz_app
@testable import PortavozTestSupport

final class SpotlightIndexerTests: XCTestCase {
    func testExcludingMeetingDeletesItsSpotlightEntityAndReindexes() async throws {
        let store = try await seededStore()
        let meetings = try await store.meetings()
        let meetingID = try XCTUnwrap(meetings.first?.id)
        let backend = SpotlightBackendSpy()
        let indexer = SpotlightIndexer(
            store: store,
            enabled: true,
            backend: backend,
            legacyCleanupState: SpotlightLegacyCleanupStateSpy(),
            indexingLevel: { .titleAndDate },
            debounce: .zero,
            retryDelays: [],
            sleep: { _ in })

        await indexer.requestReindex()
        await indexer.waitUntilIdle()
        var snapshot = await backend.snapshot()
        XCTAssertEqual(snapshot.meetingCounts, [1])
        XCTAssertEqual(snapshot.meetingContentDescriptions, [[""]])

        try await store.setExcludeFromSystemIndex(true, for: meetingID)
        await indexer.deleteMeetingEntity(meetingID)
        await indexer.waitUntilIdle()

        snapshot = await backend.snapshot()
        XCTAssertEqual(snapshot.deletedMeetingIDs, [meetingID])
        XCTAssertEqual(snapshot.meetingCounts.last, 0)
    }

    func testRequestDuringTheFinalStatusIsNotLost() async throws {
        let link = SpotlightIndexerLink()
        let backend = SpotlightBackendSpy()
        let store = try await seededStore()
        let indexer = SpotlightIndexer(
            store: store,
            enabled: true,
            backend: backend,
            legacyCleanupState: SpotlightLegacyCleanupStateSpy(),
            indexingLevel: { link.level },
            debounce: .zero,
            retryDelays: [],
            sleep: { _ in },
            statusChanged: { status, _ in
                guard status == .idle, link.level != .titleAndDate else { return }
                link.level = .titleAndDate
                await link.indexer?.requestReindex()
            })
        link.indexer = indexer

        await indexer.requestReindex()
        await indexer.waitUntilIdle()
        let snapshot = await backend.snapshot()
        XCTAssertEqual(snapshot.replacements, 2, "the lowered level must reach the index")
    }

    func testMeetingExcludedAndIncludedDuringAReplacementIsPublishedAgain() async throws {
        let link = SpotlightIndexerLink()
        let backend = SpotlightBackendSpy()
        let store = try await seededStore()
        let meetings = try await store.meetings()
        let meetingID = try XCTUnwrap(meetings.first?.id)
        let indexer = SpotlightIndexer(
            store: store,
            enabled: true,
            backend: backend,
            legacyCleanupState: SpotlightLegacyCleanupStateSpy(),
            debounce: .zero,
            retryDelays: [],
            sleep: { _ in })
        link.indexer = indexer
        await backend.duringFirstReplacement { await link.indexer?.deleteMeetingEntity(meetingID) }

        await indexer.requestReindex()
        await indexer.waitUntilIdle()
        let snapshot = await backend.snapshot()
        XCTAssertEqual(snapshot.deletedMeetingIDs, [meetingID])
        XCTAssertEqual(snapshot.replacements, 2)
    }

    func testBurstRequestsCoalesceIntoOneProtectedReplacement() async throws {
        let store = try await seededStore()
        let backend = SpotlightBackendSpy()
        let sleeper = SuspendedSpotlightSleep()
        let indexer = SpotlightIndexer(
            store: store,
            enabled: true,
            backend: backend,
            legacyCleanupState: SpotlightLegacyCleanupStateSpy(),
            debounce: .milliseconds(250),
            retryDelays: [],
            sleep: { _ in try await sleeper.sleep() })

        await indexer.requestReindex()
        await sleeper.waitUntilSuspended()
        await indexer.requestReindex()
        await indexer.requestReindex()
        await sleeper.release()
        await indexer.waitUntilIdle()

        let snapshot = await backend.snapshot()
        XCTAssertEqual(snapshot.replacements, 1)
        XCTAssertEqual(snapshot.meetingCounts, [1])
        XCTAssertEqual(snapshot.personCounts, [0])
        XCTAssertEqual(snapshot.commitmentCounts, [0])
        XCTAssertEqual(snapshot.legacyRemovals, 1)
        let status = await indexer.status
        XCTAssertEqual(status, .idle)
    }

    func testMatchingClientStateSkipsReplacementAndCleansLegacyIndexOnceAcrossRequests() async throws {
        let store = try await seededStore()
        let projection = try await store.spotlightIndexSnapshot()
        let backend = SpotlightBackendSpy(
            clientState: SpotlightIndexer.clientState(for: projection))
        let indexer = SpotlightIndexer(
            store: store,
            enabled: true,
            backend: backend,
            legacyCleanupState: SpotlightLegacyCleanupStateSpy(),
            debounce: .zero,
            retryDelays: [],
            sleep: { _ in })

        await indexer.requestReindex()
        await indexer.waitUntilIdle()
        await indexer.requestReindex()
        await indexer.waitUntilIdle()

        let snapshot = await backend.snapshot()
        XCTAssertEqual(snapshot.replacements, 0)
        XCTAssertEqual(snapshot.legacyRemovals, 1)
        let status = await indexer.status
        XCTAssertEqual(status, .idle)
    }

    func testLegacyCleanupFailureRetriesUntilItSucceeds() async throws {
        let store = try await seededStore()
        let projection = try await store.spotlightIndexSnapshot()
        let backend = SpotlightBackendSpy(
            clientState: SpotlightIndexer.clientState(for: projection),
            legacyRemovalFailures: 1)
        let indexer = SpotlightIndexer(
            store: store,
            enabled: true,
            backend: backend,
            legacyCleanupState: SpotlightLegacyCleanupStateSpy(),
            debounce: .zero,
            retryDelays: [.zero],
            sleep: { _ in })

        await indexer.requestReindex()
        await indexer.waitUntilIdle()
        await indexer.requestReindex()
        await indexer.waitUntilIdle()

        let snapshot = await backend.snapshot()
        XCTAssertEqual(snapshot.replacements, 0)
        XCTAssertEqual(snapshot.legacyRemovals, 2)
        let status = await indexer.status
        XCTAssertEqual(status, .idle)
    }

    func testTransientFailureRetriesWithoutLosingPendingWork() async throws {
        let store = try await seededStore()
        let backend = SpotlightBackendSpy(replacementFailures: 2)
        let indexer = SpotlightIndexer(
            store: store,
            enabled: true,
            backend: backend,
            legacyCleanupState: SpotlightLegacyCleanupStateSpy(),
            debounce: .zero,
            retryDelays: [.zero, .zero],
            sleep: { _ in })

        await indexer.requestReindex()
        await indexer.waitUntilIdle()

        let snapshot = await backend.snapshot()
        XCTAssertEqual(snapshot.replacements, 3)
        XCTAssertEqual(snapshot.legacyRemovals, 1)
        let status = await indexer.status
        XCTAssertEqual(status, .idle)
    }

    func testStatusCallbackPublishesEveryPhaseAndExactRetryDate() async throws {
        let store = try await seededStore()
        let backend = SpotlightBackendSpy(replacementFailures: 1)
        let recorder = SpotlightStatusRecorder()
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let indexer = SpotlightIndexer(
            store: store,
            enabled: true,
            backend: backend,
            legacyCleanupState: SpotlightLegacyCleanupStateSpy(),
            debounce: .zero,
            retryDelays: [.seconds(2)],
            now: { now },
            sleep: { _ in },
            statusChanged: { status, retryAt in
                await recorder.record(status, retryAt: retryAt)
            })

        await indexer.requestReindex()
        await indexer.waitUntilIdle()

        let events = await recorder.events
        XCTAssertEqual(events.map(\.status), [
            .scheduled,
            .projecting,
            .publishing,
            .retrying(attempt: 1),
            .scheduled,
            .projecting,
            .publishing,
            .idle,
        ])
        XCTAssertEqual(
            events.compactMap(\.retryAt),
            [now.addingTimeInterval(2)])
    }

    func testExhaustedRetriesRemainVisibleAndANewRequestCanRecover() async throws {
        let store = try await seededStore()
        let backend = SpotlightBackendSpy(replacementFailures: 2)
        let indexer = SpotlightIndexer(
            store: store,
            enabled: true,
            backend: backend,
            legacyCleanupState: SpotlightLegacyCleanupStateSpy(),
            debounce: .zero,
            retryDelays: [.zero],
            sleep: { _ in })

        await indexer.requestReindex()
        await indexer.waitUntilIdle()
        let failedStatus = await indexer.status
        XCTAssertEqual(failedStatus, .failed(attempts: 2))

        await indexer.requestReindex()
        await indexer.waitUntilIdle()

        let snapshot = await backend.snapshot()
        XCTAssertEqual(snapshot.replacements, 3)
        XCTAssertEqual(snapshot.legacyRemovals, 1)
        let recoveredStatus = await indexer.status
        XCTAssertEqual(recoveredStatus, .idle)
    }

    func testSuccessfulLegacyCleanupSurvivesIndexerRecreation() async throws {
        let store = try await seededStore()
        let projection = try await store.spotlightIndexSnapshot()
        let backend = SpotlightBackendSpy(
            clientState: SpotlightIndexer.clientState(for: projection))
        let cleanupState = SpotlightLegacyCleanupStateSpy()

        let first = SpotlightIndexer(
            store: store,
            enabled: true,
            backend: backend,
            legacyCleanupState: cleanupState,
            debounce: .zero,
            retryDelays: [],
            sleep: { _ in })
        await first.requestReindex()
        await first.waitUntilIdle()

        let relaunched = SpotlightIndexer(
            store: store,
            enabled: true,
            backend: backend,
            legacyCleanupState: cleanupState,
            debounce: .zero,
            retryDelays: [],
            sleep: { _ in })
        await relaunched.requestReindex()
        await relaunched.waitUntilIdle()

        let snapshot = await backend.snapshot()
        XCTAssertEqual(snapshot.replacements, 0)
        XCTAssertEqual(snapshot.legacyRemovals, 1)
    }

    func testReconciliationEmitsOnlyMaintenanceIndexBoundaries() async throws {
        let store = try await seededStore()
        let recorder = ResourceWorkloadEventRecorder()
        let indexer = SpotlightIndexer(
            store: store,
            enabled: true,
            backend: SpotlightBackendSpy(),
            legacyCleanupState: SpotlightLegacyCleanupStateSpy(),
            debounce: .zero,
            retryDelays: [],
            telemetry: ResourceWorkloadTelemetry(receiver: recorder.receive),
            sleep: { _ in })

        await indexer.requestReindex()
        await indexer.waitUntilIdle()

        guard case .started(let started) = recorder.events.first,
              case .finished(let finished, let outcome) = recorder.events.last
        else {
            return XCTFail("Expected one matched indexing interval")
        }
        XCTAssertEqual(recorder.events.count, 2)
        XCTAssertEqual(started, finished)
        XCTAssertEqual(
            started.descriptor,
            ResourceWorkloadDescriptor(
                workloadClass: .maintenance,
                kind: .searchIndex,
                operation: .execute))
        XCTAssertEqual(outcome, .completed)
    }

    func testIndexPublishesMeetingsPeopleAndCommitments() async throws {
        let store = try MeetingStore.inMemory()
        let meeting = Meeting(
            title: "Planning",
            startedAt: Date(timeIntervalSince1970: 1_700_000_000))
        let speaker = Speaker(meetingID: meeting.id, label: "S1")
        try await store.save(meeting)
        try await store.save([speaker])
        _ = try await store.createPersonAndLink(
            speakerID: speaker.id,
            preferredName: "Ana",
            source: .manualName)
        _ = try await store.confirmCommitment(
            CommitmentConfirmation(
                title: "Send brief",
                origin: .manual(meetingID: meeting.id)),
            at: Date(timeIntervalSince1970: 1_700_000_100))

        let entityBackend = SpotlightBackendSpy()
        let entityIndexer = SpotlightIndexer(
            store: store,
            enabled: true,
            backend: entityBackend,
            legacyCleanupState: SpotlightLegacyCleanupStateSpy(),
            debounce: .zero,
            retryDelays: [],
            sleep: { _ in })
        await entityIndexer.requestReindex()
        await entityIndexer.waitUntilIdle()

        let entitySnapshot = await entityBackend.snapshot()
        XCTAssertEqual(entitySnapshot.meetingCounts, [1])
        XCTAssertEqual(entitySnapshot.personCounts, [1])
        XCTAssertEqual(entitySnapshot.commitmentCounts, [1])
    }

    func testCorrectionChangesClientStateAndReplacesPublishedMeetingBody() async throws {
        let store = try MeetingStore.inMemory()
        let meeting = Meeting(
            title: "Correction",
            startedAt: Date(timeIntervalSince1970: 1_700_000_000))
        let segment = TranscriptSegment(
            meetingID: meeting.id,
            channel: .system,
            text: "original rollout",
            startTime: 0,
            endTime: 1,
            isFinal: true)
        try await store.save(meeting)
        try await store.save([segment])
        let backend = SpotlightBackendSpy()
        let indexer = SpotlightIndexer(
            store: store,
            enabled: true,
            backend: backend,
            legacyCleanupState: SpotlightLegacyCleanupStateSpy(),
            debounce: .zero,
            retryDelays: [],
            sleep: { _ in })

        await indexer.requestReindex()
        await indexer.waitUntilIdle()
        _ = try await store.appendTranscriptCorrection(TranscriptCorrectionEvent(
            meetingID: meeting.id,
            baseTranscriptRevision: meeting.transcriptRevision,
            targetSegmentIDs: [segment.id],
            kind: .replaceText(text: "corrected deployment", language: "en"),
            sourceDeviceID: UUID(),
            createdAt: Date()))
        await indexer.requestReindex()
        await indexer.waitUntilIdle()

        let snapshot = await backend.snapshot()
        XCTAssertEqual(snapshot.replacements, 2)
        XCTAssertEqual(snapshot.meetingContentDescriptions, [
            ["original rollout"],
            ["corrected deployment"]
        ])
    }

    func testEntityClientStateCoversEveryPublishedProjection() {
        let baseline = Self.clientStateBaseline()
        let meeting = baseline.meetings[0]
        let variants = [
            baseline.replacingMeeting(id: MeetingID()),
            baseline.replacingMeeting(title: "Renamed planning"),
            baseline.replacingMeeting(
                startedAt: meeting.startedAt.addingTimeInterval(1)),
            baseline.replacingMeeting(contentDescription: "Changed search body"),
            baseline.replacingPerson(id: PersonID()),
            baseline.replacingPerson(name: "Ana María"),
            baseline.replacingCommitment(id: CommitmentID()),
            baseline.replacingCommitment(title: "Send revised brief"),
            baseline.replacingCommitmentDueAt(with: nil)
        ]

        let states = ([baseline] + variants).map {
            SpotlightIndexer.clientState(for: $0)
        }
        XCTAssertEqual(Set(states).count, states.count)
        XCTAssertTrue(String(bytes: states[0], encoding: .utf8)?.hasPrefix("app-entities-v1:") == true)
    }

    func testEntityFactoryPreservesIdentityAndSearchAttributes() {
        let meeting = SpotlightDocument(
            meetingID: MeetingID(),
            title: "Planning",
            startedAt: Date(timeIntervalSince1970: 1_700_000_000),
            contentDescription: "Capped searchable body")
        let person = SpotlightPersonDocument(
            personID: PersonID(),
            preferredName: "Ana")
        let commitment = SpotlightCommitmentDocument(
            commitmentID: CommitmentID(),
            title: "Send brief",
            dueAt: Date(timeIntervalSince1970: 1_700_086_400))

        let meetingEntity = SpotlightAppEntityFactory.meeting(meeting)
        let personEntity = SpotlightAppEntityFactory.person(person)
        let commitmentEntity = SpotlightAppEntityFactory.commitment(commitment)

        XCTAssertEqual(meetingEntity.id, meeting.meetingID.rawValue.uuidString)
        XCTAssertEqual(meetingEntity.attributeSet.title, meeting.title)
        XCTAssertEqual(
            meetingEntity.attributeSet.contentDescription,
            meeting.contentDescription)
        XCTAssertEqual(personEntity.id, person.personID.rawValue.uuidString)
        XCTAssertEqual(personEntity.attributeSet.title, person.preferredName)
        XCTAssertEqual(
            commitmentEntity.id,
            commitment.commitmentID.rawValue.uuidString)
        XCTAssertEqual(commitmentEntity.attributeSet.title, commitment.title)
        XCTAssertEqual(commitmentEntity.attributeSet.dueDate, commitment.dueAt)
    }

    private func seededStore() async throws -> MeetingStore {
        let store = try MeetingStore.inMemory()
        try await store.save(Meeting(
            title: "Searchable",
            startedAt: Date(timeIntervalSince1970: 1_700_000_000)))
        return store
    }

    private static func clientStateBaseline() -> SpotlightIndexSnapshot {
        SpotlightIndexSnapshot(
            meetings: [SpotlightDocument(
                meetingID: MeetingID(),
                title: "Planning",
                startedAt: Date(timeIntervalSince1970: 1_700_000_000),
                contentDescription: "Search body")],
            people: [SpotlightPersonDocument(
                personID: PersonID(),
                preferredName: "Ana")],
            commitments: [SpotlightCommitmentDocument(
                commitmentID: CommitmentID(),
                title: "Send brief",
                dueAt: Date(timeIntervalSince1970: 1_700_086_400))])
    }
}

private extension SpotlightIndexSnapshot {
    func replacingMeeting(
        id: MeetingID? = nil,
        title: String? = nil,
        startedAt: Date? = nil,
        contentDescription: String? = nil
    ) -> SpotlightIndexSnapshot {
        let current = meetings[0]
        return SpotlightIndexSnapshot(
            meetings: [SpotlightDocument(
                meetingID: id ?? current.meetingID,
                title: title ?? current.title,
                startedAt: startedAt ?? current.startedAt,
                contentDescription: contentDescription ?? current.contentDescription)],
            people: people,
            commitments: commitments)
    }

    func replacingPerson(
        id: PersonID? = nil,
        name: String? = nil
    ) -> SpotlightIndexSnapshot {
        let current = people[0]
        return SpotlightIndexSnapshot(
            meetings: meetings,
            people: [SpotlightPersonDocument(
                personID: id ?? current.personID,
                preferredName: name ?? current.preferredName)],
            commitments: commitments)
    }

    func replacingCommitment(
        id: CommitmentID? = nil,
        title: String? = nil
    ) -> SpotlightIndexSnapshot {
        let current = commitments[0]
        return SpotlightIndexSnapshot(
            meetings: meetings,
            people: people,
            commitments: [SpotlightCommitmentDocument(
                commitmentID: id ?? current.commitmentID,
                title: title ?? current.title,
                dueAt: current.dueAt)])
    }

    func replacingCommitmentDueAt(with dueAt: Date?) -> SpotlightIndexSnapshot {
        let current = commitments[0]
        return SpotlightIndexSnapshot(
            meetings: meetings,
            people: people,
            commitments: [SpotlightCommitmentDocument(
                commitmentID: current.commitmentID,
                title: current.title,
                dueAt: dueAt)])
    }
}

private actor SpotlightLegacyCleanupStateSpy: SpotlightLegacyCleanupState {
    private var complete = false

    func isComplete() -> Bool { complete }

    func markComplete() {
        complete = true
    }
}

private actor SpotlightStatusRecorder {
    struct Event: Sendable {
        let status: SpotlightIndexer.Status
        let retryAt: Date?
    }

    private(set) var events: [Event] = []

    func record(_ status: SpotlightIndexer.Status, retryAt: Date?) {
        events.append(Event(status: status, retryAt: retryAt))
    }
}

/// Lets a callback reach the indexer that is calling it.
private final class SpotlightIndexerLink: Sendable {
    private let state = Mutex<(SpotlightIndexer?, SpotlightIndexingLevel)>((nil, .summaryAndTranscript))

    var indexer: SpotlightIndexer? {
        get { state.withLock { $0.0 } }
        set { state.withLock { $0.0 = newValue } }
    }

    var level: SpotlightIndexingLevel {
        get { state.withLock { $0.1 } }
        set { state.withLock { $0.1 = newValue } }
    }
}

private actor SpotlightBackendSpy: SpotlightIndexBackend {
    struct Snapshot: Sendable {
        let replacements: Int
        let meetingCounts: [Int]
        let personCounts: [Int]
        let commitmentCounts: [Int]
        let meetingContentDescriptions: [[String]]
        let legacyRemovals: Int
        let deletedMeetingIDs: [MeetingID]
    }

    private var clientState: Data?
    private var remainingReplacementFailures: Int
    private var remainingLegacyRemovalFailures: Int
    private var replacementCount = 0
    private var meetingCounts: [Int] = []
    private var personCounts: [Int] = []
    private var commitmentCounts: [Int] = []
    private var meetingContentDescriptions: [[String]] = []
    private var legacyRemovalCount = 0
    private var deletedMeetingIDs: [MeetingID] = []
    private var firstReplacement: (@Sendable () async -> Void)?

    func duringFirstReplacement(_ action: @escaping @Sendable () async -> Void) {
        firstReplacement = action
    }

    init(
        clientState: Data? = nil,
        replacementFailures: Int = 0,
        legacyRemovalFailures: Int = 0
    ) {
        self.clientState = clientState
        remainingReplacementFailures = replacementFailures
        remainingLegacyRemovalFailures = legacyRemovalFailures
    }

    func lastClientState() async throws -> Data? { clientState }

    func replace(_ snapshot: SpotlightIndexSnapshot, clientState: Data) async throws {
        replacementCount += 1
        meetingCounts.append(snapshot.meetings.count)
        personCounts.append(snapshot.people.count)
        commitmentCounts.append(snapshot.commitments.count)
        meetingContentDescriptions.append(snapshot.meetings.map(\.contentDescription))
        if remainingReplacementFailures > 0 {
            remainingReplacementFailures -= 1
            throw SpotlightBackendSpyError.injectedFailure
        }
        self.clientState = clientState
        if let action = firstReplacement {
            firstReplacement = nil
            await action()
        }
    }

    func deleteMeetingItems(ids: [MeetingID]) async throws {
        deletedMeetingIDs.append(contentsOf: ids)
    }

    func removeLegacyItems() async throws {
        legacyRemovalCount += 1
        if remainingLegacyRemovalFailures > 0 {
            remainingLegacyRemovalFailures -= 1
            throw SpotlightBackendSpyError.injectedFailure
        }
    }

    func snapshot() -> Snapshot {
        Snapshot(
            replacements: replacementCount,
            meetingCounts: meetingCounts,
            personCounts: personCounts,
            commitmentCounts: commitmentCounts,
            meetingContentDescriptions: meetingContentDescriptions,
            legacyRemovals: legacyRemovalCount,
            deletedMeetingIDs: deletedMeetingIDs)
    }
}

private actor SuspendedSpotlightSleep {
    private var released = false
    private var continuations: [CheckedContinuation<Void, Never>] = []

    func sleep() async throws {
        guard !released else { return }
        await withCheckedContinuation { continuation in
            continuations.append(continuation)
        }
    }

    func waitUntilSuspended() async {
        while continuations.isEmpty { await Task.yield() }
    }

    func release() {
        released = true
        let pending = continuations
        continuations.removeAll()
        pending.forEach { $0.resume() }
    }
}

private enum SpotlightBackendSpyError: Error {
    case injectedFailure
}
