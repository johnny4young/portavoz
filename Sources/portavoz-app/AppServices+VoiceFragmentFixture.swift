import Foundation
import PortavozCore

extension AppServices {
    /// Remote voices added to the seeded meeting for cast fixtures.
    func seedExtraVoicesIfRequested(meetingID: MeetingID, startedAt: Date) async {
        await seedManyVoicesIfRequested(meetingID: meetingID)
        await seedKnownSpeakerNamesIfRequested(before: startedAt)
        await seedVoiceFragmentIfRequested(meetingID: meetingID)
    }

    /// Ana's short replies split into their own unnamed voice.
    private func seedVoiceFragmentIfRequested(meetingID: MeetingID) async {
        guard ProcessInfo.processInfo.arguments.contains(MeetingVoiceFragmentFixture.argument) else { return }
        let fragment = Speaker(meetingID: meetingID, label: "S2")
        try? await store.save([fragment])
        try? await store.save([230.0, 240.0, 250.0].map {
            TranscriptSegment(
                meetingID: meetingID, speakerID: fragment.id, channel: .system,
                text: "Okay, sure.", startTime: $0, endTime: $0 + 2, isFinal: true)
        })
    }
}
