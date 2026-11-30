import ApplicationKit
import Foundation
@testable import IntegrationsKit
import PortavozCore
import StorageKit
import XCTest

final class LinearIssueSkillTests: XCTestCase {
    func testLinearTeamIDValidationRejectsMalformedInput() {
        XCTAssertNotNil(LinearTeamID("team-alpha"))
        XCTAssertNotNil(LinearTeamID("123e4567-e89b-12d3-a456-426614174000"))
        XCTAssertEqual(LinearTeamID("  TEAM_42  ")?.rawValue, "TEAM_42")
        XCTAssertNil(LinearTeamID(""))
        XCTAssertNil(LinearTeamID("a"))
        XCTAssertNil(LinearTeamID("bad team"))
        XCTAssertNil(LinearTeamID("team/with/slash"))
    }

    func testPrepareLinearIssueDraftIncludesExactCitationsAndValidatesState() async throws {
        let store = try MeetingStore.inMemory()
        let meeting = Meeting(title: "API Launch Sync", startedAt: Date())
        let speaker = Speaker(id: SpeakerID(), meetingID: meeting.id, label: "S1", displayName: "Ana")
        let segment = TranscriptSegment(
            meetingID: meeting.id,
            speakerID: speaker.id,
            channel: .system,
            text: "Ana will publish the migration guide by Friday.",
            startTime: 42,
            endTime: 48,
            isFinal: true)
        let actionItem = ActionItem(
            text: "Publish the migration guide",
            ownerSpeakerID: speaker.id,
            deadlineText: "Friday")
        let draftSummary = SummaryDraft(
            meetingID: meeting.id,
            recipeID: Recipe.general.id,
            language: "en",
            markdown: "Team aligned on the API launch.",
            actionItems: [actionItem],
            actionItemEvidence: [
                SummaryActionItemEvidence(
                    actionItemID: actionItem.id,
                    sourceTranscriptRevision: 0,
                    evidenceSegmentIDs: [segment.id])
            ])
        try await store.save(meeting)
        try await store.save([speaker])
        try await store.save([segment])
        _ = try await store.saveSummary(draftSummary)

        let prepared = try await PrepareLinearIssueDraft(
            library: QueryMeetingLibrary.local(store: store)
        ).execute(PrepareLinearIssueDraftRequest(
            meetingID: meeting.id,
            actionItemID: actionItem.id,
            teamID: "ENG"))

        XCTAssertEqual(prepared.teamID.rawValue, "ENG")
        XCTAssertEqual(prepared.title, "Publish the migration guide")
        XCTAssertTrue(prepared.description.contains("API Launch Sync"))
        XCTAssertTrue(prepared.description.contains("Ana"))
        XCTAssertEqual(prepared.citations.count, 1)
        XCTAssertEqual(prepared.citations.first?.segmentID, segment.id)
        XCTAssertTrue(prepared.isValid)

        let key = LinearIssueCreateSkill.idempotencyKey(for: prepared)
        XCTAssertTrue(key.hasPrefix("\(LinearIssueCreateSkill.id):"))
        XCTAssertTrue(key.hasSuffix(":eng"))
    }

    func testLinearExporterPublishExactDraftAndRejectNonLinearURLs() async throws {
        let gateway = LinearCapturingGateway(
            responseJSON: #"{"data":{"issueCreate":{"success":true,"issue":{"url":"https://linear.app/acme/issue/DEMO-99"}}}}"#)
        let exporter = LinearExporter(
            teamID: "TEAM-DEMO",
            token: "lin_api_secret",
            gateway: gateway)
        let meetingID = MeetingID()

        let url = try await exporter.publish(
            title: "Ship WAL pooling",
            description: "Reviewed body with [00:42] Ana excerpt.",
            meetingID: meetingID)

        XCTAssertEqual(url.absoluteString, "https://linear.app/acme/issue/DEMO-99")
        let captured = await gateway.lastRequest()
        XCTAssertEqual(captured?.metadata.operation, .createLinearIssue)
        XCTAssertEqual(captured?.metadata.consentSource, .explicitLinearIssuePublish)
        XCTAssertEqual(captured?.metadata.providerDisclosure.providerID, "api.linear.app")

        let hostileGateway = LinearCapturingGateway(
            responseJSON: #"{"data":{"issueCreate":{"success":true,"issue":{"url":"https://evil.example/phish"}}}}"#)
        let hostileExporter = LinearExporter(
            teamID: "ENG-TEAM",
            token: "lin_api_secret",
            gateway: hostileGateway)
        do {
            _ = try await hostileExporter.publish(
                title: "Ship WAL pooling",
                description: "Body",
                meetingID: meetingID)
            XCTFail("expected non-linear.app response URL to be rejected")
        } catch IssueExporterError.malformedResponse {
            // Expected.
        }

        let authFailGateway = LinearCapturingGateway(
            responseJSON: #"{"errors":[{"message":"Authentication required"}]}"#,
            statusCode: 401)
        do {
            _ = try await LinearExporter(teamID: "ENG", token: "bad", gateway: authFailGateway)
                .publish(title: "Title", description: "Body", meetingID: meetingID)
            XCTFail("expected requestFailed(status: 401) on 401")
        } catch IssueExporterError.requestFailed(let status, _) {
            XCTAssertEqual(status, 401)
        }

        let graphQLErrorGateway = LinearCapturingGateway(
            responseJSON: #"{"errors":[{"message":"Team not found"}]}"#,
            statusCode: 200)
        do {
            _ = try await LinearExporter(teamID: "BAD", token: "tok", gateway: graphQLErrorGateway)
                .publish(title: "Title", description: "Body", meetingID: meetingID)
            XCTFail("expected graphQLError on Linear errors payload")
        } catch IssueExporterError.graphQLError(let msg) {
            XCTAssertEqual(msg, "Team not found")
        }
    }
}

private actor LinearCapturingGateway: DataEgressGateway {
    struct Captured: Sendable {
        let request: URLRequest
        let metadata: DataEgressRequest
    }

    private let responseJSON: String
    private let statusCode: Int
    private var captured: Captured?

    init(responseJSON: String, statusCode: Int = 200) {
        self.responseJSON = responseJSON
        self.statusCode = statusCode
    }

    func perform(
        _ request: URLRequest,
        metadata: DataEgressRequest
    ) async throws -> DataEgressResponse {
        captured = Captured(request: request, metadata: metadata)
        return DataEgressResponse(data: Data(responseJSON.utf8), statusCode: statusCode)
    }

    func lastRequest() -> Captured? {
        captured
    }
}
