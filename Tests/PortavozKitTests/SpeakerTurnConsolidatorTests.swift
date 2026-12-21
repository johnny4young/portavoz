import DiarizationKit
import Foundation
import PortavozCore
import XCTest

final class SpeakerTurnConsolidatorTests: XCTestCase {
    private func turn(_ label: String, _ start: TimeInterval, _ end: TimeInterval, conf: Double? = 0.8) -> SpeakerTurn {
        SpeakerTurn(voiceLabel: label, startTime: start, endTime: end, confidence: conf)
    }

    func testShortBracketedMicroIslandIsAbsorbedAndCoalesced() {
        let turns = [
            turn("S1", 0.0, 5.0),
            turn("S2", 5.05, 5.85),
            turn("S1", 5.9, 12.0),
        ]

        let result = SpeakerTurnConsolidator.consolidate(turns)

        XCTAssertEqual(result.islandsMerged, 1)
        XCTAssertEqual(result.turns.count, 1)
        XCTAssertEqual(result.turns[0].voiceLabel, "S1")
        XCTAssertEqual(result.turns[0].startTime, 0.0, accuracy: 1e-6)
        XCTAssertEqual(result.turns[0].endTime, 12.0, accuracy: 1e-6)
    }

    func testIslandLongerThanOneSecondIsPreserved() {
        let turns = [
            turn("S1", 0.0, 5.0),
            turn("S2", 5.05, 6.25),
            turn("S1", 6.3, 12.0),
        ]

        let result = SpeakerTurnConsolidator.consolidate(turns)

        XCTAssertEqual(result.islandsMerged, 0)
        XCTAssertEqual(result.turns.map(\.voiceLabel), ["S1", "S2", "S1"])
    }

    func testIslandWithWideBoundaryGapIsPreserved() {
        let turns = [
            turn("S1", 0.0, 5.0),
            turn("S2", 5.6, 6.2),
            turn("S1", 6.3, 12.0),
        ]

        let result = SpeakerTurnConsolidator.consolidate(turns)

        XCTAssertEqual(result.islandsMerged, 0)
        XCTAssertEqual(result.turns.map(\.voiceLabel), ["S1", "S2", "S1"])
    }

    func testIslandAcrossCaptureDiscontinuityIsNeverAbsorbed() throws {
        let turns = [
            turn("S1", 0.0, 5.0),
            turn("S2", 5.05, 5.85),
            turn("S1", 5.9, 12.0),
        ]
        let report = try CaptureReport(channels: [
            CaptureChannelReport(
                channel: .system,
                acceptedFrames: 192_000,
                paddingFrames: 1_600,
                writtenFrames: 192_000,
                sampleRate: 16_000,
                discontinuities: [
                    CaptureDiscontinuity(startFrame: 80_000, frameCount: 1_600, reason: .routeChange)
                ]),
        ])

        let result = SpeakerTurnConsolidator.consolidate(turns, captureReport: report)

        XCTAssertEqual(result.islandsMerged, 0)
        XCTAssertEqual(result.turns.map(\.voiceLabel), ["S1", "S2", "S1"])
    }

    func testEnrolledMeTurnIsNeverAbsorbedAndNeverAbsorbs() {
        let meIsland = [
            turn("S1", 0.0, 5.0),
            turn(PyannoteDiarizer.enrolledLabel, 5.05, 5.65),
            turn("S1", 5.7, 10.0),
        ]
        XCTAssertEqual(SpeakerTurnConsolidator.consolidate(meIsland).islandsMerged, 0)

        let aroundRemote = [
            turn(PyannoteDiarizer.enrolledLabel, 0.0, 5.0),
            turn("S1", 5.05, 5.65),
            turn(PyannoteDiarizer.enrolledLabel, 5.7, 10.0),
        ]
        XCTAssertEqual(SpeakerTurnConsolidator.consolidate(aroundRemote).islandsMerged, 0)
    }

    func testDisappearingMiddleLabelRenumbersRemainingSpeakers() {
        let turns = [
            turn("S1", 0.0, 5.0),
            turn("S2", 5.05, 5.7),
            turn("S1", 5.75, 10.0),
            turn("S3", 11.0, 20.0),
        ]

        let result = SpeakerTurnConsolidator.consolidate(turns)

        XCTAssertEqual(result.islandsMerged, 1)
        XCTAssertEqual(result.turns.map(\.voiceLabel), ["S1", "S2"])
        XCTAssertEqual(result.turns[0].endTime, 10.0, accuracy: 1e-6)
        XCTAssertEqual(result.turns[1].startTime, 11.0, accuracy: 1e-6)
    }

    func testNonFiniteTimestampsFailSafeWithoutTrapping() {
        let turns = [
            turn("S1", .nan, 5.0),
            turn("S2", -.infinity, 5.6),
            turn("S1", .infinity, 10.0),
            turn("S3", .nan, .nan),
        ]

        let result = SpeakerTurnConsolidator.consolidate(turns)
        XCTAssertEqual(result.islandsMerged, 0)
    }

    func testOverlappingCrosstalkIsNeverAbsorbedAsGlitch() {
        let turns = [
            turn("S1", 0.0, 10.0),
            turn("S2", 3.0, 3.8),
            turn("S1", 4.0, 8.0),
        ]

        let result = SpeakerTurnConsolidator.consolidate(turns)
        XCTAssertEqual(result.islandsMerged, 0)
        XCTAssertEqual(result.turns.map(\.voiceLabel), ["S1", "S2", "S1"])
    }

    func testAdjacentCompetingShortTurnsAbsorbShorterGlitchNotOpeningTurn() {
        let turns = [
            turn("S1", 0.0, 5.0),
            turn("S2", 5.0, 5.9),
            turn("S1", 5.9, 6.2),
            turn("S2", 6.2, 12.0),
        ]

        let result = SpeakerTurnConsolidator.consolidate(turns)
        XCTAssertEqual(result.islandsMerged, 1)
        XCTAssertEqual(result.turns.map(\.voiceLabel), ["S1", "S2"])
        XCTAssertEqual(result.turns[0].endTime, 5.0, accuracy: 1e-6)
        XCTAssertEqual(result.turns[1].startTime, 5.0, accuracy: 1e-6)
        XCTAssertEqual(result.turns[1].endTime, 12.0, accuracy: 1e-6)
    }

    func testCoalescingNeverMutatesEnrolledMeOrUnrelatedRemoteTurns() {
        let turns = [
            turn(PyannoteDiarizer.enrolledLabel, 0.0, 2.0),
            turn(PyannoteDiarizer.enrolledLabel, 2.05, 4.0),
            turn("S1", 5.0, 8.0),
            turn("S1", 8.05, 10.0),
            turn("S1", 12.0, 15.0),
            turn("S2", 15.05, 15.55),
            turn("S1", 15.6, 20.0),
        ]

        let result = SpeakerTurnConsolidator.consolidate(turns)
        XCTAssertEqual(result.islandsMerged, 1)
        XCTAssertEqual(
            result.turns.map(\.voiceLabel),
            [PyannoteDiarizer.enrolledLabel, PyannoteDiarizer.enrolledLabel, "S1", "S1", "S1"])
        XCTAssertEqual(result.turns[0].endTime, 2.0, accuracy: 1e-6)
        XCTAssertEqual(result.turns[1].startTime, 2.05, accuracy: 1e-6)
        XCTAssertEqual(result.turns[2].endTime, 8.0, accuracy: 1e-6)
        XCTAssertEqual(result.turns[3].startTime, 8.05, accuracy: 1e-6)
        XCTAssertEqual(result.turns[4].startTime, 12.0, accuracy: 1e-6)
        XCTAssertEqual(result.turns[4].endTime, 20.0, accuracy: 1e-6)
    }
}
