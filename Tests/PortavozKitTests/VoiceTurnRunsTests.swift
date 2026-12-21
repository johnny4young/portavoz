import Foundation
import XCTest

@testable import ApplicationKit

final class VoiceTurnRunsTests: XCTestCase {
    private func isMeBackchannel(_ key: String, _ start: TimeInterval, _ end: TimeInterval) -> Bool {
        key == "Me" && VoiceTurnRuns.isShortBackchannelDuration(start: start, end: end)
    }

    func testEnclosedShortUserBackchannelDoesNotSplitRemoteTurn() {
        let rows: [(key: String, start: TimeInterval, end: TimeInterval)] = [
            ("S1", 0.0, 5.0),
            ("Me", 2.0, 2.8),
            ("S1", 5.2, 10.0),
        ]

        let result = VoiceTurnRuns.merge(rows, isBackchannel: isMeBackchannel)

        XCTAssertEqual(result.turns["S1"], [0.0...10.0])
        XCTAssertEqual(result.turns["Me"], [2.0...2.8])
    }

    func testAPauseAfterAnEnclosedBackchannelKeepsTheRemoteTurn() {
        let rows: [(key: String, start: TimeInterval, end: TimeInterval)] = [
            ("S1", 0.0, 10.0),
            ("Me", 3.0, 3.5),
            ("S1", 10.8, 15.0),
        ]

        let result = VoiceTurnRuns.merge(rows, isBackchannel: isMeBackchannel)

        XCTAssertEqual(result.turns["S1"], [0.0...15.0])
    }

    func testBridgingShortUserBackchannelWithinGapDoesNotSplitRemoteTurn() {
        let rows: [(key: String, start: TimeInterval, end: TimeInterval)] = [
            ("S1", 0.0, 5.0),
            ("Me", 5.1, 6.0),
            ("S1", 6.3, 10.0),
        ]

        let result = VoiceTurnRuns.merge(rows, isBackchannel: isMeBackchannel)

        XCTAssertEqual(result.turns["S1"], [0.0...10.0])
        XCTAssertEqual(result.turns["Me"], [5.1...6.0])
    }

    func testLongPauseAfterBackchannelStartsNewRemoteTurn() {
        let rows: [(key: String, start: TimeInterval, end: TimeInterval)] = [
            ("S1", 0.0, 5.0),
            ("Me", 5.1, 6.0),
            ("S1", 8.5, 12.0),
        ]

        let result = VoiceTurnRuns.merge(rows, isBackchannel: isMeBackchannel)

        XCTAssertEqual(result.turns["S1"], [0.0...5.0, 8.5...12.0])
    }

    func testOtherRemoteSpeakerShortInterjectionStillSplitsTurn() {
        let rows: [(key: String, start: TimeInterval, end: TimeInterval)] = [
            ("S1", 0.0, 5.0),
            ("S2", 5.1, 5.8),
            ("S1", 6.0, 10.0),
        ]

        let result = VoiceTurnRuns.merge(rows, isBackchannel: isMeBackchannel)

        XCTAssertEqual(result.turns["S1"], [0.0...5.0, 6.0...10.0])
        XCTAssertEqual(result.turns["S2"], [5.1...5.8])
    }

    func testLongUserTurnStillSplitsRemoteTurn() {
        let rows: [(key: String, start: TimeInterval, end: TimeInterval)] = [
            ("S1", 0.0, 5.0),
            ("Me", 5.1, 7.5),
            ("S1", 7.8, 10.0),
        ]

        let result = VoiceTurnRuns.merge(rows, isBackchannel: isMeBackchannel)

        XCTAssertEqual(result.turns["S1"], [0.0...5.0, 7.8...10.0])
        XCTAssertEqual(result.turns["Me"], [5.1...7.5])
    }

    func testConsecutiveShortUserSegmentsDoNotBridgeAcrossFullUserTurn() {
        let rows: [(key: String, start: TimeInterval, end: TimeInterval)] = [
            ("S1", 0.0, 10.0),
            ("Me", 10.2, 11.5),
            ("Me", 11.8, 13.1),
            ("Me", 13.4, 14.7),
            ("Me", 15.0, 16.3),
            ("S1", 16.6, 25.0),
        ]

        let result = VoiceTurnRuns.merge(rows, isBackchannel: isMeBackchannel)

        XCTAssertEqual(result.turns["S1"], [0.0...10.0, 16.6...25.0])
        XCTAssertEqual(result.turns["Me"], [10.2...16.3])
    }
}
