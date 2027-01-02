import Foundation
import PortavozCore
import TranscriptionKit
import XCTest

final class MicBleedFilterShortUtteranceTests: XCTestCase {
    private let meetingID = MeetingID()

    private func segment(
        _ text: String,
        channel: AudioChannel,
        start: TimeInterval,
        end: TimeInterval
    ) -> TranscriptSegment {
        TranscriptSegment(
            meetingID: meetingID,
            speakerID: nil,
            channel: channel,
            text: text,
            startTime: start,
            endTime: end,
            isFinal: true)
    }

    func testAFigureRepeatedFromTheRemoteSideIsBleed() {
        let system = [
            segment("We ship in 2027.", channel: .system, start: 10, end: 13),
            segment("Call 555 0199 now", channel: .system, start: 20, end: 23),
            segment("It costs $1,500,000", channel: .system, start: 30, end: 33),
        ]
        let echoes = [
            segment("2027.", channel: .microphone, start: 12, end: 13),
            segment("555 0199", channel: .microphone, start: 21, end: 22),
            segment("$1.500.000", channel: .microphone, start: 32, end: 33),
        ]
        XCTAssertTrue(MicBleedFilter.filter(microphone: echoes, system: system).isEmpty)

        let replies = [
            segment("1", channel: .microphone, start: 32, end: 33),
            segment("2028.", channel: .microphone, start: 12, end: 13),
            segment("2027.", channel: .microphone, start: 14, end: 15),
        ]
        XCTAssertEqual(
            MicBleedFilter.filter(microphone: replies, system: system).map(\.id), replies.map(\.id))
    }

    func testShortOriginalRepliesSurviveScatteredSystemWords() {
        let system = [
            segment(
                "Yes, I think we should probably agree on Friday after lunch",
                channel: .system, start: 10, end: 15),
            segment(
                "Sí, creo que deberíamos ponernos de acuerdo mañana temprano",
                channel: .system, start: 20, end: 25),
            segment(
                "No, I doubt we ever said we can't ship the patch",
                channel: .system, start: 30, end: 35),
        ]
        let mic = [
            segment("Yes, I agree", channel: .microphone, start: 12, end: 13),
            segment("Sí, de acuerdo", channel: .microphone, start: 22, end: 23),
            segment("No, we can't", channel: .microphone, start: 32, end: 33),
        ]

        let kept = MicBleedFilter.filter(microphone: mic, system: system)
        XCTAssertEqual(kept.map(\.id), mic.map(\.id))
    }

    func testFourWordOriginalReplySurvivesScatteredSystemWords() {
        let system = [
            segment(
                "Yes, I really think we should totally agree after testing",
                channel: .system, start: 10, end: 15)
        ]
        let mic = [
            segment("Yes, I totally agree", channel: .microphone, start: 12, end: 13.4)
        ]

        let kept = MicBleedFilter.filter(microphone: mic, system: system)
        XCTAssertEqual(kept.map(\.id), mic.map(\.id))
    }

    func testShortEchoSplitAcrossAdjacentSystemRowsIsStillDropped() {
        let system = [
            segment("we updated all", channel: .system, start: 10, end: 11.2),
            segment("of the node", channel: .system, start: 11.2, end: 12.5),
        ]
        let mic = [
            segment("updated all of the", channel: .microphone, start: 10.3, end: 12.1)
        ]

        XCTAssertTrue(MicBleedFilter.filter(microphone: mic, system: system).isEmpty)
    }

    func testThreeWordEchoWithOneInsertedRemoteWordIsDropped() {
        let system = [
            segment("we updated all the node IDs", channel: .system, start: 10, end: 13)
        ]
        let mic = [
            segment("updated all node", channel: .microphone, start: 10.5, end: 12)
        ]

        XCTAssertTrue(MicBleedFilter.filter(microphone: mic, system: system).isEmpty)
    }

    func testFiveWordBroadContainmentFallbackRemainsActive() {
        let system = [
            segment(
                "we updated all of the node asset IDs based on the spreadsheets",
                channel: .system, start: 100, end: 106)
        ]
        let mic = [
            segment(
                "updated all node asset IDs spreadsheets",
                channel: .microphone, start: 101, end: 105)
        ]

        XCTAssertTrue(MicBleedFilter.filter(microphone: mic, system: system).isEmpty)
    }

    func testExactLCSCatchesEchoWhenEarlierWordRepeatsLateInWindow() {
        let system = [
            segment("deploy is ready for the release", channel: .system, start: 10, end: 13),
            segment("is it good", channel: .system, start: 20, end: 22),
        ]
        let mic = [
            segment("the deploy is ready", channel: .microphone, start: 10.2, end: 12.8),
            segment("it is it good", channel: .microphone, start: 20.1, end: 21.9),
        ]

        XCTAssertTrue(MicBleedFilter.filter(microphone: mic, system: system).isEmpty)
    }

    func testContractionsDoNotCollideWithDistinctWords() {
        let system = [
            segment("hope you feel well check the id today", channel: .system, start: 10, end: 14)
        ]
        let mic = [
            segment("we'll check I'd", channel: .microphone, start: 10.5, end: 12.5)
        ]

        XCTAssertEqual(MicBleedFilter.filter(microphone: mic, system: system).map(\.id), mic.map(\.id))
    }

    func testAContractionAndItsBareWordMatchAsBleed() {
        let system = [segment("we'll ship tomorrow", channel: .system, start: 10, end: 12)]
        let mic = [segment("we ship tomorrow", channel: .microphone, start: 10.2, end: 12)]

        XCTAssertTrue(MicBleedFilter.filter(microphone: mic, system: system).isEmpty)
    }

    func testElisionsAndNamesWithApostrophesStayWhole() {
        for (remote, mine) in [("C'est l'idée", "C'est l'heure"), ("Ask O'Neill", "Ask O'Brien")] {
            let system = [segment(remote, channel: .system, start: 10, end: 11)]
            let mic = [segment(mine, channel: .microphone, start: 10, end: 11)]

            XCTAssertEqual(
                MicBleedFilter.filter(microphone: mic, system: system).map(\.id), mic.map(\.id), mine)
        }
    }

    func testPauseSeparatedSystemSegmentsDoNotFabricateSyntheticBigram() {
        let system = [
            segment("actually I think", channel: .system, start: 10.0, end: 10.8),
            segment("so too much", channel: .system, start: 12.5, end: 13.5),
        ]
        let mic = [
            segment("I think so too", channel: .microphone, start: 11.0, end: 12.2)
        ]

        XCTAssertEqual(MicBleedFilter.filter(microphone: mic, system: system).map(\.id), mic.map(\.id))
    }

    func testNonFiniteTimestampsFailSafeWithoutTrapping() {
        let system = [
            segment("valid system text here", channel: .system, start: .nan, end: 12),
            segment("we updated all of it", channel: .system, start: 10, end: 12),
        ]
        let mic = [
            segment("valid system text", channel: .microphone, start: 10, end: 11),
            segment("we updated all", channel: .microphone, start: .nan, end: 11),
        ]

        XCTAssertEqual(MicBleedFilter.filter(microphone: mic, system: system).count, 2)
    }
}
