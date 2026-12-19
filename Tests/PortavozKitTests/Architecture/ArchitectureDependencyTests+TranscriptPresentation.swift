import XCTest

extension ArchitectureDependencyTests {
    func testTranscriptPresentationDerivesOnlyAtOwnedInputBoundaries() throws {
        let model = try Self.contents(of: "Sources/PortavozFeatureKit/MeetingDetailModel.swift")
        let view = try Self.contents(of: "Sources/portavoz-app/MeetingDetailView.swift")
        let projection = try Self.contents(of: "Sources/PortavozFeatureKit/MeetingDetailTranscriptPresentation.swift")

        XCTAssertTrue(model.contains("isCore: update.isCore"))
        XCTAssertTrue(projection.contains("if case .core = self"))
        XCTAssertTrue(model.contains("next.transcriptPresentationState.receive("))
        XCTAssertTrue(projection.contains("if isCore {"))
        XCTAssertTrue(model.contains("resetChapterTitles: transition.correctionRevisionChanged"))
        XCTAssertTrue(model.contains("next.transcriptPresentationState.mergeChapterTitles("))
        XCTAssertTrue(projection.contains("guard merged != chapterTitles else { return false }"))
        XCTAssertEqual(projection.components(separatedBy: "MeetingDetailTranscriptPresentation(detail:").count - 1, 2)
        XCTAssertTrue(projection.contains("presentation = detail.map"))
        XCTAssertTrue(projection.contains("if resetChapterTitles { chapterTitles = [:] }"))
        XCTAssertTrue(model.contains("state = next"))
        let metadata = try Self.contents(of: "Sources/PortavozFeatureKit/MeetingDetailMetadataSuggestionState.swift")
        XCTAssertTrue(model.contains("content: presentation.current"))
        XCTAssertTrue(metadata.contains("content.generationSegments(meetingID: review.meeting.id)"))
        XCTAssertFalse(metadata.contains("transcriptGenerationMaterial("))
        XCTAssertFalse(metadata.contains(".transcriptContent("))
        XCTAssertTrue(view.contains("transcriptPresentation.current"))
        XCTAssertTrue(view.contains("transcriptPresentation.structure"))
        XCTAssertEqual(view.components(separatedBy: "model.state.transcriptPresentation?.current").count - 1, 3)
        for repeatedDerivation in [
            ".transcriptContent(", ".acceptedTranscriptContent(", ".transcriptReadings(", ".transcriptStructureProjection("
        ] {
            XCTAssertFalse(view.contains(repeatedDerivation), repeatedDerivation)
        }
        // One composition supplies both readings; the projection never re-derives accepted content.
        for derivation in [".transcriptReadings(", ".transcriptStructureProjection("] {
            XCTAssertTrue(projection.contains(derivation), derivation)
        }
        XCTAssertFalse(projection.contains(".acceptedTranscriptContent("))
        for forbidden in ["import SwiftUI", "@Observable", "static var", "Task", "UserDefaults", "corrections.isEmpty"] {
            XCTAssertFalse(projection.contains(forbidden), forbidden)
        }
    }
}
