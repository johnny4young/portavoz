import PortavozCore
import XCTest

@testable import portavoz_app
import PortavozFeatureKit

final class TodaySpeakerRenameTests: XCTestCase {
    func testUnnamedSpeakerSelectionPrefersSaidByFallsBackToOwnerAndSkipsNamedOrMe() {
        let s1 = SpeakerID()
        let s2 = SpeakerID()
        let me = OpenItemSource.Voice(speakerID: SpeakerID(), isMe: true, label: "Me", displayName: nil)
        let named = OpenItemSource.Voice(speakerID: s1, isMe: false, label: "S1", displayName: "Ana")
        let unnamed1 = OpenItemSource.Voice(speakerID: s1, isMe: false, label: "S1", displayName: nil)
        let unnamed2 = OpenItemSource.Voice(speakerID: s2, isMe: false, label: "S2", displayName: "   ")
        let personOnly = OpenItemSource.Voice(speakerID: nil, isMe: false, label: "S3", displayName: nil)

        XCTAssertEqual(
            HomeYoursToDo.unnamedSpeaker(
                in: OpenItemSource(saidBy: unnamed1, time: 10, owner: unnamed2, dueAt: nil)),
            unnamed1)
        XCTAssertEqual(
            HomeYoursToDo.unnamedSpeaker(
                in: OpenItemSource(saidBy: me, time: 10, owner: unnamed2, dueAt: nil)),
            unnamed2)
        XCTAssertNil(
            HomeYoursToDo.unnamedSpeaker(
                in: OpenItemSource(saidBy: named, time: 10, owner: me, dueAt: nil)))
        XCTAssertNil(
            HomeYoursToDo.unnamedSpeaker(
                in: OpenItemSource(saidBy: personOnly, time: 10, owner: nil, dueAt: nil)))
    }

    func testPrioritizedCandidatesPutCalendarFirstDeduplicateAndExcludeOwnerAndTaken() {
        let candidates = TodaySpeakerRenameCandidates.prioritized(
            calendar: ["Johnny Young", "Reinaldo", "José", "Ana"],
            remembered: ["Jose", "Carlos", "Elena", "Marta", "Luis", "Sofía"],
            takenNames: ["Ana"],
            ownerName: "Johnny Young",
            limit: 5)

        XCTAssertEqual(candidates, ["Reinaldo", "José", "Carlos", "Elena", "Marta"])
    }
}
