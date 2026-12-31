import Foundation
import PortavozCore

extension AppServices {
    /// Seeds one current-week meeting and one old meeting when `-seed-ask-dates` is passed.
    /// Previous month is deliberately left empty for empty-range UI checks.
    func seedAskDatesIfRequested() async {
        guard usesTemporaryMeetingStore,
              ProcessInfo.processInfo.arguments.contains("-seed-ask-dates")
        else { return }

        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        let currentStart = calendar.date(byAdding: .hour, value: 10, to: today) ?? today
        let oldStart = calendar.date(byAdding: .day, value: -120, to: today) ?? today

        let currentMeeting = Meeting(
            id: MeetingID(rawValue: UUID(uuidString: "57100000-0000-4000-8000-000000000001")!),
            title: "Weekly Sprint Sync",
            startedAt: currentStart,
            endedAt: currentStart.addingTimeInterval(1_800),
            language: "en")
        let oldMeeting = Meeting(
            id: MeetingID(rawValue: UUID(uuidString: "57100000-0000-4000-8000-000000000002")!),
            title: "Q2 Roadmap Archive",
            startedAt: oldStart,
            endedAt: oldStart.addingTimeInterval(1_800),
            language: "en")

        do {
            try await store.save(currentMeeting)
            try await store.save(oldMeeting)

            let currentSpeaker = Speaker(meetingID: currentMeeting.id, label: "Me", isMe: true)
            let oldSpeaker = Speaker(meetingID: oldMeeting.id, label: "Me", isMe: true)
            try await store.save([currentSpeaker, oldSpeaker])

            try await store.save([
                TranscriptSegment(
                    id: UUID(uuidString: "57100000-0000-4000-8000-000000000101")!,
                    meetingID: currentMeeting.id,
                    speakerID: currentSpeaker.id,
                    channel: .microphone,
                    text: "I commit to shipping the onboarding checklist by Friday.",
                    startTime: 12,
                    endTime: 24,
                    isFinal: true),
                TranscriptSegment(
                    id: UUID(uuidString: "57100000-0000-4000-8000-000000000201")!,
                    meetingID: oldMeeting.id,
                    speakerID: oldSpeaker.id,
                    channel: .microphone,
                    text: "I commit to updating the archived pricing deck.",
                    startTime: 40,
                    endTime: 55,
                    isFinal: true)
            ])
        } catch {
            assertionFailure("Could not seed Ask date fixture: \(error)")
        }
    }
}
