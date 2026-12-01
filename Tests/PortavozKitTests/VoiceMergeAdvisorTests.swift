import DiarizationKit
import XCTest

final class VoiceMergeAdvisorTests: XCTestCase {
    func testShortRepliesFoldIntoTheCloseVoiceWithMoreSpeech() {
        let suggestions = VoiceMergeAdvisor.suggestions(
            voiceprints: ["S1": [1, 0.1, 0], "S2": [0, 1, 0], "S3": [1, 0, 0]],
            speechSeconds: ["S1": 72, "S2": 750, "S3": 462])

        XCTAssertEqual(suggestions.map(\.voiceLabel), ["S1"])
        XCTAssertEqual(suggestions.first?.intoLabel, "S3")
        XCTAssertNotNil(suggestions.first?.runnerUpDistance)
    }

    func testDistinctPeopleAtTheMeasuredFloorAreNotSuggested() {
        // cos distance 0.53, like the two real AMI speakers.
        let angle = acos(Float(1 - 0.53))
        let suggestions = VoiceMergeAdvisor.suggestions(
            voiceprints: ["S1": [1, 0], "S2": [cos(angle), sin(angle)]],
            speechSeconds: ["S1": 13, "S2": 10])

        XCTAssertTrue(suggestions.isEmpty)
    }

    func testAmbiguousTargetIsNotSuggested() {
        let suggestions = VoiceMergeAdvisor.suggestions(
            voiceprints: ["S1": [1, 0], "S2": [0, 1], "S3": [1, 1]],
            speechSeconds: ["S1": 100, "S2": 90, "S3": 5])

        XCTAssertFalse(suggestions.contains { $0.voiceLabel == "S3" })
    }

    func testSuggestionsNeverChainThroughAFoldedVoice() {
        let suggestions = VoiceMergeAdvisor.suggestions(
            voiceprints: ["S1": [1, 0], "S2": [1, 0.05], "S3": [1, 0.1]],
            speechSeconds: ["S1": 300, "S2": 60, "S3": 10])

        XCTAssertEqual(Set(suggestions.map(\.intoLabel)), ["S1"])
    }
}
