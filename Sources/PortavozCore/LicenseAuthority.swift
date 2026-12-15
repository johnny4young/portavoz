import Foundation

/// Commerce backend backing a stored Portavoz Pro license activation.
public enum LicenseProvider: String, Codable, Equatable, Sendable {
    case polar
}

/// Keychain-persisted record of one activated Mac seat.
public struct LicenseActivationRecord: Codable, Equatable, Sendable {
    public let provider: LicenseProvider
    public let licenseKey: String
    public let activationID: String
    public let instanceLabel: String
    public let benefitID: String
    public let organizationID: String
    public let activatedAt: Date
    public let lastValidatedAt: Date
    public let expiresAt: Date?
    /// Set when the provider refused the key. The activation stays so a rotated key can reclaim its seat.
    public let revokedAt: Date?

    public init(
        provider: LicenseProvider = .polar,
        licenseKey: String,
        activationID: String,
        instanceLabel: String,
        benefitID: String,
        organizationID: String,
        activatedAt: Date,
        lastValidatedAt: Date,
        expiresAt: Date? = nil,
        revokedAt: Date? = nil
    ) {
        self.provider = provider
        self.licenseKey = licenseKey
        self.activationID = activationID
        self.instanceLabel = instanceLabel
        self.benefitID = benefitID
        self.organizationID = organizationID
        self.activatedAt = activatedAt
        self.lastValidatedAt = lastValidatedAt
        self.expiresAt = expiresAt
        self.revokedAt = revokedAt
    }

    public func validated(at date: Date, expiresAt: Date?) -> LicenseActivationRecord {
        replacing(key: licenseKey, validatedAt: date, expiresAt: expiresAt)
    }

    /// Polar said the key expired but no date is known: such a record covers no build.
    public static let unknownExpiry = Date.distantPast

    public var hasKnownExpiry: Bool { expiresAt.map { $0 != Self.unknownExpiry } ?? true }

    public func revoked(at date: Date) -> LicenseActivationRecord {
        LicenseActivationRecord(
            provider: provider,
            licenseKey: licenseKey,
            activationID: activationID,
            instanceLabel: instanceLabel,
            benefitID: benefitID,
            organizationID: organizationID,
            activatedAt: activatedAt,
            lastValidatedAt: lastValidatedAt,
            expiresAt: expiresAt,
            revokedAt: date)
    }

    public func replacing(key: String, validatedAt date: Date, expiresAt: Date?) -> LicenseActivationRecord {
        LicenseActivationRecord(
            provider: provider,
            licenseKey: key,
            activationID: activationID,
            instanceLabel: instanceLabel,
            benefitID: benefitID,
            organizationID: organizationID,
            activatedAt: activatedAt,
            lastValidatedAt: date,
            expiresAt: expiresAt)
    }

    /// Redacted license key suitable for Settings display without exposing the full secret.
    public var maskedLicenseKey: String {
        let trimmed = licenseKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count > 8 else { return "••••" }
        let suffix = trimmed.suffix(4)
        return "••••-••••-\(suffix)"
    }
}

/// Injected HTTPS transport so license validators remain pure and unit-testable.
public protocol LicenseHTTPTransport: Sendable {
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse)
}

/// Typed activation errors surfaced to Settings and the Paywall UI.
public enum LicenseAuthorityError: Error, Equatable, Sendable {
    case unconfigured
    case invalidKey
    case activationLimitReached
    case benefitMismatch
    case revokedOrExpired
    /// Polar no longer activates a key whose year of updates ended.
    case keyExpired
    /// The request may have reached Polar, so a seat may be held without this Mac knowing its ID.
    case activationOutcomeUnknown
    case networkUnavailable
    case serverError(Int)
    case unexpectedResponse
}

/// Conclusive vs transient validation outcome so offline grace is never revoked on ambiguity.
public enum LicenseValidationOutcome: Equatable, Sendable {
    case valid(LicenseActivationRecord)
    /// The key is genuine but its year of updates ended; builds released by then stay Pro.
    case expired(LicenseActivationRecord)
    case transientFailure(reason: String)
    case revoked(reason: String)
}

/// Outcome of releasing a seat on the licensing backend.
public enum LicenseDeactivationOutcome: Equatable, Sendable {
    case deactivated
    case alreadyInactive
    case transientFailure(reason: String)
}

/// Provider-neutral license lifecycle contract. The app never imports a commerce SDK.
public protocol LicenseAuthority: Sendable {
    func activate(key: String, instanceLabel: String) async throws -> LicenseActivationRecord
    func validate(record: LicenseActivationRecord) async -> LicenseValidationOutcome
    func deactivate(record: LicenseActivationRecord) async -> LicenseDeactivationOutcome
}

/// Generates an anonymous device label ("Portavoz Mac · XXXX") without reading host or user names.
public enum AnonymousInstanceLabel {
    public static let prefix = "Portavoz Mac · "
    private static let hexCharacters = Set("0123456789ABCDEF")

    public static func generate() -> String {
        var generator = SystemRandomNumberGenerator()
        return generate(using: &generator)
    }

    public static func generate(using generator: inout some RandomNumberGenerator) -> String {
        let token = UInt16.random(in: 0...UInt16.max, using: &generator)
        return prefix + String(format: "%04X", token)
    }

    public static func isValid(_ value: String) -> Bool {
        guard value.hasPrefix(prefix) else { return false }
        let suffix = value.dropFirst(prefix.count)
        return suffix.count == 4 && suffix.allSatisfy { hexCharacters.contains($0) }
    }
}

/// Device-only Keychain store for the active `LicenseActivationRecord`.
public struct LicenseActivationStore: Sendable {
    private let secrets: any SecretStoring

    public init(secrets: any SecretStoring) {
        self.secrets = secrets
    }

    public func load() throws -> LicenseActivationRecord? {
        guard let raw = try secrets.value(for: .proLicenseActivation), !raw.isEmpty else {
            return nil
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        // An undecodable record names no seat to keep; throwing would block every later activation.
        return try? decoder.decode(LicenseActivationRecord.self, from: Data(raw.utf8))
    }

    public func save(_ record: LicenseActivationRecord) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(record)
        guard let string = String(data: data, encoding: .utf8) else {
            throw LicenseAuthorityError.unexpectedResponse
        }
        try secrets.set(string, for: .proLicenseActivation)
    }

    public func clear() throws {
        try secrets.delete(.proLicenseActivation)
    }
}
