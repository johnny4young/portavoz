import ApplicationKit
import Foundation
import IntelligenceKit
import PortavozCore

extension AppServices {
    func meetingDetailMetadataSuggestions(
        _ request: SuggestMeetingReviewMetadataRequest
    ) async throws -> MeetingReviewMetadataSuggestions {
        let arguments = ProcessInfo.processInfo.arguments
        if arguments.contains("-use-temp-store"),
            arguments.contains("-seed-ai-suggestions") {
            return MeetingReviewMetadataSuggestions(
                meetingTitle: request.suggestMeetingTitle
                    ? arguments.contains("-seed-showcase")
                        ? "Zephyr sprint review"
                        : "Budget planning"
                    : nil,
                recipe: request.suggestRecipe ? .planning : nil)
        }
        return try await SuggestMeetingReviewMetadata(
            generator: AppMeetingReviewMetadataGenerator(
                isScaleFixture: ProcessInfo.processInfo.arguments.contains("-seed-scale"),
                foundationModelsAvailable: foundationModelsCapability.isAvailable)
        ).execute(request)
    }
}

/// Owns the concrete Foundation Models generators and the app's deterministic
/// scale-fixture exclusion. ApplicationKit receives only capability-neutral
/// optional values and independently admits them before presentation.
private struct AppMeetingReviewMetadataGenerator: MeetingReviewMetadataGenerating {
    let isScaleFixture: Bool
    let foundationModelsAvailable: Bool

    var isAvailable: Bool { !isScaleFixture }

    func chapterTitle(for text: String) async throws -> String? {
        guard foundationModelsAvailable else { return nil }
        #if canImport(FoundationModels)
        guard #available(macOS 26.0, *) else { return nil }
        let result = await ChapterTitler.title(forChapterText: text)
        try Task.checkCancellation()
        return result
        #else
        return nil
        #endif
    }

    func meetingTitle(
        summaryMarkdown: String,
        currentTitle: String
    ) async throws -> String? {
        guard foundationModelsAvailable else { return nil }
        #if canImport(FoundationModels)
        guard #available(macOS 26.0, *) else { return nil }
        let result = await TitleSuggester.suggest(
            summaryMarkdown: summaryMarkdown,
            currentTitle: currentTitle)
        try Task.checkCancellation()
        return result
        #else
        return nil
        #endif
    }

    func meetingRecipe(
        segments: [TranscriptSegment],
        speakerCount: Int
    ) async throws -> Recipe? {
        try await meetingRecipe(title: "", segments: segments, speakerCount: speakerCount)
    }

    func meetingRecipe(
        title: String,
        segments: [TranscriptSegment],
        speakerCount: Int
    ) async throws -> Recipe? {
        if let deterministic = MeetingTypeDetector.classifyDeterministically(
            title: title,
            segments: segments,
            speakerCount: speakerCount) {
            return deterministic
        }
        guard foundationModelsAvailable else { return nil }
        #if canImport(FoundationModels)
        guard #available(macOS 26.0, *) else { return nil }
        let result = await MeetingTypeDetector.detect(
            segments: segments,
            speakerCount: speakerCount,
            title: title)
        try Task.checkCancellation()
        return result
        #else
        return nil
        #endif
    }
}
