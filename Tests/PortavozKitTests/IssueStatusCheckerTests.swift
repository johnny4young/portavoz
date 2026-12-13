import Foundation
import PortavozCore
import XCTest

@testable import IntegrationsKit
@testable import StorageKit

final class IssueStatusCheckerTests: XCTestCase {
    func testGitHubStatusCheckerParsesAllStatesAndRecordsEgressReceipt() async throws {
        let store = try MeetingStore.inMemory()
        let meeting = Meeting(title: "Release sync", startedAt: Date())
        try await store.save(meeting)
        let link = ExportedIssueLink(
            meetingID: meeting.id,
            actionItemID: UUID(),
            provider: .github,
            externalRef: "acme/portavoz#42",
            issueURL: try XCTUnwrap(URL(string: "https://github.com/acme/portavoz/issues/42")),
            exportedAt: Date())

        let cases: [(String, ExportedIssueRemoteState)] = [
            (#"{"state":"open","state_reason":null}"#, .open),
            (#"{"state":"closed","state_reason":"completed"}"#, .closed),
            (#"{"state":"closed"}"#, .closed),
            (#"{"state":"closed","state_reason":"not_planned"}"#, .canceled),
            (#"{"state":"draft"}"#, .unknown),
        ]

        for (payload, expected) in cases {
            let gateway = CapturingIssueStatusGateway(
                store: store,
                response: DataEgressResponse(data: Data(payload.utf8), statusCode: 200))
            let checker = GitHubIssueStatusChecker(token: "ghp_secret", gateway: gateway)
            let state = try await checker.fetchState(for: link)
            XCTAssertEqual(state, expected, payload)

            let lastRequest = await gateway.lastRequest
            let captured = try XCTUnwrap(lastRequest)
            XCTAssertEqual(captured.request.httpMethod, "GET")
            XCTAssertNil(captured.request.httpBody)
            XCTAssertEqual(
                captured.request.url?.absoluteString,
                "https://api.github.com/repos/acme/portavoz/issues/42")
            XCTAssertEqual(
                captured.request.value(forHTTPHeaderField: "Authorization"),
                "Bearer ghp_secret")
            XCTAssertEqual(captured.metadata.operation, .checkGitHubIssueStatus)
            XCTAssertEqual(captured.metadata.dataClassification, .exportedIssueReference)
            XCTAssertEqual(captured.metadata.consentSource, .explicitIssueStatusCheck)
            XCTAssertEqual(captured.metadata.meetingID, meeting.id)
            XCTAssertNil(captured.metadata.providerDisclosure.modelID)
            try URLSessionDataEgressGateway.validate(captured.request, metadata: captured.metadata)
        }

        let receipts = try await store.dataEgressEvents(for: meeting.id)
        XCTAssertEqual(receipts.count, cases.count)
        XCTAssertTrue(receipts.allSatisfy {
            $0.operation == .checkGitHubIssueStatus
                && $0.dataClassification == .exportedIssueReference
                && $0.consentSource == .explicitIssueStatusCheck
                && $0.destinationHost == "api.github.com"
        })
    }

    func testGitHubStatusCheckerClassifiesErrorResponses() throws {
        XCTAssertThrowsError(try GitHubIssueStatusChecker.parseResponse(
            DataEgressResponse(data: Data(), statusCode: 401))) {
            XCTAssertEqual($0 as? IssueStatusCheckError, .authenticationFailed(status: 401))
        }
        XCTAssertThrowsError(try GitHubIssueStatusChecker.parseResponse(
            DataEgressResponse(data: Data(), statusCode: 403))) {
            XCTAssertEqual($0 as? IssueStatusCheckError, .authenticationFailed(status: 403))
        }
        XCTAssertThrowsError(try GitHubIssueStatusChecker.parseResponse(
            DataEgressResponse(
                data: Data(),
                statusCode: 403,
                headers: ["x-ratelimit-remaining": "0", "retry-after": "120"]))) {
            XCTAssertEqual($0 as? IssueStatusCheckError, .rateLimited(retryAfterSeconds: 120))
        }
        XCTAssertThrowsError(try GitHubIssueStatusChecker.parseResponse(
            DataEgressResponse(data: Data(), statusCode: 404))) {
            XCTAssertEqual($0 as? IssueStatusCheckError, .notFound)
        }
        XCTAssertThrowsError(try GitHubIssueStatusChecker.parseResponse(
            DataEgressResponse(
                data: Data(),
                statusCode: 429,
                headers: ["retry-after": "30"]))) {
            XCTAssertEqual($0 as? IssueStatusCheckError, .rateLimited(retryAfterSeconds: 30))
        }
        XCTAssertThrowsError(try GitHubIssueStatusChecker.parseResponse(
            DataEgressResponse(data: Data("not-json".utf8), statusCode: 200))) {
            XCTAssertEqual($0 as? IssueStatusCheckError, .malformedResponse)
        }
        XCTAssertThrowsError(try GitHubIssueStatusChecker.parseResponse(
            DataEgressResponse(data: Data(#"{"state":""}"#.utf8), statusCode: 200))) {
            XCTAssertEqual($0 as? IssueStatusCheckError, .malformedResponse)
        }
    }

    func testLinearStatusCheckerParsesAllStatesAndSendsOnlyIdentifier() async throws {
        let store = try MeetingStore.inMemory()
        let meeting = Meeting(title: "Product sync", startedAt: Date())
        try await store.save(meeting)
        let link = ExportedIssueLink(
            meetingID: meeting.id,
            actionItemID: UUID(),
            provider: .linear,
            externalRef: "POR-42",
            issueURL: try XCTUnwrap(URL(string: "https://linear.app/acme/issue/POR-42")),
            exportedAt: Date())

        let cases: [(String, ExportedIssueRemoteState)] = [
            ("backlog", .open),
            ("unstarted", .open),
            ("started", .open),
            ("completed", .completed),
            ("canceled", .canceled),
            ("custom_phase", .unknown),
        ]

        for (typeName, expected) in cases {
            let body = #"{"data":{"issue":{"identifier":"POR-42","state":{"name":"State","type":"\#(typeName)"}}}}"#
            let gateway = CapturingIssueStatusGateway(
                store: store,
                response: DataEgressResponse(data: Data(body.utf8), statusCode: 200))
            let checker = LinearIssueStatusChecker(token: "lin_api_key", gateway: gateway)
            let state = try await checker.fetchState(for: link)
            XCTAssertEqual(state, expected, typeName)

            let lastRequest = await gateway.lastRequest
            let captured = try XCTUnwrap(lastRequest)
            XCTAssertEqual(captured.request.httpMethod, "POST")
            XCTAssertEqual(captured.request.url?.absoluteString, "https://api.linear.app/graphql")
            XCTAssertEqual(
                captured.request.value(forHTTPHeaderField: "Authorization"),
                "lin_api_key")
            let rawBody = try XCTUnwrap(captured.request.httpBody)
            let json = try XCTUnwrap(
                JSONSerialization.jsonObject(with: rawBody) as? [String: Any])
            let variables = try XCTUnwrap(json["variables"] as? [String: String])
            XCTAssertEqual(variables, ["id": "POR-42"])
            XCTAssertFalse(String(decoding: rawBody, as: UTF8.self).contains("Product sync"))
            XCTAssertEqual(captured.metadata.operation, .checkLinearIssueStatus)
            XCTAssertEqual(captured.metadata.dataClassification, .exportedIssueReference)
            XCTAssertEqual(captured.metadata.consentSource, .explicitIssueStatusCheck)
            try URLSessionDataEgressGateway.validate(captured.request, metadata: captured.metadata)
        }

        let receipts = try await store.dataEgressEvents(for: meeting.id)
        XCTAssertEqual(receipts.count, cases.count)
        XCTAssertTrue(receipts.allSatisfy {
            $0.operation == .checkLinearIssueStatus
                && $0.destinationHost == "api.linear.app"
        })
    }

    func testLinearStatusCheckerClassifiesErrorsAndMalformedPayloads() throws {
        XCTAssertThrowsError(try LinearIssueStatusChecker.parseResponse(
            DataEgressResponse(data: Data(), statusCode: 401))) {
            XCTAssertEqual($0 as? IssueStatusCheckError, .authenticationFailed(status: 401))
        }
        XCTAssertThrowsError(try LinearIssueStatusChecker.parseResponse(
            DataEgressResponse(
                data: Data(),
                statusCode: 429,
                headers: ["retry-after": "45"]))) {
            XCTAssertEqual($0 as? IssueStatusCheckError, .rateLimited(retryAfterSeconds: 45))
        }
        XCTAssertThrowsError(try LinearIssueStatusChecker.parseResponse(
            DataEgressResponse(
                data: Data(#"{"data":{"issue":null}}"#.utf8),
                statusCode: 200))) {
            XCTAssertEqual($0 as? IssueStatusCheckError, .notFound)
        }
        XCTAssertThrowsError(try LinearIssueStatusChecker.parseResponse(
            DataEgressResponse(
                data: Data(#"{"errors":[{"message":"Entity not found"}]}"#.utf8),
                statusCode: 200))) {
            XCTAssertEqual($0 as? IssueStatusCheckError, .notFound)
        }
        XCTAssertThrowsError(try LinearIssueStatusChecker.parseResponse(
            DataEgressResponse(
                data: Data(#"{"errors":[{"message":"Bad key","extensions":{"code":"AUTHENTICATION_ERROR"}}]}"#.utf8),
                statusCode: 200))) {
            XCTAssertEqual($0 as? IssueStatusCheckError, .authenticationFailed(status: 401))
        }
        XCTAssertThrowsError(try LinearIssueStatusChecker.parseResponse(
            DataEgressResponse(
                data: Data(#"{"errors":[{"message":"Bad key","extensions":{"code":"AUTHENTICATION_ERROR"}}]}"#.utf8),
                statusCode: 400))) {
            XCTAssertEqual($0 as? IssueStatusCheckError, .authenticationFailed(status: 401))
        }
        XCTAssertThrowsError(try LinearIssueStatusChecker.parseResponse(
            DataEgressResponse(
                data: Data(),
                statusCode: 429,
                headers: ["retry-after": "-5"]))) {
            XCTAssertEqual($0 as? IssueStatusCheckError, .rateLimited(retryAfterSeconds: nil))
        }
        XCTAssertThrowsError(try GitHubIssueStatusChecker.parseResponse(
            DataEgressResponse(
                data: Data(),
                statusCode: 403,
                headers: ["retry-after": "60", "x-ratelimit-remaining": "4999"]))) {
            XCTAssertEqual($0 as? IssueStatusCheckError, .rateLimited(retryAfterSeconds: 60))
        }
        XCTAssertThrowsError(try LinearIssueStatusChecker.parseResponse(
            DataEgressResponse(data: Data(#"{"data":{"issue":{"state":{}}}}"#.utf8), statusCode: 200))) {
            XCTAssertEqual($0 as? IssueStatusCheckError, .malformedResponse)
        }
        XCTAssertThrowsError(try LinearIssueStatusChecker.parseResponse(
            DataEgressResponse(data: Data("{".utf8), statusCode: 200))) {
            XCTAssertEqual($0 as? IssueStatusCheckError, .malformedResponse)
        }
    }

    func testGatewayRejectsInvalidIssueStatusMetadataAndNonCanonicalURLs() throws {
        let meetingID = MeetingID()
        let badGitHubURL = try XCTUnwrap(URL(string: "https://api.github.com/repos/acme/app/issues"))
        var postReq = URLRequest(url: badGitHubURL)
        postReq.httpMethod = "POST"
        let badMeta = DataEgressRequest(
            operation: .checkGitHubIssueStatus,
            destination: DataEgressDestination(url: badGitHubURL),
            dataClassification: .exportedIssueReference,
            meetingID: meetingID,
            consentSource: .explicitIssueStatusCheck,
            providerDisclosure: DataEgressProviderDisclosure(providerID: "api.github.com"))
        XCTAssertThrowsError(try URLSessionDataEgressGateway.validate(postReq, metadata: badMeta))

        let validGitHubURL = try XCTUnwrap(URL(string: "https://api.github.com/repos/acme/app/issues/7"))
        var getWithBody = URLRequest(url: validGitHubURL)
        getWithBody.httpMethod = "GET"
        getWithBody.httpBody = Data("meeting transcript".utf8)
        let validMeta = DataEgressRequest(
            operation: .checkGitHubIssueStatus,
            destination: DataEgressDestination(url: validGitHubURL),
            dataClassification: .exportedIssueReference,
            meetingID: meetingID,
            consentSource: .explicitIssueStatusCheck,
            providerDisclosure: DataEgressProviderDisclosure(providerID: "api.github.com"))
        XCTAssertThrowsError(try URLSessionDataEgressGateway.validate(getWithBody, metadata: validMeta))
    }
}

private actor CapturingIssueStatusGateway: DataEgressGateway {
    struct Captured {
        let request: URLRequest
        let metadata: DataEgressRequest
    }

    private let store: MeetingStore
    private let response: DataEgressResponse
    private(set) var lastRequest: Captured?

    init(store: MeetingStore, response: DataEgressResponse) {
        self.store = store
        self.response = response
    }

    func perform(
        _ networkRequest: URLRequest,
        metadata: DataEgressRequest
    ) async throws -> DataEgressResponse {
        lastRequest = Captured(request: networkRequest, metadata: metadata)
        try await store.recordDataEgressEvent(DataEgressEvent(
            request: metadata,
            attemptedAt: Date()))
        return response
    }
}
