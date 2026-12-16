import Foundation
import GRDB
import PortavozCore
import XCTest

@testable import StorageKit

final class ExportedIssueLinkStorageTests: XCTestCase {
    func testV68MigratesToV69WithExportedIssueLinkSchemaAndAdmitsStatusReceipts() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("portavoz-exported-issue-v69-\(UUID().uuidString)")
        let databaseURL = root.appendingPathComponent("portavoz.sqlite")
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)

        let legacyDB = try DatabaseQueue(path: databaseURL.path)
        try StorageSchema.migrator().migrate(legacyDB, upTo: "v68")
        let meetingID = MeetingID()
        let baseDate = Date(timeIntervalSince1970: 1_780_000_000)
        try await legacyDB.write { db in
            try db.execute(
                sql: """
                    INSERT INTO meeting (
                        id, title, startedAt, retention, visibility, createdAt, updatedAt
                    ) VALUES (?, ?, ?, ?, ?, ?, ?)
                    """,
                arguments: [
                    meetingID.rawValue.uuidString,
                    "Architecture sync",
                    baseDate,
                    try MeetingRecord.encode(.keep),
                    "private",
                    baseDate,
                    baseDate,
                ])
            try db.execute(
                sql: """
                    INSERT INTO dataEgressEvent (
                        id, meetingID, operation, destinationScope, destinationHost,
                        dataClassification, consentSource, providerID, modelID, attemptedAt
                    ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, NULL, ?)
                    """,
                arguments: [
                    UUID().uuidString,
                    meetingID.rawValue.uuidString,
                    DataEgressOperation.createGitHubIssue.rawValue,
                    DataEgressDestinationScope.remote.rawValue,
                    "api.github.com",
                    DataEgressClassification.meetingActionItem.rawValue,
                    DataEgressConsentSource.explicitGitHubIssuePublish.rawValue,
                    "api.github.com",
                    baseDate,
                ])
        }

        let store = try MeetingStore(databaseURL: databaseURL)
        try await store.database.read { db in
            let migrations = try String.fetchAll(
                db, sql: "SELECT identifier FROM grdb_migrations ORDER BY rowid")
            XCTAssertEqual(migrations, (1...StorageSchema.version).map { "v\($0)" })

            let columns = try Set(
                Row.fetchAll(db, sql: "PRAGMA table_info(exportedIssueLink)")
                    .map { $0["name"] as String })
            XCTAssertEqual(columns, [
                "id", "meetingID", "actionItemID", "commitmentID", "provider",
                "externalRef", "issueURL", "remoteState", "remoteStateCheckedAt",
                "exportedAt", "updatedAt",
            ])

            let indexes = try Set(
                Row.fetchAll(db, sql: "PRAGMA index_list(exportedIssueLink)")
                    .map { $0["name"] as String })
            XCTAssertTrue(indexes.contains("exportedIssueLink_on_meetingID"))
            XCTAssertTrue(indexes.contains("exportedIssueLink_on_commitmentID"))
            XCTAssertFalse(indexes.contains("exportedIssueLink_on_actionItemID"))
            XCTAssertFalse(indexes.contains("exportedIssueLink_on_provider_updatedAt"))
            XCTAssertTrue(try Row.fetchAll(db, sql: "PRAGMA foreign_key_check").isEmpty)
        }

        // Existing egress row survived and new status-check egress rows are admitted.
        let statusEvent = DataEgressEvent(
            meetingID: meetingID,
            operation: .checkGitHubIssueStatus,
            destinationScope: .remote,
            destinationHost: "api.github.com",
            dataClassification: .exportedIssueReference,
            consentSource: .explicitIssueStatusCheck,
            providerID: "api.github.com",
            modelID: nil,
            attemptedAt: baseDate.addingTimeInterval(60))
        try await store.recordDataEgressEvent(statusEvent)

        let events = try await store.dataEgressEvents(for: meetingID)
        XCTAssertEqual(events.map(\.operation), [.createGitHubIssue, .checkGitHubIssueStatus])
    }

    func testRecordAndResolveLinksBeforeAndAfterConfirmationPreservesRemoteState() async throws {
        let store = try MeetingStore.inMemory()
        let t0 = Date(timeIntervalSince1970: 1_780_000_000)
        let fixture = try await seedMeetingWithActionItem(
            in: store,
            title: "Launch sync",
            speakerName: "Ana",
            actionItemText: "Ship release checklist",
            segmentStart: 42,
            startedAt: t0)

        let issueURL = try XCTUnwrap(URL(string: "https://github.com/portavoz/app/issues/42"))
        let recorded = try await store.recordExportedIssueLink(ExportedIssueLink(
            meetingID: fixture.meeting.id,
            actionItemID: fixture.item.id,
            provider: .github,
            externalRef: "portavoz/app#42",
            issueURL: issueURL,
            exportedAt: t0.addingTimeInterval(10)))
        XCTAssertNil(recorded.commitmentID)
        XCTAssertEqual(recorded.remoteState, .open)
        XCTAssertNil(recorded.remoteStateCheckedAt)

        // Confirm commitment AFTER export — lookup still resolves via commitmentSource.actionItemID.
        let envelope = try await store.confirmCommitment(
            CommitmentConfirmation(
                title: fixture.item.text,
                assignee: .me,
                dueAt: t0.addingTimeInterval(86_400),
                origin: .generatedActionItem(fixture.item.id)),
            at: t0.addingTimeInterval(20))

        let linksBeforeSync = try await store.exportedIssueLinks(
            forCommitmentIDs: [envelope.commitment.id])
        XCTAssertEqual(linksBeforeSync[envelope.commitment.id]?.map(\.id), [recorded.id])

        // Update remote state; local commitment status stays confirmed.
        let checkedAt = t0.addingTimeInterval(120)
        let updated = try await store.updateExportedIssueRemoteState(
            id: recorded.id,
            remoteState: .closed,
            checkedAt: checkedAt)
        XCTAssertEqual(updated?.remoteState, .closed)
        XCTAssertEqual(updated?.remoteStateCheckedAt, checkedAt)

        let radar = try await store.commitmentRadar(CommitmentRadarQuery(
            dayStart: t0,
            dueSoonEnd: t0.addingTimeInterval(7 * 86_400),
            newSince: t0.addingTimeInterval(-7 * 86_400)))
        XCTAssertEqual(radar.items.first?.commitment.status, .confirmed)

        // Re-recording the same link does NOT wipe cached remoteState / remoteStateCheckedAt.
        let reRecorded = try await store.recordExportedIssueLink(ExportedIssueLink(
            meetingID: fixture.meeting.id,
            actionItemID: fixture.item.id,
            commitmentID: envelope.commitment.id,
            provider: .github,
            externalRef: "portavoz/app#42",
            issueURL: issueURL,
            remoteState: .open,
            remoteStateCheckedAt: nil,
            exportedAt: t0.addingTimeInterval(200)))
        XCTAssertEqual(reRecorded.id, recorded.id)
        XCTAssertEqual(reRecorded.commitmentID, envelope.commitment.id)
        XCTAssertEqual(reRecorded.remoteState, .closed)
        XCTAssertEqual(reRecorded.remoteStateCheckedAt, checkedAt)
        XCTAssertEqual(reRecorded.exportedAt, t0.addingTimeInterval(10))
    }

    func testExportedFollowUpsForMeetingBriefSurfacesRecurringParticipantFollowUpsAndMoments() async throws {
        let store = try MeetingStore.inMemory()
        let base = Date(timeIntervalSince1970: 1_785_000_000)
        let upcomingStart = base.addingTimeInterval(10 * 86_400)

        // Prior meeting 1: overdue open follow-up with Ana (matched via canonical Person).
        let m1 = try await seedMeetingWithActionItem(
            in: store,
            title: "Design review",
            speakerName: "Ana Gomez",
            actionItemText: "Finalize API contract",
            segmentStart: 125,
            startedAt: base)
        let linkedAna = try await store.createPersonAndLink(
            speakerID: m1.speaker.id,
            preferredName: "Ana Gomez",
            source: .manualName)
        let c1 = try await store.confirmCommitment(
            CommitmentConfirmation(
                title: "Finalize API contract",
                assignee: .person(linkedAna.person.id),
                dueAt: upcomingStart.addingTimeInterval(-86_400),
                origin: .generatedActionItem(m1.item.id)),
            at: base.addingTimeInterval(60))
        let l1 = try await store.recordExportedIssueLink(ExportedIssueLink(
            meetingID: m1.meeting.id,
            actionItemID: m1.item.id,
            commitmentID: c1.commitment.id,
            provider: .linear,
            externalRef: "POR-17",
            issueURL: try XCTUnwrap(URL(string: "https://linear.app/acme/issue/POR-17")),
            exportedAt: base.addingTimeInterval(120)))
        try await store.updateExportedIssueRemoteState(
            id: l1.id,
            remoteState: .open,
            checkedAt: base.addingTimeInterval(3_600))

        // Prior meeting 2: recently completed follow-up (within 14 days) with Ana.
        let m2 = try await seedMeetingWithActionItem(
            in: store,
            title: "Sprint check-in",
            speakerName: "Ana Gomez",
            actionItemText: "Publish benchmark results",
            segmentStart: 310,
            startedAt: base.addingTimeInterval(2 * 86_400))
        let c2 = try await store.confirmCommitment(
            CommitmentConfirmation(
                title: "Publish benchmark results",
                assignee: .person(linkedAna.person.id),
                dueAt: nil,
                origin: .generatedActionItem(m2.item.id)),
            at: base.addingTimeInterval(2 * 86_400 + 60))
        _ = try await store.applyCommitmentTransition(
            .complete,
            to: c2.commitment.id,
            eventID: CommitmentEventID(),
            sourceMeetingID: nil,
            evidence: nil,
            at: upcomingStart.addingTimeInterval(-3 * 86_400))
        let l2 = try await store.recordExportedIssueLink(ExportedIssueLink(
            meetingID: m2.meeting.id,
            actionItemID: m2.item.id,
            commitmentID: c2.commitment.id,
            provider: .github,
            externalRef: "acme/core#99",
            issueURL: try XCTUnwrap(URL(string: "https://github.com/acme/core/issues/99")),
            exportedAt: base.addingTimeInterval(2 * 86_400 + 120)))
        try await store.updateExportedIssueRemoteState(
            id: l2.id,
            remoteState: .closed,
            checkedAt: upcomingStart.addingTimeInterval(-2 * 86_400))

        // Unrelated meeting with someone else must NOT appear.
        let m3 = try await seedMeetingWithActionItem(
            in: store,
            title: "Hiring panel",
            speakerName: "Carlos Ruiz",
            actionItemText: "Send interview feedback",
            segmentStart: 88,
            startedAt: base.addingTimeInterval(3 * 86_400))
        let c3 = try await store.confirmCommitment(
            CommitmentConfirmation(
                title: "Send interview feedback",
                assignee: .me,
                dueAt: nil,
                origin: .generatedActionItem(m3.item.id)),
            at: base.addingTimeInterval(3 * 86_400 + 60))
        _ = try await store.recordExportedIssueLink(ExportedIssueLink(
            meetingID: m3.meeting.id,
            actionItemID: m3.item.id,
            commitmentID: c3.commitment.id,
            provider: .github,
            externalRef: "acme/hiring#5",
            issueURL: try XCTUnwrap(URL(string: "https://github.com/acme/hiring/issues/5")),
            exportedAt: base.addingTimeInterval(3 * 86_400 + 120)))

        let followUps = try await store.exportedFollowUpsForMeetingBrief(
            attendees: ["Ana Gomez"],
            relatedMeetingIDs: [],
            before: upcomingStart,
            limit: 8)

        XCTAssertEqual(followUps.map(\.commitmentID), [c1.commitment.id, c2.commitment.id])
        XCTAssertTrue(followUps[0].isOverdue)
        XCTAssertFalse(followUps[0].isDoneLocally)
        XCTAssertEqual(followUps[0].provider, .linear)
        XCTAssertEqual(followUps[0].externalRef, "POR-17")
        XCTAssertEqual(followUps[0].remoteState, .open)
        XCTAssertEqual(followUps[0].evidenceTimestamp, 125)
        XCTAssertEqual(followUps[0].ownerName, "Ana Gomez")

        XCTAssertTrue(followUps[1].isDoneLocally)
        XCTAssertFalse(followUps[1].isOverdue)
        XCTAssertEqual(followUps[1].provider, .github)
        XCTAssertEqual(followUps[1].shortRef, "#99")
        XCTAssertEqual(followUps[1].remoteState, .closed)
        XCTAssertEqual(followUps[1].evidenceTimestamp, 310)

        // Negative limit is safely clamped to 1 rather than SQLite unlimited (-1).
        let clamped = try await store.exportedFollowUpsForMeetingBrief(
            attendees: ["Ana Gomez"],
            relatedMeetingIDs: [],
            before: upcomingStart,
            limit: -5)
        XCTAssertEqual(clamped.count, 1)
    }

    func testRecentlyCompletedCommitmentSurvivesStaleRemoteStateCheck() async throws {
        let store = try MeetingStore.inMemory()
        let base = Date(timeIntervalSince1970: 1_780_000_000)
        let upcomingStart = base.addingTimeInterval(30 * 86_400)

        let meeting = try await seedMeetingWithActionItem(
            in: store,
            title: "Design review",
            speakerName: "Ana Gomez",
            actionItemText: "Ship revised copy",
            segmentStart: 42,
            startedAt: base)
        let ana = try await store.createPersonAndLink(
            speakerID: meeting.speaker.id,
            preferredName: "Ana Gomez",
            source: .manualName)
        let confirmed = try await store.confirmCommitment(
            CommitmentConfirmation(
                title: "Ship revised copy",
                assignee: .person(ana.person.id),
                dueAt: nil,
                origin: .generatedActionItem(meeting.item.id)),
            at: base.addingTimeInterval(60))
        let link = try await store.recordExportedIssueLink(ExportedIssueLink(
            meetingID: meeting.meeting.id,
            actionItemID: meeting.item.id,
            commitmentID: confirmed.commitment.id,
            provider: .github,
            externalRef: "acme/core#77",
            issueURL: try XCTUnwrap(URL(string: "https://github.com/acme/core/issues/77")),
            exportedAt: base.addingTimeInterval(120)))
        // Remote state was last checked 25 days before the upcoming meeting (> 14 day window).
        try await store.updateExportedIssueRemoteState(
            id: link.id,
            remoteState: .open,
            checkedAt: base.addingTimeInterval(5 * 86_400))
        // Completed locally 2 days before the upcoming meeting (inside the 14 day window).
        _ = try await store.applyCommitmentTransition(
            .complete,
            to: confirmed.commitment.id,
            eventID: CommitmentEventID(),
            sourceMeetingID: nil,
            evidence: nil,
            at: upcomingStart.addingTimeInterval(-2 * 86_400))

        let followUps = try await store.exportedFollowUpsForMeetingBrief(
            attendees: ["Ana Gomez"],
            relatedMeetingIDs: [],
            before: upcomingStart,
            limit: 8)
        XCTAssertEqual(followUps.map(\.commitmentID), [confirmed.commitment.id])
        XCTAssertEqual(followUps.map(\.isDoneLocally), [true])
    }

    private func seedMeetingWithActionItem(
        in store: MeetingStore,
        title: String,
        speakerName: String,
        actionItemText: String,
        segmentStart: TimeInterval,
        startedAt: Date
    ) async throws -> (meeting: Meeting, speaker: Speaker, item: ActionItem) {
        let meeting = Meeting(title: title, startedAt: startedAt, language: "en")
        let speaker = Speaker(meetingID: meeting.id, label: "S1", displayName: speakerName)
        let segment = TranscriptSegment(
            meetingID: meeting.id,
            speakerID: speaker.id,
            channel: .system,
            text: "We will \(actionItemText.lowercased()) before launch.",
            startTime: segmentStart,
            endTime: segmentStart + 4,
            isFinal: true)
        let item = ActionItem(text: actionItemText, ownerSpeakerID: speaker.id)
        try await store.save(meeting)
        try await store.save([speaker])
        try await store.save([segment])
        _ = try await store.saveSummary(SummaryDraft(
            meetingID: meeting.id,
            recipeID: "general",
            language: "en",
            markdown: "## Action items",
            actionItems: [item],
            actionItemEvidence: [SummaryActionItemEvidence(
                actionItemID: item.id,
                sourceTranscriptRevision: meeting.transcriptRevision,
                evidenceSegmentIDs: [segment.id])]))
        return (meeting, speaker, item)
    }
}
