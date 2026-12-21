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

    func testOneOnOneCollapsePathAAdmitsCalendarCorroboratedFragmentAndBlocksDistinctAMI() {
        let closeAngle = acos(Float(1 - 0.38))
        let admitted = VoiceMergeAdvisor.oneOnOneCollapsePlan(
            labels: ["S1", "S2"],
            voiceprints: ["S1": [1, 0], "S2": [cos(closeAngle), sin(closeAngle)]],
            speechSeconds: ["S1": 120, "S2": 45],
            calendarExpectsSingleRemote: true)
        XCTAssertEqual(admitted, .init(intoLabel: "S1", mergeLabels: ["S2"]))

        // Distinct AMI floor (0.53): 2nd person in a conference room blocks Path A.
        let distinctAngle = acos(Float(1 - 0.53))
        let blocked = VoiceMergeAdvisor.oneOnOneCollapsePlan(
            labels: ["S1", "S2"],
            voiceprints: ["S1": [1, 0], "S2": [cos(distinctAngle), sin(distinctAngle)]],
            speechSeconds: ["S1": 120, "S2": 45],
            calendarExpectsSingleRemote: true)
        XCTAssertNil(blocked)
    }

    func testOneOnOneCollapsePathBRequiresStrongDominanceAndStrictDistance() {
        let tightAngle = acos(Float(1 - 0.30))
        let admitted = VoiceMergeAdvisor.oneOnOneCollapsePlan(
            labels: ["S1", "S2"],
            voiceprints: ["S1": [1, 0], "S2": [cos(tightAngle), sin(tightAngle)]],
            speechSeconds: ["S1": 90, "S2": 10],
            calendarExpectsSingleRemote: false)
        XCTAssertEqual(admitted, .init(intoLabel: "S1", mergeLabels: ["S2"]))

        // 70%/30% split refuses acoustic-only collapse (stays tap-confirmed chip).
        let splitBlocked = VoiceMergeAdvisor.oneOnOneCollapsePlan(
            labels: ["S1", "S2"],
            voiceprints: ["S1": [1, 0], "S2": [cos(tightAngle), sin(tightAngle)]],
            speechSeconds: ["S1": 70, "S2": 30],
            calendarExpectsSingleRemote: false)
        XCTAssertNil(splitBlocked)

        // Missing voiceprint fails closed.
        let missingBlocked = VoiceMergeAdvisor.oneOnOneCollapsePlan(
            labels: ["S1", "S2"],
            voiceprints: ["S1": [1, 0]],
            speechSeconds: ["S1": 95, "S2": 5],
            calendarExpectsSingleRemote: true)
        XCTAssertNil(missingBlocked)
    }

    func testOneOnOneCollapseRejectsMutuallyDistantSecondariesNonFiniteSpeechAndMe() {
        // S2 and S3 are each 0.35 from S1 on opposite sides (~99 deg apart -> pairwise distance > 1.15).
        let angle = acos(Float(1 - 0.35))
        let mutuallyDistant = VoiceMergeAdvisor.oneOnOneCollapsePlan(
            labels: ["S1", "S2", "S3"],
            voiceprints: [
                "S1": [1, 0],
                "S2": [cos(angle), sin(angle)],
                "S3": [cos(angle), -sin(angle)],
            ],
            speechSeconds: ["S1": 90, "S2": 5, "S3": 5],
            calendarExpectsSingleRemote: true)
        XCTAssertNil(mutuallyDistant)

        let tight = acos(Float(1 - 0.20))
        let nanSpeech = VoiceMergeAdvisor.oneOnOneCollapsePlan(
            labels: ["S1", "S2"],
            voiceprints: ["S1": [1, 0], "S2": [cos(tight), sin(tight)]],
            speechSeconds: ["S1": 90, "S2": .nan],
            calendarExpectsSingleRemote: false)
        XCTAssertNil(nanSpeech)

        let infSpeech = VoiceMergeAdvisor.oneOnOneCollapsePlan(
            labels: ["S1", "S2"],
            voiceprints: ["S1": [1, 0], "S2": [cos(tight), sin(tight)]],
            speechSeconds: ["S1": .infinity, "S2": 10],
            calendarExpectsSingleRemote: true)
        XCTAssertNil(infSpeech)

        let meBlocked = VoiceMergeAdvisor.oneOnOneCollapsePlan(
            labels: [PyannoteDiarizer.enrolledLabel, "S1"],
            voiceprints: [PyannoteDiarizer.enrolledLabel: [1, 0], "S1": [1, 0]],
            speechSeconds: [PyannoteDiarizer.enrolledLabel: 95, "S1": 5],
            calendarExpectsSingleRemote: true)
        XCTAssertNil(meBlocked)
    }
}
