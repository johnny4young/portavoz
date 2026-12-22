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

    func testAmbiguousMiddleSpeechCandidateIsNotSuggestedAgainstLowerSpeechRunnerUp() {
        let suggestions = VoiceMergeAdvisor.suggestions(
            voiceprints: ["S1": [1, 0], "S2": [1, 1], "S3": [0, 1]],
            speechSeconds: ["S1": 100, "S2": 91, "S3": 90])

        XCTAssertTrue(suggestions.isEmpty)
    }

    func testIncompatibleVoiceStaysKeptAnchorForDownstreamMarginCheck() {
        let suggestions = VoiceMergeAdvisor.suggestions(
            voiceprints: ["S1": [1, 0], "S2": [0.95, 0.31], "S3": [0.94, 0.34]],
            speechSeconds: ["S1": 300, "S2": 100, "S3": 10],
            canMerge: { voice, into in !(voice == "S2" && into == "S1") })

        XCTAssertFalse(suggestions.contains { $0.voiceLabel == "S3" && $0.intoLabel == "S1" })
        XCTAssertTrue(suggestions.isEmpty)
    }

    func testDistancesReturnsClosestPairsFirst() {
        let pairs = VoiceMergeAdvisor.distances(
            voiceprints: ["S1": [1, 0], "S2": [0, 1], "S3": [1, 0.1]])

        XCTAssertEqual(pairs.count, 3)
        XCTAssertEqual(pairs.first?.0, "S1")
        XCTAssertEqual(pairs.first?.1, "S3")
        XCTAssertLessThan(pairs[0].2, pairs[1].2)
    }
}
