import ApplicationKit
import Foundation
import IntelligenceKit
import PortavozCore
import StorageKit

/// App-edge adapter from current GRDB summaries and commitments into the
/// storage-independent meeting-preparation contract.
struct AppMeetingBriefLibraryReader: MeetingBriefLibraryReading {
    let store: MeetingStore

    func meetingBriefSummaryMarkdowns(
        for meetingIDs: [MeetingID]
    ) async throws -> [MeetingID: String] {
        try await store.meetingBriefSummaryMarkdowns(for: meetingIDs)
    }

    func openMeetingBriefItems(
        limit: Int
    ) async throws -> [MeetingBrief.OpenItem] {
        try await store.openActionItems(limit: limit).map { open in
            MeetingBrief.OpenItem(
                id: open.item.id,
                meetingID: open.meetingID,
                meetingTitle: open.meetingTitle,
                text: open.item.text)
        }
    }

    func exportedFollowUpsForMeetingBrief(
        attendees: [String],
        relatedMeetingIDs: [MeetingID],
        before date: Date,
        limit: Int
    ) async throws -> [MeetingBrief.ExportedFollowUp] {
        try await store.exportedFollowUpsForMeetingBrief(
            attendees: attendees,
            relatedMeetingIDs: relatedMeetingIDs,
            before: date,
            limit: limit)
    }
}

extension AppMeetingBriefLibraryReader: MeetingBriefSourceRecording {
    func previousMeetingBriefOccurrence(
        eventID: String,
        title: String,
        before date: Date
    ) async throws -> MeetingID? {
        try await store.previousMeetingOccurrence(eventID: eventID, title: title, before: date)
    }

    func recordMeetingBriefSource(
        eventID: String,
        eventStartAt: Date,
        sourceMeetingID: MeetingID?
    ) async throws {
        try await store.recordMeetingBriefSource(
            eventID: eventID,
            eventStartAt: eventStartAt,
            sourceMeetingID: sourceMeetingID)
    }
}

extension AppMeetingBriefLibraryReader: MeetingBriefLinesReading {
    func meetingBriefLines(
        for occurrence: MeetingBriefLines.Occurrence
    ) async throws -> MeetingBriefLines? {
        try await store.meetingBriefLines(for: occurrence)
    }
}

/// Optional Foundation Models synthesis stays behind the application port.
/// Invalid model source indexes cannot escape into presentation.
struct AppOnDeviceMeetingBriefSynthesizer: MeetingBriefSynthesizing {
    func synthesizeMeetingBrief(
        eventTitle: String,
        sources: [MeetingBrief.SynthesisSource]
    ) async throws -> [MeetingBrief.SynthesisPoint] {
        #if canImport(FoundationModels)
        guard #available(macOS 26.0, *),
              FoundationModelSummaryProvider.unavailabilityReason() == nil
        else { return [] }
        let passages = sources.map {
            RAGPassage(
                meetingID: $0.meetingID,
                meetingTitle: $0.meetingTitle,
                timestamp: 0,
                text: $0.overview)
        }
        return await BriefSynthesizer.whatToKnow(
            eventTitle: eventTitle,
            passages: passages
        ).compactMap { point in
            let sourceIndex = point.passageIndex - 1
            guard sources.indices.contains(sourceIndex) else { return nil }
            return MeetingBrief.SynthesisPoint(
                text: point.text,
                sourceIndex: sourceIndex)
        }
        #else
        return []
        #endif
    }
}

/// Disposable app automation never borrows an installed host model. The rest
/// of the real retrieval and artifact pipeline still runs against its private
/// SQLite fixture.
struct UITestMeetingBriefSynthesizer: MeetingBriefSynthesizing {
    func synthesizeMeetingBrief(
        eventTitle: String,
        sources: [MeetingBrief.SynthesisSource]
    ) async throws -> [MeetingBrief.SynthesisPoint] {
        []
    }
}

/// The first standing attempt can fail deterministically so XCUITest proves
/// explicit recovery without timing out, using a provider, or touching TCC.
actor UITestFailOnceStandingBriefPreparer:
    StandingPreMeetingBriefPreparing {
    private let base: any StandingPreMeetingBriefPreparing
    private var hasFailed = false

    init(base: any StandingPreMeetingBriefPreparing) {
        self.base = base
    }

    func prepareStandingPreMeetingBrief(
        for event: UpcomingEvent
    ) async throws -> MeetingBrief {
        guard hasFailed else {
            hasFailed = true
            throw UITestStandingBriefFailure()
        }
        return try await base.prepareStandingPreMeetingBrief(for: event)
    }
}

private struct UITestStandingBriefFailure: Error {}
