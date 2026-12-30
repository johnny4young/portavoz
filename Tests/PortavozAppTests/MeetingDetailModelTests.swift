import AVFoundation
import ApplicationKit
import Foundation
import PortavozCore
import XCTest
import Testing

@testable import portavoz_app
@testable import PortavozTestSupport

extension MeetingDetailModelTests {
    func testTranscriptPresentationPreservesBothApplicationReadingsAndLineage() async throws {
        let fixture = MeetingDetailModelFixture()
        let client = MeetingDetailModelClientFake(updates: fixture.updates)
        let model = MeetingDetailModel(meetingID: fixture.meeting.id, client: client)
        await model.observe()

        let detail = try XCTUnwrap(model.state.readModel)
        let presentation = try XCTUnwrap(model.state.transcriptPresentation)
        XCTAssertEqual(presentation.current, detail.transcriptContent())
        XCTAssertEqual(presentation.structure, detail.transcriptStructureProjection(
            current: detail.transcriptContent(), accepted: detail.acceptedTranscriptContent()))
        XCTAssertNotEqual(presentation.current.lineage, presentation.structure.accepted.lineage)
    }

    func testOptionalUpdatesAndCoreFailureRetainTheSameTranscriptPresentation() async throws {
        let fixture = MeetingDetailModelFixture()
        let client = MeetingDetailModelClientFake(updates: fixture.updates)
        let model = MeetingDetailModel(meetingID: fixture.meeting.id, client: client)
        await model.observe()
        let presentation = try XCTUnwrap(model.state.transcriptPresentation)

        client.updates = [
            .summary(nil), .privacyReceipt(nil), .notes(MeetingReviewNotes()),
            .companionCards([]), .processingJobs([]), .commitmentReviewStates([]), .translations([]),
            .failed(.core),
        ]
        await model.observe()
        model.invalidatePlayback()
        model.recordLastActionError("A recoverable action failed")

        XCTAssertTrue(model.state.transcriptPresentation === presentation)
        XCTAssertEqual(model.state.readModel?.segments.first?.text, fixture.segment.text)
        XCTAssertEqual(model.state.phase, .degraded(failures: 1))
    }

    func testMergingIntoTheOpenMeetingOffersAThirdPart() async {
        let fixture = MeetingDetailModelFixture()
        let client = MeetingDetailModelClientFake(updates: fixture.updates)
        let model = MeetingDetailModel(meetingID: fixture.meeting.id, client: client)
        func candidate(_ source: MeetingID) -> MeetingMergeCandidate {
            MeetingMergeCandidate(
                targetID: fixture.meeting.id, sourceID: source, otherMeetingID: source, otherTitle: "Sync",
                otherStartedAt: fixture.meeting.startedAt, gapSeconds: 60, confidence: .high,
                matchReason: .sameNormalizedTitle)
        }
        let (second, third) = (MeetingID(), MeetingID())
        client.mergeCandidates = [candidate(second), candidate(third)]
        client.meetingMergeResult = MeetingMergeResult(
            targetMeetingID: fixture.meeting.id, sourceMeetingID: second, offsetSeconds: 60, mergedAudioDuration: nil,
            newAudioDirectory: nil, copiedSegmentCount: 1, copiedContextItemCount: 0, copiedCompanionCardCount: 0,
            newTranscriptRevision: 1)
        await model.loadMergeCandidate()
        XCTAssertEqual(model.state.meetingMerge.candidate?.sourceID, second)

        _ = await model.mergeWithMeeting(second)

        XCTAssertEqual(model.state.meetingMerge.candidate?.sourceID, third)
    }

    func testSameRevisionCoreDeliveryReplacesRowsAndRefinedLineage() async throws {
        let fixture = MeetingDetailModelFixture()
        let client = MeetingDetailModelClientFake(updates: fixture.updates)
        let model = MeetingDetailModel(meetingID: fixture.meeting.id, client: client)
        await model.observe()
        let original = try XCTUnwrap(model.state.transcriptPresentation)
        var segment = fixture.segment
        segment.text = "The next Friday — otra revisión."
        segment.language = "en"
        let core = MeetingReviewCore(
            meeting: fixture.meeting, speakers: [fixture.speaker], segments: [segment],
            isRefinedTranscript: true)
        XCTAssertEqual(core.correctionRevision, fixture.core.correctionRevision)
        client.updates = [.core(core)]
        await model.observe()

        let current = try XCTUnwrap(model.state.transcriptPresentation)
        XCTAssertFalse(current === original)
        XCTAssertEqual(current.current.rows.first?.text, segment.text)
        XCTAssertNotEqual(current.current.lineage, original.current.lineage)
        let detail = try XCTUnwrap(model.state.readModel)
        XCTAssertEqual(current.current, detail.transcriptContent())
        XCTAssertEqual(current.structure.accepted, detail.acceptedTranscriptContent())
    }

    func testMissingCoreClearsTranscriptAndDoesNotShareAnotherRouteProjection() async throws {
        let fixture = MeetingDetailModelFixture()
        let client = MeetingDetailModelClientFake(updates: fixture.updates)
        let first = MeetingDetailModel(meetingID: fixture.meeting.id, client: client)
        let second = MeetingDetailModel(meetingID: fixture.meeting.id, client: client)
        await first.observe()
        await second.observe()
        let secondPresentation = try XCTUnwrap(second.state.transcriptPresentation)
        XCTAssertFalse(first.state.transcriptPresentation === secondPresentation)

        client.updates = [.core(nil), .failed(.core)]
        await first.observe()
        XCTAssertNil(first.state.readModel)
        XCTAssertNil(first.state.transcriptPresentation)
        XCTAssertTrue(second.state.transcriptPresentation === secondPresentation)
    }

    func testChapterTitleChangesRebuildPresentationAndCorrectionsClearTitles() async throws {
        let fixture = MeetingDetailModelFixture()
        let client = MeetingDetailModelClientFake(updates: metadataUpdates(
            fixture, title: "2026-07-18 Meeting", segments: [fixture.segment]))
        client.metadataSuggestionsResult = MeetingReviewMetadataSuggestions(
            chapterTitles: [0: "Plan del viernes"])
        let model = MeetingDetailModel(meetingID: fixture.meeting.id, client: client)
        await model.observe()
        let original = try XCTUnwrap(model.state.transcriptPresentation)
        await model.send(.loadMetadataSuggestions)
        let titled = try XCTUnwrap(model.state.transcriptPresentation)
        XCTAssertFalse(titled === original)
        XCTAssertEqual(model.state.transcriptPresentationState.chapterTitles, [0: "Plan del viernes"])
        let detail = try XCTUnwrap(model.state.readModel)
        XCTAssertEqual(titled.current, detail.transcriptContent(chapterTitles: model.state.transcriptPresentationState.chapterTitles))
        XCTAssertEqual(titled.structure.accepted,
                       detail.acceptedTranscriptContent(chapterTitles: model.state.transcriptPresentationState.chapterTitles))
        await model.send(.loadMetadataSuggestions)
        XCTAssertTrue(model.state.transcriptPresentation === titled)

        let correction = TranscriptCorrectionEvent(
            meetingID: fixture.meeting.id, baseTranscriptRevision: fixture.meeting.transcriptRevision,
            targetSegmentIDs: [fixture.segment.id], kind: .replaceText(text: "El lunes.", language: "es"),
            sourceDeviceID: UUID(), createdAt: Date())
        client.updates = [.core(MeetingReviewCore(
            meeting: fixture.meeting, speakers: [fixture.speaker], segments: [fixture.segment],
            corrections: [correction]))]
        await model.observe()
        let corrected = try XCTUnwrap(model.state.transcriptPresentation)
        XCTAssertFalse(corrected === titled)
        XCTAssertTrue(model.state.transcriptPresentationState.chapterTitles.isEmpty)
        XCTAssertEqual(corrected.current.rows.first?.text, "El lunes.")
        XCTAssertEqual(corrected.structure.accepted.rows.first?.text, fixture.segment.text)
    }

    func testInvalidCorrectionRetainsTheExactAcceptedFallbackAndStructuralProjection() async throws {
        let fixture = MeetingDetailModelFixture()
        let invalid = TranscriptCorrectionEvent(
            meetingID: fixture.meeting.id, baseTranscriptRevision: fixture.meeting.transcriptRevision,
            targetSegmentIDs: [UUID()], kind: .suppress, sourceDeviceID: UUID(), createdAt: Date())
        let client = MeetingDetailModelClientFake(updates: [.core(MeetingReviewCore(
            meeting: fixture.meeting, speakers: [fixture.speaker], segments: [fixture.segment],
            corrections: [invalid]))])
        let model = MeetingDetailModel(meetingID: fixture.meeting.id, client: client)
        await model.observe()
        let detail = try XCTUnwrap(model.state.readModel)
        let presentation = try XCTUnwrap(model.state.transcriptPresentation)
        XCTAssertEqual(presentation.current, detail.acceptedTranscriptContent())
        XCTAssertEqual(presentation.structure, detail.transcriptStructureProjection(
            current: detail.transcriptContent(), accepted: detail.acceptedTranscriptContent()))
    }
}

@MainActor
final class MeetingDetailModelTests: XCTestCase {
    func testFirstContentTraceBeginsOnObserveAndClosesWhenContentNeverAppears() async {
        let fixture = MeetingDetailModelFixture()
        let recorder = ResourceWorkloadEventRecorder()
        let telemetry = ResourceWorkloadTelemetry(receiver: recorder.receive)
        // SwiftUI may build and drop models it never shows; those must not open spans.
        _ = MeetingDetailModel(
            meetingID: fixture.meeting.id,
            client: MeetingDetailModelClientFake(updates: []),
            workloadTelemetry: telemetry)
        let model = MeetingDetailModel(
            meetingID: fixture.meeting.id,
            client: MeetingDetailModelClientFake(updates: []),
            workloadTelemetry: telemetry)
        XCTAssertTrue(recorder.events.isEmpty)

        await model.observe()
        await model.observe()
        model.abandonFirstContent()

        let started = recorder.events.compactMap { event -> ResourceWorkloadSpan? in
            guard case .started(let span) = event else { return nil }
            return span
        }
        let finished = recorder.events.compactMap { event -> ResourceWorkloadOutcome? in
            guard case .finished(let span, let outcome) = event, started.contains(span) else { return nil }
            return outcome
        }
        XCTAssertEqual(started.count, 1)
        XCTAssertEqual(finished, [.cancelled])
    }

    func testObservationPublishesOneCompleteReviewProjection() async throws {
        let fixture = MeetingDetailModelFixture()
        let client = MeetingDetailModelClientFake(updates: fixture.updates)
        let model = MeetingDetailModel(meetingID: fixture.meeting.id, client: client)

        await model.observe()

        XCTAssertEqual(model.state.phase, .loaded)
        XCTAssertEqual(model.state.readModel?.meeting.id, fixture.meeting.id)
        XCTAssertEqual(model.state.readModel?.speakers.map(\.id), [fixture.speaker.id])
        XCTAssertEqual(model.state.readModel?.segments.map(\.id), [fixture.segment.id])
        XCTAssertEqual(model.state.readModel?.summary?.version, 2)
        XCTAssertEqual(model.state.readModel?.companionCards.map(\.id), [fixture.card.id])
        XCTAssertEqual(
            model.state.readModel?.privacyReceipt?.status,
            .allContentStayedOnDevice)
        XCTAssertTrue(model.state.readModel?.processingJobs.isEmpty == true)
        XCTAssertEqual(client.calls, [.observe(fixture.meeting.id)])
    }

    func testPartialFailurePreservesHealthySections() async {
        let fixture = MeetingDetailModelFixture()
        let client = MeetingDetailModelClientFake(updates: [
            .core(fixture.core),
            .failed(.summary),
            .companionCards([fixture.card]),
            .privacyReceipt(fixture.receipt),
            .processingJobs([]), .notes(MeetingReviewNotes()),
            .commitmentReviewStates([]), .translations([]),
        ])
        let model = MeetingDetailModel(meetingID: fixture.meeting.id, client: client)

        await model.observe()

        XCTAssertEqual(model.state.phase, .degraded(failures: 1))
        XCTAssertEqual(model.state.readModel?.segments.map(\.id), [fixture.segment.id])
        XCTAssertNil(model.state.readModel?.summary)
        XCTAssertEqual(model.state.readModel?.companionCards.map(\.id), [fixture.card.id])
    }

    func testMissingMeetingIsDistinctFromReadFailure() async {
        let fixture = MeetingDetailModelFixture()
        let missingClient = MeetingDetailModelClientFake(updates: [
            .core(nil), .summary(nil), .companionCards([]), .privacyReceipt(nil),
            .processingJobs([]), .notes(MeetingReviewNotes()),
            .commitmentReviewStates([]), .translations([]),
        ])
        let missing = MeetingDetailModel(
            meetingID: fixture.meeting.id,
            client: missingClient)
        await missing.observe()

        let failedClient = MeetingDetailModelClientFake(
            updates: MeetingReviewSection.allCases.map(MeetingReviewUpdate.failed))
        let failed = MeetingDetailModel(
            meetingID: fixture.meeting.id,
            client: failedClient)
        await failed.observe()

        XCTAssertEqual(missing.state.phase, .missing)
        XCTAssertNil(missing.state.readModel)
        XCTAssertEqual(failed.state.phase, .failed)
        XCTAssertNil(failed.state.readModel)
    }

    func testLaterUpdateReplacesOnlyItsProjection() async {
        let fixture = MeetingDetailModelFixture()
        let replacement = MeetingReviewSummary(
            draft: SummaryDraft(
                meetingID: fixture.meeting.id,
                recipeID: Recipe.standup.id,
                language: "es",
                markdown: "## Nuevo",
                actionItems: []),
            version: 1)
        let client = MeetingDetailModelClientFake(updates: fixture.updates + [
            .summary(replacement),
        ])
        let model = MeetingDetailModel(meetingID: fixture.meeting.id, client: client)

        await model.observe()

        XCTAssertEqual(model.state.readModel?.summary?.draft.recipeID, Recipe.standup.id)
        XCTAssertEqual(model.state.readModel?.summary?.version, 1)
        XCTAssertEqual(model.state.readModel?.segments.map(\.id), [fixture.segment.id])
        XCTAssertEqual(model.state.readModel?.companionCards.map(\.id), [fixture.card.id])
        XCTAssertEqual(model.state.revision, 9)
    }

    func testCorrectionRevisionMarksGeneratedSummaryAndCompanionTruthfullyStale() async throws {
        let fixture = MeetingDetailModelFixture()
        let correction = TranscriptCorrectionEvent(
            meetingID: fixture.meeting.id,
            baseTranscriptRevision: fixture.meeting.transcriptRevision,
            targetSegmentIDs: [fixture.segment.id],
            kind: .replaceText(text: "Este viernes.", language: "es"),
            sourceDeviceID: UUID(),
            createdAt: Date())
        let revision = try TranscriptCorrectionRevision.current(
            meetingID: fixture.meeting.id,
            baseTranscriptRevision: fixture.meeting.transcriptRevision,
            history: [correction])
        let stale = MeetingReviewReadModel(
            core: MeetingReviewCore(
                meeting: fixture.meeting,
                speakers: [fixture.speaker],
                segments: [fixture.segment],
                corrections: [correction]),
            summary: fixture.summary,
            companionCards: [fixture.card],
            privacyReceipt: nil,
            processingJobs: [])

        XCTAssertEqual(stale.correctionRevision, revision)
        XCTAssertEqual(stale.summaryFreshness, .stale)
        XCTAssertEqual(stale.companionFreshness(fixture.card), .stale)

        let current = MeetingReviewReadModel(
            core: stale.core,
            summary: MeetingReviewSummary(
                draft: fixture.summary.draft,
                version: fixture.summary.version,
                correctionSource: .revision(revision)),
            companionCards: [fixture.card],
            companionCorrectionSources: [fixture.card.id: .revision(revision)],
            privacyReceipt: nil,
            processingJobs: [])
        XCTAssertEqual(current.summaryFreshness, .current)
        XCTAssertEqual(current.companionFreshness(fixture.card), .current)
    }

    func testMutationActionsOwnPersistenceEffectsAndSearchInvalidation() async {
        let fixture = MeetingDetailModelFixture()
        let client = MeetingDetailModelClientFake(updates: [], person: fixture.person)
        let model = MeetingDetailModel(meetingID: fixture.meeting.id, client: client)

        await model.send(.renameMeeting(fixture.meeting, title: "Weekly planning"))
        let nameEffect = await model.send(
            .acceptNameSuggestion(fixture.speaker, name: "Ana"))
        let voiceEffect = await model.send(
            .acceptVoiceSuggestion(fixture.speaker, name: "Bea"))
        let renameEffect = await model.send(
            .renameSpeaker(fixture.speaker, name: "Carla"))
        let peopleEffect = await model.send(
            .findCanonicalPeople(fixture.speaker, source: .manualName))
        let linkEffect = await model.send(
            .linkCanonicalPerson(
                fixture.speaker,
                source: .manualName,
                selection: .existing(fixture.person.id)))
        await model.send(.setActionItem(fixture.actionItem.id, done: true))
        let feedbackEffect = await model.send(
            .setSummaryClaimFeedback(fixture.claimID, .unsupported))
        await model.send(.removeCompanionCard(fixture.card.id))
        await model.send(.searchableContentChanged)
        let deleteEffect = await model.send(.deleteMeeting)
        await model.send(.retryProcessing)

        XCTAssertEqual(client.calls, [
            .renameMeeting("Weekly planning"),
            .renameSpeaker("Ana"),
            .renameSpeaker("Bea"),
            .renameSpeaker("Carla"),
            .findPeople("Ana"),
            .linkPerson(fixture.speaker.id, fixture.person.id),
            .setActionItem(fixture.actionItem.id, true),
            .setClaimFeedback(fixture.claimID, .unsupported, fixture.meeting.id),
            .deleteCompanion(fixture.card.id),
            .deleteMeeting(fixture.meeting.id),
            .retryProcessing(fixture.meeting.id),
        ])
        // Accepting the name it already has leaves the summary alone.
        XCTAssertEqual(client.summaryRenames, [["Ana", "Bea"], ["Ana", "Carla"]])
        XCTAssertEqual(client.searchReindexRequests, 8)
        XCTAssertEqual(effectSpeakerName(nameEffect), "Ana")
        XCTAssertEqual(effectSpeakerName(voiceEffect), "Bea")
        XCTAssertEqual(effectSpeakerName(renameEffect), "Carla")
        guard case .canonicalPeopleFound(_, .manualName, let people) = peopleEffect else {
            return XCTFail("candidate lookup must preserve its explicit source")
        }
        XCTAssertEqual(people.map(\.id), [fixture.person.id])
        guard case .canonicalPersonLinked(let link) = linkEffect else {
            return XCTFail("explicit linking must preserve its result")
        }
        XCTAssertEqual(link.person.id, fixture.person.id)
        guard case .summaryClaimFeedbackSaved(let claimID) = feedbackEffect else {
            return XCTFail("claim feedback must preserve its successful mutation effect")
        }
        XCTAssertEqual(claimID, fixture.claimID)
        guard case .meetingDeleted(let id) = deleteEffect else {
            return XCTFail("delete must preserve the navigation effect")
        }
        XCTAssertEqual(id, fixture.meeting.id)
        XCTAssertNil(model.state.lastActionError)
    }

    /// The retraction gesture reaches the client with the exact link identity
    /// and leaves no stale error behind.
    func testRetractingADecisionTopicLinkCallsTheClientWithItsIdentity() async {
        let fixture = MeetingDetailModelFixture()
        let client = MeetingDetailModelClientFake(updates: [])
        let model = MeetingDetailModel(meetingID: fixture.meeting.id, client: client)
        let retraction = DecisionTopicLinkRetraction(linkID: DecisionTopicLinkID())

        await model.send(.retractDecisionTopic(retraction))

        XCTAssertEqual(client.calls, [.retractDecisionTopic(retraction.linkID)])
        XCTAssertNil(model.state.lastActionError)
    }

    /// The skill gesture routes the exact offer and destination to the client
    /// and reloads offers so the banner reflects the durable outcome.
    func testSkillActionsRouteOfferIdentityAndReloadOffers() async {
        let fixture = MeetingDetailModelFixture()
        let client = MeetingDetailModelClientFake(updates: [])
        let model = MeetingDetailModel(meetingID: fixture.meeting.id, client: client)
        let offer = MeetingSkillOffer(
            kind: .packageExport,
            meetingID: fixture.meeting.id)
        let preview = MeetingSkillPreview.packageExport(
            meetingTitle: fixture.meeting.title,
            destination: "/tmp/x.portavoz")
        let proposalID = UUID()
        let proposedAt = Date(timeIntervalSince1970: 100)

        let effect = await model.send(
            .performSkill(
                offer,
                proposalID: proposalID,
                proposedAt: proposedAt,
                preview: preview,
                destination: "/tmp/x.portavoz"))
        await model.send(.dismissSkillOffer(offer))

        guard case .skillPerformed(let performed, let outputURL) = effect else {
            return XCTFail("a successful run must report its effect")
        }
        XCTAssertEqual(performed.offerKey, offer.offerKey)
        XCTAssertNil(outputURL)
        XCTAssertTrue(client.calls.contains(
            .performSkill(
                offer.offerKey,
                proposalID,
                proposedAt,
                preview,
                "/tmp/x.portavoz")))
        XCTAssertTrue(client.calls.contains(.dismissSkillOffer(offer.offerKey)))
        XCTAssertNil(model.state.lastActionError)
    }

    func testSkillRetryRoutesTheOriginalProposalIdentity() async {
        let fixture = MeetingDetailModelFixture()
        let client = MeetingDetailModelClientFake(updates: [])
        client.skillFailuresRemaining = 1
        let model = MeetingDetailModel(meetingID: fixture.meeting.id, client: client)
        let offer = MeetingSkillOffer(
            kind: .recapDraft,
            meetingID: fixture.meeting.id)
        let preview = MeetingSkillPreview.recap(subject: "Recap", body: "Body")
        let proposalID = UUID()
        let proposedAt = Date(timeIntervalSince1970: 100)

        let first = await model.send(.performSkill(
            offer,
            proposalID: proposalID,
            proposedAt: proposedAt,
            preview: preview,
            destination: nil))
        let retry = await model.send(.performSkill(
            offer,
            proposalID: proposalID,
            proposedAt: proposedAt,
            preview: preview,
            destination: nil))

        XCTAssertNil(first)
        guard case .skillPerformed = retry else {
            return XCTFail("the original proposal must remain retryable")
        }
        let attempts = client.calls.compactMap { call -> (UUID, Date)? in
            guard case .performSkill(
                _, let routedID, let routedDate, _, _
            ) = call else {
                return nil
            }
            return (routedID, routedDate)
        }
        XCTAssertEqual(attempts.map(\.0), [proposalID, proposalID])
        XCTAssertEqual(attempts.map(\.1), [proposedAt, proposedAt])
    }

    func testAmbiguousGistResultClosesRetryPathAndPreservesKnownURL() async {
        let fixture = MeetingDetailModelFixture()
        let client = MeetingDetailModelClientFake(updates: [])
        let outputURL = URL(string: "https://gist.github.com/example/result")
        client.skillExecutionResult = .outcomeUnknown(
            message: "Check GitHub",
            outputURL: outputURL)
        let model = MeetingDetailModel(
            meetingID: fixture.meeting.id,
            client: client)
        let offer = MeetingSkillOffer(
            kind: .secretGistPublish,
            meetingID: fixture.meeting.id)
        let preview = MeetingSkillPreview.secretGist(SecretGistDraft(
            meetingID: fixture.meeting.id,
            markdown: "# Approved",
            filename: "approved.md",
            description: "Approved"))

        let effect = await model.send(.performSkill(
            offer,
            proposalID: UUID(),
            proposedAt: Date(),
            preview: preview,
            destination: nil))

        guard case .skillOutcomeUnknown(
            let performed,
            let message,
            let preservedURL
        ) = effect else {
            return XCTFail("ambiguous remote work must not become retryable")
        }
        XCTAssertEqual(performed, offer)
        XCTAssertEqual(message, "Check GitHub")
        XCTAssertEqual(preservedURL, outputURL)
        XCTAssertNil(model.state.lastActionError)
    }

    func testGitHubIssuePreparationAndExecutionPreserveExactReviewedMaterial() async throws {
        let fixture = MeetingDetailModelFixture()
        let client = MeetingDetailModelClientFake(updates: [])
        let draft = GitHubIssueDraft(
            meetingID: fixture.meeting.id,
            actionItemID: fixture.actionItem.id,
            repository: try XCTUnwrap(GitHubRepository("portavoz/demo")),
            title: fixture.actionItem.text,
            body: "Approved body",
            citations: [GitHubIssueCitation(
                segmentID: fixture.segment.id,
                timestamp: fixture.segment.startTime,
                speaker: "Ana",
                excerpt: fixture.segment.text)])
        client.gitHubIssueDraft = draft
        client.gitHubIssueExecutionResult = .succeeded(
            outputURL: URL(string: "https://github.com/portavoz/demo/issues/42"))
        let model = MeetingDetailModel(meetingID: fixture.meeting.id, client: client)
        let request = PrepareGitHubIssueDraftRequest(
            meetingID: fixture.meeting.id,
            actionItemID: fixture.actionItem.id,
            repository: "portavoz/demo")
        let proposalID = UUID()
        let proposedAt = Date(timeIntervalSince1970: 100)

        let prepared = await model.send(.prepareGitHubIssue(request))
        let performed = await model.send(.performGitHubIssue(
            draft,
            proposalID: proposalID,
            proposedAt: proposedAt))

        guard case .gitHubIssuePrepared(let preparedDraft) = prepared else {
            return XCTFail("preparation must return the exact immutable draft")
        }
        XCTAssertEqual(preparedDraft, draft)
        guard case .gitHubIssuePerformed(let outputURL) = performed else {
            return XCTFail("successful confirmation must preserve the GitHub URL")
        }
        XCTAssertEqual(outputURL?.absoluteString, "https://github.com/portavoz/demo/issues/42")
        XCTAssertTrue(client.calls.contains(.prepareGitHubIssue(request)))
        XCTAssertTrue(client.calls.contains(
            .performGitHubIssue(draft, proposalID, proposedAt)))
        XCTAssertNil(model.state.lastActionError)
    }

    func testAmbiguousGitHubIssueResultIsTerminalAndPreservesKnownURL() async throws {
        let fixture = MeetingDetailModelFixture()
        let client = MeetingDetailModelClientFake(updates: [])
        let outputURL = URL(string: "https://github.com/portavoz/demo/issues/42")
        let draft = GitHubIssueDraft(
            meetingID: fixture.meeting.id,
            actionItemID: fixture.actionItem.id,
            repository: try XCTUnwrap(GitHubRepository("portavoz/demo")),
            title: fixture.actionItem.text,
            body: "Approved body",
            citations: [GitHubIssueCitation(
                segmentID: fixture.segment.id,
                timestamp: fixture.segment.startTime,
                speaker: "Ana",
                excerpt: fixture.segment.text)])
        client.gitHubIssueExecutionResult = .outcomeUnknown(
            message: "Check GitHub before taking another action.",
            outputURL: outputURL)
        let model = MeetingDetailModel(meetingID: fixture.meeting.id, client: client)

        let effect = await model.send(.performGitHubIssue(
            draft,
            proposalID: UUID(),
            proposedAt: Date()))

        guard case .gitHubIssueOutcomeUnknown(let message, let preservedURL) = effect else {
            return XCTFail("ambiguous remote work must not become retryable")
        }
        XCTAssertEqual(message, "Check GitHub before taking another action.")
        XCTAssertEqual(preservedURL, outputURL)
        XCTAssertNil(model.state.lastActionError)
    }

    func testCommitmentAdmissionAndReviewStayBehindTheFeatureOwner() async {
        let fixture = MeetingDetailModelFixture()
        let client = MeetingDetailModelClientFake(updates: [])
        let model = MeetingDetailModel(meetingID: fixture.meeting.id, client: client)
        let confirmation = ConfirmMeetingCommitmentRequest(
            meetingID: fixture.meeting.id,
            actionItemID: fixture.actionItem.id,
            title: fixture.actionItem.text,
            canonicalPersonID: fixture.person.id)
        let review = ReviewMeetingCommitmentRequest.dismiss(
            meetingID: fixture.meeting.id,
            actionItemID: fixture.actionItem.id)

        let confirmationEffect = await model.send(.confirmCommitment(confirmation))
        let reviewEffect = await model.send(.reviewCommitment(review))

        guard case .commitmentConfirmed(let commitment) = confirmationEffect else {
            return XCTFail("explicit admission must return confirmed user truth")
        }
        XCTAssertEqual(commitment, client.confirmedCommitmentResult)
        guard case .commitmentReviewSaved = reviewEffect else {
            return XCTFail("review treatment must return a typed success effect")
        }
        XCTAssertEqual(client.calls, [
            .confirmCommitment(confirmation),
            .reviewCommitment(review),
        ])
        XCTAssertEqual(client.searchReindexRequests, 1)
        XCTAssertEqual(client.memoryGraphReindexRequests, 1)
        XCTAssertNil(model.state.lastActionError)

        client.failures = [.confirmCommitment, .reviewCommitment]
        let failedConfirmation = await model.send(.confirmCommitment(confirmation))
        XCTAssertNil(failedConfirmation)
        XCTAssertEqual(client.searchReindexRequests, 1)
        XCTAssertEqual(client.memoryGraphReindexRequests, 1)
        XCTAssertNotNil(model.state.lastActionError)
        let failedReview = await model.send(.reviewCommitment(review))
        XCTAssertNil(failedReview)
        XCTAssertNotNil(model.state.lastActionError)
    }

    func testTranscriptCorrectionReturnsTypedEffectAndReindexesCorrectedSearch() async {
        let fixture = MeetingDetailModelFixture()
        let client = MeetingDetailModelClientFake(updates: [])
        let correction = TranscriptCorrectionEvent(
            meetingID: fixture.meeting.id,
            baseTranscriptRevision: fixture.meeting.transcriptRevision,
            targetSegmentIDs: [fixture.segment.id],
            kind: .replaceText(text: "Este viernes.", language: "es"),
            sourceDeviceID: UUID(),
            createdAt: Date())
        client.correctionResult = CorrectMeetingTranscriptResult(events: [correction])
        let model = MeetingDetailModel(meetingID: fixture.meeting.id, client: client)
        let original = MeetingTranscriptContent.Row(
            id: fixture.segment.id,
            sourceSegmentIDs: [fixture.segment.id],
            speakerID: fixture.segment.speakerID,
            channel: fixture.segment.channel,
            text: fixture.segment.text,
            language: fixture.segment.language,
            startTime: fixture.segment.startTime,
            endTime: fixture.segment.endTime,
            confidence: fixture.segment.confidence,
            isFinal: fixture.segment.isFinal)
        let request = CorrectMeetingTranscriptRequest(
            meetingID: fixture.meeting.id,
            baseTranscriptRevision: fixture.meeting.transcriptRevision,
            original: original,
            correctedText: "Este viernes.",
            correctedSpeakerID: fixture.speaker.id)

        let effect = await model.send(.correctTranscript(request))

        guard case .transcriptCorrected(let result) = effect else {
            return XCTFail("the model must preserve the typed correction result")
        }
        XCTAssertEqual(result.events, [correction])
        XCTAssertEqual(client.calls, [.correctTranscript(request)])
        XCTAssertEqual(client.searchReindexRequests, 1)
        XCTAssertNil(model.state.lastActionError)

        client.failures.insert(.correctTranscript)
        let failed = await model.send(.correctTranscript(request))
        guard case .operationFailed = failed else {
            return XCTFail("persistence failures must stay visible to the editor")
        }
        XCTAssertEqual(client.searchReindexRequests, 1)
        XCTAssertNotNil(model.state.lastActionError)
    }

    func testTranscriptRestructureReturnsTypedEffectAndReindexesCorrectedSearch() async {
        let fixture = MeetingDetailModelFixture()
        let client = MeetingDetailModelClientFake(updates: [])
        let accepted = MeetingTranscriptContent.accepted(
            baseTranscriptRevision: fixture.meeting.transcriptRevision,
            segments: [fixture.segment],
            chapterTitles: [:],
            baseMaterial: .raw)
        let correction = TranscriptCorrectionEvent(
            meetingID: fixture.meeting.id,
            baseTranscriptRevision: fixture.meeting.transcriptRevision,
            targetSegmentIDs: [fixture.segment.id],
            kind: .suppress,
            sourceDeviceID: UUID(),
            createdAt: Date())
        client.restructureResult = RestructureMeetingTranscriptResult(event: correction)
        let request = RestructureMeetingTranscriptRequest(
            meetingID: fixture.meeting.id,
            baseTranscriptRevision: fixture.meeting.transcriptRevision,
            accepted: accepted,
            operation: .suppress(sourceSegmentID: fixture.segment.id))
        let model = MeetingDetailModel(meetingID: fixture.meeting.id, client: client)

        let effect = await model.send(.restructureTranscript(request))

        guard case .transcriptRestructured(let result) = effect else {
            return XCTFail("the model must preserve the typed restructure result")
        }
        XCTAssertEqual(result.event, correction)
        XCTAssertEqual(client.calls, [.restructureTranscript(request)])
        XCTAssertEqual(client.searchReindexRequests, 1)
        XCTAssertNil(model.state.lastActionError)

        client.failures.insert(.restructureTranscript)
        let failed = await model.send(.restructureTranscript(request))
        guard case .operationFailed = failed else {
            return XCTFail("structural persistence failures must remain visible")
        }
        XCTAssertEqual(client.searchReindexRequests, 1)
        XCTAssertNotNil(model.state.lastActionError)
    }

    func testDocumentNameAndVoiceActionsStayBehindTheFeatureOwner() async {
        let fixture = MeetingDetailModelFixture()
        let client = MeetingDetailModelClientFake(updates: [.core(fixture.unnamedCore)])
        let model = MeetingDetailModel(meetingID: fixture.meeting.id, client: client)
        await model.observe()

        let document = await model.send(.prepareDocument(.markdown))
        let gist = await model.send(.publishGist)
        let names = await model.send(.loadNameSuggestions)
        await model.send(.loadVoiceSuggestions)
        await model.send(.loadVoiceSuggestions)
        let offer = await model.send(.checkVoiceMemoryOffer(name: "Ana"))
        let remembered = await model.send(.rememberVoice(fixture.speaker.id, consent: sampleVoiceConsent))
        _ = await model.send(.acceptVoiceSuggestion(fixture.speaker, name: "Ana"))

        guard case .documentPrepared(let prepared) = document else {
            return XCTFail("the native save surface must receive a prepared document effect")
        }
        XCTAssertEqual(prepared.filename, "planning.md")
        XCTAssertEqual(String(decoding: prepared.data, as: UTF8.self), "prepared")
        guard case .gistPublished(let url) = gist else {
            return XCTFail("explicit publication must return its URL as an effect")
        }
        XCTAssertEqual(url.absoluteString, "https://gist.github.com/portavoz/test")
        guard case .nameSuggestionsLoaded = names else {
            return XCTFail("name generation must return a typed loaded effect")
        }
        // Voice evidence outranks the text proposal for the same label (the
        // text chip is suppressed), and the accepted voice suggestion above
        // consumed its own chip — both arrays end empty.
        XCTAssertEqual(model.state.nameSuggestions.map(\.name), [])
        XCTAssertEqual(model.state.voiceSuggestions.map(\.name), [])
        XCTAssertFalse(model.state.isSuggestingNames)
        guard case .voiceMemoryOfferChecked(true) = offer else {
            return XCTFail("the feature owner must preserve duplicate-offer admission")
        }
        guard case .voiceRemembered = remembered else {
            return XCTFail("the feature owner must preserve explicit voice-memory success")
        }
        XCTAssertTrue(model.state.voiceSuggestions.isEmpty)
        XCTAssertEqual(client.calls, [
            .observe(fixture.meeting.id),
            .prepareDocument(fixture.meeting.id, .markdown),
            .publishGist(fixture.meeting.id),
            .loadNameSuggestions(fixture.meeting.id),
            .loadVoiceSuggestions(fixture.meeting.id),
            .checkVoiceMemoryOffer("Ana"),
            .rememberVoice(fixture.meeting.id, fixture.speaker.id, sampleVoiceConsent),
            .renameSpeaker("Ana"),
        ])
    }

    func testVoiceSuggestionKeepsNameLookupSuccessfulWhenItSuppressesText() async {
        let fixture = MeetingDetailModelFixture()
        let client = MeetingDetailModelClientFake(updates: [.core(fixture.unnamedCore)])
        let model = MeetingDetailModel(meetingID: fixture.meeting.id, client: client)
        await model.observe()

        await model.send(.loadVoiceSuggestions)
        let effect = await model.send(.loadNameSuggestions)

        guard case .nameSuggestionsLoaded = effect else {
            return XCTFail(
                "verified voice evidence must keep the suggestion action successful")
        }
        XCTAssertTrue(model.state.nameSuggestions.isEmpty)
        XCTAssertEqual(model.state.voiceSuggestions.map(\.name), ["Ana"])
        XCTAssertNil(model.state.lastActionError)
        XCTAssertEqual(client.calls, [
            .observe(fixture.meeting.id),
            .loadVoiceSuggestions(fixture.meeting.id),
            .loadNameSuggestions(fixture.meeting.id),
        ])
    }

    func testVoiceSuggestionsFollowTheSpeakersThatAppearAndGetNamed() async {
        let fixture = MeetingDetailModelFixture()
        let client = MeetingDetailModelClientFake(updates: [])
        client.voiceSuggestionsResult = [
            MeetingVoiceSuggestion(speakerLabel: "S1", name: "Ana", distance: 0.2),
            MeetingVoiceSuggestion(speakerLabel: "S2", name: "Bea", distance: 0.3),
        ]
        let model = MeetingDetailModel(meetingID: fixture.meeting.id, client: client)
        let second = Speaker(meetingID: fixture.meeting.id, label: "S2")

        // Before diarization there is no cast, so nothing is evaluated or latched.
        await model.send(.loadVoiceSuggestions)
        client.updates = [.core(fixture.unnamedCore)]
        await model.observe()
        await model.send(.loadVoiceSuggestions)
        await model.send(.loadVoiceSuggestions)
        client.updates = [.core(MeetingReviewCore(
            meeting: fixture.meeting,
            speakers: [fixture.unnamedSpeaker, second],
            segments: [fixture.segment]))]
        await model.observe()
        await model.send(.loadVoiceSuggestions)
        let bothShown = model.state.voiceSuggestions.map(\.speakerLabel)
        client.updates = [.core(MeetingReviewCore(
            meeting: fixture.meeting,
            speakers: [fixture.speaker, second],
            segments: [fixture.segment]))]
        await model.observe()

        XCTAssertEqual(bothShown, ["S1", "S2"])
        XCTAssertEqual(model.state.voiceSuggestions.map(\.speakerLabel), ["S2"])
        XCTAssertEqual(client.calls.filter { $0 == .loadVoiceSuggestions(fixture.meeting.id) }.count, 2)
    }

    func testADismissedVoiceChipStaysAwayWhenAnotherSpeakerAppears() async {
        let fixture = MeetingDetailModelFixture()
        let client = MeetingDetailModelClientFake(updates: [])
        client.voiceSuggestionsResult = [
            MeetingVoiceSuggestion(speakerLabel: "S1", name: "Ana", distance: 0.2),
        ]
        let model = MeetingDetailModel(meetingID: fixture.meeting.id, client: client)
        client.updates = [.core(fixture.unnamedCore)]
        await model.observe()
        await model.send(.loadVoiceSuggestions)
        model.dismissVoiceSuggestion(speakerLabel: "S1")

        client.updates = [.core(MeetingReviewCore(
            meeting: fixture.meeting,
            speakers: [fixture.unnamedSpeaker, Speaker(meetingID: fixture.meeting.id, label: "S2")],
            segments: [fixture.segment]))]
        await model.observe()
        await model.send(.loadVoiceSuggestions)

        XCTAssertTrue(model.state.voiceSuggestions.isEmpty)
    }

    func testVoiceMergeLifecycleClearsFoldedTargetsRetriesAfterCancellationAndSkipsZeroReindex() async {
        let meetingID = MeetingID()
        let meeting = Meeting(id: meetingID, title: "Sync", startedAt: Date(timeIntervalSince1970: 0))
        let s1 = Speaker(meetingID: meetingID, label: "S1")
        let s2 = Speaker(meetingID: meetingID, label: "S2")
        let s3 = Speaker(meetingID: meetingID, label: "S3")
        let segments = [
            TranscriptSegment(meetingID: meetingID, speakerID: s1.id, channel: .system, text: "a", startTime: 0, endTime: 10, isFinal: true),
            TranscriptSegment(meetingID: meetingID, speakerID: s2.id, channel: .system, text: "b", startTime: 11, endTime: 15, isFinal: true),
            TranscriptSegment(meetingID: meetingID, speakerID: s3.id, channel: .system, text: "c", startTime: 16, endTime: 30, isFinal: true),
        ]
        let core = MeetingReviewCore(meeting: meeting, speakers: [s1, s2, s3], segments: segments)
        let client = MeetingDetailModelClientFake(updates: [.core(core)])
        client.voiceSuggestionsResult = []
        client.voiceMergeSuggestionsResult = [
            MeetingVoiceMergeSuggestion(speakerLabel: "S2", intoLabel: "S1", distance: 0.15)
        ]
        client.voiceMergeCancellationsRemaining = 1
        let model = MeetingDetailModel(meetingID: meetingID, client: client)
        await model.observe()

        await model.send(.loadVoiceSuggestions)
        XCTAssertTrue(model.voiceMergeValues(core).suggestions.isEmpty, "cancellation leaves merges unloaded")
        await model.send(.loadVoiceSuggestions)
        XCTAssertEqual(model.voiceMergeValues(core).suggestions.map(\.speakerLabel), ["S2"], "retry after cancellation succeeds")

        // Renaming S2 to a named speaker while S1 stays unnamed must hide the now-invalid suggestion.
        let renamedS2 = Speaker(id: s2.id, meetingID: meetingID, label: "S2", displayName: "Ana")
        let renamedCore = MeetingReviewCore(meeting: meeting, speakers: [s1, renamedS2, s3], segments: segments)
        XCTAssertTrue(model.voiceMergeValues(renamedCore).suggestions.isEmpty)

        // Folding S1 away clears S2 -> S1 targeting S1, and zero changed lines skips reindexing.
        client.mergeVoicesResult = 0
        _ = await model.mergeVoices(.merge(voice: s1.id, into: s3.id))
        XCTAssertTrue(model.voiceMergeValues(core).suggestions.isEmpty)
        XCTAssertEqual(client.searchReindexRequests, 0)

        // Separate failures use separate-specific copy rather than merge copy.
        client.mergeVoicesError = MergeMeetingVoicesError.invalidVoices
        let effect = await model.mergeVoices(.separate(voice: s1.id, from: s3.id))
        guard case .operationFailed(let message) = effect else {
            return XCTFail("expected operationFailed for separate error")
        }
        XCTAssertTrue(message.contains("separate"), message)
    }

    func testOptionalSuggestionsCanBeDismissedWithoutMutatingMeetingContent() async {
        let fixture = MeetingDetailModelFixture()
        let client = MeetingDetailModelClientFake(
            updates: metadataUpdates(
                fixture,
                title: "2026-07-18 Meeting",
                segments: [fixture.segment]))
        client.voiceSuggestionsResult = [
            MeetingVoiceSuggestion(speakerLabel: "S2", name: "Bea", distance: 0),
        ]
        client.metadataSuggestionsResult = MeetingReviewMetadataSuggestions(
            meetingTitle: "Plan del trimestre",
            recipe: .planning)
        let model = MeetingDetailModel(meetingID: fixture.meeting.id, client: client)

        await model.observe()
        await model.send(.loadNameSuggestions)
        await model.send(.loadVoiceSuggestions)
        await model.send(.loadMetadataSuggestions)

        await model.dismissNameSuggestion(label: "S1")
        model.dismissVoiceSuggestion(speakerLabel: "S2")
        model.dismissSuggestedTitle()
        model.dismissSuggestedRecipe()
        model.dismissThinSummarySuggestion(version: 4)

        XCTAssertTrue(model.state.nameSuggestions.isEmpty)
        XCTAssertTrue(model.state.voiceSuggestions.isEmpty)
        XCTAssertNil(model.state.suggestedTitle)
        XCTAssertNil(model.state.suggestedRecipe)
        XCTAssertEqual(model.state.dismissedThinSummaryVersion, 4)
        XCTAssertEqual(client.searchReindexRequests, 0)
    }

    func testDocumentNameAndVoiceEffectsPreserveFailureAndDegradationPolicy() async {
        let fixture = MeetingDetailModelFixture()
        let client = MeetingDetailModelClientFake(updates: [])
        client.failures = [
            .prepareDocument, .publishGist, .loadNameSuggestions, .loadVoiceSuggestions,
        ]
        client.canRememberVoiceResult = false
        client.rememberVoiceResult = .insufficientAudio
        let model = MeetingDetailModel(meetingID: fixture.meeting.id, client: client)

        let document = await model.send(.prepareDocument(.pdf))
        let gist = await model.send(.publishGist)
        let names = await model.send(.loadNameSuggestions)
        await model.send(.loadVoiceSuggestions)
        let offer = await model.send(.checkVoiceMemoryOffer(name: "Ana"))
        let remembered = await model.send(.rememberVoice(fixture.speaker.id, consent: sampleVoiceConsent))

        guard case .operationFailed(let documentError) = document else {
            return XCTFail("document failure must remain visible")
        }
        XCTAssertTrue(documentError.contains("prepareDocument"))
        guard case .operationFailed(let gistError) = gist else {
            return XCTFail("Gist failure must remain visible")
        }
        XCTAssertTrue(gistError.contains("publishGist"))
        guard case .operationFailed(let nameError) = names else {
            return XCTFail("name-generation failure must remain visible")
        }
        XCTAssertTrue(nameError.contains("loadNameSuggestions"))
        XCTAssertTrue(model.state.nameSuggestions.isEmpty)
        XCTAssertFalse(model.state.isSuggestingNames)
        XCTAssertTrue(model.state.voiceSuggestions.isEmpty)
        guard case .voiceMemoryOfferChecked(false) = offer else {
            return XCTFail("duplicate-offer admission must remain explicit")
        }
        guard case .voiceMemoryInsufficientAudio = remembered else {
            return XCTFail("insufficient audio must remain a typed effect")
        }
    }

    func testAudioPreparationAndClipExportStayBehindTheFeatureOwner() async {
        let fixture = MeetingDetailModelFixture()
        var meeting = fixture.meeting
        meeting.audioDirectory = "Audio/meeting"
        let client = MeetingDetailModelClientFake(updates: [
            .core(MeetingReviewCore(
                meeting: meeting,
                speakers: [fixture.speaker],
                segments: [fixture.segment])),
            .summary(fixture.summary),
            .companionCards([fixture.card]),
            .privacyReceipt(fixture.receipt),
            .processingJobs([]), .notes(MeetingReviewNotes()),
            .commitmentReviewStates([]), .translations([]),
        ])
        let model = MeetingDetailModel(meetingID: meeting.id, client: client)
        let destination = FileManager.default.temporaryDirectory
            .appendingPathComponent("model-clip-\(UUID().uuidString).m4a")

        await model.observe()
        await model.send(.loadPlayback)
        await model.send(.loadPlayback)
        let exported = await model.send(.exportAudioClip(1...2, to: destination))

        guard case .audioClipExported(let url) = exported else {
            return XCTFail("successful export must return a typed destination effect")
        }
        XCTAssertEqual(url, destination)
        XCTAssertEqual(client.calls, [
            .observe(meeting.id),
            .preparePlayback("Audio/meeting"),
            .exportAudioClip("Audio/meeting", 1...2, destination),
        ])

        client.failures.insert(.exportAudioClip)
        let failed = await model.send(.exportAudioClip(1...2, to: destination))
        guard case .operationFailed(let message) = failed else {
            return XCTFail("clip failure must remain visible to presentation")
        }
        XCTAssertTrue(message.contains("exportAudioClip"))
    }

    func testCanceledAudioPreparationCanRetryForTheSameDirectory() async {
        let fixture = MeetingDetailModelFixture()
        var meeting = fixture.meeting
        meeting.audioDirectory = "Audio/meeting"
        let client = MeetingDetailModelClientFake(updates: [
            .core(MeetingReviewCore(
                meeting: meeting,
                speakers: [fixture.speaker],
                segments: [fixture.segment])),
            .summary(fixture.summary),
            .companionCards([fixture.card]),
            .privacyReceipt(fixture.receipt),
            .processingJobs([]), .notes(MeetingReviewNotes()),
            .commitmentReviewStates([]), .translations([]),
        ])
        client.playbackCancellationsRemaining = 1
        let model = MeetingDetailModel(meetingID: meeting.id, client: client)

        await model.observe()
        await model.send(.loadPlayback)
        await model.send(.loadPlayback)

        XCTAssertEqual(
            client.calls.filter { call in
                if case .preparePlayback = call { return true }
                return false
            }.count,
            2,
            "cancellation must not consume the directory-scoped playback attempt")
    }

    func testMutationFailuresPreserveSilentAndVisiblePolicies() async {
        let fixture = MeetingDetailModelFixture()
        let client = MeetingDetailModelClientFake(updates: [.core(fixture.unnamedCore)])
        let model = MeetingDetailModel(meetingID: fixture.meeting.id, client: client)
        await model.observe()
        _ = await model.send(.loadNameSuggestions)
        await model.send(.loadVoiceSuggestions)
        client.failures = Set(MeetingDetailModelFailure.allCases)

        await model.send(.renameMeeting(fixture.meeting, title: "Ignored failure"))
        let nameEffect = await model.send(
            .acceptNameSuggestion(fixture.speaker, name: "Ana"))
        let voiceEffect = await model.send(
            .acceptVoiceSuggestion(fixture.speaker, name: "Bea"))
        await model.send(.setActionItem(fixture.actionItem.id, done: true))
        let deleteEffect = await model.send(.deleteMeeting)

        guard case .operationFailed(let nameMessage) = nameEffect else {
            return XCTFail("a failed name confirmation must stay visible")
        }
        XCTAssertEqual(nameMessage, L10n.text("Could not apply this name suggestion."))
        guard case .operationFailed(let voiceMessage) = voiceEffect else {
            return XCTFail("a failed voice confirmation must stay visible")
        }
        XCTAssertEqual(voiceMessage, L10n.text("Could not apply this voice suggestion."))
        // Same voice-wins policy: only the voice chip remains for S1.
        XCTAssertEqual(model.state.nameSuggestions.map(\.name), [])
        XCTAssertEqual(model.state.voiceSuggestions.map(\.name), ["Ana"])
        guard case .meetingDeleted = deleteEffect else {
            return XCTFail("best-effort delete must preserve its navigation effect")
        }
        XCTAssertEqual(
            model.state.lastActionError,
            L10n.text("Could not apply this voice suggestion."))
        XCTAssertEqual(client.searchReindexRequests, 2)
        let feedbackEffect = await model.send(
            .setSummaryClaimFeedback(fixture.claimID, .unsupported))
        XCTAssertNil(feedbackEffect)
        XCTAssertEqual(
            model.state.lastActionError,
            L10n.text("Could not save this summary feedback. The summary may have changed."))

        let renameEffect = await model.send(
            .renameSpeaker(fixture.speaker, name: "Carla"))
        XCTAssertNil(renameEffect)
        XCTAssertEqual(
            model.state.lastActionError,
            L10n.format(
                "Could not rename: %@",
                MeetingDetailModelFailure.renameSpeaker.localizedDescription))
        XCTAssertEqual(client.searchReindexRequests, 2)

        await model.send(.removeCompanionCard(fixture.card.id))
        XCTAssertEqual(
            model.state.lastActionError,
            L10n.text("Could not remove the card."))
        XCTAssertEqual(client.searchReindexRequests, 2)

        await model.send(.retryProcessing)
        XCTAssertEqual(
            model.state.lastActionError,
            L10n.text(
                "Could not restart processing. Export a support file from Settings and try again."))
    }

    func testMetadataSuggestionsAreOwnedByTheModelAndRunOncePerCompletedInput() async {
        let fixture = MeetingDetailModelFixture()
        let later = TranscriptSegment(
            meetingID: fixture.meeting.id,
            speakerID: fixture.speaker.id,
            channel: .system,
            text: "Ahora revisamos los siguientes pasos del proyecto.",
            startTime: 310,
            endTime: 313,
            isFinal: true)
        let segments = [fixture.segment, later]
        let chapterStarts = ChapterExtractor.chapters(from: segments).map(\.startTime)
        XCTAssertEqual(chapterStarts, [0, 310])
        let client = MeetingDetailModelClientFake(
            updates: metadataUpdates(
                fixture,
                title: "2026-07-18 09.00 Meeting",
                segments: segments))
        client.metadataSuggestionsResult = MeetingReviewMetadataSuggestions(
            chapterTitles: Dictionary(
                uniqueKeysWithValues: chapterStarts.map { ($0, "Chapter \($0)") }),
            meetingTitle: "Plan del trimestre",
            recipe: .standup)
        let model = MeetingDetailModel(meetingID: fixture.meeting.id, client: client)

        await model.observe()
        await model.send(.loadMetadataSuggestions)
        await model.send(.loadMetadataSuggestions)

        XCTAssertEqual(model.state.suggestedTitle, "Plan del trimestre")
        XCTAssertEqual(model.state.suggestedRecipe?.id, Recipe.standup.id)
        XCTAssertEqual(Set(model.state.transcriptPresentationState.chapterTitles.keys), Set(chapterStarts))
        XCTAssertEqual(client.calls, [
            .observe(fixture.meeting.id),
            .loadMetadataSuggestions(
                suggestTitle: true,
                suggestRecipe: true,
                titledChapterStarts: []),
        ])

        model.dismissSuggestedRecipe()
        XCTAssertNil(model.state.suggestedRecipe)
        var meeting = fixture.meeting
        meeting.title = "2026-07-18 09.00 Meeting"
        await model.send(.renameMeeting(meeting, title: "Plan del trimestre"))
        XCTAssertNil(model.state.suggestedTitle)
        XCTAssertNil(model.state.lastActionError)
        XCTAssertEqual(client.searchReindexRequests, 1)
    }

    func testDocumentFailuresUseLocalizedPresentationMessages() async {
        let fixture = MeetingDetailModelFixture()
        let client = MeetingDetailModelClientFake(updates: [])
        client.prepareDocumentError = ExportMeetingDocumentError.meetingNotFound
        client.publishGistError = ExportMeetingDocumentError.meetingNotFound
        let model = MeetingDetailModel(meetingID: fixture.meeting.id, client: client)

        let document = await model.send(.prepareDocument(.markdown))
        let gist = await model.send(.publishGist)

        guard case .operationFailed(let documentMessage) = document else {
            return XCTFail("a missing export meeting must produce a visible failure")
        }
        guard case .operationFailed(let gistMessage) = gist else {
            return XCTFail("a missing gist meeting must produce a visible failure")
        }
        let expected = L10n.text("The meeting could not be found.")
        XCTAssertEqual(documentMessage, expected)
        XCTAssertEqual(gistMessage, expected)
    }

    func testMetadataCancellationRetriesInsteadOfConsumingOneShotSuggestions() async {
        let fixture = MeetingDetailModelFixture()
        let client = MeetingDetailModelClientFake(
            updates: metadataUpdates(
                fixture,
                title: "2026-07-18 Meeting",
                segments: [fixture.segment]))
        client.metadataCancellationsRemaining = 1
        client.metadataSuggestionsResult = MeetingReviewMetadataSuggestions(
            meetingTitle: "Plan del trimestre",
            recipe: .planning)
        let model = MeetingDetailModel(meetingID: fixture.meeting.id, client: client)

        await model.observe()
        await model.send(.loadMetadataSuggestions)
        XCTAssertNil(model.state.suggestedTitle)
        XCTAssertNil(model.state.suggestedRecipe)

        await model.send(.loadMetadataSuggestions)

        XCTAssertEqual(model.state.suggestedTitle, "Plan del trimestre")
        XCTAssertEqual(model.state.suggestedRecipe?.id, Recipe.planning.id)
        XCTAssertEqual(
            client.calls.filter { call in
                if case .loadMetadataSuggestions = call { return true }
                return false
            }.count,
            2)
    }

    func testMetadataFailureCompletesOneShotsAndFailedRenamePreservesTheChip() async {
        let fixture = MeetingDetailModelFixture()
        let client = MeetingDetailModelClientFake(
            updates: metadataUpdates(
                fixture,
                title: "2026-07-18 Meeting",
                segments: [fixture.segment]))
        client.failures.insert(.loadMetadataSuggestions)
        let model = MeetingDetailModel(meetingID: fixture.meeting.id, client: client)

        await model.observe()
        await model.send(.loadMetadataSuggestions)
        await model.send(.loadMetadataSuggestions)

        XCTAssertEqual(
            client.calls.filter { call in
                if case .loadMetadataSuggestions = call { return true }
                return false
            }.count,
            1)

        let retryClient = MeetingDetailModelClientFake(
            updates: metadataUpdates(
                fixture,
                title: "2026-07-18 Meeting",
                segments: [fixture.segment]))
        retryClient.metadataSuggestionsResult = MeetingReviewMetadataSuggestions(
            meetingTitle: "Plan del trimestre")
        let retryModel = MeetingDetailModel(
            meetingID: fixture.meeting.id,
            client: retryClient)
        await retryModel.observe()
        await retryModel.send(.loadMetadataSuggestions)
        retryClient.failures.insert(.renameMeeting)

        var meeting = fixture.meeting
        meeting.title = "2026-07-18 Meeting"
        await retryModel.send(.renameMeeting(meeting, title: "Plan del trimestre"))

        XCTAssertEqual(retryModel.state.suggestedTitle, "Plan del trimestre")
        XCTAssertEqual(
            retryModel.state.lastActionError,
            L10n.format(
                "Could not rename: %@",
                MeetingDetailModelFailure.renameMeeting.localizedDescription))
        XCTAssertEqual(retryClient.searchReindexRequests, 0)
    }

    private func metadataUpdates(
        _ fixture: MeetingDetailModelFixture,
        title: String,
        segments: [TranscriptSegment]
    ) -> [MeetingReviewUpdate] {
        var meeting = fixture.meeting
        meeting.title = title
        return [
            .core(MeetingReviewCore(
                meeting: meeting,
                speakers: [fixture.speaker],
                segments: segments)),
            .summary(fixture.summary),
            .companionCards([fixture.card]),
            .privacyReceipt(fixture.receipt),
            .processingJobs([]), .notes(MeetingReviewNotes()),
            .commitmentReviewStates([]), .translations([]),
        ]
    }

    private func effectSpeakerName(_ effect: MeetingDetailModel.Effect?) -> String? {
        switch effect {
        case .nameSuggestionAccepted(let speaker),
            .voiceSuggestionAccepted(let speaker),
            .speakerRenamed(let speaker):
            speaker.displayName
        default:
            nil
        }
    }
}

struct MeetingDetailModelFixture {
    let meeting: Meeting
    let speaker: Speaker
    let segment: TranscriptSegment
    let card: CompanionCard
    let actionItem: ActionItem
    let person: Person
    let claimID = SummaryClaimID()

    init() {
        meeting = Meeting(title: "Planning", startedAt: Date())
        speaker = Speaker(meetingID: meeting.id, label: "S1", displayName: "Ana")
        segment = TranscriptSegment(
            meetingID: meeting.id,
            speakerID: speaker.id,
            channel: .system,
            text: "El viernes.",
            startTime: 0,
            endTime: 2,
            isFinal: true)
        card = CompanionCard(
            question: "¿Cuándo?",
            answer: "El viernes.",
            kind: .context,
            source: "meeting",
            askedAt: 1)
        actionItem = ActionItem(text: "Publicar")
        person = Person(preferredName: "Ana")
    }

    var core: MeetingReviewCore {
        MeetingReviewCore(
            meeting: meeting,
            speakers: [speaker],
            segments: [segment])
    }

    var unnamedSpeaker: Speaker {
        var unnamed = speaker
        unnamed.displayName = nil
        return unnamed
    }

    var unnamedCore: MeetingReviewCore {
        MeetingReviewCore(meeting: meeting, speakers: [unnamedSpeaker], segments: [segment])
    }

    func proposal(
        name: String,
        source: SpeakerNameSource,
        state: SpeakerNameProposalState,
        evidence: String? = nil
    ) -> SpeakerNameProposal {
        SpeakerNameProposal(
            meetingID: meeting.id, speakerID: speaker.id, speakerLabel: speaker.label, name: name,
            source: source, evidence: evidence ?? name, state: state,
            createdAt: Date(timeIntervalSince1970: 1_700_000_000))
    }

    var summary: MeetingReviewSummary {
        MeetingReviewSummary(
            draft: SummaryDraft(
                meetingID: meeting.id,
                recipeID: Recipe.general.id,
                language: "es",
                markdown: "## Resumen",
                actionItems: []),
            version: 2)
    }

    var updates: [MeetingReviewUpdate] {
        [
            .core(core), .summary(summary), .companionCards([card]),
            .privacyReceipt(receipt), .processingJobs([]),
            .notes(MeetingReviewNotes()), .commitmentReviewStates([]), .translations([])
        ]
    }

    var receipt: PrivacyReceipt {
        let trackingStartedAt = meeting.startedAt.addingTimeInterval(-1)
        return PrivacyReceipt(
            meetingID: meeting.id,
            meetingStoredAt: meeting.startedAt,
            trackingStartedAt: trackingStartedAt,
            generationRuns: [],
            egressEvents: [],
            syncDisclosure: .noCloudCopyRecorded)
    }
}

@MainActor
final class MeetingDetailModelClientFake: MeetingDetailModelClient {
    var updates: [MeetingReviewUpdate]
    var calls: [MeetingDetailModelCall] = []
    var failures: Set<MeetingDetailModelFailure> = []
    var searchReindexRequests = 0
    var summaryRenames: [[String]] = []
    var memoryGraphReindexRequests = 0
    var canRememberVoiceResult = true
    var rememberVoiceResult: ManageMeetingVoiceMemoryResult = .remembered
    var metadataSuggestionsResult = MeetingReviewMetadataSuggestions()
    var metadataCancellationsRemaining = 0
    var playbackCancellationsRemaining = 0
    var preparedPlaybackResult: PreparedMeetingPlayback?
    var preparePlaybackOverride: (() async throws -> PreparedMeetingPlayback?)?
    var playbackLeases: MeetingAudioPlaybackLeaseRegistry?
    var savedPlaybackPosition: MeetingPlaybackPosition?
    var playbackPositionReads = 0
    var savedPlaybackPositions: [MeetingPlaybackPosition] = []
    var audioCompressionAllowed = true
    var audioCompressionCheckFailure = false
    var audioCompressionCheckOverride: (() async throws -> Bool)?
    var compressionResult = MeetingAudioCompressionResult(bytesFreed: 1_024)
    var skillFailuresRemaining = 0
    var skillExecutionResult: MeetingDetailSkillExecutionResult?
    var gitHubIssueDraft: GitHubIssueDraft?
    var gitHubIssueExecutionResult: MeetingDetailSkillExecutionResult?
    var confirmedCommitmentResult = Commitment(
        title: "Prepare the rollout",
        createdAt: Date(timeIntervalSince1970: 1_700_000_000))
    var correctionResult = CorrectMeetingTranscriptResult(events: [])
    var restructureResult = RestructureMeetingTranscriptResult(event:
        TranscriptCorrectionEvent(
            meetingID: MeetingID(),
            baseTranscriptRevision: 0,
            targetSegmentIDs: [UUID()],
            kind: .suppress,
            sourceDeviceID: UUID(),
            createdAt: Date()))
    var prepareDocumentError: (any Error)?
    var publishGistError: (any Error)?
    var nameSuggestionsResult: [MeetingNameSuggestion] = [
        MeetingNameSuggestion(
            label: "S1",
            name: "Ana",
            evidence: .transcript("soy Ana")),
    ]
    var voiceSuggestionsResult: [MeetingVoiceSuggestion] = [
        MeetingVoiceSuggestion(speakerLabel: "S1", name: "Ana", distance: 0),
    ]
    var calendar = MeetingDetailCalendarFake()
    var deterministicNameSuggestionsResult: [MeetingNameSuggestion] = []
    var deterministicNameSuggestionReads = 0
    var speakerNameProposalsResult: [SpeakerNameProposal] = []
    var resolvedAutomaticNames: [ResolveAutomaticSpeakerNameRequest] = []
    var resolveAutomaticNameError: (any Error)?
    var resolveAutomaticNameHold: (@MainActor () async -> Void)?
    var resolveAutomaticNameOutcome: SpeakerRenameSummaryOutcome = .unchanged
    var declinedProposals: [SpeakerID] = []
    var removedProposals: [SpeakerID] = []
    var voiceMergeSuggestionsResult: [MeetingVoiceMergeSuggestion] = []
    var voiceMergeCancellationsRemaining = 0
    var mergeCandidates: [MeetingMergeCandidate?] = []
    var meetingMergeResult: MeetingMergeResult?
    var mergeVoicesResult = 1
    var mergeVoicesError: (any Error)?
    private let person: Person

    init(
        updates: [MeetingReviewUpdate],
        person: Person = Person(preferredName: "Ana")
    ) {
        self.updates = updates
        self.person = person
    }

    func observeMeetingReview(
        _ meetingID: MeetingID
    ) -> AsyncStream<MeetingReviewUpdate> {
        calls.append(.observe(meetingID))
        return AsyncStream { continuation in
            for update in updates { continuation.yield(update) }
            continuation.finish()
        }
    }

    func renameMeetingDetailMeeting(_ meeting: Meeting) throws {
        calls.append(.renameMeeting(meeting.title))
        try fail(.renameMeeting)
    }

    func renameMeetingDetailSpeaker(_ speaker: Speaker) throws {
        calls.append(.renameSpeaker(speaker.displayName))
        try fail(.renameSpeaker)
    }

    func applyMeetingDetailSpeakerRenameToSummary(
        meetingID: MeetingID, from oldName: String, to newName: String
    ) throws -> Int? {
        summaryRenames.append([oldName, newName])
        return nil
    }

    func correctMeetingDetailTranscript(
        _ request: CorrectMeetingTranscriptRequest
    ) throws -> CorrectMeetingTranscriptResult {
        calls.append(.correctTranscript(request))
        try fail(.correctTranscript)
        return correctionResult
    }

    func restructureMeetingDetailTranscript(
        _ request: RestructureMeetingTranscriptRequest
    ) async throws -> RestructureMeetingTranscriptResult {
        calls.append(.restructureTranscript(request))
        try fail(.restructureTranscript)
        return restructureResult
    }

    func findMeetingDetailPeople(matchingAlias alias: String) throws -> [Person] {
        calls.append(.findPeople(alias))
        try fail(.findPeople)
        return [person]
    }

    func linkMeetingDetailSpeaker(
        _ request: LinkObservedSpeakerRequest
    ) throws -> ConfirmedPersonLink {
        let selectedID: PersonID?
        switch request.selection {
        case .createDistinct:
            selectedID = nil
        case .existing(let personID):
            selectedID = personID
        }
        calls.append(.linkPerson(request.speakerID, selectedID))
        try fail(.linkPerson)
        let linkedPerson = selectedID.map { Person(id: $0, preferredName: request.observedName) }
            ?? person
        let speaker = Speaker(
            id: request.speakerID,
            meetingID: MeetingID(),
            label: "S1",
            displayName: linkedPerson.preferredName,
            personID: linkedPerson.id)
        return ConfirmedPersonLink(person: linkedPerson, speaker: speaker)
    }

    func setMeetingDetailActionItem(_ id: UUID, done: Bool) throws {
        calls.append(.setActionItem(id, done))
        try fail(.setActionItem)
    }

    func confirmMeetingDetailCommitment(
        _ request: ConfirmMeetingCommitmentRequest
    ) throws -> Commitment {
        calls.append(.confirmCommitment(request))
        try fail(.confirmCommitment)
        return confirmedCommitmentResult
    }

    func reviewMeetingDetailCommitment(
        _ request: ReviewMeetingCommitmentRequest
    ) throws {
        calls.append(.reviewCommitment(request))
        try fail(.reviewCommitment)
    }

    func setMeetingDetailSummaryClaimFeedback(
        _ feedback: SummaryClaimFeedback?,
        for claimID: SummaryClaimID,
        meetingID: MeetingID
    ) throws {
        calls.append(.setClaimFeedback(claimID, feedback, meetingID))
        try fail(.setClaimFeedback)
    }

    func confirmMeetingDetailDecision(
        _ request: ConfirmDecisionAboutTopicRequest
    ) throws -> DecisionAboutTopicOutcome {
        DecisionAboutTopicOutcome(
            observationID: request.observationID,
            decisionID: DecisionID(),
            topicLabel: nil)
    }

    func retractMeetingDetailDecisionTopic(
        _ retraction: DecisionTopicLinkRetraction
    ) throws {
        calls.append(.retractDecisionTopic(retraction.linkID))
    }

    func meetingDetailSkillOffers(
        meetingID: MeetingID,
        hasSummary: Bool
    ) throws -> [MeetingSkillOffer] {
        calls.append(.loadSkillOffers(meetingID, hasSummary))
        return hasSummary
            ? [MeetingSkillOffer(kind: .recapDraft, meetingID: meetingID)]
            : []
    }

    func meetingDetailSkillReceipts(
        meetingID: MeetingID
    ) throws -> [MeetingSkillReceipt] {
        []
    }

    func meetingDetailSkillPreview(
        _ offer: MeetingSkillOffer,
        destination: String?
    ) throws -> MeetingSkillPreview {
        .recap(subject: "Recap", body: "Body")
    }

    func performMeetingDetailSkill(
        _ offer: MeetingSkillOffer,
        proposalID: UUID,
        proposedAt: Date,
        preview: MeetingSkillPreview,
        destination: String?
    ) throws -> MeetingDetailSkillExecutionResult {
        calls.append(.performSkill(
            offer.offerKey,
            proposalID,
            proposedAt,
            preview,
            destination))
        if skillFailuresRemaining > 0 {
            skillFailuresRemaining -= 1
            return .retryableFailure("failed")
        }
        return skillExecutionResult ?? .succeeded(outputURL: nil)
    }

    func prepareMeetingDetailGitHubIssueDraft(
        _ request: PrepareGitHubIssueDraftRequest
    ) throws -> GitHubIssueDraft {
        calls.append(.prepareGitHubIssue(request))
        guard let gitHubIssueDraft else {
            throw GitHubIssueSkillError.invalidDraft
        }
        return gitHubIssueDraft
    }

    func performMeetingDetailGitHubIssue(
        _ draft: GitHubIssueDraft,
        proposalID: UUID,
        proposedAt: Date
    ) throws -> MeetingDetailSkillExecutionResult {
        calls.append(.performGitHubIssue(draft, proposalID, proposedAt))
        return gitHubIssueExecutionResult ?? .succeeded(outputURL: nil)
    }

    func dismissMeetingDetailSkillOffer(_ offer: MeetingSkillOffer) throws {
        calls.append(.dismissSkillOffer(offer.offerKey))
    }

    func meetingDetailDecisionConfirmations(
        for observationIDs: [SummaryDecisionID]
    ) throws -> [DecisionObservationConfirmationState] {
        []
    }

    func meetingDetailLinkableTopics() throws -> [LinkableTopic] {
        []
    }

    func deleteMeetingDetailCompanionCard(_ id: UUID) throws {
        calls.append(.deleteCompanion(id))
        try fail(.deleteCompanion)
    }

    func deleteMeetingDetail(_ id: MeetingID) throws {
        calls.append(.deleteMeeting(id))
        try fail(.deleteMeeting)
    }

    func retryMeetingDetailProcessing(_ meetingID: MeetingID) throws {
        calls.append(.retryProcessing(meetingID))
        try fail(.retryProcessing)
    }

    func prepareMeetingDetailDocument(
        _ meetingID: MeetingID,
        format: MeetingDocumentFormat,
        options: MeetingDocumentOptions
    ) throws -> PreparedMeetingDocument {
        _ = options
        calls.append(.prepareDocument(meetingID, format))
        if let prepareDocumentError { throw prepareDocumentError }
        try fail(.prepareDocument)
        return PreparedMeetingDocument(
            data: Data("prepared".utf8),
            filename: "planning.\(format == .markdown ? "md" : "pdf")")
    }

    func publishMeetingDetailGist(
        _ meetingID: MeetingID,
        options: MeetingDocumentOptions
    ) throws -> URL {
        _ = options
        calls.append(.publishGist(meetingID))
        if let publishGistError { throw publishGistError }
        try fail(.publishGist)
        return URL(string: "https://gist.github.com/portavoz/test")!
    }

    func meetingDetailNameSuggestions(_ meetingID: MeetingID) async throws -> [MeetingNameSuggestion] {
        calls.append(.loadNameSuggestions(meetingID))
        try fail(.loadNameSuggestions)
        await calendar.beforeNameSuggestions?()
        return nameSuggestionsResult
    }

    func meetingDetailVoiceSuggestions(
        _ meetingID: MeetingID
    ) throws -> [MeetingVoiceSuggestion] {
        calls.append(.loadVoiceSuggestions(meetingID))
        try fail(.loadVoiceSuggestions)
        try Task.checkCancellation()
        return voiceSuggestionsResult
    }

    func meetingDetailDeterministicNameSuggestions(_ meetingID: MeetingID) throws -> [MeetingNameSuggestion] {
        deterministicNameSuggestionReads += 1
        return deterministicNameSuggestionsResult
    }

    func meetingDetailSpeakerNameProposals(_ meetingID: MeetingID) throws -> [SpeakerNameProposal] {
        speakerNameProposalsResult
    }

    func resolveMeetingDetailAutomaticSpeakerName(
        _ request: ResolveAutomaticSpeakerNameRequest
    ) async throws -> SpeakerRenameSummaryOutcome {
        resolvedAutomaticNames.append(request)
        await resolveAutomaticNameHold?()
        if let resolveAutomaticNameError { throw resolveAutomaticNameError }
        return resolveAutomaticNameOutcome
    }

    func declineMeetingDetailSpeakerNameProposal(meetingID: MeetingID, speakerID: SpeakerID) throws {
        declinedProposals.append(speakerID)
    }

    func removeMeetingDetailSpeakerNameProposal(meetingID: MeetingID, speakerID: SpeakerID) throws {
        removedProposals.append(speakerID)
    }

    func meetingDetailVoiceMergeSuggestions(
        _ meetingID: MeetingID
    ) throws -> [MeetingVoiceMergeSuggestion] {
        if voiceMergeCancellationsRemaining > 0 {
            voiceMergeCancellationsRemaining -= 1
            throw CancellationError()
        }
        return voiceMergeSuggestionsResult
    }

    func meetingDetailMergeCandidate(_ meetingID: MeetingID) async throws -> MeetingMergeCandidate? {
        mergeCandidates.isEmpty ? nil : mergeCandidates.removeFirst()
    }

    func mergeMeetings(firstID: MeetingID, secondID: MeetingID) async throws -> MeetingMergeResult {
        guard let meetingMergeResult else { throw MergeMeetingsError.unavailable("merge unavailable") }
        return meetingMergeResult
    }

    func mergeMeetingDetailVoices(
        _ request: MergeMeetingVoicesRequest
    ) throws -> Int {
        if let mergeVoicesError { throw mergeVoicesError }
        return mergeVoicesResult
    }

    func meetingDetailMetadataSuggestions(
        _ request: SuggestMeetingReviewMetadataRequest
    ) throws -> MeetingReviewMetadataSuggestions {
        calls.append(.loadMetadataSuggestions(
            suggestTitle: request.suggestMeetingTitle,
            suggestRecipe: request.suggestRecipe,
            titledChapterStarts: request.titledChapterStarts))
        if metadataCancellationsRemaining > 0 {
            metadataCancellationsRemaining -= 1
            throw CancellationError()
        }
        try fail(.loadMetadataSuggestions)
        return metadataSuggestionsResult
    }

    func prepareMeetingDetailPlayback(
        _ request: PrepareMeetingPlaybackRequest
    ) async throws -> PreparedMeetingPlayback? {
        calls.append(.preparePlayback(request.relativeAudioDirectory))
        if let override = preparePlaybackOverride {
            preparePlaybackOverride = nil
            return try await override()
        }
        if playbackCancellationsRemaining > 0 {
            playbackCancellationsRemaining -= 1
            throw CancellationError()
        }
        try fail(.preparePlayback)
        return preparedPlaybackResult
    }

    func acquireMeetingAudioPlaybackLease(relativeAudioDirectory: String) throws -> OwnedMeetingAudioLease? {
        guard let registry = playbackLeases else { return nil }
        return try OwnedMeetingAudioLease.acquire(from: registry, relativeAudioDirectory: relativeAudioDirectory)
    }

    func meetingDetailPlaybackPosition(_ meetingID: MeetingID) -> MeetingPlaybackPosition? {
        playbackPositionReads += 1
        return savedPlaybackPosition
    }

    func saveMeetingDetailPlaybackPosition(_ position: MeetingPlaybackPosition) {
        savedPlaybackPositions.append(position)
    }

    func compressMeetingDetailAudio(
        _ request: CompressMeetingAudioRequest
    ) throws -> MeetingAudioCompressionResult {
        calls.append(.compressAudio(request.relativeAudioDirectory))
        try fail(.compressAudio)
        return compressionResult
    }

    func trimMeetingDetailAudioTail(_ request: TrimMeetingAudioTailRequest) throws -> TimeInterval {
        calls.append(.trimAudio(request.relativeAudioDirectory, revision: request.transcriptRevision))
        try fail(.trimAudio)
        return request.duration - (TrailingSilence.cutoff(segments: request.segments, duration: request.duration) ?? 0)
    }

    func canCompressMeetingDetailAudio(relativeAudioDirectory: String) async throws -> Bool {
        if let audioCompressionCheckOverride { return try await audioCompressionCheckOverride() }
        if audioCompressionCheckFailure { throw MeetingAudioCompressionError.unavailable }
        return audioCompressionAllowed
    }

    func exportMeetingDetailAudioClip(
        _ request: ExportMeetingAudioClipRequest
    ) throws {
        calls.append(.exportAudioClip(
            request.relativeAudioDirectory,
            request.range,
            request.destination))
        try fail(.exportAudioClip)
    }

    func canRememberMeetingDetailVoice(named name: String) -> Bool {
        calls.append(.checkVoiceMemoryOffer(name))
        return canRememberVoiceResult
    }

    func rememberMeetingDetailVoice(
        meetingID: MeetingID,
        speakerID: SpeakerID,
        consent: VoiceConsent
    ) throws -> ManageMeetingVoiceMemoryResult {
        calls.append(.rememberVoice(meetingID, speakerID, consent))
        try fail(.rememberVoice)
        return rememberVoiceResult
    }

    func requestMeetingDetailSearchReindex() {
        searchReindexRequests += 1
    }

    func requestMeetingDetailMemoryGraphReindex() {
        memoryGraphReindexRequests += 1
    }

    private func fail(_ failure: MeetingDetailModelFailure) throws {
        if failures.contains(failure) { throw failure }
    }
}

@MainActor
struct MeetingDetailCompressionPermissionTests {
    @Test(.timeLimit(.minutes(1)))
    func playbackDoesNotOpenOnAudioBeingRemoved() async throws {
        let fixture = MeetingDetailModelFixture()
        var meeting = fixture.meeting
        meeting.audioDirectory = "Audio/expiring"
        let client = MeetingDetailModelClientFake(updates: [
            .core(MeetingReviewCore(meeting: meeting, speakers: [], segments: []))
        ])
        let leases = MeetingAudioPlaybackLeaseRegistry()
        client.playbackLeases = leases
        #expect(leases.reserveForRemoval("Audio/expiring"))
        let model = MeetingDetailModel(meetingID: meeting.id, client: client)
        await model.observe()

        await model.send(.loadPlayback)

        #expect(!client.calls.contains(.preparePlayback("Audio/expiring")))
        #expect(model.state.playback == nil)
        #expect(!leases.isLeased("Audio/expiring"))

        // A removal that ended without deleting must not block the next load.
        leases.endRemoval("Audio/expiring")
        await model.send(.loadPlayback)
        #expect(client.calls.contains(.preparePlayback("Audio/expiring")))
    }

    @Test(.timeLimit(.minutes(1)))
    func supersededPlaybackLoadKeepsTheNewerLease() async throws {
        let fixture = MeetingDetailModelFixture()
        var meeting = fixture.meeting
        meeting.audioDirectory = "Audio/leased"
        let client = MeetingDetailModelClientFake(updates: [
            .core(MeetingReviewCore(meeting: meeting, speakers: [], segments: []))
        ])
        let (prepared, file) = try await makePreparedPlayback()
        defer { prepared.session.invalidate(); try? FileManager.default.removeItem(at: file) }
        client.preparedPlaybackResult = prepared
        let leases = MeetingAudioPlaybackLeaseRegistry()
        client.playbackLeases = leases
        let started = AsyncStream<Void>.makeStream()
        let held = AsyncStream<Void>.makeStream()
        client.preparePlaybackOverride = {
            started.continuation.yield(())
            var values = held.stream.makeAsyncIterator()
            _ = await values.next()
            throw CocoaError(.fileReadCorruptFile)
        }
        let model = MeetingDetailModel(meetingID: meeting.id, client: client)
        await model.observe()
        let stale = Task { _ = await model.send(.loadPlayback) }
        defer { held.continuation.finish(); stale.cancel() }
        var signals = started.stream.makeAsyncIterator()
        try #require(await signals.next() != nil)

        model.invalidatePlayback()
        await model.send(.loadPlayback)
        #expect(leases.isLeased("Audio/leased"))

        held.continuation.yield(())
        await stale.value
        #expect(leases.isLeased("Audio/leased"), "the failed stale load must not release the newer lease")
    }

    @Test(.timeLimit(.minutes(1)))
    func playbackPreparationFinishesBeforeOptionalPermissionRefresh() async throws {
        enum Event: Equatable, Sendable { case permissionReadStarted, playbackReturned }
        let fixture = MeetingDetailModelFixture()
        var meeting = fixture.meeting
        meeting.audioDirectory = "Audio/imported"
        let client = MeetingDetailModelClientFake(updates: [
            .core(MeetingReviewCore(meeting: meeting, speakers: [], segments: []))
        ])
        let (prepared, file) = try await makePreparedPlayback()
        defer { prepared.session.invalidate(); try? FileManager.default.removeItem(at: file) }
        client.preparedPlaybackResult = prepared
        let events = AsyncStream<Event>.makeStream()
        let permission = AsyncStream<Bool>.makeStream()
        client.audioCompressionCheckOverride = {
            events.continuation.yield(.permissionReadStarted)
            var values = permission.stream.makeAsyncIterator()
            return await values.next() ?? false
        }
        let model = MeetingDetailModel(meetingID: meeting.id, client: client)
        await model.observe()
        let preparation = Task {
            await model.send(.loadPlayback)
            events.continuation.yield(.playbackReturned)
        }
        defer { permission.continuation.finish(); events.continuation.finish(); preparation.cancel() }
        var signals = events.stream.makeAsyncIterator()
        let first = try #require(await signals.next())
        #expect(first == .playbackReturned, "pending seeks must not wait for an optional permission read")
        #expect(model.state.playback?.session === prepared.session)
        #expect(model.state.playback?.waveform == prepared.waveform)
        let strip = MeetingDetailPlayerStripCache().strip(for: model.state)
        #expect(strip?.strip.duration == prepared.session.timeline.duration, "the strip follows the prepared timeline")
        model.state.playback?.session.seek(to: 0.1)
        #expect(model.state.playback?.session.currentTime == 0.1)
        permission.continuation.yield(false)
        permission.continuation.finish()
        _ = await preparation.value
    }

    @Test(.timeLimit(.minutes(1)), arguments: [false, true])
    func stalePermissionCannotOverrideTheLatestDenialOrReadFailure(newestReadFails: Bool) async throws {
        let fixture = MeetingDetailModelFixture()
        var meeting = fixture.meeting
        meeting.audioDirectory = "Audio/imported"
        meeting.lifecycleState = .processing
        let client = MeetingDetailModelClientFake(updates: [
            .core(MeetingReviewCore(meeting: meeting, speakers: [], segments: [])), .processingJobs([])
        ])
        let (prepared, file) = try await makePreparedPlayback()
        defer { prepared.session.invalidate(); try? FileManager.default.removeItem(at: file) }
        client.preparedPlaybackResult = prepared
        let started = AsyncStream<Void>.makeStream()
        let held = AsyncStream<Bool>.makeStream()
        client.audioCompressionCheckOverride = {
            started.continuation.yield(())
            started.continuation.finish()
            var values = held.stream.makeAsyncIterator()
            return await values.next() ?? false
        }
        let model = MeetingDetailModel(meetingID: meeting.id, client: client)
        await model.observe()
        let preparation = Task {
            await model.send(.loadPlayback)
            await model.send(.refreshAudioCompressionPermission)
        }
        defer { held.continuation.finish(); preparation.cancel() }
        var signals = started.stream.makeAsyncIterator()
        try #require(await signals.next() != nil)
        client.audioCompressionCheckOverride = {
            if newestReadFails { throw MeetingAudioCompressionError.unavailable }
            return false
        }
        await model.observe()
        #expect(model.state.playback?.canCompressAudio == false)
        held.continuation.yield(true)
        held.continuation.finish()
        _ = await preparation.value
        #expect(model.state.playback?.canCompressAudio == false)
        #expect(model.state.playback?.session === prepared.session)
        #expect(model.state.playback?.waveform == prepared.waveform)
        #expect(client.calls.filter { if case .preparePlayback = $0 { return true }; return false }.count == 1)
    }

    @Test(.timeLimit(.minutes(1)))
    func longSilentTailIsOfferedAndTrimmedThenPlaybackReloads() async throws {
        let fixture = MeetingDetailModelFixture()
        var meeting = fixture.meeting
        meeting.audioDirectory = "Audio/imported"
        let segments = [TranscriptSegment(
            meetingID: meeting.id, channel: .system, text: "Bye", startTime: 0, endTime: 30, isFinal: true)]
        let busy = ProcessingJob(meetingID: meeting.id, kind: .audioImport, inputFingerprint: "fixture")
        let client = MeetingDetailModelClientFake(updates: [
            .core(MeetingReviewCore(meeting: meeting, speakers: [], segments: segments)), .processingJobs([busy])
        ])
        let (prepared, file) = try await makePreparedPlayback(sampleRate: 8_000, frames: 2_880_000)
        defer { prepared.session.invalidate(); try? FileManager.default.removeItem(at: file) }
        client.preparedPlaybackResult = prepared
        let model = MeetingDetailModel(meetingID: meeting.id, client: client)
        await model.observe()
        await model.send(.loadPlayback)
        #expect(MeetingDetailAudioTrimState.trailingSilence(for: model.state) == nil)
        #expect(await model.send(.trimTrailingSilence) == nil)

        client.updates = [.processingJobs([])]
        await model.observe()
        #expect(MeetingDetailAudioTrimState.trailingSilence(for: model.state) == 320)
        guard case .audioTrimmed(let removed) = await model.send(.trimTrailingSilence) else {
            Issue.record("trim did not report removed audio")
            return
        }
        #expect(removed == 320)
        #expect(client.calls.contains(.trimAudio("Audio/imported", revision: 0)))
        #expect(client.calls.filter { if case .preparePlayback = $0 { return true }; return false }.count == 2)
        #expect(model.state.audioTrimMessage != nil)
        #expect(model.state.isTrimmingAudio == false)
    }

    @Test func sameDirectoryImportCompletionRefreshesCompressionWithoutReplacingPlayback() async throws {
        let fixture = MeetingDetailModelFixture()
        var meeting = fixture.meeting
        meeting.audioDirectory = "Audio/imported"
        meeting.lifecycleState = .processing
        let job = ProcessingJob(meetingID: meeting.id, kind: .audioImport, inputFingerprint: "fixture")
        let client = MeetingDetailModelClientFake(updates: [
            .core(MeetingReviewCore(meeting: meeting, speakers: [], segments: [])), .processingJobs([job])
        ])
        client.audioCompressionAllowed = false
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("permission-\(UUID().uuidString).wav")
        defer { try? FileManager.default.removeItem(at: file) }
        do {
            let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1))
            let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 3_200))
            buffer.frameLength = buffer.frameCapacity
            let samples = try #require(buffer.floatChannelData?[0])
            for index in 0..<Int(buffer.frameLength) { samples[index] = 0.1 }
            let writer = try AVAudioFile(forWriting: file, settings: format.settings)
            try writer.write(from: buffer)
        }
        let prepared = try #require(try await PrepareMeetingPlayback(
            resolver: PermissionAudioResolver(file: file), compressionAdmission: DenyAudioCompression()).execute(
                PrepareMeetingPlaybackRequest(relativeAudioDirectory: "Audio/imported", segments: [])))
        defer { prepared.session.invalidate() }
        client.preparedPlaybackResult = prepared
        let model = MeetingDetailModel(meetingID: meeting.id, client: client)
        await model.observe()
        await model.send(.loadPlayback)
        #expect(model.state.playback?.canCompressAudio == false)
        #expect(model.state.playback?.session === prepared.session)

        meeting.lifecycleState = .ready
        client.audioCompressionAllowed = true
        client.updates = [.core(MeetingReviewCore(meeting: meeting, speakers: [], segments: [])),
                          .processingJobs([ProcessingJob(id: job.id, meetingID: meeting.id, kind: .audioImport,
                                                         inputFingerprint: "fixture", state: .succeeded)])]
        await model.observe()
        #expect(model.state.playback?.canCompressAudio == true)
        #expect(model.state.playback?.session === prepared.session)
        #expect(model.state.playback?.waveform == prepared.waveform)
        #expect(client.calls.filter { if case .preparePlayback = $0 { return true }; return false }.count == 1)

        client.audioCompressionCheckFailure = true
        client.updates = [.failed(.processing)]
        await model.observe()
        #expect(model.state.playback?.canCompressAudio == false)
        #expect(model.state.playback?.session === prepared.session)
        client.audioCompressionCheckFailure = false
        await model.observe()
        #expect(model.state.playback?.canCompressAudio == true)
        #expect(model.state.playback?.session === prepared.session)
    }

    @Test(.timeLimit(.minutes(1)), arguments: [false, true])
    func canceledOrInvalidatedPermissionRefreshCannotPublishLateResult(invalidate: Bool) async throws {
        let fixture = MeetingDetailModelFixture()
        var meeting = fixture.meeting
        meeting.audioDirectory = "Audio/imported"
        let client = MeetingDetailModelClientFake(updates: [
            .core(MeetingReviewCore(meeting: meeting, speakers: [], segments: []))
        ])
        let (prepared, file) = try await makePreparedPlayback()
        defer { prepared.session.invalidate(); try? FileManager.default.removeItem(at: file) }
        client.preparedPlaybackResult = prepared
        let permission = HeldMeetingCompressionPermissionRead()
        client.audioCompressionCheckOverride = { await permission.read() }
        let model = MeetingDetailModel(meetingID: meeting.id, client: client)
        await model.observe()
        await model.send(.loadPlayback)
        let refresh = Task { await model.send(.refreshAudioCompressionPermission) }
        defer { permission.complete(false); refresh.cancel() }
        var signals = permission.started.stream.makeAsyncIterator()
        try #require(await signals.next() != nil)
        #expect(model.state.playback?.session === prepared.session)
        #expect(model.state.playback?.waveform == prepared.waveform)
        let strip = MeetingDetailPlayerStripCache().strip(for: model.state)
        #expect(strip?.strip.duration == prepared.session.timeline.duration, "the strip follows the prepared timeline")
        model.state.playback?.session.seek(to: 0.1)
        #expect(model.state.playback?.session.currentTime == 0.1)
        if invalidate {
            model.invalidatePlayback()
        } else {
            refresh.cancel()
        }
        permission.complete(true)
        _ = await refresh.value
        if invalidate {
            #expect(model.state.playback == nil)
        } else {
            #expect(model.state.playback?.canCompressAudio == false)
            #expect(model.state.playback?.session === prepared.session)
        }
    }
}

@MainActor
private final class HeldMeetingCompressionPermissionRead {
    let started = AsyncStream<Void>.makeStream()
    private var completion: CheckedContinuation<Bool, Never>?

    func read() async -> Bool {
        await withCheckedContinuation { continuation in
            completion = continuation
            started.continuation.yield(())
            started.continuation.finish()
        }
    }

    func complete(_ allowed: Bool) {
        completion?.resume(returning: allowed)
        completion = nil
    }
}

@MainActor
struct MeetingDetailPlaybackResumeTests {
    private func loadedModel(
        saved: MeetingPlaybackPosition? = nil
    ) async throws -> (MeetingDetailModel, MeetingDetailModelClientFake, PreparedMeetingPlayback, URL) {
        let fixture = MeetingDetailModelFixture()
        var meeting = fixture.meeting
        meeting.audioDirectory = "Audio/imported"
        let client = MeetingDetailModelClientFake(updates: [
            .core(MeetingReviewCore(meeting: meeting, speakers: [], segments: []))
        ])
        let (prepared, file) = try await makePreparedPlayback(frames: 80_000)
        client.preparedPlaybackResult = prepared
        client.savedPlaybackPosition = saved.map {
            MeetingPlaybackPosition(meetingID: meeting.id, seconds: $0.seconds, isHeard: $0.isHeard, updatedAt: $0.updatedAt)
        }
        let model = MeetingDetailModel(meetingID: meeting.id, client: client)
        await model.observe()
        await model.send(.loadPlayback)
        return (model, client, prepared, file)
    }

    private func waitForSaves(_ count: Int, in client: MeetingDetailModelClientFake) async {
        for _ in 0..<100 where client.savedPlaybackPositions.count < count { await Task.yield() }
    }

    @Test(.timeLimit(.minutes(1)))
    func reopeningResumesAtTheSavedPosition() async throws {
        let saved = MeetingPlaybackPosition(meetingID: MeetingID(), seconds: 2.5, isHeard: false, updatedAt: Date())
        let (model, _, prepared, file) = try await loadedModel(saved: saved)
        defer { model.invalidatePlayback(); try? FileManager.default.removeItem(at: file) }

        #expect(model.state.playback?.session === prepared.session)
        #expect(prepared.session.currentTime == 2.5)
    }

    @Test(.timeLimit(.minutes(1)))
    func aPositionAtTheEndOpensAtTheStart() async throws {
        let saved = MeetingPlaybackPosition(meetingID: MeetingID(), seconds: 4.8, isHeard: false, updatedAt: Date())
        let (model, _, prepared, file) = try await loadedModel(saved: saved)
        defer { model.invalidatePlayback(); try? FileManager.default.removeItem(at: file) }

        #expect(prepared.session.currentTime == 0)
    }

    @Test(.timeLimit(.minutes(1)))
    func browsingWithoutPlayingRecordsNothing() async throws {
        let (model, client, prepared, file) = try await loadedModel()
        defer { try? FileManager.default.removeItem(at: file) }

        prepared.session.seek(to: 1.5)
        model.invalidatePlayback()
        await waitForSaves(1, in: client)

        #expect(client.savedPlaybackPositions.isEmpty, "opening or jumping around a meeting is not listening to it")
    }

    @Test(.timeLimit(.minutes(1)))
    func pauseAndCloseSaveWhereListeningStopped() async throws {
        let (model, client, prepared, file) = try await loadedModel()
        defer { try? FileManager.default.removeItem(at: file) }

        prepared.session.play()
        prepared.session.pause()
        await waitForSaves(1, in: client)
        #expect(client.savedPlaybackPositions.count == 1, "pausing saves the position")

        prepared.session.seek(to: 3)
        model.invalidatePlayback()
        await waitForSaves(2, in: client)
        let closed = try #require(client.savedPlaybackPositions.last)
        #expect(closed.seconds == 3)
        #expect(closed.isHeard == false)
        #expect(closed.meetingID == model.meetingID)

        // The reload after an audio change resumes from memory, even before the save lands.
        let reads = client.playbackPositionReads
        let (reloaded, reloadedFile) = try await makePreparedPlayback(frames: 80_000)
        defer { reloaded.session.invalidate(); try? FileManager.default.removeItem(at: reloadedFile) }
        client.preparedPlaybackResult = reloaded
        await model.send(.loadPlayback)
        #expect(reloaded.session.currentTime == 3)
        #expect(client.playbackPositionReads == reads)
    }

    @Test(.timeLimit(.minutes(1)))
    func anAudioReloadKeepsABrowsedPositionThatLeavingForgets() async throws {
        let fixture = MeetingDetailModelFixture()
        var meeting = fixture.meeting
        meeting.audioDirectory = "Audio/imported"
        let segments = [TranscriptSegment(
            meetingID: meeting.id, channel: .system, text: "Bye", startTime: 0, endTime: 30, isFinal: true)]
        let client = MeetingDetailModelClientFake(updates: [
            .core(MeetingReviewCore(meeting: meeting, speakers: [], segments: segments)), .processingJobs([])
        ])
        client.savedPlaybackPosition = MeetingPlaybackPosition(
            meetingID: meeting.id, seconds: 2.5, isHeard: false, updatedAt: Date())
        let (prepared, file) = try await makePreparedPlayback(sampleRate: 8_000, frames: 2_880_000)
        defer { prepared.session.invalidate(); try? FileManager.default.removeItem(at: file) }
        client.preparedPlaybackResult = prepared
        let model = MeetingDetailModel(meetingID: meeting.id, client: client)
        defer { model.invalidatePlayback() }
        await model.observe()
        await model.send(.loadPlayback)
        #expect(prepared.session.currentTime == 2.5)

        prepared.session.seek(to: 20)
        let (trimmed, trimmedFile) = try await makePreparedPlayback(sampleRate: 8_000, frames: 2_880_000)
        defer { try? FileManager.default.removeItem(at: trimmedFile) }
        client.preparedPlaybackResult = trimmed
        guard case .audioTrimmed = await model.send(.trimTrailingSilence) else {
            Issue.record("trim did not reload playback")
            return
        }
        #expect(trimmed.session.currentTime == 20, "the reload opens where the replaced player stood")

        model.invalidatePlayback()
        let (reopened, reopenedFile) = try await makePreparedPlayback(sampleRate: 8_000, frames: 2_880_000)
        defer { try? FileManager.default.removeItem(at: reopenedFile) }
        client.preparedPlaybackResult = reopened
        await model.send(.loadPlayback)
        #expect(reopened.session.currentTime == 2.5, "reopening returns to the last listened position")
        #expect(client.savedPlaybackPositions.isEmpty)
    }
}

@MainActor
private func makePreparedPlayback(
    sampleRate: Double = 16_000, frames: AVAudioFrameCount = 3_200
) async throws -> (PreparedMeetingPlayback, URL) {
    let file = FileManager.default.temporaryDirectory.appendingPathComponent("permission-\(UUID().uuidString).wav")
    do {
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1))
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames))
        buffer.frameLength = buffer.frameCapacity
        let samples = try #require(buffer.floatChannelData?[0])
        for index in 0..<Int(buffer.frameLength) { samples[index] = 0.1 }
        let writer = try AVAudioFile(forWriting: file, settings: format.settings)
        try writer.write(from: buffer)
    }
    let prepared = try #require(try await PrepareMeetingPlayback(
        resolver: PermissionAudioResolver(file: file), compressionAdmission: DenyAudioCompression()).execute(
            PrepareMeetingPlaybackRequest(relativeAudioDirectory: "Audio/imported", segments: [])))
    return (prepared, file)
}

private struct PermissionAudioResolver: MeetingAudioChannelResolving {
    let file: URL
    func resolve(relativeAudioDirectory: String) -> MeetingAudioChannels { .init(system: file, microphone: nil) }
}

private struct DenyAudioCompression: MeetingAudioCompressionChecking {
    func canCompressMeetingAudio(relativeAudioDirectory: String) -> Bool { false }
}

enum MeetingDetailModelFailure: String, CaseIterable, Error, LocalizedError {
    case renameMeeting
    case renameSpeaker
    case correctTranscript
    case restructureTranscript
    case findPeople
    case linkPerson
    case setActionItem
    case confirmCommitment
    case reviewCommitment
    case setClaimFeedback
    case deleteCompanion
    case deleteMeeting
    case retryProcessing
    case prepareDocument
    case publishGist
    case loadNameSuggestions
    case loadVoiceSuggestions
    case loadMetadataSuggestions
    case preparePlayback
    case compressAudio
    case trimAudio
    case exportAudioClip
    case rememberVoice

    var errorDescription: String? { "meeting-detail-model-\(rawValue)" }
}

enum MeetingDetailModelCall: Equatable {
    case observe(MeetingID)
    case renameMeeting(String)
    case renameSpeaker(String?)
    case correctTranscript(CorrectMeetingTranscriptRequest)
    case restructureTranscript(RestructureMeetingTranscriptRequest)
    case findPeople(String)
    case linkPerson(SpeakerID, PersonID?)
    case setActionItem(UUID, Bool)
    case confirmCommitment(ConfirmMeetingCommitmentRequest)
    case reviewCommitment(ReviewMeetingCommitmentRequest)
    case setClaimFeedback(SummaryClaimID, SummaryClaimFeedback?, MeetingID)
    case deleteCompanion(UUID)
    case deleteMeeting(MeetingID)
    case retryProcessing(MeetingID)
    case prepareDocument(MeetingID, MeetingDocumentFormat)
    case publishGist(MeetingID)
    case loadNameSuggestions(MeetingID)
    case loadVoiceSuggestions(MeetingID)
    case loadMetadataSuggestions(
        suggestTitle: Bool,
        suggestRecipe: Bool,
        titledChapterStarts: Set<TimeInterval>)
    case preparePlayback(String)
    case compressAudio(String)
    case trimAudio(String, revision: Int)
    case exportAudioClip(String, ClosedRange<TimeInterval>, URL)
    case checkVoiceMemoryOffer(String)
    case rememberVoice(MeetingID, SpeakerID, VoiceConsent)
    case retractDecisionTopic(DecisionTopicLinkID)
    case loadSkillOffers(MeetingID, Bool)
    case performSkill(String, UUID, Date, MeetingSkillPreview, String?)
    case prepareGitHubIssue(PrepareGitHubIssueDraftRequest)
    case performGitHubIssue(GitHubIssueDraft, UUID, Date)
    case dismissSkillOffer(String)
}

private let sampleVoiceConsent = VoiceConsent(
    confirmedAt: Date(timeIntervalSince1970: 1_780_000_000),
    expiresAt: Date(timeIntervalSince1970: 1_790_000_000))
