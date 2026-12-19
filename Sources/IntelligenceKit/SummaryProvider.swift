import Foundation
import PortavozCore

/// Generates structured summaries. Implementations planned: Apple
/// Foundation Models (default, on-device), MLX local models, and BYOK
/// providers (Anthropic, OpenAI-compatible, Groq, OpenRouter). Local is
/// always the default; sending a transcript to a cloud provider is an
/// explicit, visibly-labeled user choice.
public protocol SummaryProvider: Sendable {
    func summarize(_ request: SummaryRequest) async throws -> SummaryDraft
}

public struct SummaryRequest: Sendable {
    public let meetingID: MeetingID
    public let segments: [TranscriptSegment]
    public let speakers: [Speaker]
    public let recipe: Recipe
    /// BCP-47 tag for the summary output — a meeting held in English can be
    /// summarized in Spanish, preserving technical terms via the glossary.
    public var targetLanguage: String
    /// Terms to keep untranslated in the output (deploy, PR, rollback…).
    public var glossary: [String]
    /// Typed glossary entries providing entity roles, aliases, and bounded notes (`g3`).
    public var glossaryEntries: [GlossaryEntry]
    /// The user's own notes (D28): intent that the summary must expand and
    /// never contradict. Empty = summarize the material alone.
    public var contextItems: [ContextItem]
    public var detail: SummaryDetail
    /// Meeting start date used to resolve relative spoken deadlines ("Friday",
    /// "tomorrow") deterministically. `nil` disables calendar date resolution.
    public var meetingDate: Date?

    public init(
        meetingID: MeetingID,
        segments: [TranscriptSegment],
        speakers: [Speaker],
        recipe: Recipe,
        targetLanguage: String = "en",
        glossary: [String] = [],
        glossaryEntries: [GlossaryEntry] = [],
        contextItems: [ContextItem] = [],
        detail: SummaryDetail = .standard,
        meetingDate: Date? = nil
    ) {
        self.meetingID = meetingID
        self.segments = segments
        self.speakers = speakers
        self.recipe = recipe
        self.targetLanguage = targetLanguage
        self.glossary = glossary
        self.glossaryEntries = glossaryEntries
        self.contextItems = contextItems
        self.detail = detail
        self.meetingDate = meetingDate
    }
}

// Recipe, SummaryDraft and ActionItem moved to PortavozCore in M5 so
// StorageKit can persist them without a Kit-to-Kit dependency.
