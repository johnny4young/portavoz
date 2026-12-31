import Foundation

public enum AskWebEvidenceLimits {
    public static let maximumURLUTF8Bytes = 2_048
    public static let maximumTitleCharacters = 200
    public static let maximumTextCharacters = 16_000
    public static let maximumTextUTF8Bytes = 64_000
}

public enum AskWebFreshness: String, Equatable, Sendable {
    case recent
    case stale
    case unknown
}

public enum AskWebObservedDateKind: String, Equatable, Sendable {
    case published
    case lastModified
    case unavailable
}

/// One direct, user-selected public source. Web evidence has no meeting or
/// segment identity, so it cannot be passed to local-meeting navigation by
/// accident.
public struct AskWebCitation: Equatable, Sendable {
    public let url: URL
    public let title: String
    public let observedDate: Date?
    public let observedDateKind: AskWebObservedDateKind
    public let retrievedAt: Date
    public let freshness: AskWebFreshness
    public let text: String
    public let isExcerptTruncated: Bool

    public init(
        url: URL,
        title: String,
        observedDate: Date?,
        observedDateKind: AskWebObservedDateKind,
        retrievedAt: Date,
        freshness: AskWebFreshness,
        text: String,
        isExcerptTruncated: Bool
    ) {
        self.url = url
        self.title = title
        self.observedDate = observedDate
        self.observedDateKind = observedDateKind
        self.retrievedAt = retrievedAt
        self.freshness = freshness
        self.text = text
        self.isExcerptTruncated = isExcerptTruncated
    }
}

public enum AskWebSourceFailureKind: String, Equatable, Sendable {
    case blockedURL
    case redirected
    case providerUnavailable
    case responseTooLarge
    case unsupportedContent
    case emptyDocument
    case transport
}

public struct AskWebSourceFailure: Equatable, Sendable {
    public let url: URL
    public let kind: AskWebSourceFailureKind

    public init(url: URL, kind: AskWebSourceFailureKind) {
        self.url = url
        self.kind = kind
    }
}

public enum AskWebRetrievalError: Error, Equatable, LocalizedError, Sendable {
    case blockedURL
    case redirected
    case providerUnavailable
    case responseTooLarge
    case unsupportedContent
    case emptyDocument
    case transport

    public var errorDescription: String? {
        switch self {
        case .blockedURL:
            "This web address is not allowed."
        case .redirected:
            "The web address redirected. Paste the final address instead."
        case .providerUnavailable:
            "The web source is unavailable."
        case .responseTooLarge:
            "The web source is too large to read safely."
        case .unsupportedContent:
            "The web source is not readable text or HTML."
        case .emptyDocument:
            "The web source contains no readable text."
        case .transport:
            "The web source could not be reached."
        }
    }

    public var failureKind: AskWebSourceFailureKind {
        switch self {
        case .blockedURL: .blockedURL
        case .redirected: .redirected
        case .providerUnavailable: .providerUnavailable
        case .responseTooLarge: .responseTooLarge
        case .unsupportedContent: .unsupportedContent
        case .emptyDocument: .emptyDocument
        case .transport: .transport
        }
    }
}

public enum AskWebURLPolicy: Equatable, Sendable {
    case publicHTTPS
    case loopbackFixture
}

/// One deterministic URL policy shared by presentation admission and the
/// concrete transport. Presentation cannot consume one-request consent for an
/// address that retrieval will reject later.
public enum AskWebURLValidator {
    public static func validate(
        _ url: URL,
        policy: AskWebURLPolicy
    ) throws {
        guard url.absoluteString.utf8.count
                <= AskWebEvidenceLimits.maximumURLUTF8Bytes,
              url.user == nil,
              url.password == nil,
              url.fragment == nil
        else { throw AskWebRetrievalError.blockedURL }
        let destination = DataEgressDestination(url: url)
        switch policy {
        case .publicHTTPS:
            guard let host = normalizedPublicHostname(for: url),
                  isValidASCIILDHHost(host),
                  url.scheme?.lowercased() == "https",
                  url.port == nil || url.port == 443,
                  destination.scope == .remote,
                  !isLiteralIPAddress(host),
                  !isPrivateName(host)
            else { throw AskWebRetrievalError.blockedURL }
        case .loopbackFixture:
            guard let host = normalizedHost(url.host),
                  !host.isEmpty,
                  destination.scope == .localDevice,
                  url.scheme?.lowercased() == "http"
                    || url.scheme?.lowercased() == "https"
            else { throw AskWebRetrievalError.blockedURL }
        }
    }

    public static func admits(
        _ url: URL,
        policy: AskWebURLPolicy
    ) -> Bool {
        do {
            try validate(url, policy: policy)
            return true
        } catch {
            return false
        }
    }

    /// Lowercased, trailing-dot-stripped hostname preserving percent-encoding so
    /// DNS resolution, TLS SNI, certificate verification, and `Host` share one value.
    public static func normalizedPublicHostname(for url: URL) -> String? {
        normalizedHost(url.host(percentEncoded: true))
    }

    private static func normalizedHost(_ rawValue: String?) -> String? {
        guard var host = rawValue?.lowercased() else { return nil }
        while host.hasSuffix(".") { host.removeLast() }
        return host
    }

    /// Strict ASCII LDH rules accept punycode (`xn--...`) while rejecting `%`,
    /// empty labels, leading/trailing hyphens, whitespace, control bytes, and raw Unicode.
    private static func isValidASCIILDHHost(_ host: String) -> Bool {
        guard !host.isEmpty, host.utf8.count <= 253 else { return false }
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        return labels.allSatisfy { label in
            let bytes = label.utf8
            guard let first = bytes.first, let last = bytes.last,
                  bytes.count <= 63,
                  first != 0x2D, last != 0x2D
            else { return false }
            return bytes.allSatisfy { byte in
                (0x61...0x7A).contains(byte)
                    || (0x30...0x39).contains(byte)
                    || byte == 0x2D
            }
        }
    }

    /// Suffixes reserved for, or commonly used by, private networks (RFC 6762 and RFC 8375).
    private static func isPrivateName(_ host: String) -> Bool {
        [".local", ".internal", ".lan", ".home", ".localhost", ".home.arpa",
         ".corp", ".intranet", ".private", ".localdomain"]
            .contains(where: host.hasSuffix)
            || !host.contains(".")
    }

    /// A numeric last label is an IPv4 literal in any spelling the resolver
    /// accepts, such as `127.1`, `2130706433` or `0x7f.1`; no public domain has one.
    private static func isLiteralIPAddress(_ host: String) -> Bool {
        if host.contains(":") { return true }
        guard let last = host.split(separator: ".").last else { return false }
        return last.hasPrefix("0x") || last.allSatisfy(\.isNumber)
    }
}

/// Capability port implemented by an outbound adapter. Keeping the evidence
/// contract in Core lets ApplicationKit own orchestration without a capability
/// module depending back on that application layer.
public protocol AskWebSourceRetrieving: Sendable {
    func retrieve(_ url: URL) async throws -> AskWebCitation
}
