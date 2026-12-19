import ApplicationKit
import Foundation
import PortavozCore

/// One immutable reading/editor pair for an authoritative core and chapter
/// title set. Reference identity lets the route retain this work across
/// unrelated review updates without comparing every transcript row.
public final class MeetingDetailTranscriptPresentation: Sendable {
    public let current: MeetingTranscriptContent
    public let structure: MeetingTranscriptStructureProjection

    public init(detail: MeetingReviewReadModel, chapterTitles: [TimeInterval: String]) {
        // Keep the application's full composer, including its accepted fallback
        // and distinct accepted/composed lineage even with no active edits.
        let readings = detail.transcriptReadings(chapterTitles: chapterTitles)
        current = readings.current
        structure = detail.transcriptStructureProjection(current: readings.current, accepted: readings.accepted)
    }
}

/// Route-local input owner. Optional review sections never enter these
/// boundaries; every core delivery and changed title set does.
public struct MeetingDetailTranscriptPresentationState {
    public private(set) var chapterTitles: [TimeInterval: String] = [:]
    public private(set) var presentation: MeetingDetailTranscriptPresentation?
    /// Everything the margin shows beside a line, keyed by that row.
    public private(set) var marginNotes = MeetingMarginNotes.empty
    /// Automatic names without a shown line; the People tab lists them.
    public private(set) var unplacedAutomaticNames: [SpeakerNameProposal] = []
    private var reviewedNotes = MeetingMarginNotes.empty
    private var automaticNames: [SpeakerNameProposal] = []
    private var speakers: [Speaker] = []

    public init() {}

    /// A core rebuilds the reading; reviews and summaries arrive outside it,
    /// so every update re-anchors the margin notes.
    public mutating func receive(_ detail: MeetingReviewReadModel?, isCore: Bool, resetChapterTitles: Bool) {
        if isCore {
            if resetChapterTitles { chapterTitles = [:] }
            presentation = detail.map {
                MeetingDetailTranscriptPresentation(detail: $0, chapterTitles: chapterTitles)
            }
        }
        reviewedNotes = presentation.flatMap { detail?.marginNotes(in: $0.current) } ?? .empty
        speakers = detail?.speakers ?? []
        placeAutomaticNames()
    }

    /// Automatic names change without a review update, so they join here.
    public mutating func receive(automaticNames names: [SpeakerNameProposal]) {
        guard names != automaticNames else { return }
        automaticNames = names
        placeAutomaticNames()
    }

    private mutating func placeAutomaticNames() {
        guard let content = presentation?.current else {
            (marginNotes, unplacedAutomaticNames) = (reviewedNotes, automaticNames)
            return
        }
        (marginNotes, unplacedAutomaticNames) = reviewedNotes.addingAutomaticNames(
            automaticNames, speakers: speakers, in: content)
    }

    @discardableResult
    public mutating func mergeChapterTitles(
        _ incoming: [TimeInterval: String], detail: MeetingReviewReadModel?
    ) -> Bool {
        var merged = chapterTitles
        merged.merge(incoming) { _, new in new }
        guard merged != chapterTitles else { return false }
        let next = detail.map {
            MeetingDetailTranscriptPresentation(detail: $0, chapterTitles: merged)
        }
        chapterTitles = merged
        presentation = next
        return true
    }
}

extension MeetingReviewUpdate {
    /// A core delivery carries the transcript; other updates carry reviews.
    public var isCore: Bool {
        if case .core = self { return true }
        return false
    }
}
