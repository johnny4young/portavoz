import Foundation

/// Strict RFC 4122 8-4-4-4-12 UUID parsing and case-insensitive equality.
public enum PolarUUID {
    private static let segmentLengths = [8, 4, 4, 4, 12]

    public static func normalized(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count == 36 else { return nil }
        let parts = trimmed.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == segmentLengths.count else { return nil }
        for (part, expectedLength) in zip(parts, segmentLengths) {
            guard part.count == expectedLength,
                  part.unicodeScalars.allSatisfy(isASCIIHex) else {
                return nil
            }
        }
        return trimmed.lowercased()
    }

    public static func equals(_ lhs: String, _ rhs: String) -> Bool {
        guard let left = normalized(lhs), let right = normalized(rhs) else { return false }
        return left == right
    }

    private static func isASCIIHex(_ scalar: UnicodeScalar) -> Bool {
        switch scalar.value {
        case 0x30...0x39, 0x41...0x46, 0x61...0x66: true
        default: false
        }
    }
}

/// Build-time Info.plist pins for the Polar.sh Customer Portal License Keys API.
/// Fails closed whenever pins are missing, unexpanded (`$(...)`), or malformed.
public struct PolarLicenseConfiguration: Equatable, Sendable {
    public static let organizationIDKey = "PortavozPolarOrganizationID"
    public static let benefitIDKey = "PortavozPolarBenefitID"
    public static let checkoutURLKey = "PortavozPolarCheckoutURL"
    public static let fallbackCheckoutURL = URL(string: "https://portavoz.app/#pricing")!
    public static let defaultAPIBaseURL = URL(string: "https://api.polar.sh")!

    public let organizationID: String
    public let benefitID: String
    public let checkoutURL: URL?
    public let apiBaseURL: URL

    public init?(
        organizationID: String,
        benefitID: String,
        checkoutURL: URL? = nil,
        apiBaseURL: URL = PolarLicenseConfiguration.defaultAPIBaseURL
    ) {
        guard !Self.isUnexpanded(organizationID),
              !Self.isUnexpanded(benefitID),
              let normalizedOrg = PolarUUID.normalized(organizationID),
              let normalizedBenefit = PolarUUID.normalized(benefitID),
              apiBaseURL.scheme?.lowercased() == "https",
              !(apiBaseURL.host?.isEmpty ?? true) else {
            return nil
        }
        self.organizationID = normalizedOrg
        self.benefitID = normalizedBenefit
        self.checkoutURL = checkoutURL
        self.apiBaseURL = apiBaseURL
    }

    public static func fromInfoDictionary(
        _ info: [String: Any]?,
        apiBaseURL: URL = defaultAPIBaseURL
    ) -> PolarLicenseConfiguration? {
        guard let info,
              let orgID = info[organizationIDKey] as? String,
              let benefitID = info[benefitIDKey] as? String else {
            return nil
        }
        let checkout = parsedCheckoutURL(from: info[checkoutURLKey] as? String)
        return PolarLicenseConfiguration(
            organizationID: orgID,
            benefitID: benefitID,
            checkoutURL: checkout,
            apiBaseURL: apiBaseURL)
    }

    public static func resolvedCheckoutURL(
        from info: [String: Any]? = Bundle.main.infoDictionary
    ) -> URL {
        parsedCheckoutURL(from: info?[checkoutURLKey] as? String) ?? fallbackCheckoutURL
    }

    private static func parsedCheckoutURL(from raw: String?) -> URL? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              !isUnexpanded(trimmed),
              let url = URL(string: trimmed),
              url.scheme?.lowercased() == "https",
              let host = url.host,
              !host.isEmpty else {
            return nil
        }
        return url
    }

    private static func isUnexpanded(_ value: String) -> Bool {
        value.contains("$(") || value.contains("${")
    }
}

/// Direct HTTPS client for Polar.sh Customer Portal License Keys endpoints.
/// Carries no Polar SDK dependency; every network call passes through `LicenseHTTPTransport`.
public struct PolarValidator: LicenseAuthority, Sendable {
    private static let transientValidateStatuses: Set<Int> = [401, 407, 408, 410, 422, 429]

    public let configuration: PolarLicenseConfiguration?
    private let transport: any LicenseHTTPTransport
    private let now: @Sendable () -> Date

    public init(
        configuration: PolarLicenseConfiguration?,
        transport: any LicenseHTTPTransport,
        now: @escaping @Sendable () -> Date = Date.init
    ) {
        self.configuration = configuration
        self.transport = transport
        self.now = now
    }

    public func activate(key: String, instanceLabel: String) async throws -> LicenseActivationRecord {
        guard let configuration else { throw LicenseAuthorityError.unconfigured }
        let trimmedKey = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedKey.isEmpty else { throw LicenseAuthorityError.invalidKey }

        let body = PolarActivatePayload(
            key: trimmedKey,
            organizationID: configuration.organizationID,
            label: instanceLabel)
        let (data, response) = try await post(
            path: "/v1/customer-portal/license-keys/activate",
            body: body,
            configuration: configuration)

        guard (200...299).contains(response.statusCode) else {
            throw mapActivationError(statusCode: response.statusCode, data: data)
        }
        return try await decodeAndVerifyActivation(
            data: data,
            key: trimmedKey,
            instanceLabel: instanceLabel,
            configuration: configuration)
    }

    public func validate(record: LicenseActivationRecord) async -> LicenseValidationOutcome {
        guard let configuration else {
            return .transientFailure(reason: "unconfigured")
        }
        let body = PolarValidatePayload(
            key: record.licenseKey,
            organizationID: configuration.organizationID,
            activationID: record.activationID)
        let data: Data
        let response: HTTPURLResponse
        do {
            (data, response) = try await post(
                path: "/v1/customer-portal/license-keys/validate",
                body: body,
                configuration: configuration)
        } catch {
            return .transientFailure(reason: "network_unavailable")
        }

        return interpretValidationResponse(
            statusCode: response.statusCode,
            data: data,
            record: record,
            configuration: configuration)
    }

    public func deactivate(record: LicenseActivationRecord) async -> LicenseDeactivationOutcome {
        guard let configuration else {
            return .transientFailure(reason: "unconfigured")
        }
        let body = PolarDeactivatePayload(
            key: record.licenseKey,
            organizationID: configuration.organizationID,
            activationID: record.activationID)
        let data: Data
        let response: HTTPURLResponse
        do {
            (data, response) = try await post(
                path: "/v1/customer-portal/license-keys/deactivate",
                body: body,
                configuration: configuration)
        } catch {
            return .transientFailure(reason: "network_unavailable")
        }

        if (200...299).contains(response.statusCode) {
            return .deactivated
        }
        if response.statusCode == 404 {
            return hasStructuredErrorPayload(data)
                ? .alreadyInactive
                : .transientFailure(reason: "http_404_bodyless")
        }
        return .transientFailure(reason: "http_\(response.statusCode)")
    }

    // MARK: - Helpers

    private func decodeAndVerifyActivation(
        data: Data,
        key: String,
        instanceLabel: String,
        configuration: PolarLicenseConfiguration
    ) async throws -> LicenseActivationRecord {
        guard let decoded = try? JSONDecoder().decode(PolarActivationResponse.self, from: data),
              !decoded.id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw LicenseAuthorityError.unexpectedResponse
        }

        let responseBenefitID = decoded.licenseKey?.benefitID ?? decoded.benefitID
        let responseOrgID = decoded.licenseKey?.organizationID ?? decoded.organizationID
        let responseStatus = decoded.licenseKey?.status ?? decoded.status
        let responseExpiresAt = parseISO8601(decoded.licenseKey?.expiresAt ?? decoded.expiresAt)

        let benefitMatches = responseBenefitID.map {
            PolarUUID.equals($0, configuration.benefitID)
        } ?? false
        let orgMatches = responseOrgID.map {
            PolarUUID.equals($0, configuration.organizationID)
        } ?? true

        if !benefitMatches || !orgMatches {
            await bestEffortDeactivate(
                key: key,
                organizationID: responseOrgID.flatMap(PolarUUID.normalized) ?? configuration.organizationID,
                activationID: decoded.id,
                configuration: configuration)
            throw LicenseAuthorityError.benefitMismatch
        }

        let timestamp = now()
        if let status = responseStatus, status.lowercased() != "granted" {
            await bestEffortDeactivate(
                key: key,
                organizationID: configuration.organizationID,
                activationID: decoded.id,
                configuration: configuration)
            throw LicenseAuthorityError.revokedOrExpired
        }
        if let responseExpiresAt, responseExpiresAt <= timestamp {
            await bestEffortDeactivate(
                key: key,
                organizationID: configuration.organizationID,
                activationID: decoded.id,
                configuration: configuration)
            throw LicenseAuthorityError.revokedOrExpired
        }

        return LicenseActivationRecord(
            provider: .polar,
            licenseKey: key,
            activationID: decoded.id,
            instanceLabel: instanceLabel,
            benefitID: configuration.benefitID,
            organizationID: configuration.organizationID,
            activatedAt: timestamp,
            lastValidatedAt: timestamp,
            expiresAt: responseExpiresAt)
    }

    private func interpretValidationResponse(
        statusCode: Int,
        data: Data,
        record: LicenseActivationRecord,
        configuration: PolarLicenseConfiguration
    ) -> LicenseValidationOutcome {
        if (200...299).contains(statusCode) {
            return interpretValidationSuccess(data: data, record: record, configuration: configuration)
        }
        if (300...399).contains(statusCode) || (500...599).contains(statusCode)
            || Self.transientValidateStatuses.contains(statusCode) {
            return .transientFailure(reason: "http_\(statusCode)")
        }
        if statusCode == 404 {
            return hasStructuredErrorPayload(data)
                ? .revoked(reason: "not_found")
                : .transientFailure(reason: "http_404_bodyless")
        }
        if statusCode == 400 || statusCode == 403 {
            return hasStructuredErrorPayload(data)
                ? .revoked(reason: "http_\(statusCode)")
                : .transientFailure(reason: "http_\(statusCode)_unstructured")
        }
        return .transientFailure(reason: "http_\(statusCode)")
    }

    private func interpretValidationSuccess(
        data: Data,
        record: LicenseActivationRecord,
        configuration: PolarLicenseConfiguration
    ) -> LicenseValidationOutcome {
        guard let decoded = try? JSONDecoder().decode(PolarValidationResponse.self, from: data) else {
            return .transientFailure(reason: "invalid_payload")
        }
        let benefitID = decoded.benefitID ?? decoded.licenseKey?.benefitID
        let organizationID = decoded.organizationID ?? decoded.licenseKey?.organizationID
        let status = decoded.status ?? decoded.licenseKey?.status
        let expiresAtRaw = decoded.expiresAt ?? decoded.licenseKey?.expiresAt

        if let benefitID, !PolarUUID.equals(benefitID, configuration.benefitID) {
            return .revoked(reason: "benefit_mismatch")
        }
        if benefitID == nil {
            return .transientFailure(reason: "missing_benefit_id")
        }
        if let organizationID, !PolarUUID.equals(organizationID, configuration.organizationID) {
            return .revoked(reason: "organization_mismatch")
        }
        if let status, status.lowercased() != "granted" {
            return .revoked(reason: status.lowercased())
        }
        let timestamp = now()
        let expiresAt = parseISO8601(expiresAtRaw)
        if let expiresAt, expiresAt <= timestamp {
            return .revoked(reason: "expired")
        }
        return .valid(record.validated(at: timestamp, expiresAt: expiresAt))
    }

    private func bestEffortDeactivate(
        key: String,
        organizationID: String,
        activationID: String,
        configuration: PolarLicenseConfiguration
    ) async {
        let payload = PolarDeactivatePayload(
            key: key,
            organizationID: organizationID,
            activationID: activationID)
        _ = try? await post(
            path: "/v1/customer-portal/license-keys/deactivate",
            body: payload,
            configuration: configuration)
    }

    private func post<Body: Encodable>(
        path: String,
        body: Body,
        configuration: PolarLicenseConfiguration
    ) async throws -> (Data, HTTPURLResponse) {
        guard let url = URL(string: path, relativeTo: configuration.apiBaseURL)?.absoluteURL else {
            throw LicenseAuthorityError.unexpectedResponse
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpBody = try JSONEncoder().encode(body)
        do {
            return try await transport.send(request)
        } catch {
            throw LicenseAuthorityError.networkUnavailable
        }
    }

    private func mapActivationError(statusCode: Int, data: Data) -> LicenseAuthorityError {
        if (300...399).contains(statusCode) || (500...599).contains(statusCode)
            || [401, 407, 408, 410, 429].contains(statusCode) {
            return .serverError(statusCode)
        }
        let message = errorSummary(from: data)?.lowercased() ?? ""
        if message.contains("activation limit") || message.contains("limit_activations")
            || message.contains("exceeded") {
            return .activationLimitReached
        }
        if message.contains("revoked") || message.contains("disabled") || message.contains("expired") {
            return .revokedOrExpired
        }
        if [400, 403, 404, 422].contains(statusCode) {
            return .invalidKey
        }
        return .serverError(statusCode)
    }

    private func hasStructuredErrorPayload(_ data: Data) -> Bool {
        guard !data.isEmpty,
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return false
        }
        return object["error"] != nil || object["detail"] != nil || object["type"] != nil
    }

    private func errorSummary(from data: Data) -> String? {
        guard !data.isEmpty,
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        if let detail = object["detail"] as? String { return detail }
        if let error = object["error"] as? String { return error }
        if let details = object["detail"] as? [[String: Any]] {
            return details.compactMap { $0["msg"] as? String }.joined(separator: " ")
        }
        return nil
    }

    private func parseISO8601(_ raw: String?) -> Date? {
        guard let raw, !raw.isEmpty else { return nil }
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = fractional.date(from: raw) { return date }
        let standard = ISO8601DateFormatter()
        standard.formatOptions = [.withInternetDateTime]
        return standard.date(from: raw)
    }
}

// MARK: - Wire Payloads

private struct PolarActivatePayload: Encodable {
    let key: String
    let organizationID: String
    let label: String

    enum CodingKeys: String, CodingKey {
        case key
        case organizationID = "organization_id"
        case label
    }
}

private struct PolarValidatePayload: Encodable {
    let key: String
    let organizationID: String
    let activationID: String

    enum CodingKeys: String, CodingKey {
        case key
        case organizationID = "organization_id"
        case activationID = "activation_id"
    }
}

private struct PolarDeactivatePayload: Encodable {
    let key: String
    let organizationID: String
    let activationID: String

    enum CodingKeys: String, CodingKey {
        case key
        case organizationID = "organization_id"
        case activationID = "activation_id"
    }
}

private struct PolarLicenseKeySnapshot: Decodable {
    let organizationID: String?
    let benefitID: String?
    let status: String?
    let expiresAt: String?

    enum CodingKeys: String, CodingKey {
        case organizationID = "organization_id"
        case benefitID = "benefit_id"
        case status
        case expiresAt = "expires_at"
    }
}

private struct PolarActivationResponse: Decodable {
    let id: String
    let licenseKey: PolarLicenseKeySnapshot?
    let organizationID: String?
    let benefitID: String?
    let status: String?
    let expiresAt: String?

    enum CodingKeys: String, CodingKey {
        case id
        case licenseKey = "license_key"
        case organizationID = "organization_id"
        case benefitID = "benefit_id"
        case status
        case expiresAt = "expires_at"
    }
}

private struct PolarValidationResponse: Decodable {
    let licenseKey: PolarLicenseKeySnapshot?
    let organizationID: String?
    let benefitID: String?
    let status: String?
    let expiresAt: String?

    enum CodingKeys: String, CodingKey {
        case licenseKey = "license_key"
        case organizationID = "organization_id"
        case benefitID = "benefit_id"
        case status
        case expiresAt = "expires_at"
    }
}
