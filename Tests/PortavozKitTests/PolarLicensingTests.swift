import Foundation
import PlatformKit
import PortavozCore
import XCTest

private final class StubLicenseHTTPTransport: LicenseHTTPTransport, @unchecked Sendable {
    struct RecordedRequest: Sendable {
        let url: URL?
        let method: String?
        let body: [String: String]
    }

    private let lock = NSLock()
    private var responses: [Result<(Data, HTTPURLResponse), Error>]
    private(set) var recordedRequests: [RecordedRequest] = []

    init(responses: [Result<(Data, HTTPURLResponse), Error>]) {
        self.responses = responses
    }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let parsedBody = request.httpBody.flatMap {
            try? JSONSerialization.jsonObject(with: $0) as? [String: String]
        } ?? [:]
        return try lock.withLock {
            recordedRequests.append(RecordedRequest(
                url: request.url,
                method: request.httpMethod,
                body: parsedBody))
            guard !responses.isEmpty else {
                throw URLError(.cannotConnectToHost)
            }
            return try responses.removeFirst().get()
        }
    }
}

final class PolarLicensingTests: XCTestCase {
    private static let orgID = "11111111-2222-4333-8444-555555555555"
    private static let benefitID = "aaaaaaaa-bbbb-4ccc-8ddd-eeeeeeeeeeee"
    private static let foreignBenefitID = "99999999-8888-4777-8666-555555555555"
    private static let checkoutURL = URL(string: "https://buy.polar.sh/polar_cl_portavoz")!

    private func makeConfig() -> PolarLicenseConfiguration {
        PolarLicenseConfiguration(
            organizationID: Self.orgID,
            benefitID: Self.benefitID,
            checkoutURL: Self.checkoutURL)!
    }

    private func httpResponse(
        statusCode: Int,
        path: String = "/v1/customer-portal/license-keys/validate"
    ) -> HTTPURLResponse {
        HTTPURLResponse(
            url: URL(string: "https://api.polar.sh\(path)")!,
            statusCode: statusCode,
            httpVersion: "HTTP/1.1",
            headerFields: ["Content-Type": "application/json"])!
    }

    private func makeRecord(
        activatedAt: Date = Date(timeIntervalSince1970: 1_700_000_000),
        lastValidatedAt: Date = Date(timeIntervalSince1970: 1_700_000_000),
        expiresAt: Date? = nil
    ) -> LicenseActivationRecord {
        LicenseActivationRecord(
            provider: .polar,
            licenseKey: "PORTAVOZ-ABCD-1234-EFGH",
            activationID: "act_123",
            instanceLabel: "Portavoz Mac · A1B2",
            benefitID: Self.benefitID,
            organizationID: Self.orgID,
            activatedAt: activatedAt,
            lastValidatedAt: lastValidatedAt,
            expiresAt: expiresAt)
    }

    // MARK: - Configuration & UUID Pins

    func testConfigurationFailsClosedWhenUnsetUnexpandedOrInvalid() {
        XCTAssertNil(PolarLicenseConfiguration.fromInfoDictionary(nil))
        XCTAssertNil(PolarLicenseConfiguration.fromInfoDictionary([:]))
        XCTAssertNil(PolarLicenseConfiguration.fromInfoDictionary([
            PolarLicenseConfiguration.organizationIDKey: "$(PORTAVOZ_POLAR_ORGANIZATION_ID)",
            PolarLicenseConfiguration.benefitIDKey: "$(PORTAVOZ_POLAR_BENEFIT_ID)",
        ]))
        XCTAssertNil(PolarLicenseConfiguration.fromInfoDictionary([
            PolarLicenseConfiguration.organizationIDKey: Self.orgID,
            PolarLicenseConfiguration.benefitIDKey: "not-a-uuid",
        ]))
        XCTAssertNil(PolarLicenseConfiguration(
            organizationID: Self.orgID,
            benefitID: Self.benefitID,
            apiBaseURL: URL(string: "http://api.polar.sh")!))
    }

    func testConfigurationAcceptsCaseInsensitiveRFC4122UUIDsAndCheckoutFallback() {
        let config = PolarLicenseConfiguration.fromInfoDictionary([
            PolarLicenseConfiguration.organizationIDKey: Self.orgID.uppercased(),
            PolarLicenseConfiguration.benefitIDKey: Self.benefitID.uppercased(),
            PolarLicenseConfiguration.checkoutURLKey: "$(PORTAVOZ_POLAR_CHECKOUT_URL)",
        ])
        XCTAssertEqual(config?.organizationID, Self.orgID)
        XCTAssertEqual(config?.benefitID, Self.benefitID)
        XCTAssertNil(config?.checkoutURL)
        XCTAssertEqual(
            PolarLicenseConfiguration.resolvedCheckoutURL(from: [
                PolarLicenseConfiguration.checkoutURLKey: "$(PORTAVOZ_POLAR_CHECKOUT_URL)"
            ]),
            PolarLicenseConfiguration.fallbackCheckoutURL)
        XCTAssertEqual(
            PolarLicenseConfiguration.resolvedCheckoutURL(from: [
                PolarLicenseConfiguration.checkoutURLKey: "http://insecure.example/pay"
            ]),
            PolarLicenseConfiguration.fallbackCheckoutURL)
        XCTAssertEqual(
            PolarLicenseConfiguration.resolvedCheckoutURL(from: [
                PolarLicenseConfiguration.checkoutURLKey: Self.checkoutURL.absoluteString
            ]),
            Self.checkoutURL)
    }

    func testAnonymousInstanceLabelFormatAndPrivacy() {
        let label = AnonymousInstanceLabel.generate()
        XCTAssertTrue(AnonymousInstanceLabel.isValid(label), label)
        XCTAssertTrue(label.hasPrefix("Portavoz Mac · "))
        XCTAssertFalse(label.contains(ProcessInfo.processInfo.hostName))
        XCTAssertFalse(AnonymousInstanceLabel.isValid("My MacBook Pro"))
        XCTAssertFalse(AnonymousInstanceLabel.isValid("Portavoz Mac · abcd"))
    }

    // MARK: - Activate

    func testActivateFailsClosedWhenUnconfigured() async {
        let transport = StubLicenseHTTPTransport(responses: [])
        let validator = PolarValidator(configuration: nil, transport: transport)
        do {
            _ = try await validator.activate(key: "PORTAVOZ-KEY", instanceLabel: "Portavoz Mac · 0001")
            XCTFail("Expected unconfigured error")
        } catch let error as LicenseAuthorityError {
            XCTAssertEqual(error, .unconfigured)
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
        XCTAssertTrue(transport.recordedRequests.isEmpty)
    }

    func testActivateAcceptsCaseInsensitiveUUIDMatch() async throws {
        let fixedNow = Date(timeIntervalSince1970: 1_750_000_000)
        let payload = """
        {
          "id": "act-99",
          "license_key": {
            "organization_id": "\(Self.orgID.uppercased())",
            "benefit_id": "\(Self.benefitID.uppercased())",
            "status": "granted",
            "expires_at": null
          }
        }
        """
        let transport = StubLicenseHTTPTransport(responses: [
            .success((Data(payload.utf8), httpResponse(statusCode: 201, path: "/v1/customer-portal/license-keys/activate")))
        ])
        let validator = PolarValidator(
            configuration: makeConfig(),
            transport: transport,
            now: { fixedNow })

        let record = try await validator.activate(
            key: "  PORTAVOZ-KEY-01  ",
            instanceLabel: "Portavoz Mac · 4F2A")

        XCTAssertEqual(record.provider, .polar)
        XCTAssertEqual(record.licenseKey, "PORTAVOZ-KEY-01")
        XCTAssertEqual(record.activationID, "act-99")
        XCTAssertEqual(record.instanceLabel, "Portavoz Mac · 4F2A")
        XCTAssertEqual(record.benefitID, Self.benefitID)
        XCTAssertEqual(record.organizationID, Self.orgID)
        XCTAssertEqual(record.activatedAt, fixedNow)
        XCTAssertEqual(record.lastValidatedAt, fixedNow)
        XCTAssertEqual(transport.recordedRequests.count, 1)
        XCTAssertEqual(
            transport.recordedRequests[0].url?.path,
            "/v1/customer-portal/license-keys/activate")
    }

    func testActivatePerformsBestEffortDeactivateWhenBenefitMismatches() async {
        let payload = """
        {
          "id": "act-foreign",
          "license_key": {
            "organization_id": "\(Self.orgID)",
            "benefit_id": "\(Self.foreignBenefitID)",
            "status": "granted"
          }
        }
        """
        let transport = StubLicenseHTTPTransport(responses: [
            .success((Data(payload.utf8), httpResponse(statusCode: 200, path: "/v1/customer-portal/license-keys/activate"))),
            .success((Data(), httpResponse(statusCode: 204, path: "/v1/customer-portal/license-keys/deactivate"))),
        ])
        let validator = PolarValidator(configuration: makeConfig(), transport: transport)

        do {
            _ = try await validator.activate(key: "FOREIGN-KEY", instanceLabel: "Portavoz Mac · 99AA")
            XCTFail("Expected benefitMismatch")
        } catch let error as LicenseAuthorityError {
            XCTAssertEqual(error, .benefitMismatch)
        } catch {
            XCTFail("Unexpected error: \(error)")
        }

        XCTAssertEqual(transport.recordedRequests.count, 2)
        XCTAssertEqual(
            transport.recordedRequests[1].url?.path,
            "/v1/customer-portal/license-keys/deactivate")
        XCTAssertEqual(transport.recordedRequests[1].body["activation_id"], "act-foreign")
    }

    func testActivatingAnExpiredKeyIsReportedAsExpired() async {
        let activationPath = "/v1/customer-portal/license-keys/activate"
        let refused = #"{"error":"NotPermitted","detail":"License key has expired."}"#
        let pastExpiry = """
        {
          "id": "act-77",
          "license_key": {
            "organization_id": "\(Self.orgID)",
            "benefit_id": "\(Self.benefitID)",
            "status": "granted",
            "expires_at": "2025-06-15T14:12:20Z"
          }
        }
        """
        let transport = StubLicenseHTTPTransport(responses: [
            .success((Data(refused.utf8), httpResponse(statusCode: 403, path: activationPath))),
            .success((Data(pastExpiry.utf8), httpResponse(statusCode: 200, path: activationPath))),
        ])
        let validator = PolarValidator(
            configuration: makeConfig(), transport: transport, now: { Date(timeIntervalSince1970: 1_750_000_000) })

        do {
            _ = try await validator.activate(key: "OLD-KEY", instanceLabel: "Portavoz Mac · 1111")
            XCTFail("Expected keyExpired")
        } catch {
            XCTAssertEqual(error as? LicenseAuthorityError, .keyExpired)
        }
        // A seat Polar granted is kept with its expiry; the build date decides whether it covers this version.
        let record = try? await validator.activate(key: "OLD-KEY", instanceLabel: "Portavoz Mac · 1111")
        XCTAssertEqual(record?.activationID, "act-77")
        XCTAssertEqual(record?.expiresAt, Date(timeIntervalSince1970: 1_749_996_740))
        XCTAssertEqual(transport.recordedRequests.count, 2, "the granted seat must not be released")
    }

    func testAnActivationThatMayHaveReachedPolarSaysASeatMayBeHeld() async {
        let activationPath = "/v1/customer-portal/license-keys/activate"
        let transport = StubLicenseHTTPTransport(responses: [
            .failure(URLError(.timedOut)),
            .failure(URLError(.networkConnectionLost)),
            .success((Data("<html>".utf8), httpResponse(statusCode: 200, path: activationPath))),
            .failure(URLError(.notConnectedToInternet)),
        ])
        let validator = PolarValidator(configuration: makeConfig(), transport: transport)
        let expected: [LicenseAuthorityError] = [
            .activationOutcomeUnknown, .activationOutcomeUnknown, .activationOutcomeUnknown, .networkUnavailable
        ]
        for expectedError in expected {
            do {
                _ = try await validator.activate(key: "KEY", instanceLabel: "Portavoz Mac · 1111")
                XCTFail("Expected \(expectedError)")
            } catch {
                XCTAssertEqual(error as? LicenseAuthorityError, expectedError)
            }
        }
    }

    func testActivateMapsActivationLimitAndInvalidErrors() async {
        let limitPayload = #"{"detail":"License key activation limit exceeded"}"#
        let transport = StubLicenseHTTPTransport(responses: [
            .success((Data(limitPayload.utf8), httpResponse(statusCode: 403))),
            .success((Data(#"{"detail":"Not found"}"#.utf8), httpResponse(statusCode: 404))),
        ])
        let validator = PolarValidator(configuration: makeConfig(), transport: transport)

        do {
            _ = try await validator.activate(key: "LIMIT-KEY", instanceLabel: "Portavoz Mac · 1111")
            XCTFail("Expected activationLimitReached")
        } catch let error as LicenseAuthorityError {
            XCTAssertEqual(error, .activationLimitReached)
        } catch {
            XCTFail("Unexpected error: \(error)")
        }

        do {
            _ = try await validator.activate(key: "BAD-KEY", instanceLabel: "Portavoz Mac · 1111")
            XCTFail("Expected invalidKey")
        } catch let error as LicenseAuthorityError {
            XCTAssertEqual(error, .invalidKey)
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    // MARK: - Validate Edge Cases

    func testValidatePreservesOfflineGraceOnAllTransientStatusesAndBodyless404() async {
        let transientCodes = [301, 302, 307, 401, 407, 408, 410, 422, 429, 500, 502, 503]
        for code in transientCodes {
            let transport = StubLicenseHTTPTransport(responses: [
                .success((Data(#"{"detail":"transient"}"#.utf8), httpResponse(statusCode: code)))
            ])
            let validator = PolarValidator(configuration: makeConfig(), transport: transport)
            let outcome = await validator.validate(record: makeRecord())
            if case .transientFailure = outcome {
                continue
            }
            XCTFail("HTTP \(code) must preserve offline grace, got \(outcome)")
        }

        // Only Polar's own ResourceNotFound is conclusive; proxies and unknown routes answer JSON too.
        let inconclusive: [(Int, String)] = [
            (404, ""), (404, "<html>Not Found</html>"), (404, #"{"detail":"Not Found"}"#),
            (403, #"{"error":"Forbidden","detail":"Blocked by policy"}"#), (400, #"{"error":"BadRequest"}"#)
        ]
        for (code, body) in inconclusive {
            let transport = StubLicenseHTTPTransport(responses: [
                .success((Data(body.utf8), httpResponse(statusCode: code)))
            ])
            let validator = PolarValidator(configuration: makeConfig(), transport: transport)
            let outcome = await validator.validate(record: makeRecord())
            if case .transientFailure = outcome {
                continue
            }
            XCTFail("\(code) \(body) must preserve offline grace, got \(outcome)")
        }

        // Network error preserves offline grace.
        let offlineTransport = StubLicenseHTTPTransport(responses: [
            .failure(URLError(.notConnectedToInternet))
        ])
        let offlineValidator = PolarValidator(configuration: makeConfig(), transport: offlineTransport)
        let offlineOutcome = await offlineValidator.validate(record: makeRecord())
        if case .transientFailure = offlineOutcome {} else {
            XCTFail("Network error must preserve offline grace, got \(offlineOutcome)")
        }
    }

    /// Polar's validate answers an expired key with this exact 404 (server/polar/license_key/service.py).
    func testValidateReportsAnExpiredKeyInsteadOfRevokingIt() async {
        let fixedNow = Date(timeIntervalSince1970: 1_750_000_000)
        let expiry = fixedNow.addingTimeInterval(-60)
        let expired404 = #"{"error":"ResourceNotFound","detail":"License key has expired."}"#
        let expired200 = """
        {
          "organization_id": "\(Self.orgID)",
          "benefit_id": "\(Self.benefitID)",
          "status": "granted",
          "expires_at": "2025-06-15T14:12:20Z"
        }
        """
        let transport = StubLicenseHTTPTransport(responses: [
            .success((Data(expired404.utf8), httpResponse(statusCode: 404))),
            .success((Data(expired404.utf8), httpResponse(statusCode: 404))),
            .success((Data(expired200.utf8), httpResponse(statusCode: 200))),
        ])
        let validator = PolarValidator(configuration: makeConfig(), transport: transport, now: { fixedNow })

        let known = await validator.validate(record: makeRecord(expiresAt: expiry))
        XCTAssertEqual(known, .expired(makeRecord(expiresAt: expiry).validated(at: fixedNow, expiresAt: expiry)))
        let unknown = await validator.validate(record: makeRecord())
        XCTAssertEqual(
            unknown,
            .expired(makeRecord().validated(at: fixedNow, expiresAt: LicenseActivationRecord.unknownExpiry)),
            "an unknown expiry must never become now")
        let past = await validator.validate(record: makeRecord())
        XCTAssertEqual(
            past,
            .expired(makeRecord().validated(at: fixedNow, expiresAt: Date(timeIntervalSince1970: 1_749_996_740))))
    }

    func testValidateRevokesOnlyOnConclusiveStructuredResponses() async {
        let structured404 = #"{"error":"ResourceNotFound","detail":"License key not found"}"#
        let revoked200 = """
        {
          "organization_id": "\(Self.orgID)",
          "benefit_id": "\(Self.benefitID)",
          "status": "revoked"
        }
        """
        let transport = StubLicenseHTTPTransport(responses: [
            .success((Data(structured404.utf8), httpResponse(statusCode: 404))),
            .success((Data(revoked200.utf8), httpResponse(statusCode: 200))),
        ])
        let validator = PolarValidator(configuration: makeConfig(), transport: transport)

        let first = await validator.validate(record: makeRecord())
        if case .revoked = first {} else { XCTFail("Structured 404 should revoke, got \(first)") }

        let second = await validator.validate(record: makeRecord())
        if case .revoked = second {} else { XCTFail("Revoked 200 should revoke, got \(second)") }
    }

    // MARK: - Deactivate

    func testDeactivateHandles204AndRejectsBodyless404Cleanup() async {
        let transport = StubLicenseHTTPTransport(responses: [
            .success((Data(), httpResponse(statusCode: 204, path: "/v1/customer-portal/license-keys/deactivate"))),
            .success((Data(), httpResponse(statusCode: 404, path: "/v1/customer-portal/license-keys/deactivate"))),
            .success((Data(#"{"error":"ResourceNotFound","detail":"Not found"}"#.utf8), httpResponse(statusCode: 404, path: "/v1/customer-portal/license-keys/deactivate"))),
        ])
        let validator = PolarValidator(configuration: makeConfig(), transport: transport)

        let outcome204 = await validator.deactivate(record: makeRecord())
        XCTAssertEqual(outcome204, .deactivated)

        let outcomeBodyless404 = await validator.deactivate(record: makeRecord())
        if case .transientFailure = outcomeBodyless404 {} else {
            XCTFail("Bodyless 404 must not conclude deactivation, got \(outcomeBodyless404)")
        }

        let outcomeStructured404 = await validator.deactivate(record: makeRecord())
        XCTAssertEqual(outcomeStructured404, .alreadyInactive)
    }

    // MARK: - Keychain Store Round Trip

    func testActivationStoreRoundTripsRecordWithProviderField() throws {
        let store = LicenseActivationStore(secrets: VolatileSecretStore())
        XCTAssertNil(try store.load())

        let record = makeRecord()
        try store.save(record)
        let loaded = try store.load()
        XCTAssertEqual(loaded, record)
        XCTAssertEqual(loaded?.provider, .polar)

        try store.clear()
        XCTAssertNil(try store.load())
    }
}
