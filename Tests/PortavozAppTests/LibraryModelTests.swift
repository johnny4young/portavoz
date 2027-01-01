import ApplicationKit
import Foundation
import IntegrationsKit
import Observation
import PortavozCore
import Synchronization
import XCTest

@testable import StorageKit
@testable import portavoz_app

@MainActor
final class LibraryModelTests: XCTestCase {
    func testAgendaAndOpenWorkPublishIndependentlyInEitherArrivalOrder() async {
        for openWorkFirst in [false, true] {
            let fixture = LibraryModelFixture()
            let client = LibraryModelClientFake(fixture: fixture)
            client.agenda = fixture.agenda
            let updates = AsyncStream<LibraryUpdate>.makeStream()
            client.libraryUpdates = updates.stream
            let model = LibraryModel(client: client, searchDelay: .zero)
            let started = expectation(description: "observation started")
            withObservationTracking { _ = model.state.loadPhase } onChange: { started.fulfill() }
            let observation = Task { await model.send(.observeLibrary) }
            defer {
                updates.continuation.finish()
                observation.cancel()
            }
            await fulfillment(of: [started], timeout: 2)
            let sections = openWorkFirst ? Array(fixture.updates().prefix(2).reversed())
                : Array(fixture.updates().prefix(2))
            for (index, section) in sections.enumerated() {
                let changed = expectation(description: "section \(index) published")
                withObservationTracking { _ = model.state } onChange: { changed.fulfill() }
                updates.continuation.yield(section)
                await fulfillment(of: [changed], timeout: 2)
                if index == 0 {
                    XCTAssertEqual(model.state.upcomingToday.isEmpty, openWorkFirst)
                    XCTAssertEqual(model.state.openItems.isEmpty, !openWorkFirst)
                    XCTAssertEqual(model.state.loadPhase, .loading)
                }
            }
            updates.continuation.yield(.trash([]))
            updates.continuation.finish()
            _ = await observation.value
            XCTAssertEqual(model.state.upcomingToday, fixture.agenda.today)
            XCTAssertEqual(model.state.openItems.map(\.item.id), [fixture.actionItem.id])
            XCTAssertEqual(model.state.loadPhase, .loaded)
        }
    }

    func testObservationPublishesOneCompleteSnapshotAndAgenda() async {
        let fixture = LibraryModelFixture()
        let client = LibraryModelClientFake(fixture: fixture)
        client.agenda = fixture.agenda
        let model = LibraryModel(client: client, searchDelay: .zero)

        _ = await model.send(.observeLibrary)

        XCTAssertEqual(model.state.loadPhase, .loaded)
        XCTAssertEqual(model.state.meetings.map(\.id), [fixture.meeting.id])
        XCTAssertEqual(model.state.voiceStrips[fixture.meeting.id], fixture.voiceStrip)
        XCTAssertEqual(model.state.voiceSources[fixture.meeting.id], fixture.voiceSource)
        let page = model.state.pageCast(pickUp: [])
        XCTAssertNotNil(page.strip(for: fixture.meeting.id), "a shown to-do's meeting is recast on the page")
        XCTAssertNotEqual(page.tint(for: fixture.marta, isMe: false, in: fixture.meeting.id), .grey)
        XCTAssertEqual(model.state.openItems.map(\.item.id), [fixture.actionItem.id])
        XCTAssertEqual(model.state.trashed.map(\.meeting.id), [fixture.deleted.meeting.id])
        XCTAssertEqual(model.state.upcomingToday, fixture.agenda.today)
        XCTAssertEqual(model.state.upcomingTomorrow, fixture.agenda.tomorrow)
        XCTAssertTrue(model.state.offerCalendar)
        XCTAssertEqual(client.calls, [.observeLibrary, .agenda])
    }

    func testObservationDistinguishesEmptyDegradedAndUnavailableState() async {
        let fixture = LibraryModelFixture()

        let emptyClient = LibraryModelClientFake(fixture: fixture)
        emptyClient.updates = fixture.updates(includeContent: false)
        let emptyModel = LibraryModel(client: emptyClient, searchDelay: .zero)
        XCTAssertFalse(emptyModel.state.showsNoMeetings, "no empty placeholder before the first read")
        _ = await emptyModel.send(.observeLibrary)
        XCTAssertEqual(emptyModel.state.loadPhase, .empty)
        XCTAssertTrue(emptyModel.state.showsNoMeetings)

        let degradedClient = LibraryModelClientFake(fixture: fixture)
        degradedClient.updates = fixture.updates(meetingFailures: 1)
        let degradedModel = LibraryModel(client: degradedClient, searchDelay: .zero)
        _ = await degradedModel.send(.observeLibrary)
        XCTAssertEqual(degradedModel.state.loadPhase, .degraded(failures: 1))
        XCTAssertEqual(degradedModel.state.meetings.map(\.id), [fixture.meeting.id])
        XCTAssertFalse(degradedModel.state.showsNoMeetings)

        let unavailableClient = LibraryModelClientFake(fixture: fixture)
        unavailableClient.updates = LibrarySection.allCases.map(LibraryUpdate.failed)
        let unavailableModel = LibraryModel(client: unavailableClient, searchDelay: .zero)
        _ = await unavailableModel.send(.observeLibrary)
        XCTAssertEqual(unavailableModel.state.loadPhase, .failed)
        XCTAssertTrue(unavailableModel.state.meetings.isEmpty)
        XCTAssertFalse(unavailableModel.state.showsNoMeetings, "an unreadable store is not an empty library")
    }

    func testLaterObservedSnapshotReplacesEarlierState() async {
        let fixture = LibraryModelFixture()
        let client = LibraryModelClientFake(fixture: fixture)
        client.updates = fixture.updates() + fixture.updates(includeContent: false)
        let model = LibraryModel(client: client, searchDelay: .zero)

        _ = await model.send(.observeLibrary)

        XCTAssertEqual(model.state.loadPhase, .empty)
        XCTAssertTrue(model.state.meetings.isEmpty)
        XCTAssertTrue(model.state.openItems.isEmpty)
        XCTAssertTrue(model.state.trashed.isEmpty)
    }

    func testObservationFailurePreservesLastSnapshotAndMarksItDegraded() async {
        let fixture = LibraryModelFixture()
        let client = LibraryModelClientFake(fixture: fixture)
        client.updates += [.failed(.meetings)]
        let model = LibraryModel(client: client, searchDelay: .zero)

        _ = await model.send(.observeLibrary)

        XCTAssertEqual(model.state.loadPhase, .degraded(failures: 1))
        XCTAssertEqual(model.state.meetings.map(\.id), [fixture.meeting.id])
        XCTAssertEqual(model.state.openItems.map(\.item.id), [fixture.actionItem.id])
    }

    func testSearchTrimsInputAndOwnsLoadedEmptyAndDegradedState() async {
        let fixture = LibraryModelFixture()
        let client = LibraryModelClientFake(fixture: fixture)
        let model = LibraryModel(client: client, searchDelay: .zero)

        _ = await model.send(.queryChanged("  presupuesto  "))
        _ = await model.send(.observeSearch)
        XCTAssertEqual(client.queries, ["presupuesto"])
        XCTAssertEqual(model.state.hits.map(\.segmentID), [fixture.hit.segmentID])
        XCTAssertEqual(model.state.searchPhase, .loaded)

        client.hits = []
        _ = await model.send(.queryChanged("missing"))
        _ = await model.send(.observeSearch)
        XCTAssertEqual(model.state.searchPhase, .empty)

        client.failures = [.search]
        _ = await model.send(.queryChanged("broken"))
        _ = await model.send(.observeSearch)
        XCTAssertTrue(model.state.hits.isEmpty)
        XCTAssertEqual(model.state.searchPhase, .degraded)

        _ = await model.send(.queryChanged("   "))
        _ = await model.send(.observeSearch)
        XCTAssertTrue(model.state.hits.isEmpty)
        XCTAssertEqual(model.state.searchPhase, .idle)
        XCTAssertEqual(client.queries, ["presupuesto", "missing", "broken"])
    }

    func testBriefPreviewIsKeptPerOccurrenceAndSurvivesAFailedRead() async {
        let fixture = LibraryModelFixture()
        let client = LibraryModelClientFake(fixture: fixture)
        let model = LibraryModel(client: client, searchDelay: .zero)

        _ = await model.send(.loadBriefPreview(fixture.eventToday))
        XCTAssertEqual(model.state.briefPreview?.isFor(fixture.eventToday), true)
        XCTAssertNil(model.state.briefPreview?.lines, "no previous occurrence is an empty preview")

        let lines = MeetingBriefLines(
            occurrence: .init(event: fixture.eventToday),
            sourceMeetingID: fixture.meeting.id, preparedAt: fixture.eventToday.startDate, people: [])
        client.briefLines = lines
        _ = await model.send(.loadBriefPreview(fixture.eventToday))
        XCTAssertEqual(model.state.briefPreview?.lines, lines, "a meeting that arrived later is found")

        client.failures = [.briefLines]
        _ = await model.send(.loadBriefPreview(fixture.eventToday))
        XCTAssertEqual(model.state.briefPreview?.lines, lines, "a failed re-read keeps what is shown")

        client.failures = []
        _ = await model.send(.loadBriefPreview(fixture.eventTomorrow))
        XCTAssertEqual(model.state.briefPreview?.isFor(fixture.eventTomorrow), true)
        XCTAssertFalse(model.state.briefPreview?.isFor(fixture.eventToday) ?? true)
    }

    func testLibraryUpdatesBumpTheRevisionTheBriefPreviewRereadsOn() async {
        let fixture = LibraryModelFixture()
        let client = LibraryModelClientFake(fixture: fixture)
        let model = LibraryModel(client: client, searchDelay: .zero)

        _ = await model.send(.observeLibrary)
        XCTAssertEqual(model.state.libraryRevision, 2, "meetings and open items each bump it")

        let today = model.state.todayVoicesRevision
        XCTAssertGreaterThan(today, 0)

        _ = await model.send(.observeLibrary)
        XCTAssertEqual(model.state.libraryRevision, 2, "an update that changes no meeting or to-do does not")
        XCTAssertEqual(model.state.todayVoicesRevision, today, "nor does it re-read today's voices")
    }

    func testPreparingTheHerosBriefReloadsItsPreview() async {
        let fixture = LibraryModelFixture()
        let client = LibraryModelClientFake(fixture: fixture)
        client.agenda = fixture.agenda
        let model = LibraryModel(client: client, searchDelay: .zero)
        _ = await model.send(.refreshAgenda)

        _ = await model.send(.openBrief(fixture.eventToday))

        XCTAssertEqual(
            client.calls.last { $0 != .observeBriefSource(fixture.eventToday.id) }, .briefLines(fixture.eventToday.id))
    }

    func testAChangeThatClearsTheHerosLinesReloadsTheBriefWithoutALibraryChange() async throws {
        let fixture = LibraryModelFixture()
        let client = LibraryModelClientFake(fixture: fixture)
        client.agenda = fixture.agenda
        let model = LibraryModel(client: client, searchDelay: .zero)
        _ = await model.send(.refreshAgenda)
        func lines(_ people: [MeetingBriefLines.Person]) -> MeetingBriefLines {
            MeetingBriefLines(
                occurrence: .init(event: fixture.eventToday), sourceMeetingID: fixture.meeting.id,
                preparedAt: fixture.eventToday.startDate, people: people)
        }
        client.briefLines = lines([])
        _ = await model.send(.loadBriefPreview(fixture.eventToday))
        _ = await model.send(.loadBriefPreview(fixture.eventToday))
        XCTAssertEqual(client.calls.filter { $0 == .observeBriefSource(fixture.eventToday.id) }.count, 1)

        let reads = { client.calls.filter { $0 == .briefLines(fixture.eventToday.id) }.count }
        client.briefSources.continuation.yield(.init(sourceMeetingID: fixture.meeting.id, linesBuiltAt: .now))
        for _ in 0..<20 { await Task.yield() }
        XCTAssertEqual(reads(), 2, "the source the card already shows is not read again")

        let resolved = lines([MeetingBriefLines.Person(
            speakerID: SpeakerID(), personID: nil, isMe: false, label: "S1", displayName: "Ana", lines: [])])
        client.briefLines = resolved
        client.briefSources.continuation.yield(.init(sourceMeetingID: fixture.meeting.id, linesBuiltAt: nil))
        let deadline = ContinuousClock.now.advanced(by: .seconds(2))
        while model.state.briefPreview?.lines != resolved, ContinuousClock.now < deadline { await Task.yield() }
        XCTAssertEqual(model.state.briefPreview?.lines, resolved, "cleared lines are read again")
    }

    func testAFailedBriefSourceObservationIsStartedAgainByTheNextLoad() async {
        let fixture = LibraryModelFixture()
        let client = LibraryModelClientFake(fixture: fixture)
        client.agenda = fixture.agenda
        let model = LibraryModel(client: client, searchDelay: .zero)
        _ = await model.send(.refreshAgenda)
        let observed = { client.calls.filter { $0 == .observeBriefSource(fixture.eventToday.id) }.count }

        _ = await model.send(.loadBriefPreview(fixture.eventToday))
        client.briefSources.continuation.finish(throwing: LibraryModelFailure.briefLines)
        // The failed observation releases itself asynchronously; a busy runner needs more than a few yields.
        let deadline = ContinuousClock.now.advanced(by: .seconds(2))
        repeat {
            for _ in 0..<20 { await Task.yield() }
            _ = await model.send(.loadBriefPreview(fixture.eventToday))
        } while observed() < 2 && ContinuousClock.now < deadline

        XCTAssertEqual(observed(), 2, "an unreadable source stops one observation, not the card's updates")
    }

    func testTodayVoicesReadTodaysAgendaAndSurviveAFailedRead() async {
        let fixture = LibraryModelFixture()
        let client = LibraryModelClientFake(fixture: fixture)
        client.agenda = fixture.agenda
        let model = LibraryModel(client: client, searchDelay: .zero)
        _ = await model.send(.refreshAgenda)

        _ = await model.send(.loadTodayVoices)
        XCTAssertEqual(client.calls.last, .todayVoices(fixture.agenda.today.map(\.id)))
        let loaded = model.state.todayVoices
        XCTAssertNotNil(loaded)

        client.failures = [.todayVoices]
        _ = await model.send(.loadTodayVoices)
        XCTAssertEqual(model.state.todayVoices, loaded, "a failed re-read keeps what is shown")
    }

    func testTheOwnerFilterOutlivesTheViewAndEveryReload() async {
        let model = LibraryModel(client: LibraryModelClientFake(fixture: LibraryModelFixture()), searchDelay: .zero)
        XCTAssertEqual(model.state.todoOwnerFilter, .mine, "Today opens on your own to-dos")
        _ = await model.send(.showTodos(.team))
        _ = await model.send(.observeLibrary)
        _ = await model.send(.loadTodayWork)
        XCTAssertEqual(model.state.todoOwnerFilter, .team)
    }

    func testTodayWorkReadsShownRowsAndKeepsWhatFailed() async {
        let fixture = LibraryModelFixture()
        let client = LibraryModelClientFake(fixture: fixture)
        let model = LibraryModel(client: client, searchDelay: .zero)
        _ = await model.send(.observeLibrary)
        XCTAssertNil(model.state.playbackPositions, "nothing reads unheard before positions load")

        let id = fixture.meeting.id
        let position = MeetingPlaybackPosition(meetingID: id, seconds: 30, isHeard: false, updatedAt: Date())
        let source = OpenItemSource(saidBy: nil, time: 12, owner: nil, dueAt: nil)
        client.todayWork = TodayWork(positions: [id: position], sources: [fixture.actionItem.id: source])
        _ = await model.send(.loadTodayWork)
        XCTAssertEqual(client.calls.last, .todayWork([id], [fixture.actionItem.id]))
        XCTAssertEqual(model.state.playbackPositions?[id], position)
        XCTAssertEqual(model.state.openItemSources[fixture.actionItem.id], source)

        client.todayWork = TodayWork(positions: nil, sources: nil)
        _ = await model.send(.loadTodayWork)
        XCTAssertEqual(model.state.playbackPositions?[id], position, "a failed part keeps what is shown")
        XCTAssertEqual(model.state.openItemSources[fixture.actionItem.id], source)

        client.failures = [.todayWork]
        _ = await model.send(.loadTodayWork)
        XCTAssertEqual(model.state.playbackPositions?[id], position)
    }

    func testEveryToDoTheOwnerFilterCanShowKeepsItsVoiceColour() async {
        let fixture = LibraryModelFixture()
        let client = LibraryModelClientFake(fixture: fixture)
        let row = LibraryMeetingRow(
            meeting: fixture.meeting, voiceStrip: fixture.voiceStrip, voiceSource: fixture.voiceSource)
        let newer = (0..<TodayPickUp.maximumOpenItems).map { index in
            LibraryOpenItem(meetingID: MeetingID(), meetingTitle: "Mine", item: ActionItem(text: "Mine \(index)"))
        }
        client.updates = [.meetings([row], failures: 0), .openItems(newer + [fixture.openItem]), .trash([])]
        let model = LibraryModel(client: client, searchDelay: .zero)
        _ = await model.send(.observeLibrary)

        let page = model.state.pageCast(pickUp: [])
        XCTAssertNotEqual(page.tint(for: fixture.marta, isMe: false, in: fixture.meeting.id), .grey)
    }

    func testTodayWorkWaitsForTheLibrary() async {
        let fixture = LibraryModelFixture()
        let client = LibraryModelClientFake(fixture: fixture)
        let model = LibraryModel(client: client, searchDelay: .zero)
        _ = await model.send(.loadTodayWork)
        XCTAssertFalse(client.calls.contains { if case .todayWork = $0 { true } else { false } })
        XCTAssertNil(model.state.playbackPositions)
    }

    func testPendingAutomationsAreReadOnRefreshOnly() async {
        let fixture = LibraryModelFixture()
        let client = LibraryModelClientFake(fixture: fixture)
        client.pendingAutomations = 2
        client.suggestionsToReview = 4
        let model = LibraryModel(client: client, searchDelay: .zero)

        _ = await model.send(.observeLibrary)
        XCTAssertEqual(model.state.pendingAutomations, 0, "the library observation never waits on the count")
        _ = await model.send(.refreshAutomations)
        XCTAssertEqual(model.state.pendingAutomations, 2)
        XCTAssertEqual(model.state.suggestionsToReview, 4)

        client.pendingAutomations = 0
        client.suggestionsToReview = nil
        _ = await model.send(.refreshAutomations)
        XCTAssertEqual(model.state.pendingAutomations, 0)
        XCTAssertEqual(model.state.suggestionsToReview, 4, "an unreadable count keeps what is shown")

        client.suggestionsToReview = 1
        _ = await model.send(.refreshSuggestions)
        XCTAssertEqual(model.state.suggestionsToReview, 1, "library changes re-read the count alone")
    }

    func testMutationsFlowThroughActionsAndReturnNavigationEffects() async {
        let fixture = LibraryModelFixture()
        let client = LibraryModelClientFake(fixture: fixture)
        let model = LibraryModel(client: client, searchDelay: .zero)

        _ = await model.send(.beginRename(fixture.meeting))
        _ = await model.send(.renameTitleChanged("  Weekly sync  "))
        let rename = try? XCTUnwrap(model.state.rename)
        if let rename {
            _ = await model.send(.confirmRename(rename.meeting, title: rename.title))
        }
        _ = await model.send(.setActionItem(fixture.actionItem.id, done: true))
        let deleteEffect = await model.send(.delete(fixture.meeting.id))
        _ = await model.send(.restore(fixture.deleted.meeting.id))
        _ = await model.send(.purge(fixture.deleted))

        XCTAssertNil(model.state.rename)
        XCTAssertEqual(deleteEffect, .deletedMeeting(fixture.meeting.id))
        XCTAssertTrue(client.calls.contains(.rename("Weekly sync")))
        XCTAssertTrue(client.calls.contains(.setActionItem(fixture.actionItem.id, true)))
        XCTAssertTrue(client.calls.contains(.delete(fixture.meeting.id)))
        XCTAssertTrue(client.calls.contains(.restore(fixture.deleted.meeting.id)))
        XCTAssertTrue(client.calls.contains(.purge(fixture.deleted.meeting.id)))
    }

    func testDegradableMutationFailureIsRecordedWithoutChangingItsEffect() async {
        let fixture = LibraryModelFixture()
        let client = LibraryModelClientFake(fixture: fixture)
        client.failures = [.delete]
        let model = LibraryModel(client: client, searchDelay: .zero)

        let effect = await model.send(.delete(fixture.meeting.id))

        XCTAssertEqual(effect, .deletedMeeting(fixture.meeting.id))
        XCTAssertEqual(model.state.lastActionError, LibraryModelFailure.delete.localizedDescription)
    }

    func testImportOwnsProgressSuccessAndVisibleFailureState() async {
        let fixture = LibraryModelFixture()
        let client = LibraryModelClientFake(fixture: fixture)
        let model = LibraryModel(client: client, searchDelay: .zero)
        let url = URL(fileURLWithPath: "/tmp/meeting.portavoz")

        let effect = await model.send(.importFile(url))

        XCTAssertEqual(effect, .openMeeting(fixture.importedID))
        XCTAssertNil(model.state.importStatus)
        XCTAssertNil(model.state.importError)
        XCTAssertTrue(client.calls.contains(.importFile(url)))

        client.failures = [.importFile]
        let failedEffect = await model.send(.importFile(url))
        XCTAssertNil(failedEffect)
        XCTAssertNil(model.state.importStatus)
        XCTAssertEqual(
            model.state.importError,
            LibraryModelFailure.importFile.localizedDescription)
        _ = await model.send(.dismissImportError)
        XCTAssertNil(model.state.importError)
    }

    func testBatchAudioAndSingleAudioReachQueueInsteadOfBundleImporter() async {
        let client = LibraryModelClientFake(fixture: LibraryModelFixture())
        let model = LibraryModel(client: client)
        let urls = ["Reunión sin puntuación.wav", "Don’t send 2.M4A"].map {
            URL(fileURLWithPath: "/tmp/" + $0)
        }
        let batch = await model.send(.importFiles(urls))
        XCTAssertEqual(batch, .showImportQueue)
        let single = await model.send(.importFile(urls[1]))
        XCTAssertEqual(single, .showImportQueue)
        XCTAssertEqual(client.calls, [.enqueue(urls), .enqueue([urls[1]])])
        XCTAssertNil(model.state.importStatus)
        client.failures = [.enqueue]
        let rejected = await model.send(.importFiles(urls))
        XCTAssertNil(rejected)
        XCTAssertNotNil(model.state.importError)
        XCTAssertNil(model.state.importStatus)
    }

    func testMixedBundlesAndEmptySelectionNeverPartiallyAdmit() async {
        let fixture = LibraryModelFixture()
        let client = LibraryModelClientFake(fixture: fixture)
        let model = LibraryModel(client: client)
        let bundle = URL(fileURLWithPath: "/tmp/a.PORTAVOZ")
        let audio = URL(fileURLWithPath: "/tmp/b.wav")
        for urls in [[], [bundle, audio], [bundle, bundle]] {
            let effect = await model.send(.importFiles(urls))
            XCTAssertNil(effect)
            XCTAssertTrue(client.calls.isEmpty)
        }
        let effect = await model.send(.importFiles([bundle]))
        XCTAssertEqual(effect, .openMeeting(fixture.importedID))
        XCTAssertNil(model.state.importError)
    }

    func testPurgeFailureRemainsVisibleUntilExplicitDismissal() async {
        let fixture = LibraryModelFixture()
        let client = LibraryModelClientFake(fixture: fixture)
        client.failures = [.purge]
        let model = LibraryModel(client: client)
        _ = await model.send(.purge(fixture.deleted))
        XCTAssertEqual(model.state.lastActionError, LibraryModelFailure.purge.localizedDescription)
        _ = await model.send(.dismissActionError)
        XCTAssertNil(model.state.lastActionError)
    }

    func testCalendarAndBriefActionsStayInsideTheFeatureModel() async {
        let fixture = LibraryModelFixture()
        let client = LibraryModelClientFake(fixture: fixture)
        client.agenda = fixture.agenda
        client.brief = fixture.brief
        let model = LibraryModel(client: client, searchDelay: .zero)

        _ = await model.send(.refreshAgenda)
        _ = await model.send(.requestCalendarAccess)
        _ = await model.send(.openBrief(fixture.eventToday))

        XCTAssertTrue(client.calls.contains(.requestCalendarAccess))
        XCTAssertTrue(client.calls.contains(.brief(fixture.eventToday.id)))
        XCTAssertNil(model.state.briefLoading)
        XCTAssertEqual(model.state.brief?.event, fixture.eventToday)
        _ = await model.send(.dismissBrief)
        XCTAssertNil(model.state.brief)
    }

    func testTodayRenameOutlivesItsPopoverAndKeepsTheRefusalVisible() async {
        let fixture = LibraryModelFixture()
        let client = LibraryModelClientFake(fixture: fixture)
        let gate = AsyncStream.makeStream(of: Void.self)
        client.renameGate = gate.stream
        client.renameOutcome = .failure(.alreadyNamed("Ana"))
        let model = LibraryModel(client: client, searchDelay: .zero)
        let target = fixture.renameTarget

        let popover = Task { await model.renameSpeaker(target, to: "Elena") }
        await waitUntil { model.state.speakerRenames[target.id] == .saving }
        popover.cancel()
        gate.continuation.yield()

        await waitUntil { model.state.speakerRenames[target.id] != .saving }
        let message = TodaySpeakerRenameMessages.describe(RenameMeetingSpeakerError.alreadyNamed("Ana"))
        XCTAssertTrue(message.contains("Ana"), message)
        XCTAssertEqual(model.state.speakerRenames[target.id], .failed(message))
        XCTAssertEqual(model.state.lastActionError, message, "a closed popover must not lose the refusal")
        XCTAssertEqual(client.renameRequests, ["S1->Elena"])
    }

    func testTodayRenameSurfacesASummaryThatKeptTheOldLabel() async {
        let fixture = LibraryModelFixture()
        let client = LibraryModelClientFake(fixture: fixture)
        client.renameOutcome = .success(.failed)
        let model = LibraryModel(client: client, searchDelay: .zero)
        let target = fixture.renameTarget

        let outcome = await model.renameSpeaker(target, to: "Elena")

        XCTAssertEqual(outcome, .saved)
        XCTAssertNil(model.state.speakerRenames[target.id])
        XCTAssertEqual(model.state.lastActionError, TodaySpeakerRenameMessages.summaryNotUpdated)
    }

    func testTodayRenameJoinsASaveAlreadyRunningForTheSameRow() async {
        let fixture = LibraryModelFixture()
        let client = LibraryModelClientFake(fixture: fixture)
        let gate = AsyncStream.makeStream(of: Void.self)
        client.renameGate = gate.stream
        let model = LibraryModel(client: client, searchDelay: .zero)
        let target = fixture.renameTarget

        let first = Task { await model.renameSpeaker(target, to: "Elena") }
        await waitUntil { model.state.speakerRenames[target.id] == .saving }
        let second = Task { await model.renameSpeaker(target, to: "Elena") }
        await Task.yield()
        gate.continuation.yield()
        let outcomes = await [first.value, second.value]

        XCTAssertEqual(outcomes, [.saved, .saved])
        XCTAssertEqual(client.renameRequests.count, 1, "a double click saves once")
    }

    func testTodayRenameRefusesADifferentNameWhileASaveIsRunning() async {
        let fixture = LibraryModelFixture()
        let client = LibraryModelClientFake(fixture: fixture)
        let gate = AsyncStream.makeStream(of: Void.self)
        client.renameGate = gate.stream
        let model = LibraryModel(client: client, searchDelay: .zero)
        let target = fixture.renameTarget

        let first = Task { await model.renameSpeaker(target, to: "Elena") }
        await waitUntil { model.state.speakerRenames[target.id] == .saving }
        let second = await model.renameSpeaker(target, to: "Bruno")
        gate.continuation.yield()
        let firstOutcome = await first.value

        XCTAssertEqual(second, .failed(TodaySpeakerRenameMessages.busy), "Bruno is refused, not silently dropped")
        XCTAssertEqual(firstOutcome, .saved)
        XCTAssertEqual(client.renameRequests, ["S1->Elena"])
    }

    func testEndingALibrarySearchCancelsItsSemanticPass() async throws {
        let (lexical, sink) = AsyncThrowingStream<[SearchHit], Error>.makeStream()
        defer { sink.finish() }
        sink.yield([])
        let started = Mutex(false)
        let cancelled = Mutex(false)
        let search = makeApplicationLibrarySearchStream(lexical: lexical) {
            started.withLock { $0 = true }
            try? await Task.sleep(for: .seconds(60))
            cancelled.withLock { $0 = Task.isCancelled }
            return []
        }

        let consumer = Task { for try await _ in search {} }
        await waitUntil { started.withLock { $0 } }
        consumer.cancel()
        await waitUntil { cancelled.withLock { $0 } }
    }

    private func waitUntil(_ condition: () -> Bool) async {
        let deadline = ContinuousClock.now + .seconds(5)
        while !condition(), ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertTrue(condition(), "condition never held")
    }
}

private struct LibraryModelFixture {
    let meeting: Meeting
    let actionItem: ActionItem
    let importedID: MeetingID
    let eventToday: UpcomingEvent
    let eventTomorrow: UpcomingEvent
    let deleted: LibraryTrashItem
    let hit: LibrarySearchHit
    let marta = SpeakerID()

    var renameTarget: TodaySpeakerRenameTarget {
        TodaySpeakerRenameTarget(
            meetingID: meeting.id, meetingTitle: meeting.title, speakerID: marta, label: "S1")
    }

    init() {
        let meeting = Meeting(
            title: "Reunión",
            startedAt: Date(timeIntervalSince1970: 1_789_000_000),
            endedAt: Date(timeIntervalSince1970: 1_789_001_800))
        self.meeting = meeting
        actionItem = ActionItem(text: "Enviar presupuesto")
        importedID = MeetingID()
        eventToday = UpcomingEvent(
            id: "event-today",
            title: "Planning",
            startDate: Date(timeIntervalSince1970: 1_789_010_000),
            attendees: ["Ana"])
        eventTomorrow = UpcomingEvent(
            id: "event-tomorrow",
            title: "Review",
            startDate: Date(timeIntervalSince1970: 1_789_100_000),
            attendees: ["Luis"])
        deleted = LibraryTrashItem(
            meeting: Meeting(
                title: "Deleted",
                startedAt: Date(timeIntervalSince1970: 1_788_000_000)),
            deletedAt: Date(timeIntervalSince1970: 1_789_200_000))
        hit = LibrarySearchHit(
            meetingID: meeting.id,
            meetingTitle: meeting.title,
            segmentID: UUID(),
            snippet: "presupuesto",
            startTime: 12)
    }

    var voiceStrip: VoiceStripColumns {
        let cast = VoiceCast(
            members: [VoiceCast.Member(key: "me", isMe: true, name: "Me", talkSeconds: 1)],
            ordering: .talkShare)
        return VoiceStripColumns(columns: [0, VoiceColumns.silence], tints: [.you], cast: cast)
    }

    var voiceSource: VoiceStripSource {
        VoiceStripSource(columns: MeetingVoiceColumns(
            duration: 60, columns: [0, VoiceColumns.silence],
            voices: [
                MeetingVoiceColumns.Voice(
                    speakerID: marta, isMe: false, label: "S1", displayName: "Marta", personID: nil,
                    talkSeconds: 30, firstHeard: 0)
            ]))
    }

    var openItem: LibraryOpenItem {
        LibraryOpenItem(
            meetingID: meeting.id,
            meetingTitle: meeting.title,
            item: actionItem)
    }

    var agenda: LibraryModel.Agenda {
        LibraryModel.Agenda(
            offerCalendar: true,
            today: [eventToday],
            tomorrow: [eventTomorrow])
    }

    var brief: MeetingBrief {
        MeetingBrief(
            event: eventToday,
            related: [],
            openItems: [],
            whatToKnow: [])
    }

    func updates(
        includeContent: Bool = true,
        meetingFailures: Int = 0
    ) -> [LibraryUpdate] {
        [
            .meetings(
                includeContent
                    ? [LibraryMeetingRow(meeting: meeting, voiceStrip: voiceStrip, voiceSource: voiceSource)]
                    : [],
                failures: meetingFailures),
            .openItems(includeContent ? [openItem] : []),
            .trash(includeContent ? [deleted] : []),
        ]
    }
}

private enum LibraryModelFailure: String, Error, Hashable, LocalizedError, Sendable {
    case search
    case rename
    case setActionItem
    case delete
    case restore
    case importFile
    case enqueue
    case purge
    case briefLines
    case todayVoices
    case todayWork

    var errorDescription: String? { "library-model-\(rawValue)" }
}

private enum LibraryModelCall: Equatable {
    case observeLibrary
    case agenda
    case search(String)
    case rename(String)
    case setActionItem(UUID, Bool)
    case delete(MeetingID)
    case restore(MeetingID)
    case purge(MeetingID)
    case importFile(URL)
    case enqueue([URL])
    case requestCalendarAccess
    case brief(String)
    case briefLines(String)
    case observeBriefSource(String)
    case todayVoices([String])
    case todayWork([MeetingID], [UUID])
}

@MainActor
private final class LibraryModelClientFake: LibraryModelClient {
    var updates: [LibraryUpdate]
    var libraryUpdates: AsyncStream<LibraryUpdate>?
    var hits: [LibrarySearchHit]
    var agenda: LibraryModel.Agenda?
    var brief: MeetingBrief?
    var pendingAutomations = 0
    var todayWork = TodayWork(positions: [:], sources: [:])
    var suggestionsToReview: Int? = 0
    var briefLines: MeetingBriefLines?
    let briefSources = AsyncThrowingStream.makeStream(of: MeetingBriefLines.SourceState?.self)
    var failures: Set<LibraryModelFailure> = []
    var calls: [LibraryModelCall] = []
    var queries: [String] = []
    let importedID: MeetingID
    var renameOutcome: Result<SpeakerRenameSummaryOutcome, RenameMeetingSpeakerError> = .success(.unchanged)
    var renameGate: AsyncStream<Void>?
    var renameRequests: [String] = []

    init(fixture: LibraryModelFixture) {
        updates = fixture.updates()
        hits = [fixture.hit]
        importedID = fixture.importedID
    }

    func observeLibrary() -> AsyncStream<LibraryUpdate> {
        calls.append(.observeLibrary)
        if let libraryUpdates { return libraryUpdates }
        return AsyncStream { continuation in
            for update in updates {
                continuation.yield(update)
            }
            continuation.finish()
        }
    }

    func observeLibrarySearch(
        _ query: String
    ) -> AsyncThrowingStream<[LibrarySearchHit], Error> {
        calls.append(.search(query))
        queries.append(query)
        return stream([hits], failure: failures.contains(.search) ? .search : nil)
    }

    func renameLibraryMeeting(_ meeting: Meeting) throws {
        calls.append(.rename(meeting.title))
        try fail(.rename)
    }

    func setLibraryActionItem(_ id: UUID, done: Bool) throws {
        calls.append(.setActionItem(id, done))
        try fail(.setActionItem)
    }

    func deleteLibraryMeeting(_ id: MeetingID) throws {
        calls.append(.delete(id))
        try fail(.delete)
    }

    func restoreLibraryMeeting(_ id: MeetingID) throws {
        calls.append(.restore(id))
        try fail(.restore)
    }

    func purgeLibraryMeeting(
        _ entry: LibraryTrashItem,
        allowTextOnlyWhenRootUnavailable: Bool
    ) throws -> PurgeMeetingOutcome {
        calls.append(.purge(entry.meeting.id))
        try fail(.purge)
        return .purged
    }

    func enqueueLibraryAudio(_ urls: [URL]) throws {
        calls.append(.enqueue(urls))
        try fail(.enqueue)
    }

    func importLibraryFile(
        _ url: URL,
        progress: @escaping @MainActor (String) -> Void
    ) throws -> MeetingID {
        calls.append(.importFile(url))
        progress("Transcribing…")
        try fail(.importFile)
        return importedID
    }

    func libraryAgenda() -> LibraryModel.Agenda? {
        calls.append(.agenda)
        return agenda
    }

    func requestLibraryCalendarAccess() {
        calls.append(.requestCalendarAccess)
    }

    func buildLibraryBrief(for event: UpcomingEvent) -> MeetingBrief? {
        calls.append(.brief(event.id))
        return brief
    }

    func libraryBriefLines(for event: UpcomingEvent) throws -> MeetingBriefLines? {
        calls.append(.briefLines(event.id))
        try fail(.briefLines)
        return briefLines
    }

    func observeLibraryBriefSource(
        for event: UpcomingEvent
    ) -> AsyncThrowingStream<MeetingBriefLines.SourceState?, Error> {
        calls.append(.observeBriefSource(event.id))
        return briefSources.stream
    }

    func libraryTodayVoices(at now: Date, events: [UpcomingEvent], later: [UpcomingEvent]) throws -> TodayVoices {
        calls.append(.todayVoices(events.map(\.id)))
        try fail(.todayVoices)
        return TodayVoices(
            day: DateInterval(start: now.addingTimeInterval(-3_600), duration: 86_400),
            now: now, meetings: [], events: events, later: later, people: [:])
    }

    func libraryTodayWork(_ request: LoadTodayWork.Request) throws -> TodayWork {
        calls.append(.todayWork(request.meetingIDs, request.itemIDs))
        try fail(.todayWork)
        return todayWork
    }

    func pendingLibraryAutomations() -> Int {
        pendingAutomations
    }

    func librarySuggestionsToReview() -> Int? {
        suggestionsToReview
    }

    func renameLibrarySpeaker(
        meetingID: MeetingID,
        speakerID: SpeakerID,
        expectedLabel: String,
        name: String
    ) async throws -> RenameMeetingSpeakerResult {
        renameRequests.append("\(expectedLabel)->\(name)")
        if let renameGate {
            for await _ in renameGate { break }
        }
        let summary = try renameOutcome.get()
        return RenameMeetingSpeakerResult(
            speaker: Speaker(id: speakerID, meetingID: meetingID, label: expectedLabel, displayName: name),
            summary: summary)
    }

    private func fail(_ failure: LibraryModelFailure) throws {
        if failures.contains(failure) { throw failure }
    }

    private func stream<Element: Sendable>(
        _ values: [Element],
        failure: LibraryModelFailure?
    ) -> AsyncThrowingStream<Element, Error> {
        AsyncThrowingStream { continuation in
            for value in values {
                continuation.yield(value)
            }
            if let failure {
                continuation.finish(throwing: failure)
            } else {
                continuation.finish()
            }
        }
    }
}
