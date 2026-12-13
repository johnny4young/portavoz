import ApplicationKit
import Foundation
import GRDB
import PortavozCore
import XCTest

@testable import StorageKit

/// Q12/D316 — the proposal surface's durable rules, against the real store:
/// a dismissed offer never returns, a succeeded one-shot draft retires, and
/// every confirmed run leaves exactly one auditable receipt for its meeting.
final class MeetingSkillOfferTests: XCTestCase {
    func testOffersRequireASummaryAndAllMeetingSkillsAppear() async throws {
        let store = try MeetingStore.inMemory()
        let meetingID = MeetingID()
        try await saveMeeting(meetingID, in: store)

        let without = try await LoadMeetingSkillOffers(store: store).execute(
            LoadMeetingSkillOffersRequest(meetingID: meetingID, hasSummary: false))
        XCTAssertTrue(without.isEmpty, "no summary, nothing to recap or export")

        let offers = try await LoadMeetingSkillOffers(store: store).execute(
            LoadMeetingSkillOffersRequest(meetingID: meetingID, hasSummary: true))
        XCTAssertEqual(
            offers.map(\.kind),
            [.recapDraft, .emailRecapDraft, .secretGistPublish, .packageExport])
    }

    func testOneShotOfferAndReceiptReadsStayBatchedAsAdaptersGrow() async throws {
        let store = RecordingMeetingSkillOfferStore()
        let meetingID = MeetingID()

        let offers = try await LoadMeetingSkillOffers(store: store).execute(
            LoadMeetingSkillOffersRequest(
                meetingID: meetingID,
                hasSummary: true))
        XCTAssertEqual(
            offers.map(\.kind),
            [.recapDraft, .emailRecapDraft, .secretGistPublish, .packageExport])
        var exactReads = await store.exactReads
        var prefixReads = await store.prefixReads
        XCTAssertEqual(exactReads, [[
            RecapDraftSkill.idempotencyKey(for: meetingID),
            EmailRecapDraftSkill.idempotencyKey(for: meetingID),
            SecretGistPublishSkill.idempotencyKey(for: meetingID)
        ]])
        XCTAssertTrue(prefixReads.isEmpty)

        _ = try await LoadMeetingSkillReceipts(store: store).execute(meetingID)
        exactReads = await store.exactReads
        prefixReads = await store.prefixReads
        XCTAssertEqual(exactReads.count, 2)
        XCTAssertEqual(exactReads.last, [
            RecapDraftSkill.idempotencyKey(for: meetingID),
            EmailRecapDraftSkill.idempotencyKey(for: meetingID),
            SecretGistPublishSkill.idempotencyKey(for: meetingID)
        ])
        XCTAssertEqual(prefixReads, [
            "\(MeetingPackageExportSkill.id):\(meetingID.rawValue.uuidString):",
            "\(GitHubIssueCreateSkill.id):\(meetingID.rawValue.uuidString):",
            "\(LinearIssueCreateSkill.id):\(meetingID.rawValue.uuidString):",
        ])
    }

    func testDismissalIsDurableIdempotentAndPerOffer() async throws {
        let store = try MeetingStore.inMemory()
        let meetingID = MeetingID()
        try await saveMeeting(meetingID, in: store)
        let recap = MeetingSkillOffer(kind: .recapDraft, meetingID: meetingID)

        try await store.dismissSkillOffer(
            offerKey: recap.offerKey,
            skillID: recap.skillID,
            at: Date(timeIntervalSince1970: 1))
        // Replay keeps the first dismissal instead of failing or rewriting.
        try await store.dismissSkillOffer(
            offerKey: recap.offerKey,
            skillID: recap.skillID,
            at: Date(timeIntervalSince1970: 2))

        let offers = try await LoadMeetingSkillOffers(store: store).execute(
            LoadMeetingSkillOffersRequest(meetingID: meetingID, hasSummary: true))
        XCTAssertEqual(
            offers.map(\.kind),
            [.emailRecapDraft, .secretGistPublish, .packageExport],
            "only the dismissed offer disappears")
    }

    func testDurableControlsRemoveOffersWithoutChangingDismissals() async throws {
        let store = try MeetingStore.inMemory()
        let meetingID = MeetingID()
        try await saveMeeting(meetingID, in: store)

        try await store.setSkill(
            RecapDraftSkill.id,
            isEnabled: false,
            at: Date())
        let oneEnabled = try await LoadMeetingSkillOffers(store: store).execute(
            LoadMeetingSkillOffersRequest(meetingID: meetingID, hasSummary: true))
        XCTAssertEqual(
            oneEnabled.map(\.kind),
            [.emailRecapDraft, .secretGistPublish, .packageExport])

        try await store.setAllSkillsPaused(true, at: Date())
        let paused = try await LoadMeetingSkillOffers(store: store).execute(
            LoadMeetingSkillOffersRequest(meetingID: meetingID, hasSummary: true))
        XCTAssertTrue(paused.isEmpty)

        try await store.setAllSkillsPaused(false, at: Date())
        let resumed = try await LoadMeetingSkillOffers(store: store).execute(
            LoadMeetingSkillOffersRequest(meetingID: meetingID, hasSummary: true))
        XCTAssertEqual(
            resumed.map(\.kind),
            [.emailRecapDraft, .secretGistPublish, .packageExport],
            "resuming must preserve the individual choice")
    }

    /// The full confirmed loop against the real claims store: execute leaves a
    /// succeeded receipt, the recap offer retires, and export keeps offering
    /// because each destination is a distinct intended effect.
    func testASucceededRecapRetiresItsOfferAndLeavesOneReceipt() async throws {
        let store = try MeetingStore.inMemory()
        let meetingID = MeetingID()
        try await saveMeeting(meetingID, in: store)
        let (proposal, key) = MeetingSkillProposalFactory.recapProposal(
            meetingID: meetingID,
            at: Date())

        let outcome = try await ExecuteSkill(
            claims: store,
            policy: store,
            effects: [RecapDraftSkill.id: NoopSkillEffect()]
        ).execute(ExecuteSkillRequest(
            proposal: proposal,
            isConfirmedByUser: true,
            egressIsPermitted: false,
            offerKey: key,
            idempotencyKey: key))
        guard case .performed = outcome else {
            return XCTFail("the confirmed recap must perform, saw \(outcome)")
        }

        let offers = try await LoadMeetingSkillOffers(store: store).execute(
            LoadMeetingSkillOffersRequest(meetingID: meetingID, hasSummary: true))
        XCTAssertEqual(
            offers.map(\.kind),
            [.emailRecapDraft, .secretGistPublish, .packageExport],
            "the draft exists; re-drafting is the manual sheet's job")

        let receipts = try await LoadMeetingSkillReceipts(store: store)
            .execute(meetingID)
        XCTAssertEqual(receipts.map(\.skillID), [RecapDraftSkill.id])
        XCTAssertEqual(receipts.map(\.state), [.succeeded])
    }

    /// The email-app boundary needs two independent facts: the user confirmed
    /// the exact proposal and that confirmation permits this exact egress.
    /// Refusal happens before the durable claim or the effect.
    func testEmailRecapRequiresEgressPermissionThenRetiresAfterHandoff() async throws {
        let store = try MeetingStore.inMemory()
        let meetingID = MeetingID()
        try await saveMeeting(meetingID, in: store)
        let (proposal, key) = MeetingSkillProposalFactory.emailRecapDraftProposal(
            meetingID: meetingID,
            at: Date())
        let effect = RecordingSkillEffect()
        let execute = ExecuteSkill(
            claims: store,
            policy: store,
            effects: [EmailRecapDraftSkill.id: effect])

        let refused = try await execute.execute(ExecuteSkillRequest(
            proposal: proposal,
            isConfirmedByUser: true,
            egressIsPermitted: false,
            offerKey: key,
            idempotencyKey: key))
        XCTAssertEqual(refused, .refused(.egressNotPermitted))
        let refusedEffectProposalIDs = await effect.proposalIDs
        XCTAssertTrue(refusedEffectProposalIDs.isEmpty)
        let refusedExecutions = try await store.skillExecutions(
            idempotencyKeyPrefix: key)
        XCTAssertTrue(
            refusedExecutions.isEmpty,
            "a refused handoff must leave no durable may-have-acted receipt")

        let performed = try await execute.execute(ExecuteSkillRequest(
            proposal: proposal,
            isConfirmedByUser: true,
            egressIsPermitted: true,
            offerKey: key,
            idempotencyKey: key))
        XCTAssertEqual(performed, .performed)
        let performedProposalIDs = await effect.proposalIDs
        XCTAssertEqual(performedProposalIDs, [proposal.id])

        let offers = try await LoadMeetingSkillOffers(store: store).execute(
            LoadMeetingSkillOffersRequest(
                meetingID: meetingID,
                hasSummary: true))
        XCTAssertEqual(
            offers.map(\.kind),
            [.recapDraft, .secretGistPublish, .packageExport])
        let receipts = try await LoadMeetingSkillReceipts(store: store)
            .execute(meetingID)
        XCTAssertEqual(receipts.map(\.skillID), [EmailRecapDraftSkill.id])
        XCTAssertEqual(receipts.map(\.state), [.succeeded])
    }

    func testExportReceiptsBelongToTheirMeetingOnly() async throws {
        let store = try MeetingStore.inMemory()
        let meetingID = MeetingID()
        let otherMeetingID = MeetingID()
        try await saveMeeting(meetingID, in: store)
        for (id, destination) in [
            (meetingID, "/tmp/a.portavoz"),
            (meetingID, "/tmp/b.portavoz"),
            (otherMeetingID, "/tmp/c.portavoz"),
        ] {
            let (proposal, key) = MeetingSkillProposalFactory
                .packageExportProposal(
                    meetingID: id,
                    destination: destination,
                    at: Date())
            _ = try await ExecuteSkill(
                claims: store,
                policy: store,
                effects: [MeetingPackageExportSkill.id: NoopSkillEffect()]
            ).execute(ExecuteSkillRequest(
                proposal: proposal,
                isConfirmedByUser: true,
                egressIsPermitted: false,
                offerKey: MeetingSkillOffer(
                    kind: .packageExport,
                    meetingID: meetingID).offerKey,
                idempotencyKey: key))
        }

        let receipts = try await LoadMeetingSkillReceipts(store: store)
            .execute(meetingID)
        XCTAssertEqual(receipts.count, 2, "the other meeting's run stays out")
        XCTAssertTrue(receipts.allSatisfy {
            $0.skillID == MeetingPackageExportSkill.id && $0.state == .succeeded
        })

        // Export keeps offering after success: a new destination is a new
        // intended effect.
        let offers = try await LoadMeetingSkillOffers(store: store).execute(
            LoadMeetingSkillOffersRequest(meetingID: meetingID, hasSummary: true))
        XCTAssertTrue(offers.contains { $0.kind == .packageExport })
    }

    /// A failed run keeps offering (retry is legitimate) and its receipt says
    /// so instead of disappearing.
    func testAFailedRecapKeepsOfferingAndReceiptsTheFailure() async throws {
        let store = try MeetingStore.inMemory()
        let meetingID = MeetingID()
        try await saveMeeting(meetingID, in: store)
        let (proposal, key) = MeetingSkillProposalFactory.recapProposal(
            meetingID: meetingID,
            at: Date())

        let outcome = try await ExecuteSkill(
            claims: store,
            policy: store,
            effects: [RecapDraftSkill.id: FailingSkillEffect()]
        ).execute(ExecuteSkillRequest(
            proposal: proposal,
            isConfirmedByUser: true,
            egressIsPermitted: false,
            offerKey: key,
            idempotencyKey: key))
        guard case .failed = outcome else {
            return XCTFail("the failing effect must settle as failed")
        }

        let offers = try await LoadMeetingSkillOffers(store: store).execute(
            LoadMeetingSkillOffersRequest(meetingID: meetingID, hasSummary: true))
        XCTAssertTrue(offers.contains { $0.kind == .recapDraft })
        let receipts = try await LoadMeetingSkillReceipts(store: store)
            .execute(meetingID)
        XCTAssertEqual(receipts.map(\.state), [.failed])
    }

    /// A remote create request has no provider idempotency key. Once its
    /// effect reports an external/ambiguous failure, the durable proposal owns
    /// the attempt and the offer must not invite a second GitHub mutation.
    func testFailedSecretGistDoesNotInviteDuplicateRemotePublication() async throws {
        let store = try MeetingStore.inMemory()
        let meetingID = MeetingID()
        try await saveMeeting(meetingID, in: store)
        let (proposal, key) = MeetingSkillProposalFactory
            .secretGistPublishProposal(
                meetingID: meetingID,
                at: Date())

        let outcome = try await ExecuteSkill(
            claims: store,
            policy: store,
            effects: [
                SecretGistPublishSkill.id: UnknownRemoteOutcomeSkillEffect()
            ]
        ).execute(ExecuteSkillRequest(
            proposal: proposal,
            isConfirmedByUser: true,
            egressIsPermitted: true,
            offerKey: key,
            idempotencyKey: key))
        XCTAssertEqual(outcome, .failed(.external))

        let offers = try await LoadMeetingSkillOffers(store: store).execute(
            LoadMeetingSkillOffersRequest(
                meetingID: meetingID,
                hasSummary: true))
        XCTAssertFalse(offers.contains { $0.kind == .secretGistPublish })
        let receipts = try await LoadMeetingSkillReceipts(store: store)
            .execute(meetingID)
        XCTAssertEqual(receipts.map(\.skillID), [SecretGistPublishSkill.id])
        XCTAssertEqual(receipts.map(\.state), [.failed])
    }

    /// An executing record means the process may have crossed the handoff
    /// before it stopped. Re-offering any one-shot draft/publication would
    /// invite a duplicate local handoff or remote mutation with no evidence.
    func testInterruptedOneShotDraftsDoNotInviteDuplicateHandoffs() async throws {
        let store = try MeetingStore.inMemory()
        let meetingID = MeetingID()
        try await saveMeeting(meetingID, in: store)
        let proposals = [
            MeetingSkillProposalFactory.recapProposal(
                meetingID: meetingID,
                at: Date(timeIntervalSince1970: 100)),
            MeetingSkillProposalFactory.emailRecapDraftProposal(
                meetingID: meetingID,
                at: Date(timeIntervalSince1970: 101)),
            MeetingSkillProposalFactory.secretGistPublishProposal(
                meetingID: meetingID,
                at: Date(timeIntervalSince1970: 102))
        ]
        for item in proposals {
            _ = try await store.confirmSkillExecution(SkillExecutionConfirmation(
                proposalID: item.proposal.id,
                skillID: item.proposal.definition.id,
                skillVersion: item.proposal.definition.version,
                subject: item.proposal.subject,
                offerKey: item.idempotencyKey,
                idempotencyKey: item.idempotencyKey,
                occurredAt: item.proposal.proposedAt))
            _ = try await store.beginSkillExecution(
                proposalID: item.proposal.id,
                at: item.proposal.proposedAt)
        }

        let offers = try await LoadMeetingSkillOffers(store: store).execute(
            LoadMeetingSkillOffersRequest(
                meetingID: meetingID,
                hasSummary: true))
        XCTAssertEqual(offers.map(\.kind), [.packageExport])

        let receipts = try await LoadMeetingSkillReceipts(store: store)
            .execute(meetingID)
        XCTAssertEqual(Set(receipts.map(\.skillID)), [
            EmailRecapDraftSkill.id,
            RecapDraftSkill.id,
            SecretGistPublishSkill.id
        ])
        XCTAssertTrue(receipts.allSatisfy { $0.state == .executing })
    }

    /// Storage spells a pre-handoff cancellation `cancelled`; the domain
    /// projects that as the terminal no-effect state `dismissed`. Receipts
    /// must keep it visible instead of dropping an unknown raw value.
    func testCancelledConfirmationRemainsVisibleAsADismissedReceipt() async throws {
        let store = try MeetingStore.inMemory()
        let meetingID = MeetingID()
        try await saveMeeting(meetingID, in: store)
        let (proposal, key) = MeetingSkillProposalFactory.recapProposal(
            meetingID: meetingID,
            at: Date(timeIntervalSince1970: 100))

        _ = try await store.confirmSkillExecution(SkillExecutionConfirmation(
            proposalID: proposal.id,
            skillID: proposal.definition.id,
            skillVersion: proposal.definition.version,
            subject: proposal.subject,
            offerKey: key,
            idempotencyKey: key,
            occurredAt: Date(timeIntervalSince1970: 100)))
        _ = try await store.cancelSkillExecution(
            proposalID: proposal.id,
            at: Date(timeIntervalSince1970: 101))

        let receipts = try await LoadMeetingSkillReceipts(store: store)
            .execute(meetingID)
        XCTAssertEqual(receipts.map(\.state), [.dismissed])
    }

    func testProposalFactoryPinsArgumentsAndIdempotency() {
        let meetingID = MeetingID()
        let recapProposalID = UUID()
        let emailProposalID = UUID()
        let gistProposalID = UUID()
        let exportProposalID = UUID()
        let now = Date(timeIntervalSince1970: 500)

        let recap = MeetingSkillProposalFactory.recapProposal(
            proposalID: recapProposalID,
            meetingID: meetingID, at: now)
        XCTAssertEqual(recap.proposal.id, recapProposalID)
        XCTAssertEqual(recap.proposal.proposedAt, now)
        XCTAssertEqual(recap.proposal.definition.id, RecapDraftSkill.id)
        XCTAssertEqual(recap.proposal.arguments, [.meeting(meetingID)])
        XCTAssertEqual(
            recap.idempotencyKey,
            RecapDraftSkill.idempotencyKey(for: meetingID))

        let email = MeetingSkillProposalFactory.emailRecapDraftProposal(
            proposalID: emailProposalID,
            meetingID: meetingID,
            at: now)
        XCTAssertEqual(email.proposal.id, emailProposalID)
        XCTAssertEqual(email.proposal.proposedAt, now)
        XCTAssertEqual(
            email.proposal.definition,
            EmailRecapDraftSkill.definition)
        XCTAssertEqual(
            email.proposal.requestedCapabilities,
            [.readMeetingMaterial, .sendRemote])
        XCTAssertEqual(email.proposal.arguments, [.meeting(meetingID)])
        XCTAssertEqual(
            email.idempotencyKey,
            EmailRecapDraftSkill.idempotencyKey(for: meetingID))

        let gist = MeetingSkillProposalFactory.secretGistPublishProposal(
            proposalID: gistProposalID,
            meetingID: meetingID,
            at: now)
        XCTAssertEqual(gist.proposal.id, gistProposalID)
        XCTAssertEqual(gist.proposal.proposedAt, now)
        XCTAssertEqual(
            gist.proposal.definition,
            SecretGistPublishSkill.definition)
        XCTAssertEqual(
            gist.proposal.requestedCapabilities,
            [.readMeetingMaterial, .sendRemote])
        XCTAssertEqual(gist.proposal.arguments, [.meeting(meetingID)])
        XCTAssertEqual(
            gist.idempotencyKey,
            SecretGistPublishSkill.idempotencyKey(for: meetingID))

        let export = MeetingSkillProposalFactory.packageExportProposal(
            proposalID: exportProposalID,
            meetingID: meetingID, destination: " /tmp/x.portavoz ", at: now)
        XCTAssertEqual(export.proposal.id, exportProposalID)
        XCTAssertEqual(export.proposal.proposedAt, now)
        XCTAssertEqual(
            export.proposal.arguments,
            [.meeting(meetingID), .text(" /tmp/x.portavoz ")])
        XCTAssertEqual(
            export.idempotencyKey,
            MeetingPackageExportSkill.idempotencyKey(
                for: meetingID,
                destination: "/tmp/x.portavoz"),
            "the key normalizes exactly as the skill's own projection does")
    }

    /// The prefix read must treat LIKE metacharacters as literals: a key
    /// containing `%` or `_` (a destination path can) must not widen the scan.
    func testReceiptPrefixReadEscapesLikeMetacharacters() async throws {
        let store = try MeetingStore.inMemory()
        let meetingID = MeetingID()
        try await saveMeeting(meetingID, in: store)
        let (proposal, key) = MeetingSkillProposalFactory
            .packageExportProposal(
                meetingID: meetingID,
                destination: "/tmp/100%_done.portavoz",
                at: Date())
        _ = try await ExecuteSkill(
            claims: store,
            policy: store,
            effects: [MeetingPackageExportSkill.id: NoopSkillEffect()]
        ).execute(ExecuteSkillRequest(
            proposal: proposal,
            isConfirmedByUser: true,
            egressIsPermitted: false,
            offerKey: MeetingSkillOffer(
                kind: .packageExport,
                meetingID: meetingID).offerKey,
            idempotencyKey: key))

        let exact = try await store.skillExecutions(idempotencyKeyPrefix: key)
        XCTAssertEqual(exact.count, 1)
        let wildcard = try await store.skillExecutions(
            idempotencyKeyPrefix: "meeting-package-export:%")
        XCTAssertTrue(
            wildcard.isEmpty,
            "a literal % prefix must not act as a wildcard")
        let otherCase = try await store.skillExecutions(idempotencyKeyPrefix: key.uppercased())
        XCTAssertTrue(otherCase.isEmpty, "keys match exactly, as the exact-key lookup does")
    }

    /// Meeting Detail runs this read three times per load over a table that is
    /// never pruned, so it must seek the unique key index instead of scanning.
    func testReceiptPrefixReadSeeksTheIdempotencyKeyIndex() async throws {
        let store = try MeetingStore.inMemory()
        let plan = try await store.database.read { database in
            let statement = try MeetingStore
                .skillExecutionsRequest(idempotencyKeyPrefix: "meeting-package-export:x:")
                .makePreparedRequest(database).statement
            return try Row.fetchAll(
                database, sql: "EXPLAIN QUERY PLAN \(statement.sql)",
                arguments: statement.arguments
            ).map { $0["detail"] as String }.joined(separator: "\n")
        }
        XCTAssertTrue(plan.contains("SEARCH skillExecutionState USING INDEX"), plan)
        XCTAssertTrue(plan.contains("idempotencyKey>? AND idempotencyKey<?"), plan)
        XCTAssertFalse(plan.contains("SCAN skillExecutionState"), plan)
        XCTAssertEqual(MeetingStore.prefixUpperBound("recap-draft:"), "recap-draft;")
        XCTAssertEqual(MeetingStore.prefixUpperBound("a\u{10FFFF}"), "b")
        XCTAssertEqual(MeetingStore.prefixUpperBound("\u{D7FF}"), "\u{E000}")
        XCTAssertNil(MeetingStore.prefixUpperBound("\u{10FFFF}"))
    }

    private func saveMeeting(
        _ id: MeetingID,
        in store: MeetingStore
    ) async throws {
        try await store.save(Meeting(
            id: id,
            title: "Private fixture",
            startedAt: Date(timeIntervalSince1970: 1)))
    }
}

private struct NoopSkillEffect: SkillEffectPerforming {
    func perform(_ proposal: SkillProposal) async throws {}
}

private actor RecordingSkillEffect: SkillEffectPerforming {
    private(set) var proposalIDs: [UUID] = []

    func perform(_ proposal: SkillProposal) {
        proposalIDs.append(proposal.id)
    }
}

private struct FailingSkillEffect: SkillEffectPerforming {
    struct Failure: Error, CategorizedFailure {
        var category: FailureCategory { .degradable }
    }

    func perform(_ proposal: SkillProposal) async throws {
        throw Failure()
    }
}

private struct UnknownRemoteOutcomeSkillEffect: SkillEffectPerforming {
    func perform(_ proposal: SkillProposal) async throws {
        throw SecretGistPublishError.outcomeUnknown
    }
}

private actor RecordingMeetingSkillOfferStore: MeetingSkillOfferStore {
    private(set) var exactReads: [[String]] = []
    private(set) var prefixReads: [String] = []
    private(set) var reconciliations: [[SkillOfferRegistration]] = []

    func skillExecutionPolicy() -> SkillExecutionPolicy {
        SkillExecutionPolicy()
    }

    func dismissedSkillOffers(offerKeys: [String]) -> Set<String> { [] }

    func skillExecutions(
        idempotencyKeys: [String]
    ) -> [SkillExecutionRecord] {
        exactReads.append(idempotencyKeys)
        return []
    }

    func skillExecutions(
        idempotencyKeyPrefix prefix: String
    ) -> [SkillExecutionRecord] {
        prefixReads.append(prefix)
        return []
    }

    func dismissSkillOffer(
        offerKey: String,
        skillID: String,
        at timestamp: Date
    ) {}

    func reconcileSkillOffers(
        candidateOfferKeys _: [String],
        active offers: [SkillOfferRegistration]
    ) {
        reconciliations.append(offers)
    }
}
