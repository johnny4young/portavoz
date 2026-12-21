import PortavozCore
import XCTest

@testable import ApplicationKit

final class MeetingVoiceTableTests: XCTestCase {
    private let meeting = MeetingID()

    func testRowsFollowTheCastByTalkShareWithTheirOwnTurns() {
        let me = Speaker(meetingID: meeting, label: "Me", isMe: true)
        let marta = Speaker(meetingID: meeting, label: "S1", displayName: "Marta")
        let silent = Speaker(meetingID: meeting, label: "S2")
        let segments = [
            segment(marta.id, 0, 4),
            segment(me.id, 14.1, 14.3),
            segment(me.id, 40, 42),
            segment(marta.id, 30, 36),
            segment(nil, 40, 41)
        ]
        let cast = VoiceCast(speakers: [me, marta, silent], lines: segments)

        let table = MeetingVoiceTable(cast: cast, lines: segments, meetingLength: 60)

        XCTAssertEqual(table.rows.map(\.speakerID), [marta.id, me.id], "a voice that never spoke has no row")
        XCTAssertTrue(table.others.isEmpty)
        XCTAssertEqual(table.rows.last?.turns, [14.1...14.3, 40...42], "turns come sorted by start")
        XCTAssertEqual(table.rows.first?.voice.talkSeconds, 10)
        XCTAssertEqual(table.duration, 60)
    }

    func testTwelveVoicesKeepSixRowsAndFoldTheRestByTalkShare() {
        let me = Speaker(meetingID: meeting, label: "Me", isMe: true)
        let remotes = (1...11).map { Speaker(meetingID: meeting, label: "S\($0)", displayName: "Voice \($0)") }
        var start: TimeInterval = 0
        var segments = [segment(me.id, 0, 1)]
        for (index, speaker) in remotes.enumerated() {
            start += 10
            segments.append(segment(speaker.id, start, start + Double(20 - index)))
        }
        let cast = VoiceCast(speakers: [me] + remotes, lines: segments)

        let table = MeetingVoiceTable(cast: cast, lines: segments)

        XCTAssertEqual(table.rows.count, 6)
        XCTAssertEqual(table.others.map(\.speakerID), Array(remotes.suffix(6).map(\.id)))
        XCTAssertEqual(table.count, 12)
        XCTAssertEqual(table.othersShare, table.others.map(\.voice.share).reduce(0, +), accuracy: 1e-9)
        XCTAssertEqual(table.othersTalkSeconds, 15 + 14 + 13 + 12 + 11 + 10)
        XCTAssertTrue(table.others.allSatisfy { $0.voice.tint == .grey })
        XCTAssertEqual(table.duration, 120, "the axis stretches to the last turn without a length")
    }

    func testAClickOnTheStripPicksTheTurnDrawnClosestToIt() throws {
        let marta = Speaker(meetingID: meeting, label: "S1", displayName: "Marta")
        let luis = Speaker(meetingID: meeting, label: "S2", displayName: "Luis")
        let segments = [
            segment(marta.id, 0, 10), segment(luis.id, 20, 30), segment(marta.id, 50, 60),
            segment(luis.id, 70, 80), segment(marta.id, 90, 100)
        ]
        let table = MeetingVoiceTable(
            cast: VoiceCast(speakers: [marta, luis], lines: segments), lines: segments, meetingLength: 100)
        let row = try XCTUnwrap(table.rows.first { $0.speakerID == marta.id })
        let axis = table.axis(playback: nil)

        XCTAssertEqual(row.turn(nearest: 0.55, on: axis), 50, "inside a turn")
        XCTAssertEqual(row.turn(nearest: 0.3, on: axis), 0, "between turns, the nearer edge wins")
        XCTAssertEqual(row.turn(nearest: 0.8, on: axis), 90)
        XCTAssertEqual(row.turn(nearest: 1, on: axis), 90)
    }

    func testRowsShareThePlayersAxisOnceAudioIsPrepared() {
        let marta = Speaker(meetingID: meeting, label: "S1", displayName: "Marta")
        let segments = [segment(marta.id, 0, 10), segment(marta.id, 100, 110)]
        let table = MeetingVoiceTable(
            cast: VoiceCast(speakers: [marta], lines: segments), lines: segments, meetingLength: 220)
        let timeline = PlaybackTimeline(duration: 110, speech: segments.map { $0.startTime...$0.endTime })

        XCTAssertEqual(table.axis(playback: nil).fraction(at: 110), 0.5, accuracy: 1e-9)
        XCTAssertEqual(table.axis(playback: nil).fraction(at: 500), 1, "a time past the axis stays on it")
        XCTAssertEqual(
            table.axis(playback: timeline).fraction(at: 100), timeline.fraction(at: 100),
            "with audio a turn sits where the player draws it, past shortened silences")
        XCTAssertLessThan(timeline.fraction(at: 100), 100 / 110, "the long pause is drawn short")
        XCTAssertEqual(table.axis(playback: timeline).fraction(at: 110), 1)
        let shortTail = PlaybackTimeline(duration: 109.5, speech: [0...10, 100...109.5])
        XCTAssertEqual(
            table.axis(playback: shortTail), .playback(shortTail),
            "a transcript a moment past the audio's end still sits on the player's axis")
        let clipped = PlaybackTimeline(duration: 6, speech: [0...6])
        XCTAssertEqual(
            table.axis(playback: clipped), .meeting(220),
            "turns past the end of the audio keep the meeting's axis instead of vanishing")
    }

    func testSteppingWalksTheTurnsAndWrapsToTheFirst() throws {
        let speaker = Speaker(meetingID: meeting, label: "S1", displayName: "Nora")
        let other = Speaker(meetingID: meeting, label: "S2", displayName: "Ilarion")
        let segments = [
            segment(speaker.id, 5, 8), segment(other.id, 10, 12), segment(speaker.id, 20, 25),
            segment(other.id, 30, 32), segment(speaker.id, 40, 42)
        ]
        let table = MeetingVoiceTable(
            cast: VoiceCast(speakers: [speaker, other], lines: segments), lines: segments)
        let row = try XCTUnwrap(table.rows.first { $0.speakerID == speaker.id })

        XCTAssertEqual(row.nextTurn(after: -.infinity), 5)
        XCTAssertEqual(row.nextTurn(after: 5), 20, "standing on a turn moves to the next one")
        XCTAssertEqual(row.nextTurn(after: 19.6), 20, "paused just before a turn, the click plays it")
        XCTAssertEqual(row.nextTurn(after: 19.95), 40, "a seek that landed a frame short of a turn is on it")
        XCTAssertEqual(row.nextTurn(after: 20.2), 40)
        XCTAssertEqual(row.nextTurn(after: 41), 5, "after the last turn it wraps")
    }

    func testConsecutiveSegmentsOfOneVoiceAreOneTurnUntilSomeoneElseSpeaks() throws {
        let marta = Speaker(meetingID: meeting, label: "S1", displayName: "Marta")
        let bruno = Speaker(meetingID: meeting, label: "S2", displayName: "Bruno")
        let segments = [
            segment(marta.id, 0, 5), segment(marta.id, 5.5, 9), segment(nil, 9, 10), segment(marta.id, 10, 12),
            segment(bruno.id, 12, 15), segment(marta.id, 15, 18)
        ]
        let table = MeetingVoiceTable(
            cast: VoiceCast(speakers: [marta, bruno], lines: segments), lines: segments)
        let row = try XCTUnwrap(table.rows.first { $0.speakerID == marta.id })

        XCTAssertEqual(row.turns, [0...12, 15...18], "a monologue split into sentences is one turn")
        XCTAssertEqual(row.nextTurn(after: 1), 15, "the next click skips to after Bruno")
    }

    func testYourShortBackchannelKeepsTheRemoteTurnWhole() throws {
        let me = Speaker(meetingID: meeting, label: "Me", isMe: true)
        let marta = Speaker(meetingID: meeting, label: "S1", displayName: "Marta")
        let segments = [segment(marta.id, 0, 5), segment(me.id, 5.1, 5.6), segment(marta.id, 5.8, 9)]
        let table = MeetingVoiceTable(
            cast: VoiceCast(speakers: [me, marta], lines: segments), lines: segments)

        XCTAssertEqual(table.rows.first { $0.speakerID == marta.id }?.turns, [0...9])
    }

    func testAMeetingWithoutAttributedSpeechHasNoRows() {
        let table = MeetingVoiceTable(
            cast: VoiceCast(members: [], ordering: .talkShare), lines: [segment(nil, 0, 3)])

        XCTAssertTrue(table.isEmpty)
        XCTAssertEqual(table.duration, 0)
    }

    private func segment(_ speaker: SpeakerID?, _ start: TimeInterval, _ end: TimeInterval) -> TranscriptSegment {
        TranscriptSegment(
            meetingID: meeting, speakerID: speaker, channel: .system, text: "x",
            startTime: start, endTime: end, isFinal: true)
    }
}
