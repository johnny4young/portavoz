import ApplicationKit
import Foundation
import PortavozCore
import XCTest

final class RefinedSpeakerNameCarryOverTests: XCTestCase {
    private let meetingID = MeetingID()

    func testEachNamedVoiceGoesToTheNewVoiceThatMostlyOverlapsIt() {
        let ana = speaker("S1", name: "Ana", person: PersonID())
        let luis = speaker("S2", name: "Luis")
        let first = speaker("S1")
        let second = speaker("S2")

        let carried = carry(
            old: [ana, luis],
            oldSegments: [segment(ana, 0, 10), segment(luis, 10, 20)],
            new: [first, second],
            newSegments: [segment(first, 0.5, 9.5), segment(second, 10.2, 19)])

        XCTAssertEqual(carried.map(\.displayName), ["Ana", "Luis"])
        XCTAssertEqual(carried[0].personID, ana.personID)
        XCTAssertEqual(carried.map(\.id), [first.id, second.id])
    }

    func testAVoiceSplitInTwoNamesOnlyTheLargerHalf() {
        let ana = speaker("S1", name: "Ana")
        let larger = speaker("S1")
        let smaller = speaker("S2")

        let carried = carry(
            old: [ana],
            oldSegments: [segment(ana, 0, 20)],
            new: [larger, smaller],
            newSegments: [segment(larger, 0, 14), segment(smaller, 14, 20)])

        XCTAssertEqual(carried.map(\.displayName), ["Ana", nil])
    }

    func testAMergedVoiceBelowTheShareKeepsNoName() {
        let ana = speaker("S1", name: "Ana")
        let luis = speaker("S2", name: "Luis")
        let merged = speaker("S1")

        let carried = carry(
            old: [ana, luis],
            oldSegments: [segment(ana, 0, 10), segment(luis, 10, 20)],
            new: [merged],
            newSegments: [segment(merged, 0, 20)])

        XCTAssertNil(carried[0].displayName, "half of each voice is no evidence for either name")
    }

    func testTooLittleOverlapIsNoEvidence() {
        let ana = speaker("S1", name: "Ana")
        let brief = speaker("S1")

        let carried = carry(
            old: [ana],
            oldSegments: [segment(ana, 0, 1.5)],
            new: [brief],
            newSegments: [segment(brief, 0, 1.5)])

        XCTAssertNil(carried[0].displayName)
    }

    func testTheOwnersVoiceIsNeverRenamed() {
        let ana = speaker("S1", name: "Ana")
        let me = Speaker(meetingID: meetingID, label: "Me", isMe: true)

        let carried = carry(
            old: [ana],
            oldSegments: [segment(ana, 0, 10)],
            new: [me],
            newSegments: [segment(me, 0, 10)])

        XCTAssertNil(carried[0].displayName)
    }

    func testOverlappingRowsOfOneVoiceCountOnce() {
        let ana = speaker("S1", name: "Ana")
        let other = speaker("S2", name: "Luis")
        let voice = speaker("S1")

        let carried = carry(
            old: [ana, other],
            oldSegments: [segment(ana, 0, 6), segment(ana, 2, 6), segment(other, 6, 10)],
            new: [voice],
            newSegments: [segment(voice, 0, 6), segment(voice, 0, 6)])

        XCTAssertEqual(carried[0].displayName, "Ana")
    }

    private func carry(
        old: [Speaker],
        oldSegments: [TranscriptSegment],
        new: [Speaker],
        newSegments: [TranscriptSegment]
    ) -> [Speaker] {
        RefinedSpeakerNameCarryOver.carry(
            from: old, oldSegments: oldSegments, to: new, newSegments: newSegments)
    }

    private func speaker(_ label: String, name: String? = nil, person: PersonID? = nil) -> Speaker {
        Speaker(meetingID: meetingID, label: label, displayName: name, personID: person)
    }

    private func segment(_ speaker: Speaker, _ start: TimeInterval, _ end: TimeInterval) -> TranscriptSegment {
        TranscriptSegment(
            meetingID: meetingID,
            speakerID: speaker.id,
            channel: .system,
            text: "words",
            startTime: start,
            endTime: end,
            isFinal: true)
    }
}
