import Foundation
import PortavozCore
import XCTest

final class OpenItemAttributionTests: XCTestCase {
    private let meetingID = MeetingID()
    private lazy var me = Speaker(meetingID: meetingID, label: "Me", isMe: true)
    private lazy var ana = Speaker(meetingID: meetingID, label: "S1", displayName: "Ana", personID: PersonID())
    private lazy var guest = Speaker(meetingID: meetingID, label: "S2", displayName: "Luis")
    private lazy var voices = Dictionary(uniqueKeysWithValues: [me, ana, guest].map { ($0.id, OpenItemSource.Voice($0)) })

    private func line(_ speaker: Speaker, heard: Speaker? = nil) -> OpenItemSource.EvidenceLine {
        OpenItemSource.EvidenceLine(storedSpeaker: speaker.id, heardSpeaker: (heard ?? speaker).id, start: 12)
    }

    func testAProposalNamesItsOwnerOnlyWhenTheVoiceIsLinkedToAPerson() {
        let linked = OpenItemSource.attributing(
            proposedOwner: ana.id, line: line(guest), confirmation: nil, voices: voices)
        XCTAssertEqual(linked.owner?.displayName, "Ana")
        XCTAssertFalse(linked.ownerSaidIt)

        for unlinked in [guest, me] {
            let source = OpenItemSource.attributing(
                proposedOwner: unlinked.id, line: line(ana), confirmation: nil, voices: voices)
            XCTAssertNil(source.owner, "confirming would preload Unassigned, so the card names no owner")
            XCTAssertEqual(source.saidBy?.displayName, "Ana")
            XCTAssertEqual(source.time, 12)
        }
    }

    func testAConfirmedPersonWhoIsNotASpeakerStillOwnsTheItem() {
        let outsider = PersonID()
        let source = OpenItemSource.attributing(
            proposedOwner: guest.id, line: line(guest),
            confirmation: .init(assignee: .person(outsider), assigneeName: "Carla", dueAt: nil),
            voices: voices)
        XCTAssertEqual(source.owner?.displayName, "Carla")
        XCTAssertEqual(source.owner?.personID, outsider)
        XCTAssertNil(source.owner?.speakerID)
        XCTAssertFalse(source.ownerSaidIt, "Luis asked, Carla owns it")
    }

    func testAConfirmedPersonKeepsTheirNameAndTheirVoicesTint() {
        let due = Date(timeIntervalSince1970: 1_800_000_000)
        let source = OpenItemSource.attributing(
            proposedOwner: nil, line: line(ana),
            confirmation: .init(assignee: .person(ana.personID!), assigneeName: "Ana María", dueAt: due),
            voices: voices)
        XCTAssertEqual(source.owner?.displayName, "Ana María", "the person's name, as Radar shows it")
        XCTAssertEqual(source.owner?.speakerID, ana.id)
        XCTAssertTrue(source.ownerSaidIt)
        XCTAssertEqual(source.dueAt, due)
    }

    func testAConfirmedPersonWhoSpokeElsewhereKeepsTheirVoicesTint() {
        let source = OpenItemSource.attributing(
            proposedOwner: guest.id, line: line(guest),
            confirmation: .init(assignee: .person(ana.personID!), assigneeName: "Ana", dueAt: nil),
            voices: voices)
        XCTAssertEqual(source.owner?.speakerID, ana.id, "Ana spoke later in the meeting")
    }

    func testAConfirmedAssigneeWinsOverTheProposal() {
        let mine = OpenItemSource.attributing(
            proposedOwner: ana.id, line: line(ana),
            confirmation: .init(assignee: .me, assigneeName: nil, dueAt: nil), voices: voices)
        XCTAssertEqual(mine.owner?.isMe, true)
        XCTAssertFalse(mine.ownerSaidIt)

        let nobody = OpenItemSource.attributing(
            proposedOwner: ana.id, line: line(ana),
            confirmation: .init(assignee: .unassigned, assigneeName: nil, dueAt: nil), voices: voices)
        XCTAssertNil(nobody.owner)

        let removed = OpenItemSource.attributing(
            proposedOwner: ana.id, line: line(ana),
            confirmation: .init(assignee: .person(PersonID()), assigneeName: nil, dueAt: nil), voices: voices)
        XCTAssertNil(removed.owner, "a removed person owns nothing")
    }

    func testAnOwnerReadOffTheLineFollowsASpeakerFix() {
        let source = OpenItemSource.attributing(
            proposedOwner: guest.id, line: line(guest, heard: ana), confirmation: nil, voices: voices)
        XCTAssertEqual(source.saidBy?.displayName, "Ana")
        XCTAssertEqual(source.owner?.displayName, "Ana")

        let bare = OpenItemSource.attributing(proposedOwner: nil, line: nil, confirmation: nil, voices: voices)
        XCTAssertNil(bare.saidBy)
        XCTAssertNil(bare.time)
        XCTAssertNil(bare.owner)
    }
}
