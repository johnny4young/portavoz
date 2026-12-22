import ApplicationKit
import Foundation
import PortavozCore
import StorageKit
import XCTest

@testable import portavoz_app

@MainActor
final class PostMeetingMarkdownTests: XCTestCase {
    func testTheShortcutReadsTheMergedVoiceAsOnePerson() async throws {
        let store = try MeetingStore.inMemory()
        let meeting = Meeting(title: "1:1", startedAt: Date(timeIntervalSince1970: 1_000))
        let me = Speaker(meetingID: meeting.id, label: "Me", isMe: true)
        let ana = Speaker(meetingID: meeting.id, label: "S1", displayName: "Ana")
        let fragment = Speaker(meetingID: meeting.id, label: "S2")
        try await store.save(meeting)
        try await store.save([me, ana, fragment])
        try await store.save([me, ana, fragment].enumerated().map { index, speaker in
            TranscriptSegment(
                meetingID: meeting.id, speakerID: speaker.id, channel: speaker.isMe ? .microphone : .system,
                text: "Line \(index).", startTime: Double(index) * 10, endTime: Double(index) * 10 + 5, isFinal: true)
        })

        let before = try await AppPostCaptureProcessingCapabilities.postMeetingMarkdown(for: meeting.id, store: store)
        XCTAssertTrue(try XCTUnwrap(before).contains("3 speaker(s)"))

        let merged = try await AutoMergeMeetingVoices(store: store, sourceDeviceID: UUID())
            .execute([fragment.id], into: ana.id, in: meeting.id)
        XCTAssertEqual(merged, 1)
        let after = try await AppPostCaptureProcessingCapabilities.postMeetingMarkdown(for: meeting.id, store: store)

        let markdown = try XCTUnwrap(after)
        XCTAssertTrue(markdown.contains("2 speaker(s)"), markdown)
        XCTAssertFalse(markdown.contains("S2"), markdown)
        XCTAssertTrue(markdown.contains("Line 2."))
    }
}
