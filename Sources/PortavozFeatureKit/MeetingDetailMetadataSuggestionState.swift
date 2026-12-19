import ApplicationKit
import Foundation
import PortavozCore

/// Owns one-shot eligibility and request identity for optional Meeting Detail
/// metadata suggestions. Generated values remain presentation state on the
/// route model; this type only decides when one request is still admissible.
public struct MeetingDetailMetadataSuggestionState {
    public struct Attempt {
        public let id: UUID
        public let request: SuggestMeetingReviewMetadataRequest
        public let suggestsMeetingTitle: Bool
        public let suggestsRecipe: Bool
    }

    private var didCompleteTitleSuggestion = false
    private var didCompleteRecipeSuggestion = false
    private var requestID = UUID()

    public init() {}

    public mutating func invalidate(correctionRevisionChanged: Bool) {
        requestID = UUID()
        guard correctionRevisionChanged else { return }
        didCompleteTitleSuggestion = false
        didCompleteRecipeSuggestion = false
    }

    public mutating func begin(
        review: MeetingReviewReadModel,
        content: MeetingTranscriptContent,
        titledChapterStarts: Set<TimeInterval>
    ) -> Attempt? {
        let suggestsMeetingTitle = !didCompleteTitleSuggestion
            && review.summaryFreshness == .current
            && review.meeting.title.first?.isNumber == true
            && review.summary != nil
        let suggestsRecipe = !didCompleteRecipeSuggestion
            && review.summaryFreshness == .current
            && !review.segments.isEmpty
            && review.summary?.draft.recipeID == Recipe.general.id
        // Derive only when eligibility is checked, from the already composed
        // reading. Displayed chapter markers can precede canonical row order.
        let chapterStarts = Set(ChapterExtractor.chapters(
            from: content.generationSegments(meetingID: review.meeting.id)).map(\.startTime))
        guard suggestsMeetingTitle
                || suggestsRecipe
                || !chapterStarts.isSubset(of: titledChapterStarts)
        else { return nil }

        let id = UUID()
        requestID = id
        return Attempt(
            id: id,
            request: SuggestMeetingReviewMetadataRequest(
                review: review,
                titledChapterStarts: titledChapterStarts,
                suggestMeetingTitle: suggestsMeetingTitle,
                suggestRecipe: suggestsRecipe),
            suggestsMeetingTitle: suggestsMeetingTitle,
            suggestsRecipe: suggestsRecipe)
    }

    public func accepts(_ attempt: Attempt) -> Bool {
        requestID == attempt.id
    }

    public mutating func complete(_ attempt: Attempt) {
        if attempt.suggestsMeetingTitle {
            didCompleteTitleSuggestion = true
        }
        if attempt.suggestsRecipe {
            didCompleteRecipeSuggestion = true
        }
    }
}
