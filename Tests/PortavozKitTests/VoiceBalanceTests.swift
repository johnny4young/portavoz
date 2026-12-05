import PortavozCore
import StorageKit
import XCTest

final class VoiceBalanceTests: XCTestCase {
    private var store: MeetingStore!

    override func setUpWithError() throws {
        store = try MeetingStore.inMemory()
    }

    /// Seeds one meeting: Me speaks 6 s, Marta 3 s, an unnamed S1 1 s.
    private func seed() async throws -> Meeting {
        let meeting = Meeting(title: "Sprint demo", startedAt: Date())
        try await store.save(meeting)
        let me = Speaker(meetingID: meeting.id, label: "Me", isMe: true)
        var marta = Speaker(meetingID: meeting.id, label: "S2")
        marta.displayName = "Marta"
        let s1 = Speaker(meetingID: meeting.id, label: "S1")
        try await store.save([me, marta, s1])
        try await store.save([
            TranscriptSegment(
                meetingID: meeting.id, speakerID: me.id, channel: .microphone,
                text: "hi", startTime: 0, endTime: 6, isFinal: true),
            TranscriptSegment(
                meetingID: meeting.id, speakerID: marta.id, channel: .system,
                text: "hola", startTime: 6, endTime: 9, isFinal: true),
            TranscriptSegment(
                meetingID: meeting.id, speakerID: s1.id, channel: .system,
                text: "sí", startTime: 9, endTime: 10, isFinal: true),
        ])
        return meeting
    }

    func testVoiceBalanceSplitsYouVsNamedPeople() async throws {
        _ = try await seed()  // Me 6 s, Marta 3 s (named), S1 1 s (unnamed)
        let balance = try await store.voiceBalance()

        XCTAssertTrue(balance.hasData)
        // Your share of ALL attributed speech: 6 / (6+3+1).
        XCTAssertEqual(balance.myOverallShare, 0.6, accuracy: 0.0001)
        // Only named, non-me people surface — Marta, not the unnamed S1.
        XCTAssertEqual(balance.participants.count, 1)
        let marta = try XCTUnwrap(balance.participants.first)
        XCTAssertEqual(marta.name, "Marta")
        XCTAssertEqual(marta.meetings, 1)
        XCTAssertEqual(marta.theirSeconds, 3, accuracy: 0.0001)
        // With Marta you dominate: 6 / (6 + 3).
        XCTAssertEqual(marta.myShareWithThem, 6.0 / 9.0, accuracy: 0.0001)
    }

    /// Diarization can split one person into two voices that both get linked
    /// to the same name; that is still one shared meeting.
    func testTwoVoicesWithOneNameCountTheMeetingOnce() async throws {
        let meeting = Meeting(title: "Split voice", startedAt: Date())
        try await store.save(meeting)
        let me = Speaker(meetingID: meeting.id, label: "Me", isMe: true)
        var first = Speaker(meetingID: meeting.id, label: "S1")
        first.displayName = "Ana"
        var second = Speaker(meetingID: meeting.id, label: "S2")
        second.displayName = "ana "
        try await store.save([me, first, second])
        try await store.save([
            TranscriptSegment(
                meetingID: meeting.id, speakerID: me.id, channel: .microphone,
                text: "hi", startTime: 0, endTime: 4, isFinal: true),
            TranscriptSegment(
                meetingID: meeting.id, speakerID: first.id, channel: .system,
                text: "hola", startTime: 4, endTime: 7, isFinal: true),
            TranscriptSegment(
                meetingID: meeting.id, speakerID: second.id, channel: .system,
                text: "sí", startTime: 7, endTime: 10, isFinal: true),
        ])

        let balance = try await store.voiceBalance()
        let ana = try XCTUnwrap(balance.participants.first)
        XCTAssertEqual(balance.participants.count, 1)
        XCTAssertEqual(ana.meetings, 1)
        XCTAssertEqual(ana.theirSeconds, 6, accuracy: 0.0001)
        XCTAssertEqual(ana.myShareWithThem, 4.0 / 10.0, accuracy: 0.0001)
    }

    func testEqualTalkTimeOrdersParticipantsByName() async throws {
        let meeting = Meeting(title: "Tie", startedAt: Date())
        try await store.save(meeting)
        let names = ["Zoe", "Bea", "Mia", "Ana", "Lia"]
        let speakers = names.enumerated().map { index, name in
            var speaker = Speaker(meetingID: meeting.id, label: "S\(index)")
            speaker.displayName = name
            return speaker
        }
        try await store.save(speakers)
        try await store.save(speakers.enumerated().map { index, speaker in
            TranscriptSegment(
                meetingID: meeting.id, speakerID: speaker.id, channel: .system,
                text: "hola", startTime: Double(index) * 2, endTime: Double(index) * 2 + 2,
                isFinal: true)
        })

        let balance = try await store.voiceBalance()
        XCTAssertEqual(balance.participants.map(\.name), ["Ana", "Bea", "Lia", "Mia", "Zoe"])
    }

    func testDeleteAndRestoreRemoveAndReturnVoiceAggregates() async throws {
        let meeting = try await seed()
        let beforeBalance = try await store.voiceBalance()

        try await store.delete(meeting.id)
        let deletedBalance = try await store.voiceBalance()
        XCTAssertFalse(deletedBalance.hasData)
        XCTAssertTrue(deletedBalance.participants.isEmpty)

        try await store.restore(meeting.id)
        let restoredBalance = try await store.voiceBalance()
        XCTAssertEqual(restoredBalance, beforeBalance)
    }

    func testVoiceBalanceEmptyWhenNoAttributedSpeech() async throws {
        let balance = try await store.voiceBalance()
        XCTAssertFalse(balance.hasData)
        XCTAssertTrue(balance.participants.isEmpty)
    }
}
