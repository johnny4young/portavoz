import ApplicationKit
import Foundation
import GRDB
import PortavozCore
import XCTest

@testable import StorageKit

final class MeetingMemoryGraphProjectionTests: XCTestCase {
    private static let baseDate = Date(timeIntervalSince1970: 1_786_500_000)

    func testV26MigratesAdditivelyAndSeedsEveryExistingAuthorityScope() throws {
        let database = try DatabaseQueue()
        let migrator = StorageSchema.migrator()
        try migrator.migrate(database, upTo: "v26")
        let baseDate = Self.baseDate
        let meeting = Meeting(title: "Legacy graph authority", startedAt: baseDate)
        let personID = PersonID()
        let topicID = TopicID()
        let decisionID = DecisionID()
        let commitmentID = CommitmentID()
        try database.write { database in
            try MeetingRecord(
                meeting,
                createdAt: baseDate,
                updatedAt: baseDate)
                .insertPreCaptureReportFixture(database)
            try database.execute(
                sql: """
                    INSERT INTO person (
                        id, preferredName, createdAt, updatedAt, deletedAt
                    ) VALUES (?, 'Ana', ?, ?, NULL)
                    """,
                arguments: [personID.rawValue.uuidString, baseDate, baseDate])
            try database.execute(
                sql: """
                    INSERT INTO topic (
                        id, preferredLabel, mergedIntoTopicID,
                        createdAt, updatedAt, deletedAt
                    ) VALUES (?, 'Release plan', NULL, ?, ?, NULL)
                    """,
                arguments: [topicID.rawValue.uuidString, baseDate, baseDate])
            try database.execute(
                sql: """
                    INSERT INTO decisionContinuity (
                        id, statement, status, createdAt, updatedAt, deletedAt
                    ) VALUES (?, 'Ship the release.', 'confirmed', ?, ?, NULL)
                    """,
                arguments: [decisionID.rawValue.uuidString, baseDate, baseDate])
            try database.execute(
                sql: """
                    INSERT INTO commitment (
                        id, canonicalPersonID, title, status, dueAt,
                        createdAt, updatedAt, deletedAt, assigneeKind
                    ) VALUES (?, ?, 'Prepare release notes', 'confirmed', NULL,
                              ?, ?, NULL, 'person')
                    """,
                arguments: [
                    commitmentID.rawValue.uuidString,
                    personID.rawValue.uuidString,
                    baseDate,
                    baseDate,
                ])
        }

        try migrator.migrate(database)

        try database.read { database in

            XCTAssertEqual(
                try String.fetchAll(
                    database,
                    sql: "SELECT identifier FROM grdb_migrations ORDER BY rowid").last,
                "v\(StorageSchema.version)")
            XCTAssertEqual(
                try Set(database.columns(in: "meetingMemoryGraphProjectionState").map(\.name)),
                ["id", "profileFingerprint", "sourceGeneration", "updatedAt"])
            XCTAssertEqual(
                try Set(database.columns(in: "meetingMemoryGraphInvalidation").map(\.name)),
                ["scopeKind", "scopeID", "sourceGeneration", "createdAt"])
            XCTAssertEqual(
                try Int.fetchOne(
                    database,
                    sql: """
                        SELECT sourceGeneration FROM derivedMaintenanceSource
                        WHERE kind = 'meeting-memory-graph'
                        """),
                1)
            XCTAssertEqual(
                try Row.fetchAll(
                    database,
                    sql: """
                        SELECT scopeKind, scopeID, sourceGeneration
                        FROM meetingMemoryGraphInvalidation
                        ORDER BY scopeKind, scopeID
                        """)
                    .map { row in
                        "\(row["scopeKind"] as String):\(row["scopeID"] as String):\(row["sourceGeneration"] as Int)"
                    },
                [
                    "commitment:\(commitmentID.rawValue.uuidString):1",
                    "decision:\(decisionID.rawValue.uuidString):1",
                    "meeting:\(meeting.id.rawValue.uuidString):1",
                    "person:\(personID.rawValue.uuidString):1",
                    "topic:\(topicID.rawValue.uuidString):1",
                ])
            XCTAssertTrue(try Row.fetchAll(database, sql: "PRAGMA foreign_key_check").isEmpty)
        }
    }

    func testProjectionPublishesTypedEdgesAndCanonicalizesMergedTopics() async throws {
        let fixture = try await seededGraphFixture()
        let result = try await projectAll(in: fixture.store, batchSize: 2)
        let snapshot = try await fixture.store.meetingMemoryGraphProjectionSnapshot()
        let pending = try await fixture.store.pendingMeetingMemoryGraphInvalidationCount()
        let requiresMaintenance = try await fixture.store
            .meetingMemoryGraphRequiresMaintenance()

        XCTAssertTrue(result.resetProjection)
        XCTAssertGreaterThanOrEqual(result.publishedEdges, 7)
        XCTAssertFalse(result.pausedByPolicy)
        XCTAssertEqual(
            snapshot.meetingPeople,
            [.init(meetingID: fixture.meeting.id, personID: fixture.personID)])
        XCTAssertEqual(
            snapshot.meetingTopics,
            [.init(meetingID: fixture.meeting.id, topicID: fixture.rootTopicID)])
        XCTAssertFalse(snapshot.meetingTopics.contains {
            $0.topicID == fixture.observedTopicID
        })
        XCTAssertEqual(
            snapshot.meetingDecisions,
            [.init(meetingID: fixture.meeting.id, decisionID: fixture.decisionID)])
        XCTAssertEqual(
            snapshot.meetingCommitments,
            [.init(meetingID: fixture.meeting.id, commitmentID: fixture.commitmentID)])
        XCTAssertEqual(
            snapshot.commitmentPeople,
            [.init(commitmentID: fixture.commitmentID, personID: fixture.personID)])
        XCTAssertEqual(
            snapshot.meetingQuestions,
            [.init(meetingID: fixture.meeting.id, questionID: fixture.questionID)])
        XCTAssertEqual(
            snapshot.topicQuestions,
            [.init(topicID: fixture.rootTopicID, questionID: fixture.questionID)])
        XCTAssertEqual(pending, 0)
        XCTAssertFalse(requiresMaintenance)
    }

    func testTopicScopeRebuildKeepsEveryFamilyEdgeOnTheLiveRoot() async throws {
        let fixture = try await seededGraphFixture()
        _ = try await fixture.store.confirmDecisionTopicLink(
            DecisionTopicLinkConfirmation(
                decisionID: fixture.decisionID,
                topicID: fixture.rootTopicID,
                observationID: fixture.decisionObservationID,
                confirmedAt: Self.baseDate.addingTimeInterval(30)))
        _ = try await projectAll(in: fixture.store)

        let successor = try await fixture.store.createTopicAndLink(
            TopicLinkProposal(
                meetingID: fixture.meeting.id,
                segmentID: fixture.segmentIDs[0],
                sourceTranscriptRevision: fixture.meeting.transcriptRevision,
                observedLabel: "Release program",
                language: "en",
                origin: .manual))
        _ = try await fixture.store.mergeTopics(
            sourceTopicID: fixture.rootTopicID,
            into: successor.topic.id,
            at: Self.baseDate.addingTimeInterval(60))

        let published = try await fixture.store.database.write { database in
            try MeetingStore.rebuildMeetingMemoryGraphTopic(
                fixture.rootTopicID.rawValue.uuidString,
                in: database)
        }
        let topicTargets = try await fixture.store.database.read { database in
            (
                try String.fetchAll(
                    database,
                    sql: "SELECT topicID FROM meetingMemoryGraphMeetingTopic"),
                try String.fetchAll(
                    database,
                    sql: "SELECT topicID FROM meetingMemoryGraphTopicQuestion"),
                try String.fetchAll(
                    database,
                    sql: "SELECT topicID FROM meetingMemoryGraphDecisionTopic")
            )
        }
        let successorID = successor.topic.id.rawValue.uuidString

        XCTAssertEqual(published, 3)
        XCTAssertEqual(topicTargets.0, [successorID])
        XCTAssertEqual(topicTargets.1, [successorID])
        XCTAssertEqual(topicTargets.2, [successorID])
    }

    func testBlockerProjectionPreservesClearedHistoryAndRemovesDeletedEndpoints()
        async throws
    {
        let fixture = try await seededGraphFixture()
        let blockerID = DecisionCommitmentBlockerID()
        _ = try await fixture.store.confirmDecisionCommitmentBlocker(
            DecisionCommitmentBlockerConfirmation(
                blockerID: blockerID,
                decisionID: fixture.decisionID,
                commitmentID: fixture.commitmentID,
                evidence: DecisionCommitmentBlockerEvidence(
                    meetingID: fixture.meeting.id,
                    sourceTranscriptRevision: fixture.meeting.transcriptRevision,
                    segmentIDs: [fixture.segmentIDs[0]]),
                confirmedAt: Self.baseDate.addingTimeInterval(30)))
        _ = try await projectAll(in: fixture.store)

        let opened = try await fixture.store.meetingMemoryGraphProjectionSnapshot()
        XCTAssertEqual(
            opened.meetingBlockers,
            [.init(meetingID: fixture.meeting.id, blockerID: blockerID)])
        XCTAssertEqual(
            opened.decisionCommitmentBlockers,
            [.init(
                blockerID: blockerID,
                decisionID: fixture.decisionID,
                commitmentID: fixture.commitmentID)])

        let clearMeeting = Meeting(
            title: "Security clearance",
            startedAt: Self.baseDate.addingTimeInterval(100))
        let clearSegment = TranscriptSegment(
            meetingID: clearMeeting.id,
            channel: .system,
            text: "Security cleared the launch blocker.",
            language: "en",
            startTime: 0,
            endTime: 3,
            isFinal: true)
        try await fixture.store.save(clearMeeting)
        try await fixture.store.save([clearSegment])
        _ = try await fixture.store.applyDecisionCommitmentBlockerTransition(
            DecisionBlockerTransitionConfirmation(
                blockerID: blockerID,
                transition: .clear,
                evidence: DecisionCommitmentBlockerEvidence(
                    meetingID: clearMeeting.id,
                    sourceTranscriptRevision: clearMeeting.transcriptRevision,
                    segmentIDs: [clearSegment.id]),
                confirmedAt: clearMeeting.startedAt.addingTimeInterval(4)))
        _ = try await projectAll(in: fixture.store)

        let cleared = try await fixture.store.meetingMemoryGraphProjectionSnapshot()
        XCTAssertEqual(
            Set(cleared.meetingBlockers),
            [
                .init(meetingID: fixture.meeting.id, blockerID: blockerID),
                .init(meetingID: clearMeeting.id, blockerID: blockerID)
            ])
        XCTAssertEqual(cleared.decisionCommitmentBlockers, opened.decisionCommitmentBlockers)
        let active = try await fixture.store.activeDecisionCommitmentBlockers(
            for: fixture.commitmentID)
        XCTAssertTrue(active.isEmpty)

        try await fixture.store.database.write { database in
            try database.execute(
                sql: "UPDATE commitment SET deletedAt = ? WHERE id = ?",
                arguments: [
                    Self.baseDate.addingTimeInterval(200),
                    fixture.commitmentID.rawValue.uuidString
                ])
        }
        _ = try await projectAll(in: fixture.store)

        let deletedEndpoint = try await fixture.store
            .meetingMemoryGraphProjectionSnapshot()
        XCTAssertTrue(deletedEndpoint.meetingBlockers.isEmpty)
        XCTAssertTrue(deletedEndpoint.decisionCommitmentBlockers.isEmpty)
    }

    func testPartialBatchDoesNotAdvanceHighWaterAndBoundedChangesRemoveEdges() async throws {
        let fixture = try await seededGraphFixture()
        _ = try await projectAll(in: fixture.store)
        let completedGeneration = try await projectionGeneration(in: fixture.store)

        try await fixture.store.database.write { database in
            try database.execute(
                sql: "UPDATE speaker SET personID = NULL WHERE id = ?",
                arguments: [fixture.speakerID.rawValue.uuidString])
        }
        _ = try await fixture.store.applyCommitmentTransition(
            .reassign(.unassigned),
            to: fixture.commitmentID,
            at: Self.baseDate.addingTimeInterval(60))
        let pendingGeneration = try await sourceGeneration(in: fixture.store)
        let owner = "graph-partial-owner"
        let job = try await claimGraphJob(in: fixture.store, owner: owner)

        let first = try await fixture.store.projectMeetingMemoryGraphBatch(
            jobID: job.id,
            owner: owner,
            through: pendingGeneration,
            limit: 1)
        let generationAfterFirst = try await projectionGeneration(in: fixture.store)
        let pendingAfterFirst = try await fixture.store
            .pendingMeetingMemoryGraphInvalidationCount()

        XCTAssertEqual(first.rebuiltScopes, 1)
        XCTAssertEqual(generationAfterFirst, completedGeneration)
        XCTAssertGreaterThan(pendingAfterFirst, 0)
        do {
            _ = try await fixture.store.meetingMemoryGraphProjectionSnapshot()
            XCTFail("A partially rebuilt graph must fail closed")
        } catch {
            XCTAssertTrue(error is StorageError)
        }

        let second = try await fixture.store.projectMeetingMemoryGraphBatch(
            jobID: job.id,
            owner: owner,
            through: pendingGeneration,
            limit: 16)
        let snapshot = try await fixture.store.meetingMemoryGraphProjectionSnapshot()
        let completedAfterSecond = try await projectionGeneration(in: fixture.store)
        let pendingAfterSecond = try await fixture.store
            .pendingMeetingMemoryGraphInvalidationCount()

        XCTAssertGreaterThanOrEqual(second.rebuiltScopes, 1)
        XCTAssertEqual(completedAfterSecond, pendingGeneration)
        XCTAssertTrue(snapshot.meetingPeople.isEmpty)
        XCTAssertTrue(snapshot.commitmentPeople.isEmpty)
        XCTAssertEqual(snapshot.meetingCommitments.count, 1)
        XCTAssertEqual(pendingAfterSecond, 0)
    }

    func testCorrectionAndDeletionInvalidateOnlyTheMeetingSubgraph() async throws {
        let fixture = try await seededGraphFixture()
        _ = try await projectAll(in: fixture.store)

        try await fixture.store.database.write { database in
            try database.execute(
                sql: "UPDATE meeting SET transcriptRevision = 1 WHERE id = ?",
                arguments: [fixture.meeting.id.rawValue.uuidString])
        }
        let correctedScopes = try await pendingScopes(in: fixture.store)
        XCTAssertEqual(correctedScopes, ["meeting:\(fixture.meeting.id.rawValue.uuidString)"])
        _ = try await projectAll(in: fixture.store)
        let afterCorrection = try await fixture.store.meetingMemoryGraphProjectionSnapshot()
        XCTAssertEqual(afterCorrection.meetingTopics.count, 1)
        XCTAssertEqual(afterCorrection.meetingDecisions.count, 1)

        let deletedAt = Self.baseDate.addingTimeInterval(120)
        try await fixture.store.database.write { database in
            try database.execute(
                sql: "UPDATE meeting SET deletedAt = ? WHERE id = ?",
                arguments: [deletedAt, fixture.meeting.id.rawValue.uuidString])
        }
        let deletedScopes = try await pendingScopes(in: fixture.store)
        XCTAssertEqual(deletedScopes, ["meeting:\(fixture.meeting.id.rawValue.uuidString)"])
        _ = try await projectAll(in: fixture.store)
        let afterDeletion = try await fixture.store.meetingMemoryGraphProjectionSnapshot()

        XCTAssertTrue(afterDeletion.meetingPeople.isEmpty)
        XCTAssertTrue(afterDeletion.meetingTopics.isEmpty)
        XCTAssertTrue(afterDeletion.meetingDecisions.isEmpty)
        XCTAssertTrue(afterDeletion.meetingCommitments.isEmpty)
        XCTAssertTrue(afterDeletion.meetingQuestions.isEmpty)
        XCTAssertEqual(afterDeletion.commitmentPeople.count, 1)
        XCTAssertEqual(afterDeletion.topicQuestions.count, 1)
    }

    func testNonTopologyLifecycleChangesDoNotScheduleProjectionWork() async throws {
        let fixture = try await seededGraphFixture()
        _ = try await projectAll(in: fixture.store)
        let completedGeneration = try await sourceGeneration(in: fixture.store)
        let triggerSQL = try await fixture.store.database.read { database in
            try Dictionary(
                uniqueKeysWithValues: Row.fetchAll(
                    database,
                    sql: """
                        SELECT name, sql FROM sqlite_master
                        WHERE type = 'trigger'
                          AND name IN (
                              'memoryGraphDecision_au',
                              'memoryGraphCommitment_au'
                          )
                        """)
                    .map { row in
                        (row["name"] as String, row["sql"] as String)
                    })
        }

        _ = try await fixture.store.applyCommitmentTransition(
            .reschedule(Self.baseDate.addingTimeInterval(3_600)),
            to: fixture.commitmentID,
            at: Self.baseDate.addingTimeInterval(180))
        _ = try await fixture.store.applyCommitmentTransition(
            .complete,
            to: fixture.commitmentID,
            at: Self.baseDate.addingTimeInterval(181))

        let currentGeneration = try await sourceGeneration(in: fixture.store)
        let scopes = try await pendingScopes(in: fixture.store)

        XCTAssertFalse(try XCTUnwrap(triggerSQL["memoryGraphDecision_au"])
            .contains("UPDATE OF status"))
        let commitmentTrigger = try XCTUnwrap(triggerSQL["memoryGraphCommitment_au"])
        XCTAssertFalse(commitmentTrigger.contains("UPDATE OF status"))
        XCTAssertFalse(commitmentTrigger.contains("dueAt"))
        XCTAssertEqual(currentGeneration, completedGeneration)
        XCTAssertTrue(scopes.isEmpty)
    }

    func testQuestionTransitionAddsOnlyItsEvidenceMeetingEdge() async throws {
        let fixture = try await seededGraphFixture()
        _ = try await projectAll(in: fixture.store)
        let followUp = Meeting(
            title: "Question follow-up",
            startedAt: Self.baseDate.addingTimeInterval(3_600))
        let evidence = TranscriptSegment(
            meetingID: followUp.id,
            channel: .system,
            text: "Legal confirmed the release window.",
            language: "en",
            startTime: 2,
            endTime: 5,
            isFinal: true)
        try await fixture.store.save(followUp)
        try await fixture.store.save([evidence])

        _ = try await fixture.store.applyMeetingQuestionTransition(
            MeetingQuestionTransitionConfirmation(
                questionID: fixture.questionID,
                transition: .resolve,
                evidence: MeetingQuestionEvidence(
                    meetingID: followUp.id,
                    sourceTranscriptRevision: followUp.transcriptRevision,
                    segmentIDs: [evidence.id]),
                confirmedAt: followUp.startedAt.addingTimeInterval(10)))

        let transitionScopes = try await pendingScopes(in: fixture.store)
        XCTAssertEqual(
            transitionScopes,
            ["meeting:\(followUp.id.rawValue.uuidString)"])
        _ = try await projectAll(in: fixture.store)
        let snapshot = try await fixture.store.meetingMemoryGraphProjectionSnapshot()
        XCTAssertEqual(
            Set(snapshot.meetingQuestions),
            Set([
                .init(meetingID: fixture.meeting.id, questionID: fixture.questionID),
                .init(meetingID: followUp.id, questionID: fixture.questionID),
            ]))
        XCTAssertEqual(
            snapshot.topicQuestions,
            [.init(topicID: fixture.rootTopicID, questionID: fixture.questionID)])
    }

    func testSoftDeletedTopicRemovesItsQuestionProjectionEdge() async throws {
        let fixture = try await seededGraphFixture()
        _ = try await projectAll(in: fixture.store)

        let topicCreatedAt = try await fixture.store.database.read { database in
            try XCTUnwrap(Date.fetchOne(
                database,
                sql: "SELECT createdAt FROM topic WHERE id = ?",
                arguments: [fixture.rootTopicID.rawValue.uuidString]))
        }

        try await fixture.store.database.write { database in
            try database.execute(
                sql: "UPDATE topic SET deletedAt = ? WHERE id = ?",
                arguments: [
                    topicCreatedAt.addingTimeInterval(120),
                    fixture.rootTopicID.rawValue.uuidString,
                ])
        }

        let scopes = try await pendingScopes(in: fixture.store)
        XCTAssertEqual(
            scopes,
            ["topic:\(fixture.rootTopicID.rawValue.uuidString)"])
        _ = try await projectAll(in: fixture.store)
        let snapshot = try await fixture.store.meetingMemoryGraphProjectionSnapshot()

        XCTAssertTrue(snapshot.meetingTopics.isEmpty)
        XCTAssertTrue(snapshot.topicQuestions.isEmpty)
        XCTAssertEqual(
            snapshot.meetingQuestions,
            [.init(meetingID: fixture.meeting.id, questionID: fixture.questionID)])
    }

    func testProfileChangeRebuildsEveryScopeWithoutTouchingAuthority() async throws {
        let fixture = try await seededGraphFixture()
        _ = try await projectAll(in: fixture.store)
        let alternateFingerprint = String(repeating: "a", count: 64)
        let owner = "graph-alternate-profile-owner"
        let job = try await claimGraphJob(
            in: fixture.store,
            owner: owner,
            targetFingerprint: alternateFingerprint)

        let rebuilt = try await ProjectMeetingMemoryGraph(store: fixture.store).all(
            job: job,
            owner: owner,
            batchSize: 1)
        let storedFingerprint = try await projectionFingerprint(in: fixture.store)
        let counts = try await graphEdgeCounts(in: fixture.store)
        let requiresDefaultProfile = try await fixture.store
            .meetingMemoryGraphRequiresMaintenance()

        XCTAssertTrue(rebuilt.resetProjection)
        XCTAssertGreaterThanOrEqual(rebuilt.rebuiltScopes, 5)
        XCTAssertEqual(storedFingerprint, alternateFingerprint)
        XCTAssertEqual(counts, [1, 1, 1, 1, 1, 1, 1])
        XCTAssertTrue(requiresDefaultProfile)
        do {
            _ = try await fixture.store.meetingMemoryGraphProjectionSnapshot()
            XCTFail("The default snapshot must reject an alternate profile")
        } catch {
            XCTAssertTrue(error is StorageError)
        }
    }

    func testProfileResetClearsLaterEdgeFamiliesBeforeTheFirstPartialBatch() async throws {
        let fixture = try await seededGraphFixture()
        _ = try await fixture.store.confirmDecisionTopicLink(
            DecisionTopicLinkConfirmation(
                decisionID: fixture.decisionID,
                topicID: fixture.rootTopicID,
                observationID: fixture.decisionObservationID,
                confirmedAt: Self.baseDate.addingTimeInterval(30)))
        _ = try await projectAll(in: fixture.store)
        let before = try await fixture.store.database.read { database in
            try Int.fetchOne(
                database,
                sql: "SELECT COUNT(*) FROM meetingMemoryGraphDecisionTopic") ?? 0
        }
        let alternateFingerprint = String(repeating: "a", count: 64)
        let owner = "graph-partial-profile-reset-owner"
        let job = try await claimGraphJob(
            in: fixture.store,
            owner: owner,
            targetFingerprint: alternateFingerprint)

        let first = try await fixture.store.projectMeetingMemoryGraphBatch(
            jobID: job.id,
            owner: owner,
            targetFingerprint: job.targetFingerprint,
            through: job.sourceGeneration,
            limit: 1)
        let after = try await fixture.store.database.read { database in
            try Int.fetchOne(
                database,
                sql: "SELECT COUNT(*) FROM meetingMemoryGraphDecisionTopic") ?? 0
        }
        let pending = try await fixture.store
            .pendingMeetingMemoryGraphInvalidationCount()

        XCTAssertEqual(before, 1)
        XCTAssertTrue(first.resetProjection)
        XCTAssertEqual(first.rebuiltScopes, 1)
        XCTAssertEqual(after, 0)
        XCTAssertGreaterThan(pending, 0)
    }

    func testCompletedProfileCanBeReadmittedAtTheSameSourceGeneration() async throws {
        let fixture = try await seededGraphFixture()
        let canonicalFingerprint = MeetingMemoryGraphProjectionProfile.fingerprint
        let alternateFingerprint = String(repeating: "a", count: 64)
        _ = try await projectAll(in: fixture.store)
        let generation = try await sourceGeneration(in: fixture.store)
        let canonicalEdges = try await graphEdgeCounts(in: fixture.store)
        _ = try await projectAll(
            in: fixture.store,
            targetFingerprint: alternateFingerprint)

        let returned = try await projectAll(
            in: fixture.store,
            targetFingerprint: canonicalFingerprint)
        let jobs = try await fixture.store.derivedMaintenanceJobs(
            kind: .meetingMemoryGraph)
        let snapshot = try await fixture.store.meetingMemoryGraphProjectionSnapshot()
        let returnedGeneration = try await sourceGeneration(in: fixture.store)
        let returnedFingerprint = try await projectionFingerprint(in: fixture.store)
        let returnedEdges = try await graphEdgeCounts(in: fixture.store)
        let requiresMaintenance = try await fixture.store
            .meetingMemoryGraphRequiresMaintenance()

        XCTAssertTrue(returned.resetProjection)
        XCTAssertEqual(returnedGeneration, generation)
        XCTAssertEqual(returnedFingerprint, canonicalFingerprint)
        XCTAssertEqual(returnedEdges, canonicalEdges)
        XCTAssertFalse(requiresMaintenance)
        XCTAssertEqual(snapshot.meetingPeople.count, 1)
        XCTAssertEqual(snapshot.meetingTopics.count, 1)
        XCTAssertEqual(snapshot.meetingDecisions.count, 1)
        XCTAssertEqual(snapshot.meetingCommitments.count, 1)
        XCTAssertEqual(snapshot.commitmentPeople.count, 1)
        XCTAssertEqual(snapshot.meetingQuestions.count, 1)
        XCTAssertEqual(snapshot.topicQuestions.count, 1)
        XCTAssertEqual(jobs.count, 2, "readmission must reuse the exact operation")
        XCTAssertEqual(
            jobs.filter { $0.targetFingerprint == canonicalFingerprint }.map(\.state),
            [.succeeded])
    }

    func testCancelledProfileOperationCanBeReadmittedWhileProjectionNeedsIt() async throws {
        let fixture = try await seededGraphFixture()
        let canonicalFingerprint = MeetingMemoryGraphProjectionProfile.fingerprint
        let alternateFingerprint = String(repeating: "a", count: 64)
        let timestamp = Self.baseDate.addingTimeInterval(1_000)
        let canonical = try await fixture.store.admitMeetingMemoryGraphMaintenance(
            targetFingerprint: canonicalFingerprint,
            at: timestamp)
        _ = try await fixture.store.admitMeetingMemoryGraphMaintenance(
            targetFingerprint: alternateFingerprint,
            at: timestamp.addingTimeInterval(1))

        let readmitted = try await fixture.store.admitMeetingMemoryGraphMaintenance(
            targetFingerprint: canonicalFingerprint,
            at: timestamp.addingTimeInterval(2))
        let claimed = try await fixture.store.claimMeetingMemoryGraphMaintenance(
            targetFingerprint: canonicalFingerprint,
            owner: "graph-readmitted-cancelled-owner",
            leaseDuration: 60,
            at: timestamp.addingTimeInterval(2))

        XCTAssertEqual(readmitted.id, canonical.id)
        XCTAssertEqual(readmitted.state, .pending)
        XCTAssertEqual(readmitted.attempt, 0)
        XCTAssertEqual(claimed?.id, canonical.id)
        XCTAssertEqual(claimed?.attempt, 1)
    }

    func testFailedProfileOperationRemainsTerminalWhenProjectionNeedsIt() async throws {
        let fixture = try await seededGraphFixture()
        let fingerprint = MeetingMemoryGraphProjectionProfile.fingerprint
        let timestamp = Self.baseDate.addingTimeInterval(2_000)
        _ = try await fixture.store.admitMeetingMemoryGraphMaintenance(
            targetFingerprint: fingerprint,
            maxAttempts: 1,
            at: timestamp)
        let claimed = try await fixture.store.claimMeetingMemoryGraphMaintenance(
            targetFingerprint: fingerprint,
            owner: "graph-terminal-failure-owner",
            leaseDuration: 60,
            at: timestamp)
        let job = try XCTUnwrap(claimed)
        let failed = try await fixture.store.failMeetingMemoryGraphMaintenance(
            job.id,
            owner: "graph-terminal-failure-owner",
            errorCode: "maintenance.memory-graph.failed",
            retryAt: timestamp.addingTimeInterval(5),
            at: timestamp.addingTimeInterval(1))

        let readmitted = try await fixture.store.admitMeetingMemoryGraphMaintenance(
            targetFingerprint: fingerprint,
            maxAttempts: 3,
            at: timestamp.addingTimeInterval(2))
        let secondClaim = try await fixture.store.claimMeetingMemoryGraphMaintenance(
            targetFingerprint: fingerprint,
            owner: "graph-terminal-failure-owner",
            leaseDuration: 60,
            at: timestamp.addingTimeInterval(2))
        let requiresMaintenance = try await fixture.store
            .meetingMemoryGraphRequiresMaintenance()

        XCTAssertEqual(failed.state, .failed)
        XCTAssertEqual(readmitted.id, job.id)
        XCTAssertEqual(readmitted.state, .failed)
        XCTAssertEqual(readmitted.attempt, 1)
        XCTAssertNil(secondClaim)
        XCTAssertTrue(requiresMaintenance)
    }

    func testGovernorPauseCommitsOneBatchAndResumeDrainsTheCursor() async throws {
        let fixture = try await seededGraphFixture()
        let owner = "graph-governor-owner"
        let job = try await claimGraphJob(in: fixture.store, owner: owner)
        let pausedProjector = ProjectMeetingMemoryGraph(
            store: fixture.store,
            maintenanceGate: DurableMaintenanceGate { _, phase in
                phase == .admission ? .proceed : .pause
            })

        let paused = try await pausedProjector.all(
            job: job,
            owner: owner,
            batchSize: 1)
        let pendingAfterPause = try await fixture.store
            .pendingMeetingMemoryGraphInvalidationCount()

        XCTAssertEqual(paused.rebuiltScopes, 1)
        XCTAssertTrue(paused.pausedByPolicy)
        XCTAssertGreaterThan(pendingAfterPause, 0)

        let resumed = try await ProjectMeetingMemoryGraph(store: fixture.store).all(
            job: job,
            owner: owner,
            batchSize: 1)
        let pendingAfterResume = try await fixture.store
            .pendingMeetingMemoryGraphInvalidationCount()

        XCTAssertFalse(resumed.pausedByPolicy)
        XCTAssertGreaterThan(resumed.rebuiltScopes, 0)
        XCTAssertEqual(pendingAfterResume, 0)
    }

    func testExpiredLeaseResumesCommittedCursorWithoutDuplicateEdges() async throws {
        let fixture = try await seededGraphFixture()
        let startedAt = Self.baseDate.addingTimeInterval(300)
        let admitted = try await fixture.store.admitMeetingMemoryGraphMaintenance(
            at: startedAt)
        let claimedBeforeRelaunch = try await fixture.store.claimMeetingMemoryGraphMaintenance(
            owner: "graph-owner-before-relaunch",
            leaseDuration: 1,
            at: startedAt)
        let first = try XCTUnwrap(claimedBeforeRelaunch)
        let partial = try await fixture.store.projectMeetingMemoryGraphBatch(
            jobID: first.id,
            owner: "graph-owner-before-relaunch",
            through: first.sourceGeneration,
            limit: 1,
            at: startedAt)

        let relaunchedAt = startedAt.addingTimeInterval(2)
        let recovered = try await fixture.store.recoverExpiredMeetingMemoryGraphMaintenance(
            at: relaunchedAt)
        XCTAssertEqual(recovered, 1)
        do {
            _ = try await fixture.store.projectMeetingMemoryGraphBatch(
                jobID: first.id,
                owner: "graph-owner-before-relaunch",
                through: first.sourceGeneration,
                at: relaunchedAt)
            XCTFail("An expired owner must not publish")
        } catch {
            XCTAssertTrue(error is StorageError)
        }
        let claimedAfterRelaunch = try await fixture.store.claimMeetingMemoryGraphMaintenance(
            owner: "graph-owner-after-relaunch",
            leaseDuration: 60,
            at: relaunchedAt)
        let second = try XCTUnwrap(claimedAfterRelaunch)
        _ = try await ProjectMeetingMemoryGraph(
            store: fixture.store,
            now: { relaunchedAt }).all(
            job: second,
            owner: "graph-owner-after-relaunch",
            batchSize: 1)
        let completed = try await fixture.store.completeMeetingMemoryGraphMaintenance(
            second.id,
            owner: "graph-owner-after-relaunch",
            at: relaunchedAt.addingTimeInterval(1))
        let jobs = try await fixture.store.derivedMaintenanceJobs(kind: .meetingMemoryGraph)
        let snapshot = try await fixture.store.meetingMemoryGraphProjectionSnapshot()

        XCTAssertEqual(first.id, admitted.id)
        XCTAssertEqual(second.id, admitted.id)
        XCTAssertEqual(partial.rebuiltScopes, 1)
        XCTAssertEqual(completed.state, .succeeded)
        XCTAssertEqual(completed.attempt, 2)
        XCTAssertEqual(jobs.count, 1)
        XCTAssertEqual(snapshot.meetingPeople.count, 1)
        XCTAssertEqual(snapshot.meetingTopics.count, 1)
        XCTAssertEqual(snapshot.meetingDecisions.count, 1)
        XCTAssertEqual(snapshot.meetingCommitments.count, 1)
        XCTAssertEqual(snapshot.commitmentPeople.count, 1)
        XCTAssertEqual(snapshot.meetingQuestions.count, 1)
        XCTAssertEqual(snapshot.topicQuestions.count, 1)
    }

    func testCaptureDeniesDurableAdmission() async throws {
        let fixture = try await seededGraphFixture()
        let workflow = ProcessMeetingMemoryGraphMaintenance(
            store: fixture.store,
            projector: ProjectMeetingMemoryGraph(store: fixture.store),
            mayStart: { false })

        let result = try await workflow.execute(owner: "graph-capture-owner")
        let jobs = try await fixture.store.derivedMaintenanceJobs(kind: .meetingMemoryGraph)
        let pending = try await fixture.store.pendingMeetingMemoryGraphInvalidationCount()

        XCTAssertEqual(result, .paused)
        XCTAssertTrue(jobs.isEmpty)
        XCTAssertGreaterThan(pending, 0)
    }

    func testTransientHeartbeatFailureKeepsTheGraphLeaseAlive() async throws {
        let fixture = try await seededGraphFixture()
        let thirdBeat = expectation(description: "heartbeat survives a transient failure")
        let release = AsyncStream<Void>.makeStream()
        let store = FlakyHeartbeatGraphStore(
            base: fixture.store,
            onBeat: { if $0 == 3 { thirdBeat.fulfill() } },
            completion: release.stream)
        let workflow = ProcessMeetingMemoryGraphMaintenance(
            store: store,
            projector: ProjectMeetingMemoryGraph(store: fixture.store),
            heartbeatInterval: .milliseconds(10))
        let run = Task { try await workflow.execute(owner: "graph-flaky-owner") }

        await fulfillment(of: [thirdBeat], timeout: 5)
        release.continuation.finish()
        _ = try await run.value
        let jobs = try await fixture.store.derivedMaintenanceJobs(kind: .meetingMemoryGraph)

        XCTAssertEqual(jobs.map(\.state), [.succeeded])
        XCTAssertEqual(jobs.map(\.attempt), [1])
        let beats = await store.beatCount
        XCTAssertGreaterThan(beats, 1)
    }

    func testSemanticAndGraphMaintenanceOwnIndependentLeases() async throws {
        let fixture = try await seededGraphFixture()
        let fingerprint = MeetingMemoryGraphProjectionProfile.fingerprint
        _ = try await fixture.store.admitSemanticCorpusMaintenance(
            targetFingerprint: fingerprint)
        _ = try await fixture.store.admitMeetingMemoryGraphMaintenance(
            targetFingerprint: fingerprint)
        let semantic = try await fixture.store.claimSemanticCorpusMaintenance(
            targetFingerprint: fingerprint,
            owner: "semantic-owner",
            leaseDuration: 60)
        let graph = try await fixture.store.claimMeetingMemoryGraphMaintenance(
            targetFingerprint: fingerprint,
            owner: "graph-owner",
            leaseDuration: 60)

        let claimedSemantic = try XCTUnwrap(semantic)
        let claimedGraph = try XCTUnwrap(graph)
        XCTAssertNotEqual(claimedSemantic.id, claimedGraph.id)
        XCTAssertEqual(claimedSemantic.kind, .semanticCorpus)
        XCTAssertEqual(claimedGraph.kind, .meetingMemoryGraph)
        do {
            _ = try await fixture.store.completeSemanticCorpusMaintenance(
                claimedGraph.id,
                owner: "graph-owner")
            XCTFail("A derived owner must not settle another maintenance kind")
        } catch {
            XCTAssertTrue(error is StorageError)
        }
    }

    private struct GraphFixture {
        let store: MeetingStore
        let meeting: Meeting
        let speakerID: SpeakerID
        let personID: PersonID
        let rootTopicID: TopicID
        let observedTopicID: TopicID
        let decisionID: DecisionID
        let decisionObservationID: SummaryDecisionID
        let commitmentID: CommitmentID
        let questionID: MeetingQuestionID
        let segmentIDs: [UUID]
    }

    private func seededGraphFixture() async throws -> GraphFixture {
        let store = try MeetingStore.inMemory()
        let baseDate = Self.baseDate
        let meeting = Meeting(title: "Graph projection", startedAt: baseDate)
        let speaker = Speaker(meetingID: meeting.id, label: "S1")
        let segments = [
            TranscriptSegment(
                meetingID: meeting.id,
                speakerID: speaker.id,
                channel: .system,
                text: "The release plan is approved.",
                language: "en",
                startTime: 0,
                endTime: 4,
                isFinal: true),
            TranscriptSegment(
                meetingID: meeting.id,
                speakerID: speaker.id,
                channel: .system,
                text: "El plan de lanzamiento sigue aprobado.",
                language: "es",
                startTime: 5,
                endTime: 9,
                isFinal: true),
        ]
        try await store.save(meeting)
        try await store.save([speaker])
        try await store.save(segments)
        let person = try await store.createPersonAndLink(
            speakerID: speaker.id,
            preferredName: "Ana",
            source: .manualName)
        let rootTopic = try await store.createTopicAndLink(TopicLinkProposal(
            meetingID: meeting.id,
            segmentID: segments[0].id,
            sourceTranscriptRevision: meeting.transcriptRevision,
            observedLabel: "Release plan",
            language: "en",
            origin: .manual))
        let observedTopic = try await store.linkTopic(
            TopicLinkProposal(
                meetingID: meeting.id,
                segmentID: segments[1].id,
                sourceTranscriptRevision: meeting.transcriptRevision,
                observedLabel: "Plan de lanzamiento",
                language: "es",
                origin: .generatedSimilarity,
                similarityCandidate: TopicSimilarityCandidate(
                    topicID: rootTopic.topic.id,
                    similarity: 0.91,
                    profileFingerprint: "graph-projection-test-profile")),
            to: rootTopic.topic.id)
        let commitment = try await store.confirmCommitment(
            CommitmentConfirmation(
                title: "Prepare release notes",
                assignee: .person(person.person.id),
                origin: .manual(meetingID: meeting.id)),
            at: baseDate.addingTimeInterval(20))
        let question = try await store.confirmMeetingQuestion(
            MeetingQuestionConfirmation(
                topicID: rootTopic.topic.id,
                text: "Which release window remains open?",
                evidence: MeetingQuestionEvidence(
                    meetingID: meeting.id,
                    sourceTranscriptRevision: meeting.transcriptRevision,
                    segmentIDs: [segments[1].id]),
                confirmedAt: baseDate.addingTimeInterval(21)))
        let decisionID = DecisionID()
        let decisionSourceID = DecisionSourceID()
        let decisionObservationID = SummaryDecisionID()
        try await store.database.write { database in
            try database.execute(
                sql: """
                    INSERT INTO decisionContinuity (
                        id, statement, status, createdAt, updatedAt, deletedAt
                    ) VALUES (?, 'Ship the release.', 'confirmed', ?, ?, NULL)
                    """,
                arguments: [decisionID.rawValue.uuidString, baseDate, baseDate])
            try database.execute(
                sql: """
                    INSERT INTO decisionContinuitySource (
                        id, decisionID, summaryDecisionID, summaryID, meetingID,
                        observedStatement, sourceTranscriptRevision, observedAt, linkedAt
                    ) VALUES (?, ?, ?, ?, ?, 'Ship the release.', 0, ?, ?)
                    """,
                arguments: [
                    decisionSourceID.rawValue.uuidString,
                    decisionID.rawValue.uuidString,
                    decisionObservationID.rawValue.uuidString,
                    SummaryID().rawValue.uuidString,
                    meeting.id.rawValue.uuidString,
                    baseDate,
                    baseDate,
                ])
            try database.execute(
                sql: """
                    INSERT INTO decisionContinuityEvidenceSegment (
                        sourceID, segmentID, ordinal
                    ) VALUES (?, ?, 0)
                    """,
                arguments: [
                    decisionSourceID.rawValue.uuidString,
                    segments[0].id.uuidString,
                ])
            try database.execute(
                sql: """
                    INSERT INTO decisionContinuityEvent (
                        id, decisionID, kind, sourceID, relatedDecisionID, occurredAt
                    ) VALUES (?, ?, 'confirm', ?, NULL, ?)
                    """,
                arguments: [
                    DecisionEventID().rawValue.uuidString,
                    decisionID.rawValue.uuidString,
                    decisionSourceID.rawValue.uuidString,
                    baseDate,
                ])
        }
        return GraphFixture(
            store: store,
            meeting: meeting,
            speakerID: speaker.id,
            personID: person.person.id,
            rootTopicID: rootTopic.topic.id,
            observedTopicID: observedTopic.observedTopic.id,
            decisionID: decisionID,
            decisionObservationID: decisionObservationID,
            commitmentID: commitment.commitment.id,
            questionID: question.question.id,
            segmentIDs: segments.map(\.id))
    }

    private func sourceGeneration(in store: MeetingStore) async throws -> Int {
        try await store.database.read { database in
            try XCTUnwrap(Int.fetchOne(
                database,
                sql: """
                    SELECT sourceGeneration FROM derivedMaintenanceSource
                    WHERE kind = 'meeting-memory-graph'
                    """))
        }
    }

    private func projectionGeneration(in store: MeetingStore) async throws -> Int {
        try await store.database.read { database in
            try XCTUnwrap(Int.fetchOne(
                database,
                sql: """
                    SELECT sourceGeneration FROM meetingMemoryGraphProjectionState
                    WHERE id = 'current'
                    """))
        }
    }

    private func projectionFingerprint(in store: MeetingStore) async throws -> String? {
        try await store.database.read { database in
            try String.fetchOne(
                database,
                sql: """
                    SELECT profileFingerprint FROM meetingMemoryGraphProjectionState
                    WHERE id = 'current'
                    """)
        }
    }

    private func pendingScopes(in store: MeetingStore) async throws -> [String] {
        try await store.database.read { database in
            try Row.fetchAll(
                database,
                sql: """
                    SELECT scopeKind, scopeID
                    FROM meetingMemoryGraphInvalidation
                    ORDER BY scopeKind, scopeID
                    """)
                .map { row in
                    "\(row["scopeKind"] as String):\(row["scopeID"] as String)"
                }
        }
    }

    private func claimGraphJob(
        in store: MeetingStore,
        owner: String,
        targetFingerprint: String = MeetingMemoryGraphProjectionProfile.fingerprint,
        at timestamp: Date = Date()
    ) async throws -> DerivedMaintenanceJob {
        _ = try await store.admitMeetingMemoryGraphMaintenance(
            targetFingerprint: targetFingerprint,
            at: timestamp)
        let claimed = try await store.claimMeetingMemoryGraphMaintenance(
            targetFingerprint: targetFingerprint,
            owner: owner,
            leaseDuration: 120,
            at: timestamp)
        let jobs = try await store.derivedMaintenanceJobs(kind: .meetingMemoryGraph)
        return try XCTUnwrap(claimed, "Graph jobs: \(jobs)")
    }

    @discardableResult
    private func projectAll(
        in store: MeetingStore,
        targetFingerprint: String = MeetingMemoryGraphProjectionProfile.fingerprint,
        batchSize: Int = 128
    ) async throws -> MeetingMemoryGraphProjectionResult {
        let owner = "graph-test-owner-\(UUID().uuidString)"
        let generation = try await sourceGeneration(in: store)
        let timestamp = Self.baseDate.addingTimeInterval(
            TimeInterval(10_000 + generation))
        let job = try await claimGraphJob(
            in: store,
            owner: owner,
            targetFingerprint: targetFingerprint,
            at: timestamp)
        let result = try await ProjectMeetingMemoryGraph(
            store: store,
            now: { timestamp }).all(
            job: job,
            owner: owner,
            batchSize: batchSize)
        _ = try await store.completeMeetingMemoryGraphMaintenance(
            job.id,
            owner: owner,
            at: timestamp)
        return result
    }

    private func graphEdgeCounts(in store: MeetingStore) async throws -> [Int] {
        try await store.database.read { database in
            try [
                "meetingMemoryGraphMeetingPerson",
                "meetingMemoryGraphMeetingTopic",
                "meetingMemoryGraphMeetingDecision",
                "meetingMemoryGraphMeetingCommitment",
                "meetingMemoryGraphCommitmentPerson",
                "meetingMemoryGraphMeetingQuestion",
                "meetingMemoryGraphTopicQuestion",
            ].map { table in
                try Int.fetchOne(database, sql: "SELECT COUNT(*) FROM \(table)") ?? 0
            }
        }
    }
}

/// Forwards to the real store, but its first heartbeat fails like a busy
/// database and completion waits until the test has seen later beats.
private actor FlakyHeartbeatGraphStore: MeetingMemoryGraphMaintenanceStore {
    private let base: MeetingStore
    private let onBeat: @Sendable (Int) -> Void
    private let completion: AsyncStream<Void>
    private(set) var beatCount = 0

    init(
        base: MeetingStore,
        onBeat: @escaping @Sendable (Int) -> Void,
        completion: AsyncStream<Void>
    ) {
        self.base = base
        self.onBeat = onBeat
        self.completion = completion
    }

    func heartbeatMeetingMemoryGraphMaintenance(
        _ id: DerivedMaintenanceJobID,
        owner: String,
        leaseDuration: TimeInterval,
        at timestamp: Date
    ) async throws {
        beatCount += 1
        onBeat(beatCount)
        if beatCount == 1 { throw TransientStoreFailure() }
        try await base.heartbeatMeetingMemoryGraphMaintenance(
            id, owner: owner, leaseDuration: leaseDuration, at: timestamp)
    }

    func completeMeetingMemoryGraphMaintenance(
        _ id: DerivedMaintenanceJobID,
        owner: String,
        at timestamp: Date
    ) async throws -> DerivedMaintenanceJob {
        for await _ in completion {}
        return try await base.completeMeetingMemoryGraphMaintenance(
            id, owner: owner, at: timestamp)
    }

    func meetingMemoryGraphRequiresMaintenance(targetFingerprint: String) async throws -> Bool {
        try await base.meetingMemoryGraphRequiresMaintenance(targetFingerprint: targetFingerprint)
    }

    func admitMeetingMemoryGraphMaintenance(
        targetFingerprint: String, maxAttempts: Int, at timestamp: Date
    ) async throws -> DerivedMaintenanceJob {
        try await base.admitMeetingMemoryGraphMaintenance(
            targetFingerprint: targetFingerprint, maxAttempts: maxAttempts, at: timestamp)
    }

    func claimMeetingMemoryGraphMaintenance(
        targetFingerprint: String, owner: String, leaseDuration: TimeInterval, at timestamp: Date
    ) async throws -> DerivedMaintenanceJob? {
        try await base.claimMeetingMemoryGraphMaintenance(
            targetFingerprint: targetFingerprint, owner: owner,
            leaseDuration: leaseDuration, at: timestamp)
    }

    func suspendMeetingMemoryGraphMaintenance(
        _ id: DerivedMaintenanceJobID, owner: String, at timestamp: Date
    ) async throws -> DerivedMaintenanceJob {
        try await base.suspendMeetingMemoryGraphMaintenance(id, owner: owner, at: timestamp)
    }

    func failMeetingMemoryGraphMaintenance(
        _ id: DerivedMaintenanceJobID, owner: String, errorCode: String,
        retryAt: Date, at timestamp: Date
    ) async throws -> DerivedMaintenanceJob {
        try await base.failMeetingMemoryGraphMaintenance(
            id, owner: owner, errorCode: errorCode, retryAt: retryAt, at: timestamp)
    }

    func recoverExpiredMeetingMemoryGraphMaintenance(at timestamp: Date) async throws -> Int {
        try await base.recoverExpiredMeetingMemoryGraphMaintenance(at: timestamp)
    }

    func nextScheduledMeetingMemoryGraphMaintenanceDate(after timestamp: Date) async throws -> Date? {
        try await base.nextScheduledMeetingMemoryGraphMaintenanceDate(after: timestamp)
    }

    func hasDueMeetingMemoryGraphMaintenance(
        targetFingerprint: String, at timestamp: Date
    ) async throws -> Bool {
        try await base.hasDueMeetingMemoryGraphMaintenance(
            targetFingerprint: targetFingerprint, at: timestamp)
    }
}

private struct TransientStoreFailure: Error {}
