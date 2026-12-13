import PortavozCore
import XCTest

@testable import portavoz_app

final class PortavozAppIntentBridgeTests: XCTestCase {
    func testIndexedEntityAttributesKeepSearchMaterialNarrowAndTyped() {
        let startedAt = Date(timeIntervalSince1970: 1_700_000_000)
        let dueAt = Date(timeIntervalSince1970: 1_700_086_400)
        let meeting = PortavozMeetingEntity(
            id: UUID().uuidString,
            title: "Search title",
            dateDescription: "Nov 14, 2023",
            startedAt: startedAt,
            searchableContent: "Capped transcript material")
        let person = PortavozPersonEntity(
            id: UUID().uuidString,
            name: "Ana")
        let commitment = PortavozCommitmentEntity(
            id: UUID().uuidString,
            title: "Send brief",
            dueDescription: "Nov 15, 2023",
            dueAt: dueAt)

        XCTAssertEqual(meeting.attributeSet.title, meeting.title)
        XCTAssertEqual(meeting.attributeSet.contentCreationDate, startedAt)
        XCTAssertEqual(
            meeting.attributeSet.contentDescription,
            meeting.searchableContent)
        XCTAssertEqual(person.attributeSet.title, person.name)
        XCTAssertEqual(commitment.attributeSet.title, commitment.title)
        XCTAssertEqual(commitment.attributeSet.dueDate, dueAt)
        XCTAssertEqual(
            commitment.attributeSet.contentDescription,
            commitment.dueDescription)
    }

    @MainActor
    func testLatestBufferedEntityNavigationWinsAndIsConsumedOnce() async {
        _ = PortavozAppIntentBridge.consumeNavigationRequest()
        PortavozAppIntentBridge.requestNavigation(.meeting(UUID().uuidString))
        PortavozAppIntentBridge.requestNavigation(.commitments)

        XCTAssertEqual(
            PortavozAppIntentBridge.consumeNavigationRequest(),
            .commitments)
        XCTAssertNil(PortavozAppIntentBridge.consumeNavigationRequest())
    }

    @MainActor
    func testEntityNavigationRejectsMalformedTypedIdentifiersToRecoveryRoutes() async {
        XCTAssertEqual(
            PortavozAppDelegate.route(for: .meeting("invalid")),
            .library)
        XCTAssertEqual(
            PortavozAppDelegate.route(for: .person("invalid")),
            .commitments(nil))
        XCTAssertEqual(
            PortavozAppDelegate.route(for: .commitment("invalid")),
            .commitments(nil))
    }

    @MainActor
    func testEntityOpenActionsRevalidateAndPublishEveryExactRoute() async {
        _ = PortavozAppIntentBridge.consumeNavigationRequest()
        let meeting = PortavozMeetingEntity(
            id: UUID().uuidString,
            title: "Stored meeting",
            dateDescription: "Today")
        let person = PortavozPersonEntity(
            id: UUID().uuidString,
            name: "Stored person")
        let commitment = PortavozCommitmentEntity(
            id: UUID().uuidString,
            title: "Stored commitment",
            dueDescription: nil)
        let catalog = StubPortavozAppEntityCatalog(
            meetingValues: [meeting],
            personValues: [person],
            commitmentValues: [commitment])

        _ = await PortavozAppEntityOpenAction.openMeeting(
            meeting,
            catalog: catalog)
        XCTAssertEqual(
            PortavozAppIntentBridge.consumeNavigationRequest(),
            .meeting(meeting.id))

        _ = await PortavozAppEntityOpenAction.showPersonCommitments(
            person,
            catalog: catalog)
        XCTAssertEqual(
            PortavozAppIntentBridge.consumeNavigationRequest(),
            .person(person.id))

        _ = await PortavozAppEntityOpenAction.openCommitment(
            commitment,
            catalog: catalog)
        XCTAssertEqual(
            PortavozAppIntentBridge.consumeNavigationRequest(),
            .commitment(commitment.id))
        XCTAssertNil(PortavozAppIntentBridge.consumeNavigationRequest())
    }

    @MainActor
    func testEntityOpenActionsRecoverFromMissingAndUnreadableCatalogValues() async {
        _ = PortavozAppIntentBridge.consumeNavigationRequest()
        let meeting = PortavozMeetingEntity(
            id: UUID().uuidString,
            title: "Missing meeting",
            dateDescription: "Today")
        let person = PortavozPersonEntity(
            id: UUID().uuidString,
            name: "Missing person")
        let commitment = PortavozCommitmentEntity(
            id: UUID().uuidString,
            title: "Missing commitment",
            dueDescription: nil)
        let missingCatalog = StubPortavozAppEntityCatalog()
        let unreadableCatalog = StubPortavozAppEntityCatalog(shouldFail: true)

        for catalog in [missingCatalog, unreadableCatalog] {
            _ = await PortavozAppEntityOpenAction.openMeeting(
                meeting,
                catalog: catalog)
            XCTAssertEqual(
                PortavozAppIntentBridge.consumeNavigationRequest(),
                .library)

            _ = await PortavozAppEntityOpenAction.showPersonCommitments(
                person,
                catalog: catalog)
            XCTAssertEqual(
                PortavozAppIntentBridge.consumeNavigationRequest(),
                .commitments)

            _ = await PortavozAppEntityOpenAction.openCommitment(
                commitment,
                catalog: catalog)
            XCTAssertEqual(
                PortavozAppIntentBridge.consumeNavigationRequest(),
                .commitments)
        }
        XCTAssertNil(PortavozAppIntentBridge.consumeNavigationRequest())
    }

    @MainActor
    func testPendingRequestCanBeRepublishedAfterServicesBecomeReady() async {
        _ = PortavozAppIntentBridge.consumeStartRecordingRequest()
        var deliveries = 0
        let observer = NotificationCenter.default.addObserver(
            forName: PortavozAppIntentBridge.startRecordingRequested,
            object: nil,
            queue: nil
        ) { _ in
            MainActor.assumeIsolated { deliveries += 1 }
        }
        defer {
            NotificationCenter.default.removeObserver(observer)
            _ = PortavozAppIntentBridge.consumeStartRecordingRequest()
        }

        PortavozAppIntentBridge.requestStartRecording()
        PortavozAppIntentBridge.notifyPendingStartRecordingRequest()

        XCTAssertEqual(deliveries, 2)
        XCTAssertTrue(PortavozAppIntentBridge.consumeStartRecordingRequest())
    }

    @MainActor
    func testStartRecordingIntentHandsOffExactlyOnceInsideItsOwningProcess() async throws {
        // Drain any request left by a failed test before proving one-shot
        // delivery. The bridge is process-scoped by design.
        let savedServices = PortavozAppDelegate.services
        PortavozAppDelegate.services = nil
        PortavozAppIntentBridge.markDatabaseAvailable()
        _ = PortavozAppIntentBridge.consumeStartRecordingRequest()
        var consumptions = 0
        let observer = NotificationCenter.default.addObserver(
            forName: PortavozAppIntentBridge.startRecordingRequested,
            object: nil,
            queue: nil
        ) { _ in
            MainActor.assumeIsolated {
                if PortavozAppIntentBridge.consumeStartRecordingRequest(as: .accepted) {
                    consumptions += 1
                }
            }
        }
        defer {
            NotificationCenter.default.removeObserver(observer)
            PortavozAppIntentBridge.markDatabaseAvailable()
            _ = PortavozAppIntentBridge.consumeStartRecordingRequest()
            PortavozAppDelegate.services = savedServices
        }

        _ = try await StartRecordingIntent().perform()

        XCTAssertEqual(consumptions, 1)
        XCTAssertFalse(
            PortavozAppIntentBridge.consumeStartRecordingRequest(),
            "one invocation must not start a second recording later")
    }

    @MainActor
    func testPendingStopRequestCanBeRepublishedAfterServicesBecomeReady() async {
        _ = PortavozAppIntentBridge.consumeStopRecordingRequest(as: .queued)
        var deliveries = 0
        let observer = NotificationCenter.default.addObserver(
            forName: PortavozAppIntentBridge.stopRecordingRequested,
            object: nil,
            queue: nil
        ) { _ in
            MainActor.assumeIsolated { deliveries += 1 }
        }
        defer {
            NotificationCenter.default.removeObserver(observer)
            _ = PortavozAppIntentBridge.consumeStopRecordingRequest(as: .queued)
        }

        XCTAssertEqual(PortavozAppIntentBridge.requestStopRecording(), .queued)
        PortavozAppIntentBridge.notifyPendingStopRecordingRequest()

        XCTAssertEqual(deliveries, 2)
        XCTAssertTrue(
            PortavozAppIntentBridge.consumeStopRecordingRequest(as: .accepted))
        XCTAssertFalse(
            PortavozAppIntentBridge.consumeStopRecordingRequest(as: .accepted),
            "one request must never be accepted twice")
    }

    @MainActor
    func testStopRecordingIntentReturnsTheDelegateDispositionExactlyOnce() async throws {
        _ = PortavozAppIntentBridge.consumeStopRecordingRequest(as: .queued)
        let observer = NotificationCenter.default.addObserver(
            forName: PortavozAppIntentBridge.stopRecordingRequested,
            object: nil,
            queue: nil
        ) { _ in
            MainActor.assumeIsolated {
                XCTAssertTrue(PortavozAppIntentBridge.consumeStopRecordingRequest(
                    as: .accepted))
            }
        }
        defer {
            NotificationCenter.default.removeObserver(observer)
            _ = PortavozAppIntentBridge.consumeStopRecordingRequest(as: .queued)
        }

        _ = try await StopRecordingIntent().perform()

        XCTAssertFalse(
            PortavozAppIntentBridge.consumeStopRecordingRequest(as: .accepted),
            "perform() must not leave a second stop behind after acceptance")
    }

    @MainActor
    func testStopRecordingDispositionNamesEveryLifecycleRecovery() async {
        XCTAssertEqual(
            PortavozAppDelegate.stopRecordingIntentDisposition(
                for: .idle,
                stopTaskIsRunning: false),
            .noActiveRecording)
        XCTAssertEqual(
            PortavozAppDelegate.stopRecordingIntentDisposition(
                for: .preparing,
                stopTaskIsRunning: false),
            .recordingIsPreparing)
        XCTAssertEqual(
            PortavozAppDelegate.stopRecordingIntentDisposition(
                for: .recording,
                stopTaskIsRunning: false),
            .accepted)
        XCTAssertEqual(
            PortavozAppDelegate.stopRecordingIntentDisposition(
                for: .processing("Saving"),
                stopTaskIsRunning: false),
            .alreadyStopping)
        XCTAssertEqual(
            PortavozAppDelegate.stopRecordingIntentDisposition(
                for: .done(MeetingID()),
                stopTaskIsRunning: false),
            .noActiveRecording)
        XCTAssertEqual(
            PortavozAppDelegate.stopRecordingIntentDisposition(
                for: .failed("Failed"),
                stopTaskIsRunning: false),
            .recoveryRequired)
        XCTAssertEqual(
            PortavozAppDelegate.stopRecordingIntentDisposition(
                for: .recording,
                stopTaskIsRunning: true),
            .alreadyStopping,
            "the in-flight fence must win before another stop can schedule")
    }


    @MainActor
    func testStartRecordingExpiresAtLifetimeBoundaryAndIsNotConsumed() async {
        let savedServices = PortavozAppDelegate.services
        PortavozAppDelegate.services = nil
        PortavozAppIntentBridge.markDatabaseAvailable()
        _ = PortavozAppIntentBridge.consumeStartRecordingRequest()
        let t0: TimeInterval = 10_000
        let ttl = PortavozAppIntentBridge.startRequestLifetime

        var deliveries = 0
        let observer = NotificationCenter.default.addObserver(
            forName: PortavozAppIntentBridge.startRecordingRequested,
            object: nil,
            queue: nil
        ) { _ in
            MainActor.assumeIsolated { deliveries += 1 }
        }
        defer {
            NotificationCenter.default.removeObserver(observer)
            PortavozAppIntentBridge.markDatabaseAvailable()
            _ = PortavozAppIntentBridge.consumeStartRecordingRequest()
            PortavozAppDelegate.services = savedServices
        }

        XCTAssertEqual(PortavozAppIntentBridge.requestStartRecording(uptime: t0), .queued)
        XCTAssertFalse(
            PortavozAppIntentBridge.consumeStartRecordingRequest(
                as: .accepted,
                uptime: t0 + ttl),
            "a start request at the exact TTL boundary must expire")

        deliveries = 0
        XCTAssertEqual(PortavozAppIntentBridge.requestStartRecording(uptime: t0), .queued)
        XCTAssertEqual(deliveries, 1)
        PortavozAppIntentBridge.notifyPendingStartRecordingRequest(uptime: t0 + ttl + 1)
        XCTAssertEqual(deliveries, 1, "expired start must not republish")
        XCTAssertFalse(PortavozAppIntentBridge.consumeStartRecordingRequest(uptime: t0 + ttl + 1))
    }

    @MainActor
    func testStartAndStopRequestsCancelEachOtherSoLatestWins() async {
        let savedServices = PortavozAppDelegate.services
        PortavozAppDelegate.services = nil
        PortavozAppIntentBridge.markDatabaseAvailable()
        _ = PortavozAppIntentBridge.consumeStartRecordingRequest()
        _ = PortavozAppIntentBridge.consumeStopRecordingRequest(as: .queued)
        defer {
            PortavozAppIntentBridge.markDatabaseAvailable()
            _ = PortavozAppIntentBridge.consumeStartRecordingRequest()
            _ = PortavozAppIntentBridge.consumeStopRecordingRequest(as: .queued)
            PortavozAppDelegate.services = savedServices
        }

        let t0: TimeInterval = 10_000
        XCTAssertEqual(PortavozAppIntentBridge.requestStartRecording(uptime: t0), .queued)
        XCTAssertEqual(PortavozAppIntentBridge.requestStopRecording(), .queued)
        XCTAssertFalse(
            PortavozAppIntentBridge.consumeStartRecordingRequest(uptime: t0),
            "stop must cancel a pending start")
        XCTAssertTrue(PortavozAppIntentBridge.consumeStopRecordingRequest(as: .accepted))

        XCTAssertEqual(PortavozAppIntentBridge.requestStopRecording(), .queued)
        XCTAssertEqual(PortavozAppIntentBridge.requestStartRecording(uptime: t0), .queued)
        XCTAssertFalse(
            PortavozAppIntentBridge.consumeStopRecordingRequest(as: .accepted),
            "start must cancel a pending stop")
        XCTAssertTrue(PortavozAppIntentBridge.consumeStartRecordingRequest(uptime: t0))

        // A Start rejected for databaseUnavailable must not cancel an already pending Stop.
        XCTAssertEqual(PortavozAppIntentBridge.requestStopRecording(), .queued)
        PortavozAppIntentBridge.markDatabaseUnavailable()
        XCTAssertEqual(
            PortavozAppIntentBridge.requestStartRecording(uptime: t0),
            .databaseUnavailable)
        XCTAssertTrue(
            PortavozAppIntentBridge.consumeStopRecordingRequest(as: .accepted),
            "a rejected start must not clear a pending stop")
    }

    @MainActor
    func testDatabaseUnavailableClearsAndRejectsStartRecording() async {
        let savedServices = PortavozAppDelegate.services
        PortavozAppDelegate.services = nil
        PortavozAppIntentBridge.markDatabaseAvailable()
        defer {
            PortavozAppIntentBridge.markDatabaseAvailable()
            _ = PortavozAppIntentBridge.consumeStartRecordingRequest()
            PortavozAppDelegate.services = savedServices
        }

        let t0: TimeInterval = 10_000
        XCTAssertEqual(PortavozAppIntentBridge.requestStartRecording(uptime: t0), .queued)
        PortavozAppIntentBridge.markDatabaseUnavailable()
        XCTAssertFalse(
            PortavozAppIntentBridge.consumeStartRecordingRequest(uptime: t0),
            "a failed database open must clear any queued start request")
        XCTAssertEqual(
            PortavozAppIntentBridge.requestStartRecording(uptime: t0),
            .databaseUnavailable)
        XCTAssertFalse(PortavozAppIntentBridge.consumeStartRecordingRequest(uptime: t0))

        PortavozAppIntentBridge.markDatabaseAvailable()
        XCTAssertFalse(
            PortavozAppIntentBridge.consumeStartRecordingRequest(uptime: t0),
            "retrying open later must not trigger an earlier rejected start")
    }

    @MainActor
    func testWaitForStartRecordingResolutionReportsConsumeDatabaseFailureStopAndExpiry() async {
        let savedServices = PortavozAppDelegate.services
        PortavozAppDelegate.services = nil
        PortavozAppIntentBridge.markDatabaseAvailable()
        defer {
            PortavozAppIntentBridge.markDatabaseAvailable()
            _ = PortavozAppIntentBridge.consumeStartRecordingRequest()
            _ = PortavozAppIntentBridge.consumeStopRecordingRequest(as: .queued)
            PortavozAppDelegate.services = savedServices
        }

        // 1. Cold-launch consumption reports actual disposition.
        XCTAssertEqual(PortavozAppIntentBridge.requestStartRecording(), .queued)
        let consumeTask = Task { @MainActor in
            await PortavozAppIntentBridge.waitForStartRecordingResolution(timeout: .seconds(5))
        }
        await Task.yield()
        XCTAssertTrue(PortavozAppIntentBridge.consumeStartRecordingRequest(as: .recoveryRequired))
        let consumedDisposition = await consumeTask.value
        XCTAssertEqual(consumedDisposition, .recoveryRequired)

        // 2. Cold-launch database failure resolves immediately with .databaseUnavailable.
        XCTAssertEqual(PortavozAppIntentBridge.requestStartRecording(), .queued)
        let dbFailTask = Task { @MainActor in
            await PortavozAppIntentBridge.waitForStartRecordingResolution(timeout: .seconds(5))
        }
        await Task.yield()
        PortavozAppIntentBridge.markDatabaseUnavailable()
        let dbFailDisposition = await dbFailTask.value
        XCTAssertEqual(dbFailDisposition, .databaseUnavailable)
        PortavozAppIntentBridge.markDatabaseAvailable()

        // 3. Timeout expires the buffered Start and resolves with .expired.
        XCTAssertEqual(PortavozAppIntentBridge.requestStartRecording(), .queued)
        let expiredDisposition = await PortavozAppIntentBridge.waitForStartRecordingResolution(
            timeout: .milliseconds(30))
        XCTAssertEqual(expiredDisposition, .expired)
        XCTAssertFalse(PortavozAppIntentBridge.consumeStartRecordingRequest())
    }

    @MainActor
    func testStartRecordingDispositionNamesEveryLifecycleState() async {
        XCTAssertEqual(
            PortavozAppDelegate.startRecordingIntentDisposition(
                for: .idle, stopTaskIsRunning: false),
            .accepted)
        XCTAssertEqual(
            PortavozAppDelegate.startRecordingIntentDisposition(
                for: .done(MeetingID()), stopTaskIsRunning: false),
            .accepted)
        XCTAssertEqual(
            PortavozAppDelegate.startRecordingIntentDisposition(
                for: .preparing, stopTaskIsRunning: false),
            .alreadyRecording)
        XCTAssertEqual(
            PortavozAppDelegate.startRecordingIntentDisposition(
                for: .recording, stopTaskIsRunning: false),
            .alreadyRecording)
        XCTAssertEqual(
            PortavozAppDelegate.startRecordingIntentDisposition(
                for: .processing("Saving"), stopTaskIsRunning: false),
            .alreadyStopping)
        XCTAssertEqual(
            PortavozAppDelegate.startRecordingIntentDisposition(
                for: .failed("Failed"), stopTaskIsRunning: false),
            .recoveryRequired)
        XCTAssertEqual(
            PortavozAppDelegate.startRecordingIntentDisposition(
                for: .idle, stopTaskIsRunning: true),
            .alreadyStopping)
    }

    @MainActor
    func testEntityQueriesDuringLaunchWaitForTheOpenedLibrary() async throws {
        PortavozAppEntityCatalogLaunch.markOpening()
        let meeting = PortavozMeetingEntity(
            id: UUID().uuidString, title: "Opened later", dateDescription: "Nov 14, 2023")
        let waiting = Task { @MainActor in
            await PortavozAppEntityCatalogLaunch.catalog(waitingUpTo: .seconds(5))
        }
        await Task.yield()
        PortavozAppEntityCatalogLaunch.publish(StubPortavozAppEntityCatalog(meetingValues: [meeting]))

        let published = await waiting.value
        let catalog = try XCTUnwrap(published)
        let meetings = try await catalog.meetings(identifiers: nil, matching: nil, limit: 1)
        XCTAssertEqual(meetings.map(\.id), [meeting.id])
    }

    @MainActor
    func testEntityQueriesStopWaitingWhenTheLibraryCannotOpenOrTimeOut() async {
        PortavozAppEntityCatalogLaunch.markOpening()
        let expired = await PortavozAppEntityCatalogLaunch.catalog(waitingUpTo: .milliseconds(20))
        XCTAssertNil(expired)

        let waiting = Task { @MainActor in
            await PortavozAppEntityCatalogLaunch.catalog(waitingUpTo: .seconds(5))
        }
        await Task.yield()
        let started = ContinuousClock.now
        PortavozAppEntityCatalogLaunch.markUnavailable()
        let failedWaiter = await waiting.value
        let failedLater = await PortavozAppEntityCatalogLaunch.catalog(waitingUpTo: .seconds(5))
        XCTAssertNil(failedWaiter)
        XCTAssertNil(failedLater)
        XCTAssertLessThan(ContinuousClock.now - started, .seconds(1), "a failed open must not hold queries")
        PortavozAppEntityCatalogLaunch.markOpening()
    }
}

private struct StubPortavozAppEntityCatalog: PortavozAppEntityCatalog {
    enum Failure: Error {
        case unreadable
    }

    var meetingValues: [PortavozMeetingEntity] = []
    var personValues: [PortavozPersonEntity] = []
    var commitmentValues: [PortavozCommitmentEntity] = []
    var shouldFail = false

    func meetings(
        identifiers: [String]?,
        matching: String?,
        limit: Int
    ) async throws -> [PortavozMeetingEntity] {
        _ = (identifiers, matching, limit)
        if shouldFail { throw Failure.unreadable }
        return meetingValues
    }

    func people(
        identifiers: [String]?,
        matching: String?,
        limit: Int
    ) async throws -> [PortavozPersonEntity] {
        _ = (identifiers, matching, limit)
        if shouldFail { throw Failure.unreadable }
        return personValues
    }

    func commitments(
        identifiers: [String]?,
        matching: String?,
        limit: Int
    ) async throws -> [PortavozCommitmentEntity] {
        _ = (identifiers, matching, limit)
        if shouldFail { throw Failure.unreadable }
        return commitmentValues
    }
}
