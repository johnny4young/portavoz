import Foundation
import GRDB
import PortavozCore
import XCTest

@testable import ApplicationKit
@testable import IntelligenceKit
@testable import StorageKit

final class AskDateRangeRetrievalTests: XCTestCase {
    private let profile = SemanticEmbeddingProfile(
        modelIdentifier: "test-model",
        modelRevision: 1,
        vectorDimension: 2,
        pipelineIdentifier: "test-pipe",
        pipelineRevision: 1,
        vectorSchemaVersion: 1)

    private func makeStore() throws -> (MeetingStore, URL) {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("portavoz-ask-dates-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let dbURL = dir.appendingPathComponent("test.sqlite")
        let store = try MeetingStore(databaseURL: dbURL)
        return (store, dir)
    }

    private func utcCalendar() -> Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        cal.firstWeekday = 2
        return cal
    }

    private func utcDate(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 12) -> Date {
        utcCalendar().date(from: DateComponents(year: year, month: month, day: day, hour: hour))!
    }

    private struct FakeAnswering: AskMeetingAnswering, AskNoteAnswering {
        func answer(question: String, citations: [AskCitation]) async throws -> String? {
            citations.isEmpty ? nil : "Grounded answer [1]."
        }
        func answer(question: String, citations: [AskNoteCitation]) async throws -> String? {
            citations.isEmpty ? nil : "Grounded note answer [1]."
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

    private struct NonOverridingSemanticIndex: SemanticIndexSearching {
        func search(_ query: [Float], profile: SemanticEmbeddingProfile, limit: Int) async throws -> [SearchHit] { [] }
    }

    private struct NonOverridingMeetingRetrieval: AskMeetingRetrieving {
        func search(query: String, limit: Int) async throws -> [AskSearchResult] { [] }
        func retrieve(question: String, limit: Int) async throws -> [AskCitation] { [] }
        func search(query: String, limit: Int, trace: AskPipelineTrace) async throws -> [AskSearchResult] { [] }
        func retrieve(question: String, limit: Int, trace: AskPipelineTrace) async throws -> [AskCitation] { [] }
        func retrieve(question: String, limit: Int, trace: AskPipelineTrace, onEvidence: @escaping AskEvidenceReceiver) async throws -> [AskCitation] { [] }
        func search(query: String, source: AskSourceScope, limit: Int, trace: AskPipelineTrace) async throws -> [AskSearchResult] { [] }
        func retrieve(question: String, source: AskSourceScope, limit: Int, trace: AskPipelineTrace, onEvidence: @escaping AskEvidenceReceiver) async throws -> [AskCitation] { [] }
    }

    private struct NonOverridingNoteRetrieval: AskNoteRetrieving {
        func retrieve(question: String, limit: Int, onEvidence: @escaping AskNoteEvidenceReceiver) async throws -> [AskNoteCitation] { [] }
    }

    func testLexicalAndSemanticFilterAcrossThreeLanesAndBypassWarmCache() async throws {
        let (store, dir) = try makeStore()
        defer { try? FileManager.default.removeItem(at: dir) }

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

        let thisWeek = AskQueryTimeParser.resolve("this week", now: utcDate(2026, 12, 30), calendar: utcCalendar()).dateRange!

        let lexicalHits = try await store.search("commit", limit: 10, requireAll: false, dateRange: thisWeek)
        XCTAssertEqual(Set(lexicalHits.map(\.meetingID)), [curMeeting.id])
        XCTAssertTrue(lexicalHits.contains(where: { $0.text.contains("beta launch") }))
        XCTAssertTrue(lexicalHits.contains(where: { $0.text.contains("gamma pricing") }))
        XCTAssertTrue(lexicalHits.contains(where: { $0.text.contains("delta docs") }))
        XCTAssertTrue(lexicalHits.contains(where: { $0.text.contains("epsilon merge") }))
        XCTAssertFalse(lexicalHits.contains(where: { $0.text.contains("deleted ghost") }))
        XCTAssertTrue(lexicalHits.allSatisfy { $0.meetingStartedAt != nil })

        let semanticHits = try await store.searchSemantic([1, 0], profile: profile, limit: 10, dateRange: thisWeek)
        XCTAssertFalse(semanticHits.isEmpty)
        XCTAssertEqual(Set(semanticHits.map(\.meetingID)), [curMeeting.id])
        XCTAssertTrue(semanticHits.allSatisfy { $0.meetingStartedAt != nil })
        XCTAssertFalse(semanticHits.contains(where: { $0.meetingID == oldMeeting.id }))
    }

    func testStoredEvidenceExclusionsAndTopicPreservingRanking() async throws {
        let (store, dir) = try makeStore()
        defer { try? FileManager.default.removeItem(at: dir) }

        let now = utcDate(2026, 12, 30)
        let thisWeek = AskQueryTimeParser.resolve("this week", now: now, calendar: utcCalendar()).dateRange!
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
        var extraSegs: [TranscriptSegment] = []
        for idx in 0..<7 {
            extraSegs.append(TranscriptSegment(
                meetingID: meeting.id, channel: .microphone,
                text: "Unrelated follow-up task \(idx).",
                startTime: Double(100 + idx * 5), endTime: Double(104 + idx * 5), isFinal: true))
        }
        try await store.save(
            [pricingSeg, confirmedSeg, dismissedCommitSeg, dismissedReviewSeg, suppressedSeg, decidedConfirmedSeg, decidedSupersededSeg, decidedReversedSeg, oldSeg] + extraSegs)

        // Suppress suppressedSeg
        _ = try await store.appendTranscriptCorrection(TranscriptCorrectionEvent(
            id: UUID(), meetingID: meeting.id, baseTranscriptRevision: 0,
            targetSegmentIDs: [suppressedSeg.id], kind: .suppress,
            sourceDeviceID: UUID(), createdAt: utcDate(2026, 12, 29, 12)))

        let t0 = utcDate(2026, 12, 29, 11)
        let t1 = utcDate(2026, 12, 29, 12)
        let extraSegments = extraSegs
        try await store.database.write { db in
            let sumOld = UUID().uuidString
            let sumNew = UUID().uuidString
            try db.execute(sql: "INSERT INTO summary (id, meetingID, recipeID, language, markdown, version, createdAt) VALUES (?, ?, 'general', 'en', 'old', 1, ?)", arguments: [sumOld, meeting.id.rawValue.uuidString, t0])
            try db.execute(sql: "INSERT INTO summary (id, meetingID, recipeID, language, markdown, version, createdAt) VALUES (?, ?, 'general', 'en', 'new', 2, ?)", arguments: [sumNew, meeting.id.rawValue.uuidString, t1])

            func addActionItem(summaryID: String, segID: UUID, text: String) throws -> String {
                let ai = UUID().uuidString
                let ev = UUID().uuidString
                try db.execute(sql: "INSERT INTO actionItem (id, summaryID, meetingID, text, isDone, createdAt, updatedAt) VALUES (?, ?, ?, ?, 0, ?, ?)", arguments: [ai, summaryID, meeting.id.rawValue.uuidString, text, t1, t1])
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
            // Dismissed review action item (row stays in actionItem!)
            let dismissedAI = try addActionItem(summaryID: sumNew, segID: dismissedReviewSeg.id, text: "Dismissed review")
            try db.execute(sql: "INSERT INTO commitmentReviewDecision (actionItemID, disposition, revisitAt, createdAt, updatedAt) VALUES (?, 'dismissed', NULL, ?, ?)", arguments: [dismissedAI, t1, t1])

            // Confirmed commitment
            let cConf = UUID().uuidString
            let csConf = UUID().uuidString
            try db.execute(sql: "INSERT INTO commitment (id, title, status, createdAt, updatedAt) VALUES (?, 'Send report', 'confirmed', ?, ?)", arguments: [cConf, t1, t1])
            try db.execute(sql: "INSERT INTO commitmentSource (id, commitmentID, kind, meetingID, transcriptRevision, firstSeenAt) VALUES (?, ?, 'manual', ?, NULL, ?)", arguments: [csConf, cConf, meeting.id.rawValue.uuidString, t1])
            try db.execute(sql: "INSERT INTO commitmentEvidenceSegment (sourceID, segmentID, role, ordinal) VALUES (?, ?, 'promise', 0)", arguments: [csConf, confirmedSeg.id.uuidString])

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

        let commitHits = try await store.dateScopedEvidence(intent: .commitments, dateRange: thisWeek, limit: 20)
        let commitIDs = Set(commitHits.map(\.segmentID))
        XCTAssertTrue(commitIDs.contains(pricingSeg.id))
        XCTAssertTrue(commitIDs.contains(confirmedSeg.id))
        XCTAssertFalse(commitIDs.contains(dismissedCommitSeg.id))
        XCTAssertFalse(commitIDs.contains(dismissedReviewSeg.id))
        XCTAssertFalse(commitIDs.contains(suppressedSeg.id))
        XCTAssertFalse(commitIDs.contains(oldSeg.id))

        let decHits = try await store.dateScopedEvidence(intent: .decisions, dateRange: thisWeek, limit: 20)
        let decIDs = Set(decHits.map(\.segmentID))
        XCTAssertTrue(decIDs.contains(decidedConfirmedSeg.id))
        XCTAssertFalse(decIDs.contains(decidedSupersededSeg.id))
        XCTAssertFalse(decIDs.contains(decidedReversedSeg.id))

        // Topic-preserving AskMeetings.answer with >6 unrelated commitments still surfaces pricing.
        let ask = AskMeetings(
            retrieval: LocalAskMeetingRetrieval(store: store, runtime: UnavailableRuntime()),
            answering: FakeAnswering(),
            now: { now },
            calendar: utcCalendar())
        let topicAnswer = try await ask.answer("What did I commit to about pricing this week?", source: .library, limit: 4)
        XCTAssertEqual(topicAnswer.appliedDateRange, thisWeek)
        XCTAssertEqual(topicAnswer.citations.first?.segmentID, pricingSeg.id)

        // Date-only fallback returns bounded in-range hits without widening.
        let fallback = try await ask.answer("What happened yesterday?", source: .library, limit: 4)
        XCTAssertNotNil(fallback.appliedDateRange)
        XCTAssertEqual(fallback.citations.count, 4)
        XCTAssertTrue(fallback.citations.allSatisfy { $0.meetingID == meeting.id })

        // Empty range never widens.
        let empty = try await ask.answer("What happened last month?", source: .library, limit: 4)
        XCTAssertNotNil(empty.appliedDateRange)
        XCTAssertTrue(empty.citations.isEmpty)

        // .allTime strips temporal phrase and finds old July pricing meeting.
        let allTime = try await ask.answer("pricing this week", source: .library, limit: 4, dateScope: .allTime)
        XCTAssertNil(allTime.appliedDateRange)
        XCTAssertTrue(allTime.citations.contains(where: { $0.meetingID == oldMeeting.id }))

        // PrepareMeetingBrief / AskMeetings.evidence must NOT auto-parse dates.
        let undatedEvidence = try await ask.evidence("pricing July", source: .library, limit: 4)
        XCTAssertTrue(undatedEvidence.contains(where: { $0.meetingID == oldMeeting.id }))
    }

    func testNotesRetrievalFailClosedFakesGraphParityAndPrompts() async throws {
        let (store, dir) = try makeStore()
        defer { try? FileManager.default.removeItem(at: dir) }

        let now = utcDate(2026, 12, 30)
        let oldMeeting = Meeting(title: "May Notes", startedAt: utcDate(2026, 5, 10), endedAt: utcDate(2026, 5, 10, 11), language: "en")
        let curMeeting = Meeting(title: "Today Notes", startedAt: utcDate(2026, 12, 30, 9), endedAt: utcDate(2026, 12, 30, 10), language: "en")
        try await store.save(oldMeeting)
        try await store.save(curMeeting)
        try await store.save([
            ContextItem(meetingID: oldMeeting.id, kind: .note, content: "Follow up on budget.", timestamp: 5),
            ContextItem(meetingID: curMeeting.id, kind: .note, content: "Check onboarding checklist.", timestamp: 5),
        ])

        let askNotes = AskNotes(
            retrieval: LocalAskNoteRetrieval(store: store),
            answering: FakeAnswering(),
            now: { now },
            calendar: utcCalendar())
        let noteAnswer = try await askNotes.answer("What happened today?", limit: 4)
        XCTAssertNotNil(noteAnswer.appliedDateRange)
        XCTAssertEqual(noteAnswer.citations.count, 1)
        XCTAssertEqual(noteAnswer.citations.first?.meetingID, curMeeting.id)

        // Fail-closed non-overriding fakes
        let range = AskDateRange(kind: .today, startInclusive: utcDate(2026, 12, 30, 0), endExclusive: utcDate(2026, 12, 31, 0))!
        let trace = AskPipelineTrace(identity: AskPipelineTraceIdentity(operation: .evidence), receiver: { _ in })
        do {
            _ = try await NonOverridingSemanticIndex().search([1, 0], profile: profile, limit: 4, dateRange: range)
            XCTFail("Expected dateRangeUnavailable")
        } catch let error as AskDateFilterPolicyError {
            XCTAssertEqual(error, .dateRangeUnavailable)
        }
        do {
            _ = try await NonOverridingMeetingRetrieval().retrieve(
                question: "q",
                source: .library,
                limit: 4,
                filter: AskQueryFilter(dateRange: range, intent: .general),
                trace: trace,
                onEvidence: { _ in })
            XCTFail("Expected dateRangeUnavailable")
        } catch let error as AskDateFilterPolicyError {
            XCTAssertEqual(error, .dateRangeUnavailable)
        }
        do {
            _ = try await NonOverridingNoteRetrieval().retrieve(question: "q", limit: 4, dateRange: range, onEvidence: { _ in })
            XCTFail("Expected dateRangeUnavailable")
        } catch let error as AskDateFilterPolicyError {
            XCTAssertEqual(error, .dateRangeUnavailable)
        }

        // Graph fact shared segment keeps meetingStartedAt parity so RAGAnswerContext.isValid passes.
        let sharedSegID = UUID()
        let evidence = MeetingMemoryGraphEvidence(
            meetingID: curMeeting.id, meetingTitle: "Today Notes",
            meetingStartedAt: curMeeting.startedAt, transcriptRevision: 0,
            segmentID: sharedSegID, startTime: 10, endTime: 20,
            text: "We decided to ship.", language: "en")
        let fact = MeetingMemoryGraphFact(
            id: .decisionAboutness(DecisionTopicLinkID()),
            kind: .decisionAboutTopic,
            subject: .decision(DecisionID()),
            object: .topic(TopicID()),
            subjectText: "launch", objectText: "ship",
            status: .confirmed, occurredAt: curMeeting.startedAt,
            evidence: [evidence],
            primaryEvidenceSegmentID: sharedSegID)
        let synthesis = AskGraphFactSynthesisEvidence(fact: fact)!
        XCTAssertEqual(synthesis.sourceSegments.first?.meetingStartedAt, curMeeting.startedAt)

        // Prompt grounding checks
        let passage = RAGPassage(
            segmentID: sharedSegID, meetingID: curMeeting.id, meetingTitle: "Today Notes",
            timestamp: 10, transcriptRevision: 0, meetingDate: utcDate(2026, 12, 30), text: "Ship today.")
        let ragPrompt = try RAGAnswerPrompt.make(
            question: "What happened today?", passages: [passage], referenceDate: now, calendar: utcCalendar())
        XCTAssertTrue(ragPrompt.user.contains("Today's date: 2026-12-30"))
        XCTAssertTrue(ragPrompt.user.contains("date=\"2026-12-30\""))

        let notePrompt = try RAGNoteAnswerPrompt.make(
            question: "Notes today?",
            passages: [RAGNotePassage(noteID: UUID(), meetingID: curMeeting.id, meetingTitle: "Today Notes", author: "local-user", authoredAt: now, timestamp: 5, text: "Check list.")],
            referenceDate: now,
            calendar: utcCalendar())
        XCTAssertTrue(notePrompt.user.contains("Today's date: 2026-12-30"))

        let factContext = RAGAnswerContext(
            transcriptPassages: [passage],
            factPage: RAGFactPage(facts: [RAGFact(kind: .decisionAboutTopic, subjectText: "launch", objectText: "ship", status: .confirmed, occurredAt: now, primarySourceSegmentID: sharedSegID, sources: [passage])], hasMore: false, projectionGeneration: 1, omittedStaleCount: 0, omittedUnavailableCount: 0),
            selection: RAGAnswerSelectionDisclosure(transcriptCandidateCount: 1, selectedTranscriptCount: 1, graphFactCandidateCount: 1, selectedGraphFactCount: 1, additionalGraphSourceCount: 0, omittedGraphFactCount: 0))
        XCTAssertTrue(factContext.isFactAwareReady)
        let factPrompt = RAGFactAnswerPrompt.make(question: "Decisions?", context: factContext, referenceDate: now, calendar: utcCalendar())
        XCTAssertTrue(factPrompt.contains("Today's date: 2026-12-30"))
        XCTAssertTrue(factPrompt.contains("date=\"2026-12-30\""))

        let followUp = try RAGFollowUpPrompt.make(question: "Today?", answer: "Ship [1].", passages: [passage], calendar: utcCalendar())
        XCTAssertTrue(followUp.user.contains("date=\"2026-12-30\""))
    }

    func testLocalAskMeetingRetrievalRethrowsDateRangeUnavailableFromSemanticIndex() async throws {
        struct ReadyEmbedder: SemanticTextEmbedding {
            let profile: SemanticEmbeddingProfile
            func semanticEmbeddingProfile() async -> SemanticEmbeddingProfile { profile }
            func vectors(for texts: [String]) async throws -> [[Float]] {
                texts.map { _ in [1, 0] }
            }
        }
        struct AvailableRuntime: SemanticEmbeddingRuntimeClient {
            let profile: SemanticEmbeddingProfile
            var hasAvailableAssets: Bool { get async { true } }
            func semanticEmbeddingProfile() async -> SemanticEmbeddingProfile? { profile }
            func prepare(allowAssetDownload: Bool) async throws {}
            func withPreparedEmbedding<Result: Sendable>(
                allowAssetDownload: Bool,
                operation: @Sendable (any SemanticTextEmbedding) async throws -> Result
            ) async throws -> Result {
                try await operation(ReadyEmbedder(profile: profile))
            }
        }

        let (store, dir) = try makeStore()
        defer { try? FileManager.default.removeItem(at: dir) }
        let now = utcDate(2026, 12, 30)
        let range = AskDateRange(kind: .today, startInclusive: utcDate(2026, 12, 30, 0), endExclusive: utcDate(2026, 12, 31, 0))!
        let retrieval = LocalAskMeetingRetrieval(
            store: store,
            runtime: AvailableRuntime(profile: profile),
            semanticIndex: NonOverridingSemanticIndex())
        let trace = AskPipelineTrace(identity: AskPipelineTraceIdentity(operation: .evidence), receiver: { _ in })

        do {
            _ = try await retrieval.retrieve(
                question: "pricing",
                source: .library,
                limit: 4,
                filter: AskQueryFilter(dateRange: range, intent: .general),
                trace: trace,
                onEvidence: { _ in })
            XCTFail("Expected AskDateFilterPolicyError.dateRangeUnavailable to propagate")
        } catch let error as AskDateFilterPolicyError {
            XCTAssertEqual(error, .dateRangeUnavailable)
        }
        _ = now
    }

    func testUndatedLexicalSearchPreservesStopwordTerms() async throws {
        let (store, dir) = try makeStore()
        defer { try? FileManager.default.removeItem(at: dir) }
        let meeting = Meeting(title: "Stopword Test", startedAt: utcDate(2026, 12, 29, 10), endedAt: utcDate(2026, 12, 29, 11), language: "en")
        try await store.save(meeting)
        let onlyAbout = TranscriptSegment(meetingID: meeting.id, channel: .microphone, text: "Notes about quarterly plan.", startTime: 10, endTime: 20, isFinal: true)
        let onlyBudget = TranscriptSegment(meetingID: meeting.id, channel: .microphone, text: "Notes on budget plan.", startTime: 30, endTime: 40, isFinal: true)
        try await store.save([onlyAbout, onlyBudget])

        let undated = try await LocalAskMeetingRetrieval.retrieveLexical(
            queries: ["about budget"],
            store: store,
            limit: 6,
            dateRange: nil)
        XCTAssertTrue(undated.contains(where: { $0.segmentID == onlyAbout.id }), "Undated lexical search must keep origin/main stopword behavior")

        let range = AskDateRange(kind: .thisWeek, startInclusive: utcDate(2026, 12, 28, 0), endExclusive: utcDate(2027, 1, 4, 0))!
        let dated = try await LocalAskMeetingRetrieval.retrieveLexical(
            queries: ["about budget"],
            store: store,
            limit: 6,
            dateRange: range)
        XCTAssertEqual(dated.map(\.segmentID), [onlyBudget.id], "Dated lexical search strips stopwords")
    }
}
