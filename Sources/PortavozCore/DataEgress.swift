import Foundation

/// Whether an outbound destination is provably loopback or may leave the Mac.
/// Unknown and private-network hosts are conservatively remote.
public enum DataEgressDestinationScope: String, Codable, Sendable {
    case localDevice = "local-device"
    case remote
}

public struct DataEgressDestination: Equatable, Sendable {
    public let url: URL
    public let scope: DataEgressDestinationScope

    public init(url: URL) {
        self.url = url
        scope = url.host.map(Self.scope(forHost:)) ?? .remote
    }

    /// Shared conservative host classifier for request validation and durable
    /// receipt validation. Unknown and private-network hosts remain remote.
    public static func scope(forHost rawHost: String) -> DataEgressDestinationScope {
        var host = rawHost.lowercased()
        if host.hasPrefix("[") && host.hasSuffix("]") {
            host.removeFirst()
            host.removeLast()
        }
        while host.hasSuffix(".") { host.removeLast() }
        if host == "localhost" || host.hasSuffix(".localhost") || isIPv6Loopback(host) {
            return .localDevice
        }
        if let ipv4 = parseIPv4Literal(host), (ipv4 >> 24) == 127 {
            return .localDevice
        }
        return .remote
    }

    /// Parses dotted-quad, shorthand, integer, octal, or hex IPv4 literals
    /// following POSIX `inet_aton` rules.
    static func parseIPv4Literal(_ host: String) -> UInt32? {
        guard !host.isEmpty else { return nil }
        let parts = host.split(separator: ".", omittingEmptySubsequences: false)
        guard (1...4).contains(parts.count) else { return nil }
        var values: [UInt64] = []
        values.reserveCapacity(parts.count)
        for part in parts {
            guard let parsed = parseIPv4Part(part) else { return nil }
            values.append(parsed)
        }
        let maxLast: [UInt64] = [0xFFFF_FFFF, 0xFF_FFFF, 0xFFFF, 0xFF]
        guard let last = values.last, last <= maxLast[values.count - 1],
              values.dropLast().allSatisfy({ $0 <= 0xFF })
        else { return nil }
        var address = last
        for (index, value) in values.dropLast().enumerated() {
            address |= value << UInt64(24 - index * 8)
        }
        return UInt32(address)
    }

    private static func parseIPv4Part(_ part: Substring) -> UInt64? {
        guard !part.isEmpty else { return nil }
        if part.hasPrefix("0x") {
            let digits = part.dropFirst(2)
            guard !digits.isEmpty, digits.allSatisfy(\.isHexDigit) else { return nil }
            return UInt64(digits, radix: 16)
        }
        if part.count > 1 && part.hasPrefix("0") {
            let digits = part.dropFirst()
            guard digits.allSatisfy({ $0 >= "0" && $0 <= "7" }) else { return nil }
            return UInt64(digits, radix: 8)
        }
        guard part.allSatisfy({ $0 >= "0" && $0 <= "9" }) else { return nil }
        return UInt64(part, radix: 10)
    }

    private static func isIPv6Loopback(_ host: String) -> Bool {
        guard host.contains(":") else { return false }
        let stripped = host.split(separator: "%", maxSplits: 1).first.map(String.init) ?? host
        if stripped.hasPrefix("::ffff:") {
            let suffix = String(stripped.dropFirst("::ffff:".count))
            if let ipv4 = parseIPv4Literal(suffix) {
                return (ipv4 >> 24) == 127
            }
            let hexParts = suffix.split(separator: ":", omittingEmptySubsequences: false)
            if hexParts.count == 2,
               let high = UInt16(hexParts[0], radix: 16),
               UInt16(hexParts[1], radix: 16) != nil {
                return (high >> 8) == 127
            }
            return false
        }
        guard let groups = expandIPv6Groups(stripped) else { return false }
        return groups.dropLast().allSatisfy { $0 == 0 } && groups.last == 1
    }

    private static func expandIPv6Groups(_ host: String) -> [UInt16]? {
        let halves = host.components(separatedBy: "::")
        guard halves.count <= 2 else { return nil }
        func parseGroups(_ text: String) -> [UInt16]? {
            if text.isEmpty { return [] }
            let tokens = text.split(separator: ":", omittingEmptySubsequences: false)
            var result: [UInt16] = []
            for token in tokens {
                guard !token.isEmpty, token.count <= 4, let value = UInt16(token, radix: 16) else {
                    return nil
                }
                result.append(value)
            }
            return result
        }
        guard let left = parseGroups(halves[0]) else { return nil }
        if halves.count == 1 {
            return left.count == 8 ? left : nil
        }
        guard let right = parseGroups(halves[1]) else { return nil }
        let missing = 8 - (left.count + right.count)
        guard missing >= 1 else { return nil }
        return left + Array(repeating: UInt16(0), count: missing) + right
    }
}

public enum DataEgressOperation: String, Codable, Sendable {
    case companionKnowledgeAnswer = "companion-knowledge-answer"
    case askAnswerGeneration = "ask-answer-generation"
    case webSourceRetrieval = "web-source-retrieval"
    case summaryGeneration = "summary-generation"
    case publishGitHubGist = "publish-github-gist"
    case createGitHubIssue = "create-github-issue"
    case createLinearIssue = "create-linear-issue"
    case checkGitHubIssueStatus = "check-github-issue-status"
    case checkLinearIssueStatus = "check-linear-issue-status"
    /// Retired with dictation (D640): decodes 1.x receipts; the gateway and store refuse new ones.
    case dictationPolish = "dictation-polish"
}

public enum DataEgressClassification: String, Codable, Sendable {
    /// Only the classified participant question, never transcript context.
    case meetingQuestionOnly = "meeting-question-only"
    /// Bounded retrieved passages plus the explicit question required to
    /// answer across the user's local meeting library.
    case meetingAnswerMaterial = "meeting-answer-material"
    /// Bounded excerpts from user-selected public pages plus the explicit
    /// question sent only to the selected local answer engine.
    case publicWebAnswerMaterial = "public-web-answer-material"
    /// One user-selected public page request. The question and all local
    /// meeting material stay out of the HTTP request.
    case publicWebSourceRequest = "public-web-source-request"
    /// Formatted transcript, speaker labels, user notes, glossary, and recipe
    /// instructions required to generate one summary.
    case meetingSummaryMaterial = "meeting-summary-material"
    /// A rendered meeting document selected for explicit publication.
    case meetingExportDocument = "meeting-export-document"
    /// One meeting-derived action item plus its attribution context.
    case meetingActionItem = "meeting-action-item"
    /// Only the previously exported issue identifier/URL needed to read status;
    /// meeting text, transcripts, and secrets never leave the device.
    case exportedIssueReference = "exported-issue-reference"
    /// Retired with dictation (D640): one dictated text on a 1.x receipt.
    case dictationText = "dictation-text"
}

public enum DataEgressConsentSource: String, Codable, Sendable {
    /// The persisted Companion BYOK opt-in in Settings.
    case companionBYOKSettings = "companion-byok-settings"
    /// A caller directly constructed a Companion client with a gateway.
    case explicitCompanionClient = "explicit-companion-client"
    /// The user selected the configured summary engine in app Settings.
    case summaryEngineSettings = "summary-engine-settings"
    /// A one-request confirmation on the manual Web Ask surface.
    case explicitWebAsk = "explicit-web-ask"
    /// A caller explicitly constructed an external summary provider.
    case explicitSummaryProvider = "explicit-summary-provider"
    /// The user explicitly confirmed or invoked GitHub Gist publication.
    case explicitGistPublish = "explicit-gist-publish"
    /// The user explicitly invoked GitHub Issue publication.
    case explicitGitHubIssuePublish = "explicit-github-issue-publish"
    /// The user explicitly invoked Linear Issue publication.
    case explicitLinearIssuePublish = "explicit-linear-issue-publish"
    /// The user explicitly triggered an on-demand issue status refresh.
    case explicitIssueStatusCheck = "explicit-issue-status-check"
    /// Retired with dictation (D640): the 1.x Polish dictation mode.
    case dictationPolishMode = "dictation-polish-mode"
}

public struct DataEgressProviderDisclosure: Equatable, Sendable {
    public let providerID: String
    public let modelID: String?

    public init(providerID: String, modelID: String? = nil) {
        self.providerID = providerID
        self.modelID = modelID
    }
}

/// Content-free policy metadata for one outbound operation. The payload is
/// carried separately so policy, diagnostics, and future receipts never create
/// a second copy of meeting material.
public struct DataEgressRequest: Equatable, Sendable {
    public let operation: DataEgressOperation
    public let destination: DataEgressDestination
    public let dataClassification: DataEgressClassification
    public let meetingID: MeetingID?
    public let consentSource: DataEgressConsentSource
    public let providerDisclosure: DataEgressProviderDisclosure

    public init(
        operation: DataEgressOperation,
        destination: DataEgressDestination,
        dataClassification: DataEgressClassification,
        meetingID: MeetingID?,
        consentSource: DataEgressConsentSource,
        providerDisclosure: DataEgressProviderDisclosure
    ) {
        self.operation = operation
        self.destination = destination
        self.dataClassification = dataClassification
        self.meetingID = meetingID
        self.consentSource = consentSource
        self.providerDisclosure = providerDisclosure
    }
}

public struct DataEgressResponse: Sendable {
    public let data: Data
    public let statusCode: Int
    public let headers: [String: String]

    public init(
        data: Data,
        statusCode: Int,
        headers: [String: String] = [:]
    ) {
        self.data = data
        self.statusCode = statusCode
        self.headers = headers
    }
}

/// Immutable, content-free evidence that one validated transfer was handed to
/// the network boundary. It deliberately stores a host instead of the full URL
/// so paths, queries, and fragments can never copy meeting-derived material
/// into diagnostics.
public struct DataEgressEvent: Codable, Equatable, Sendable, Identifiable {
    public let id: DataEgressEventID
    public let meetingID: MeetingID?
    public let operation: DataEgressOperation
    public let destinationScope: DataEgressDestinationScope
    public let destinationHost: String
    public let dataClassification: DataEgressClassification
    public let consentSource: DataEgressConsentSource
    public let providerID: String
    public let modelID: String?
    public let attemptedAt: Date

    public init(
        id: DataEgressEventID = DataEgressEventID(),
        meetingID: MeetingID?,
        operation: DataEgressOperation,
        destinationScope: DataEgressDestinationScope,
        destinationHost: String,
        dataClassification: DataEgressClassification,
        consentSource: DataEgressConsentSource,
        providerID: String,
        modelID: String?,
        attemptedAt: Date
    ) {
        self.id = id
        self.meetingID = meetingID
        self.operation = operation
        self.destinationScope = destinationScope
        self.destinationHost = destinationHost
        self.dataClassification = dataClassification
        self.consentSource = consentSource
        self.providerID = providerID
        self.modelID = modelID
        self.attemptedAt = attemptedAt
    }

    public init(
        id: DataEgressEventID = DataEgressEventID(),
        request: DataEgressRequest,
        attemptedAt: Date = Date()
    ) {
        self.id = id
        self.meetingID = request.meetingID
        self.operation = request.operation
        self.destinationScope = request.destination.scope
        self.destinationHost = request.destination.url.host?.lowercased() ?? ""
        self.dataClassification = request.dataClassification
        self.consentSource = request.consentSource
        self.providerID = request.providerDisclosure.providerID
        self.modelID = request.providerDisclosure.modelID
        self.attemptedAt = attemptedAt
    }
}

/// Durable sink owned by the composition root. A gateway with a recorder must
/// persist the event before URLSession can observe the request body; recorder
/// failure therefore fails closed instead of creating an unreceipted transfer.
public protocol DataEgressEventRecorder: Sendable {
    func recordDataEgressEvent(_ event: DataEgressEvent) async throws
}

public enum PrivacyReceiptCoverage: Equatable, Sendable {
    /// The meeting entered the local store after receipt tracking began.
    case complete
    /// The meeting predates tracking, so silence before this date is unknown.
    case since(Date)
}

public enum PrivacyReceiptStatus: Equatable, Sendable {
    case allContentStayedOnDevice
    case noRemoteTransferRecorded
    case remoteTransferAttempted
}

/// Purpose-built projection of model provenance. Configuration JSON, prompts,
/// fingerprints, metrics, transcript, and generated output are intentionally
/// absent from the user-facing privacy surface.
public struct PrivacyReceiptGeneration: Equatable, Sendable {
    public let kind: GenerationRunKind
    public let providerID: String
    public let modelID: String
    public let modelRevision: String?
    public let startedAt: Date
    public let finishedAt: Date?
    public let outcome: GenerationRunOutcome?

    public init(_ run: GenerationRun) {
        kind = run.kind
        providerID = run.providerID
        modelID = run.modelID
        modelRevision = run.modelRevision
        startedAt = run.startedAt
        finishedAt = run.finishedAt
        outcome = run.outcome
    }
}

/// Content-free disclosure of one meeting's private-sync standing, read from
/// the meeting database's sync journal. HTTP egress attempts and private
/// CloudKit sync are different transports with different consent surfaces;
/// the receipt reports BOTH so "did anything leave this Mac?" has one honest
/// answer. Audio, embeddings, and voiceprints never sync.
///
/// The journal records every local change unconditionally, so an
/// unacknowledged entry cannot distinguish "sync disabled" from "first upload
/// in flight" — only an acknowledgement is durable proof of a cloud copy,
/// which is why the disclosure has exactly these two cases.
public enum PrivacyReceiptSyncDisclosure: String, Codable, Equatable, Sendable {
    /// No generation was ever acknowledged: as far as the durable record
    /// knows, this meeting's text has no private-cloud copy.
    case noCloudCopyRecorded = "no-cloud-copy-recorded"
    /// The user's private cloud database acknowledged at least one generation
    /// of this meeting's text aggregate: its text left the Mac already
    /// encrypted, in CloudKit encrypted fields or a client-encrypted asset.
    /// End-to-end protection additionally depends on the user's Advanced Data
    /// Protection setting, which Portavoz cannot inspect and therefore does
    /// not claim here.
    case acknowledgedByPrivateCloud = "acknowledged-by-private-cloud"
}

/// Local, content-free audit projection for one meeting.
public struct PrivacyReceipt: Equatable, Sendable {
    public let meetingID: MeetingID
    public let coverage: PrivacyReceiptCoverage
    public let trackingStartedAt: Date
    public let generation: [PrivacyReceiptGeneration]
    public let egressEvents: [DataEgressEvent]
    public let syncDisclosure: PrivacyReceiptSyncDisclosure

    public init(
        meetingID: MeetingID,
        meetingStoredAt: Date,
        trackingStartedAt: Date,
        generationRuns: [GenerationRun],
        egressEvents: [DataEgressEvent],
        syncDisclosure: PrivacyReceiptSyncDisclosure
    ) {
        self.meetingID = meetingID
        self.coverage = meetingStoredAt >= trackingStartedAt
            ? .complete
            : .since(trackingStartedAt)
        self.trackingStartedAt = trackingStartedAt
        self.generation = generationRuns.map(PrivacyReceiptGeneration.init)
        self.egressEvents = egressEvents
        self.syncDisclosure = syncDisclosure
    }

    public var remoteEvents: [DataEgressEvent] {
        egressEvents.filter { $0.destinationScope == .remote }
    }

    public var localDeviceEvents: [DataEgressEvent] {
        egressEvents.filter { $0.destinationScope == .localDevice }
    }

    public var status: PrivacyReceiptStatus {
        if !remoteEvents.isEmpty { return .remoteTransferAttempted }
        switch coverage {
        case .complete: return .allContentStayedOnDevice
        case .since: return .noRemoteTransferRecorded
        }
    }
}

public enum DataEgressGatewayError: Error, Equatable, Sendable {
    case invalidMetadata(String)
    case nonHTTPResponse
    case responseTooLarge(actualBytes: Int, maximumBytes: Int)
    /// A loopback server would run this model on somebody else's computer.
    case cloudModel(String)
    /// Ollama answered without the model list that shows where the model runs.
    case unverifiedLocalModel(String)
}

extension DataEgressGatewayError: LocalizedError {
    /// English text for the CLI; the app localizes these cases itself.
    public var errorDescription: String? {
        switch self {
        case .cloudModel(let model):
            "“\(model)” runs on Ollama’s servers, not on this Mac, so nothing was sent. Choose a local model."
        case .unverifiedLocalModel(let model):
            "Ollama did not confirm that “\(model)” runs on this Mac, so nothing was sent. Update Ollama and try again."
        case .invalidMetadata, .nonHTTPResponse, .responseTooLarge:
            nil
        }
    }
}

/// The only transport port for meeting-derived data leaving a capability.
/// Concrete network policy and URLSession execution live in an outbound Kit.
public protocol DataEgressGateway: Sendable {
    func perform(
        _ networkRequest: URLRequest,
        metadata: DataEgressRequest
    ) async throws -> DataEgressResponse
}
