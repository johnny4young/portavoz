import Foundation
import PortavozCore
import XCTest

@testable import ApplicationKit
@testable import IntelligenceKit
@testable import StorageKit
@testable import PortavozCLIKit

/// Ask limits retrieval to the dates a question names, and says which ones.
final class AskDateFilterTests: XCTestCase {
    private let profile = SemanticEmbeddingProfile(
        modelIdentifier: "test-model",
        modelRevision: 1,
        vectorDimension: 2,
        pipelineIdentifier: "test-pipe",
        pipelineRevision: 1,
        vectorSchemaVersion: 1)

    private func utcCalendar() -> Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        cal.firstWeekday = 2
        return cal
    }

    private func utcDate(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 12) -> Date {
        utcCalendar().date(from: DateComponents(year: year, month: month, day: day, hour: hour))!
    }

    private func range(_ start: Date, _ end: Date) -> AskDateRange {
        AskDateRange(start: start, end: end)!
    }

    private func ask(_ store: MeetingStore, now: Date) -> AskMeetings {
        var ask = AskMeetings(
            retrieval: LocalAskMeetingRetrieval(store: store, runtime: UnavailableRuntime()),
            answering: FakeAnswering())
        ask.now = { now }
        ask.calendar = utcCalendar()
        return ask
    }

    private struct FakeAnswering: AskMeetingAnswering, AskNoteAnswering {
        func answer(question: String, citations: [AskCitation]) async throws -> String? {
            citations.isEmpty ? nil : "Grounded answer [1]."
        }
        func answer(question: String, citations: [AskNoteCitation]) async throws -> String? {
            nil
        }
    }

    private struct UnavailableRuntime: SemanticEmbeddingRuntimeClient {
        var hasAvailableAssets: Bool { get async { false } }
        func semanticEmbeddingProfile() async -> SemanticEmbeddingProfile? { nil }
        func prepare(allowAssetDownload: Bool) async throws {}
        func withPreparedEmbedding<Result: Sendable>(
            allowAssetDownload: Bool,
            operation: @Sendable (any SemanticTextEmbedding) async throws -> Result
        ) async throws -> Result {
            throw CancellationError()
        }
    }

    func testThisWeekIsNotAnsweredFromAnOldMeeting() async throws {
        let store = try MeetingStore.inMemory()
        let old = Meeting(title: "Summer", startedAt: utcDate(2026, 7, 1), language: "en")
        let current = Meeting(title: "Sprint", startedAt: utcDate(2026, 12, 29), language: "en")
        try await store.save(old)
        try await store.save(current)
        func segment(_ meeting: Meeting, _ text: String) -> TranscriptSegment {
            TranscriptSegment(
                meetingID: meeting.id, channel: .microphone, text: text, startTime: 1, endTime: 2, isFinal: true)
        }
        try await store.save([
            segment(old, "What did I commit to this week? Pricing."),
            segment(current, "I will send the pricing report on Friday.")
        ])
        let ask = ask(store, now: utcDate(2026, 12, 30))

        for question in ["What did I commit to this week?", "What did we say about pricing this week?", "¿A qué me comprometí esta semana?"] {
            let answer = try await ask.answer(question, source: .library)
            XCTAssertEqual(Set(answer.citations.map(\.meetingID)), [current.id], question)
            XCTAssertEqual(answer.dateRange, range(utcDate(2026, 12, 28, 0), utcDate(2027, 1, 4, 0)))
        }
        let empty = try await ask.answer("What did we say last month?", source: .library)
        XCTAssertTrue(empty.citations.isEmpty)
        XCTAssertNotNil(empty.dateRange, "an empty range is disclosed, never widened")

        let everywhere = try await ask.answer("What did we say about pricing this week?", source: .library, dates: .allDates, onEvidence: { _ in }, onAnswer: { _ in })
        XCTAssertEqual(Set(everywhere.citations.map(\.meetingID)), [old.id, current.id])
        XCTAssertNil(everywhere.dateRange)
        let tool = try XCTUnwrap(
            MeetingToolbox.tools(library: QueryMeetingLibrary(reader: ToolboxReaderFake()), ask: ask).first { $0.name == "ask" })
        let question = #""question":"What did we say about pricing this week?""#
        let filtered = try await tool.handler(Data("{\(question)}".utf8))
        XCTAssertTrue(filtered.hasPrefix("Date filter: 2026-12-2"), filtered)
        XCTAssertFalse(filtered.contains("Summer"))
        let wide = try await tool.handler(Data("{\(question),\"all_dates\":true}".utf8))
        XCTAssertTrue(wide.contains("Summer"), wide)
        XCTAssertFalse(wide.contains("Date filter"))
        XCTAssertTrue(tool.description.contains("all_dates"))
        let undated = try await ask.answer("Who talked about pricing?", source: .library)
        XCTAssertEqual(Set(undated.citations.map(\.meetingID)), [old.id, current.id])
        XCTAssertNil(undated.dateRange)
        // "Today" inside one chosen meeting must not hide that meeting.
        let oneMeeting = try await ask.answer("What did we say about pricing today?", source: .meeting(old.id))
        XCTAssertEqual(oneMeeting.citations.map(\.meetingID), [old.id])
        XCTAssertNil(oneMeeting.dateRange)
    }

    func testLexicalAndSemanticSearchStayInsideTheRangeInEveryLane() async throws {
        let store = try MeetingStore.inMemory()

        let oldMeeting = Meeting(title: "Old Meeting", startedAt: utcDate(2026, 6, 10), endedAt: utcDate(2026, 6, 10, 13), language: "en")
        let curMeeting = Meeting(title: "Current Meeting", startedAt: utcDate(2026, 12, 29), endedAt: utcDate(2026, 12, 29, 13), language: "en")
        try await store.save(oldMeeting)
        try await store.save(curMeeting)

        let oldSeg = TranscriptSegment(meetingID: oldMeeting.id, channel: .microphone, text: "I commit to alpha roadmap.", startTime: 10, endTime: 20, isFinal: true)
        let curAccepted = TranscriptSegment(meetingID: curMeeting.id, channel: .microphone, text: "I commit to beta launch.", startTime: 10, endTime: 20, isFinal: true)
        let curReplaced = TranscriptSegment(meetingID: curMeeting.id, channel: .microphone, text: "Placeholder line.", startTime: 30, endTime: 40, isFinal: true)
        let curSplit = TranscriptSegment(meetingID: curMeeting.id, channel: .microphone, text: "First part and second part.", startTime: 50, endTime: 60, isFinal: true)
        let curMergeA = TranscriptSegment(meetingID: curMeeting.id, channel: .microphone, text: "Merge first.", startTime: 70, endTime: 75, isFinal: true)
        let curMergeB = TranscriptSegment(meetingID: curMeeting.id, channel: .microphone, text: "Merge second.", startTime: 75, endTime: 80, isFinal: true)
        let curDeleted = TranscriptSegment(meetingID: curMeeting.id, channel: .microphone, text: "I commit to deleted ghost.", startTime: 90, endTime: 95, isFinal: true)
        try await store.save([oldSeg, curAccepted, curReplaced, curSplit, curMergeA, curMergeB, curDeleted])
        let deletedAt = utcDate(2026, 12, 29, 16)
        try await store.database.write { db in
            try db.execute(
                sql: "UPDATE segment SET deletedAt = ? WHERE id = ?",
                arguments: [deletedAt, curDeleted.id.uuidString])
        }

        // Apply replaceText and split corrections inside current week.
        let deviceID = UUID()
        let replaceEvent = TranscriptCorrectionEvent(
            id: UUID(), meetingID: curMeeting.id, baseTranscriptRevision: 0,
            targetSegmentIDs: [curReplaced.id],
            kind: .replaceText(text: "I commit to gamma pricing.", language: "en"),
            sourceDeviceID: deviceID, createdAt: utcDate(2026, 12, 29, 14))
        _ = try await store.appendTranscriptCorrection(replaceEvent)
        let splitEvent = TranscriptCorrectionEvent(
            id: UUID(), meetingID: curMeeting.id, baseTranscriptRevision: 0,
            targetSegmentIDs: [curSplit.id],
            kind: .split([
                TranscriptCorrectionPart(text: "I commit to delta docs.", speakerID: nil, language: "en", startTime: 50, endTime: 55),
                TranscriptCorrectionPart(text: "We ship delta Friday.", speakerID: nil, language: "en", startTime: 55, endTime: 60),
            ]),
            sourceDeviceID: deviceID, createdAt: utcDate(2026, 12, 29, 15))
        _ = try await store.appendTranscriptCorrection(splitEvent)
        let mergeEvent = TranscriptCorrectionEvent(
            id: UUID(), meetingID: curMeeting.id, baseTranscriptRevision: 0,
            targetSegmentIDs: [curMergeA.id, curMergeB.id],
            kind: .merge(replacementText: "I commit to epsilon merge.", language: "en"),
            sourceDeviceID: deviceID, createdAt: utcDate(2026, 12, 29, 16))
        _ = try await store.appendTranscriptCorrection(mergeEvent)

        // Seed embeddings for old + current (accepted, corrected, structural).
        let curVecs = try await store.database.read { db in
            try String.fetchAll(db, sql: "SELECT resultID FROM transcriptStructuralSearchRow WHERE meetingID = ?", arguments: [curMeeting.id.rawValue.uuidString])
        }
        let fingerprint = profile.fingerprint
        try await store.database.write { db in
            let blob = MeetingStore.blob(from: [1, 0])
            try db.execute(sql: "UPDATE segment SET embedding = ?, embeddingFingerprint = ? WHERE id = ?", arguments: [blob, fingerprint, curAccepted.id.uuidString])
            try db.execute(sql: "UPDATE segment SET embedding = ?, embeddingFingerprint = ? WHERE id = ?", arguments: [blob, fingerprint, oldSeg.id.uuidString])
            try db.execute(sql: "UPDATE segmentCorrectedText SET embedding = ?, embeddingFingerprint = ? WHERE segmentID = ?", arguments: [blob, fingerprint, curReplaced.id.uuidString])
            for rid in curVecs {
                try db.execute(sql: "UPDATE transcriptStructuralSearchRow SET embedding = ?, embeddingFingerprint = ? WHERE resultID = ?", arguments: [blob, fingerprint, rid])
            }
        }

        // Warm unfiltered semantic vector pack cache first.
        let warmHits = try await store.searchSemantic([1, 0], profile: profile, limit: 10)
        XCTAssertTrue(warmHits.contains(where: { $0.meetingID == oldMeeting.id }))
        XCTAssertTrue(warmHits.allSatisfy { $0.meetingStartedAt != nil })

        let thisWeek = range(utcDate(2026, 12, 28, 0), utcDate(2027, 1, 4, 0))

        let lexicalHits = try await store.search("commit", limit: 10, requireAll: false, dateRange: thisWeek)
        XCTAssertEqual(Set(lexicalHits.map(\.meetingID)), [curMeeting.id])
        XCTAssertTrue(lexicalHits.contains(where: { $0.text.contains("beta launch") }))
        XCTAssertTrue(lexicalHits.contains(where: { $0.text.contains("gamma pricing") }))
        XCTAssertTrue(lexicalHits.contains(where: { $0.text.contains("delta docs") }))
        XCTAssertTrue(lexicalHits.contains(where: { $0.text.contains("epsilon merge") }))
        XCTAssertFalse(lexicalHits.contains(where: { $0.text.contains("deleted ghost") }))
        XCTAssertTrue(lexicalHits.allSatisfy { $0.meetingStartedAt != nil })

        let semanticHits = try await store.searchSemantic([1, 0], profile: profile, limit: 10, dateRange: thisWeek)
        XCTAssertEqual(Set(semanticHits.map(\.meetingID)), [curMeeting.id])
        XCTAssertEqual(
            Set(semanticHits.map(\.text)),
            Set(lexicalHits.map(\.text)).union(["We ship delta Friday."]))
        XCTAssertTrue(semanticHits.allSatisfy { $0.meetingStartedAt == curMeeting.startedAt })
    }

    func testStoredCommitmentsAndDecisionsLeadWithoutWhatTheUserRejected() async throws {
        let store = try MeetingStore.inMemory()

        let now = utcDate(2026, 12, 30)
        let thisWeek = range(utcDate(2026, 12, 28, 0), utcDate(2027, 1, 4, 0))
        let meeting = Meeting(title: "Sprint Week", startedAt: utcDate(2026, 12, 29, 10), endedAt: utcDate(2026, 12, 29, 11), language: "en")
        let oldMeeting = Meeting(title: "Summer", startedAt: utcDate(2026, 7, 1, 10), endedAt: utcDate(2026, 7, 1, 11), language: "en")
        try await store.save(meeting)
        try await store.save(oldMeeting)

        let pricingSeg = TranscriptSegment(meetingID: meeting.id, channel: .microphone, text: "I commit to finalizing pricing today.", startTime: 5, endTime: 10, isFinal: true)
        let confirmedSeg = TranscriptSegment(meetingID: meeting.id, channel: .microphone, text: "I promise to send the report.", startTime: 15, endTime: 20, isFinal: true)
        let dismissedCommitSeg = TranscriptSegment(meetingID: meeting.id, channel: .microphone, text: "Dismissed promise.", startTime: 25, endTime: 30, isFinal: true)
        let dismissedReviewSeg = TranscriptSegment(meetingID: meeting.id, channel: .microphone, text: "Dismissed review action item.", startTime: 35, endTime: 40, isFinal: true)
        let suppressedSeg = TranscriptSegment(meetingID: meeting.id, channel: .microphone, text: "Suppressed commitment.", startTime: 45, endTime: 50, isFinal: true)
        let decidedConfirmedSeg = TranscriptSegment(meetingID: meeting.id, channel: .microphone, text: "We decided to use Postgres.", startTime: 55, endTime: 60, isFinal: true)
        let decidedSupersededSeg = TranscriptSegment(meetingID: meeting.id, channel: .microphone, text: "We decided to use SQLite only.", startTime: 65, endTime: 70, isFinal: true)
        let decidedReversedSeg = TranscriptSegment(meetingID: meeting.id, channel: .microphone, text: "We decided to pause billing.", startTime: 75, endTime: 80, isFinal: true)
        let oldSeg = TranscriptSegment(meetingID: oldMeeting.id, channel: .microphone, text: "I commit to pricing in July.", startTime: 10, endTime: 15, isFinal: true)
        let othersSeg = TranscriptSegment(meetingID: meeting.id, channel: .system, text: "Ana commits to pricing slides.", startTime: 85, endTime: 90, isFinal: true)
        var extraSegs: [TranscriptSegment] = []
        for idx in 0..<7 {
            extraSegs.append(TranscriptSegment(
                meetingID: meeting.id, channel: .microphone,
                text: "Unrelated follow-up task \(idx).",
                startTime: Double(100 + idx * 5), endTime: Double(104 + idx * 5), isFinal: true))
        }
        try await store.save(
            [pricingSeg, confirmedSeg, dismissedCommitSeg, dismissedReviewSeg, suppressedSeg, decidedConfirmedSeg, decidedSupersededSeg, decidedReversedSeg, oldSeg, othersSeg] + extraSegs)

        // Suppress suppressedSeg
        _ = try await store.appendTranscriptCorrection(TranscriptCorrectionEvent(
            id: UUID(), meetingID: meeting.id, baseTranscriptRevision: 0,
            targetSegmentIDs: [suppressedSeg.id], kind: .suppress,
            sourceDeviceID: UUID(), createdAt: utcDate(2026, 12, 29, 12)))

        let me = UUID().uuidString
        let t0 = utcDate(2026, 12, 29, 11)
        let t1 = utcDate(2026, 12, 29, 12)
        let extraSegments = extraSegs
        try await store.database.write { db in
            let sumOld = UUID().uuidString
            let sumNew = UUID().uuidString
            try db.execute(sql: "INSERT INTO summary (id, meetingID, recipeID, language, markdown, version, createdAt) VALUES (?, ?, 'general', 'en', 'old', 1, ?)", arguments: [sumOld, meeting.id.rawValue.uuidString, t0])
            try db.execute(sql: "INSERT INTO summary (id, meetingID, recipeID, language, markdown, version, createdAt) VALUES (?, ?, 'general', 'en', 'new', 2, ?)", arguments: [sumNew, meeting.id.rawValue.uuidString, t1])

            try db.execute(sql: "INSERT INTO speaker (id, meetingID, label, isMe, createdAt, updatedAt) VALUES (?, ?, 'S1', 1, ?, ?)", arguments: [me, meeting.id.rawValue.uuidString, t1, t1])

            func addActionItem(summaryID: String, segID: UUID, text: String) throws -> String {
                let ai = UUID().uuidString
                let ev = UUID().uuidString
                try db.execute(sql: "INSERT INTO actionItem (id, summaryID, meetingID, text, ownerSpeakerID, isDone, createdAt, updatedAt) VALUES (?, ?, ?, ?, ?, 0, ?, ?)", arguments: [ai, summaryID, meeting.id.rawValue.uuidString, text, segID == othersSeg.id ? nil : me, t1, t1])
                try db.execute(sql: "INSERT INTO summaryActionItemEvidence (id, actionItemID, sourceTranscriptRevision, createdAt) VALUES (?, ?, 0, ?)", arguments: [ev, ai, t1])
                try db.execute(sql: "INSERT INTO summaryActionItemEvidenceSegment (id, evidenceID, segmentID, ordinal, createdAt) VALUES (?, ?, ?, 0, ?)", arguments: [UUID().uuidString, ev, segID.uuidString, t1])
                return ai
            }

            // Pricing action item + 7 unrelated newer action items
            _ = try addActionItem(summaryID: sumNew, segID: pricingSeg.id, text: "Finalize pricing")
            _ = try addActionItem(summaryID: sumNew, segID: suppressedSeg.id, text: "Suppressed")
            for seg in extraSegments {
                _ = try addActionItem(summaryID: sumNew, segID: seg.id, text: seg.text)
            }
            _ = try addActionItem(summaryID: sumNew, segID: othersSeg.id, text: "Ana sends pricing")
            // Dismissed review action item (row stays in actionItem!)
            let dismissedAI = try addActionItem(summaryID: sumNew, segID: dismissedReviewSeg.id, text: "Dismissed review")
            try db.execute(sql: "INSERT INTO commitmentReviewDecision (actionItemID, disposition, revisitAt, createdAt, updatedAt) VALUES (?, 'dismissed', NULL, ?, ?)", arguments: [dismissedAI, t1, t1])

            // Confirmed commitment
            let cConf = UUID().uuidString
            let csConf = UUID().uuidString
            try db.execute(sql: "INSERT INTO commitment (id, title, status, assigneeKind, createdAt, updatedAt) VALUES (?, 'Send report', 'confirmed', 'me', ?, ?)", arguments: [cConf, t1, t1])
            try db.execute(sql: "INSERT INTO commitmentSource (id, commitmentID, kind, meetingID, transcriptRevision, firstSeenAt) VALUES (?, ?, 'manual', ?, NULL, ?)", arguments: [csConf, cConf, meeting.id.rawValue.uuidString, t1])
            try db.execute(sql: "INSERT INTO commitmentEvidenceSegment (sourceID, segmentID, role, ordinal) VALUES (?, ?, 'promise', 0)", arguments: [csConf, confirmedSeg.id.uuidString])

            // Confirmed, but nobody said it is the user's
            let cOther = UUID().uuidString
            let csOther = UUID().uuidString
            try db.execute(sql: "INSERT INTO commitment (id, title, status, assigneeKind, createdAt, updatedAt) VALUES (?, 'Pricing slides', 'confirmed', 'unassigned', ?, ?)", arguments: [cOther, t1, t1])
            try db.execute(sql: "INSERT INTO commitmentSource (id, commitmentID, kind, meetingID, transcriptRevision, firstSeenAt) VALUES (?, ?, 'manual', ?, NULL, ?)", arguments: [csOther, cOther, meeting.id.rawValue.uuidString, t1])
            try db.execute(sql: "INSERT INTO commitmentEvidenceSegment (sourceID, segmentID, role, ordinal) VALUES (?, ?, 'promise', 0)", arguments: [csOther, othersSeg.id.uuidString])

            // Dismissed commitment (linked to actionItem so it must NOT leak back)
            let dAI = try addActionItem(summaryID: sumNew, segID: dismissedCommitSeg.id, text: "Dismissed promise")
            let cDism = UUID().uuidString
            let csDism = UUID().uuidString
            try db.execute(sql: "INSERT INTO commitment (id, title, status, createdAt, updatedAt) VALUES (?, 'Dismissed promise', 'dismissed', ?, ?)", arguments: [cDism, t1, t1])
            try db.execute(sql: "INSERT INTO commitmentSource (id, commitmentID, kind, meetingID, actionItemID, transcriptRevision, firstSeenAt) VALUES (?, ?, 'generated-action-item', ?, ?, 0, ?)", arguments: [csDism, cDism, meeting.id.rawValue.uuidString, dAI, t1])
            try db.execute(sql: "INSERT INTO commitmentEvidenceSegment (sourceID, segmentID, role, ordinal) VALUES (?, ?, 'promise', 0)", arguments: [csDism, dismissedCommitSeg.id.uuidString])

            // Decisions: one confirmed, one superseded (original summaryDecisionEvidence row still present!)
            let sdConf = UUID().uuidString
            try db.execute(sql: "INSERT INTO summaryDecisionEvidence (id, summaryID, sectionOrdinal, bulletOrdinal, sourceTranscriptRevision, createdAt) VALUES (?, ?, 0, 0, 0, ?)", arguments: [sdConf, sumNew, t1])
            try db.execute(sql: "INSERT INTO summaryDecisionEvidenceSegment (id, decisionID, segmentID, ordinal, createdAt) VALUES (?, ?, ?, 0, ?)", arguments: [UUID().uuidString, sdConf, decidedConfirmedSeg.id.uuidString, t1])

            let sdSup = UUID().uuidString
            try db.execute(sql: "INSERT INTO summaryDecisionEvidence (id, summaryID, sectionOrdinal, bulletOrdinal, sourceTranscriptRevision, createdAt) VALUES (?, ?, 0, 1, 0, ?)", arguments: [sdSup, sumNew, t1])
            try db.execute(sql: "INSERT INTO summaryDecisionEvidenceSegment (id, decisionID, segmentID, ordinal, createdAt) VALUES (?, ?, ?, 0, ?)", arguments: [UUID().uuidString, sdSup, decidedSupersededSeg.id.uuidString, t1])

            let dcConf = UUID().uuidString
            let dcsConf = UUID().uuidString
            try db.execute(sql: "INSERT INTO decisionContinuity (id, statement, status, createdAt, updatedAt) VALUES (?, 'Use Postgres', 'confirmed', ?, ?)", arguments: [dcConf, t0, t0])
            try db.execute(sql: "INSERT INTO decisionContinuitySource (id, decisionID, summaryDecisionID, summaryID, meetingID, observedStatement, sourceTranscriptRevision, observedAt, linkedAt) VALUES (?, ?, ?, ?, ?, 'Use Postgres', 0, ?, ?)", arguments: [dcsConf, dcConf, sdConf, sumNew, meeting.id.rawValue.uuidString, t0, t0])
            try db.execute(sql: "INSERT INTO decisionContinuityEvidenceSegment (sourceID, segmentID, ordinal) VALUES (?, ?, 0)", arguments: [dcsConf, decidedConfirmedSeg.id.uuidString])

            let dcSup = UUID().uuidString
            let dcsSup = UUID().uuidString
            try db.execute(sql: "INSERT INTO decisionContinuity (id, statement, status, createdAt, updatedAt) VALUES (?, 'Use SQLite only', 'confirmed', ?, ?)", arguments: [dcSup, t0, t0])
            try db.execute(sql: "INSERT INTO decisionContinuitySource (id, decisionID, summaryDecisionID, summaryID, meetingID, observedStatement, sourceTranscriptRevision, observedAt, linkedAt) VALUES (?, ?, ?, ?, ?, 'Use SQLite only', 0, ?, ?)", arguments: [dcsSup, dcSup, sdSup, sumNew, meeting.id.rawValue.uuidString, t0, t0])
            try db.execute(sql: "INSERT INTO decisionContinuityEvidenceSegment (sourceID, segmentID, ordinal) VALUES (?, ?, 0)", arguments: [dcsSup, decidedSupersededSeg.id.uuidString])
            try db.execute(sql: "INSERT INTO decisionContinuityEvent (id, decisionID, kind, sourceID, relatedDecisionID, occurredAt) VALUES (?, ?, 'supersede', NULL, ?, ?)", arguments: [UUID().uuidString, dcSup, dcConf, t1])
            try db.execute(sql: "UPDATE decisionContinuity SET status = 'superseded', updatedAt = ? WHERE id = ?", arguments: [t1, dcSup])

            let sdRev = UUID().uuidString
            try db.execute(sql: "INSERT INTO summaryDecisionEvidence (id, summaryID, sectionOrdinal, bulletOrdinal, sourceTranscriptRevision, createdAt) VALUES (?, ?, 0, 2, 0, ?)", arguments: [sdRev, sumNew, t1])
            try db.execute(sql: "INSERT INTO summaryDecisionEvidenceSegment (id, decisionID, segmentID, ordinal, createdAt) VALUES (?, ?, ?, 0, ?)", arguments: [UUID().uuidString, sdRev, decidedReversedSeg.id.uuidString, t1])
            let dcRev = UUID().uuidString
            let dcsRev = UUID().uuidString
            try db.execute(sql: "INSERT INTO decisionContinuity (id, statement, status, createdAt, updatedAt) VALUES (?, 'Pause billing', 'confirmed', ?, ?)", arguments: [dcRev, t0, t0])
            try db.execute(sql: "INSERT INTO decisionContinuitySource (id, decisionID, summaryDecisionID, summaryID, meetingID, observedStatement, sourceTranscriptRevision, observedAt, linkedAt) VALUES (?, ?, ?, ?, ?, 'Pause billing', 0, ?, ?)", arguments: [dcsRev, dcRev, sdRev, sumNew, meeting.id.rawValue.uuidString, t0, t0])
            try db.execute(sql: "INSERT INTO decisionContinuityEvidenceSegment (sourceID, segmentID, ordinal) VALUES (?, ?, 0)", arguments: [dcsRev, decidedReversedSeg.id.uuidString])
            try db.execute(sql: "INSERT INTO decisionContinuityEvent (id, decisionID, kind, sourceID, relatedDecisionID, occurredAt) VALUES (?, ?, 'reverse', NULL, ?, ?)", arguments: [UUID().uuidString, dcRev, dcConf, t1])
            try db.execute(sql: "UPDATE decisionContinuity SET status = 'reversed', updatedAt = ? WHERE id = ?", arguments: [t1, dcRev])
        }

        let commitments = try await store.datedEvidence(
            AskDateFilter(range: thisWeek, subject: .myCommitments), limit: 20)
        XCTAssertEqual(
            Set(commitments.map(\.segmentID)),
            Set([pricingSeg.id, confirmedSeg.id] + extraSegs.map(\.id)))
        let decisions = try await store.datedEvidence(
            AskDateFilter(range: thisWeek, subject: .decisions), limit: 20)
        XCTAssertEqual(decisions.map(\.segmentID), [decidedConfirmedSeg.id])

        let ask = ask(store, now: now)
        let onTopic = try await ask.answer("What did I commit to about pricing this week?", source: .library, limit: 4)
        XCTAssertEqual(onTopic.dateRange, thisWeek)
        XCTAssertTrue(onTopic.citations.contains { $0.segmentID == pricingSeg.id })
        XCTAssertFalse(onTopic.citations.contains { $0.text.contains("Unrelated") || $0.segmentID == confirmedSeg.id })
        for request in ["List the decisions from this week", "Dame las decisiones de esta semana",
                        "¿Qué decisiones se tomaron esta semana?", "What did we decide this week?"] {
            let listed = try await ask.answer(request, source: .library)
            XCTAssertEqual(listed.citations.first?.segmentID, decidedConfirmedSeg.id, request)
            XCTAssertFalse(listed.showsOtherMoments, request)
        }
    }

    /// Words nobody said must not read as an empty period.
    func testAPeriodWithoutMatchesShowsMomentsOfEveryMeeting() async throws {
        let store = try MeetingStore.inMemory()
        let meetings = (28...30).map { Meeting(title: "Day \($0)", startedAt: utcDate(2026, 12, $0, 9), language: "en") }
        for meeting in meetings {
            try await store.save(meeting)
            try await store.save((0..<6).map { index in
                TranscriptSegment(
                    meetingID: meeting.id, channel: .microphone,
                    text: index == 3 ? "The long line of \(meeting.title) about hiring." : "Hi \(index).",
                    startTime: Double(index), endTime: Double(index + 1), isFinal: true)
            })
            try await store.save([
                ContextItem(meetingID: meeting.id, kind: .note, content: "First note of \(meeting.title).", timestamp: 1),
                ContextItem(meetingID: meeting.id, kind: .note, content: "Second note of \(meeting.title).", timestamp: 2)
            ])
        }
        let ask = ask(store, now: utcDate(2026, 12, 30))
        let missed = try await ask.answer("What did we say about zebras this week?", source: .library, limit: 3)
        XCTAssertEqual(missed.citations.map(\.text), [30, 29, 28].map { "The long line of Day \($0) about hiring." })
        XCTAssertTrue(missed.showsOtherMoments)
        XCTAssertTrue(AskCommand.dateFilterLines(missed, calendar: utcCalendar()).contains("No passage matched"))

        let period = try await ask.answer("What did we talk about this week?", source: .library, limit: 3)
        XCTAssertEqual(period.citations, missed.citations)
        XCTAssertTrue(period.showsOtherMoments)

        var notes = AskNotes(retrieval: LocalAskNoteRetrieval(store: store), answering: FakeAnswering())
        let now = utcDate(2026, 12, 30)
        notes.now = { now }
        notes.calendar = utcCalendar()
        let missedNotes = try await notes.answer("What did we say about zebras this week?", limit: 3)
        XCTAssertEqual(missedNotes.citations.map(\.text), [30, 29, 28].map { "First note of Day \($0)." })
        XCTAssertTrue(missedNotes.showsOtherMoments)
    }

    func testShortWordsFindTheirPassage() async throws {
        let store = try MeetingStore.inMemory()
        let meeting = Meeting(title: "Sync", startedAt: utcDate(2026, 12, 29), language: "en")
        try await store.save(meeting)
        try await store.save(([(0, "Tax is due."), (1, "Ana: sí.")]
            + (2..<8).map { (Double($0), "A much longer line number \($0) covers the hiring plan.") }).map {
            TranscriptSegment(
                meetingID: meeting.id, channel: .microphone, text: $0.1, startTime: $0.0, endTime: $0.0 + 1, isFinal: true)
        })
        try await store.save([ContextItem(meetingID: meeting.id, kind: .note, content: "The tax note.", timestamp: 1)])
        let ask = ask(store, now: utcDate(2026, 12, 30))
        for (question, line) in [("What did we say about tax this week?", "Tax is due."), ("¿Qué dijo Ana esta semana?", "Ana: sí.")] {
            let answer = try await ask.answer(question, source: .library, limit: 6)
            XCTAssertEqual(answer.citations.map(\.text), [line], question)
            XCTAssertFalse(answer.showsOtherMoments)
        }
        var notes = AskNotes(retrieval: LocalAskNoteRetrieval(store: store), answering: FakeAnswering())
        let now = utcDate(2026, 12, 30)
        notes.now = { now }
        notes.calendar = utcCalendar()
        let note = try await notes.answer("What did we say about tax this week?")
        XCTAssertEqual(note.citations.map(\.text), ["The tax note."])
        XCTAssertFalse(note.showsOtherMoments)
    }

    func testNotesStayInsideTheRange() async throws {
        let store = try MeetingStore.inMemory()
        let old = Meeting(title: "Old", startedAt: utcDate(2026, 5, 10), language: "en")
        let current = Meeting(title: "Current", startedAt: utcDate(2026, 12, 30, 9), language: "en")
        for meeting in [old, current] {
            try await store.save(meeting)
            try await store.save([
                ContextItem(meetingID: meeting.id, kind: .note, content: "Budget of \(meeting.title).", timestamp: 5)
            ])
        }
        var notes = AskNotes(retrieval: LocalAskNoteRetrieval(store: store), answering: FakeAnswering())
        let now = utcDate(2026, 12, 30)
        notes.now = { now }
        notes.calendar = utcCalendar()

        for question in ["What did we say about the budget today?", "What did we discuss today?"] {
            let answer = try await notes.answer(question)
            XCTAssertEqual(answer.citations.map(\.meetingID), [current.id], question)
            XCTAssertNotNil(answer.dateRange)
        }
        let everywhere = try await notes.answer("What did we say about the budget today?", dates: .allDates)
        XCTAssertEqual(Set(everywhere.citations.map(\.meetingID)), [old.id, current.id])
        XCTAssertNil(everywhere.dateRange)
    }

    func testPromptsAndCommandOutputNameTheDates() throws {
        let calendar = utcCalendar()
        let passage = RAGPassage(
            segmentID: UUID(), meetingID: MeetingID(), meetingTitle: "Sprint", timestamp: 10,
            meetingDate: utcDate(2026, 12, 29), text: "Ship it.")
        let prompt = try RAGAnswerPrompt.make(
            question: "When?", passages: [passage], today: utcDate(2026, 12, 30), calendar: calendar).user
        XCTAssertTrue(prompt.hasPrefix("Today: 2026-12-30\n"), prompt)
        XCTAssertTrue(prompt.contains("meeting=\"Sprint\" date=\"2026-12-29\" at=\"00:10\""), prompt)
        XCTAssertFalse(RAGAnswerPrompt.instructions.contains("names a time"), "undated passages could never answer")

        var answer = AskMeetingAnswer(question: "q", generatedText: nil, citations: [])
        XCTAssertEqual(AskCommand.dateFilterLines(answer, calendar: calendar), "")
        answer.dateRange = range(utcDate(2026, 12, 28, 0), utcDate(2027, 1, 4, 0))
        XCTAssertEqual(
            AskCommand.dateFilterLines(answer, calendar: calendar), "Date filter: 2026-12-28 to 2027-01-03\n")
    }
}
