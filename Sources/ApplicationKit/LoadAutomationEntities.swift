import Foundation
import PortavozCore
import StorageKit

public enum AutomationEntityLookupError: Error, Equatable, Sendable {
    case invalidLimit
    case tooManyIdentifiers
    case queryTooLong
    case conflictingSelectors
}

/// One bounded query shape shared by protected local entity-catalog consumers.
/// `nil` identifiers means a suggestion or text-search request; an empty
/// identifier list is an exact request for no values.
public struct AutomationEntityLookup<ID: Hashable & Sendable>: Sendable {
    public static var maximumResultCount: Int { 50 }
    public static var maximumQueryCharacterCount: Int { 120 }

    public let identifiers: [ID]?
    public let matching: String?
    public let limit: Int

    public init(
        identifiers: [ID]? = nil,
        matching: String? = nil,
        limit: Int = 20
    ) throws {
        guard (1...Self.maximumResultCount).contains(limit) else {
            throw AutomationEntityLookupError.invalidLimit
        }
        if let identifiers,
           identifiers.count > Self.maximumResultCount {
            throw AutomationEntityLookupError.tooManyIdentifiers
        }
        // Bound the raw value first: `normalizedQuery` rebuilds the whole
        // string, so an oversized query must be refused before that work, not
        // after. Collapsing whitespace never lengthens a value.
        if let matching,
           matching.prefix(Self.maximumQueryCharacterCount + 1).count
               > Self.maximumQueryCharacterCount {
            throw AutomationEntityLookupError.queryTooLong
        }
        let matching = matching.map(Self.normalizedQuery)
        if identifiers != nil, matching?.isEmpty == false {
            throw AutomationEntityLookupError.conflictingSelectors
        }
        self.identifiers = identifiers.map(Self.uniqueIdentifiers)
        self.matching = matching?.isEmpty == false ? matching : nil
        self.limit = limit
    }

    private static func normalizedQuery(_ value: String) -> String {
        value.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    private static func uniqueIdentifiers(_ values: [ID]) -> [ID] {
        var seen = Set<ID>()
        return values.filter { seen.insert($0).inserted }
    }
}

public protocol AutomationEntityCatalogReading: Sendable {
    func automationMeetings(
        identifiers: [MeetingID]?,
        matchingTitle: String?,
        limit: Int,
        audience: AutomationEntityAudience
    ) async throws -> [Meeting]

    func automationPeople(
        identifiers: [PersonID]?,
        matchingName: String?,
        limit: Int,
        audience: AutomationEntityAudience
    ) async throws -> [Person]

    func automationCommitments(
        identifiers: [CommitmentID]?,
        matchingTitle: String?,
        limit: Int,
        audience: AutomationEntityAudience
    ) async throws -> [Commitment]
}

extension MeetingStore: AutomationEntityCatalogReading {}

/// Application-owned, read-only boundary for native automation and explicit
/// local selectors. It never opens transcript, audio, summary, or evidence.
public struct LoadAutomationEntities: Sendable {
    private let catalog: any AutomationEntityCatalogReading
    private let audience: @Sendable () -> AutomationEntityAudience

    public init(
        catalog: any AutomationEntityCatalogReading,
        audience: @escaping @Sendable () -> AutomationEntityAudience = { .app }
    ) {
        self.catalog = catalog
        self.audience = audience
    }

    public func meetings(
        _ lookup: AutomationEntityLookup<MeetingID>
    ) async throws -> [Meeting] {
        try await catalog.automationMeetings(
            identifiers: lookup.identifiers,
            matchingTitle: lookup.matching,
            limit: lookup.limit,
            audience: audience())
    }

    public func people(
        _ lookup: AutomationEntityLookup<PersonID>
    ) async throws -> [Person] {
        try await catalog.automationPeople(
            identifiers: lookup.identifiers,
            matchingName: lookup.matching,
            limit: lookup.limit,
            audience: audience())
    }

    public func commitments(
        _ lookup: AutomationEntityLookup<CommitmentID>
    ) async throws -> [Commitment] {
        try await catalog.automationCommitments(
            identifiers: lookup.identifiers,
            matchingTitle: lookup.matching,
            limit: lookup.limit,
            audience: audience())
    }
}
