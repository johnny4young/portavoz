import ApplicationKit
import Foundation
import PortavozCore

extension AppServices {
    static let seedAutoMergedVoiceArgument = "-seed-auto-merged-voice"

    /// Remote voices added to the seeded meeting for cast fixtures.
    func seedExtraVoicesIfRequested(meetingID: MeetingID, startedAt: Date) async {
        await seedManyVoicesIfRequested(meetingID: meetingID)
        await seedKnownSpeakerNamesIfRequested(before: startedAt)
        await seedVoiceFragmentIfRequested(meetingID: meetingID)
        await seedAutoMergedVoiceIfRequested(meetingID: meetingID)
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

    /// Ana's short replies already folded into `S1` with durable auto-merge provenance.
    private func seedAutoMergedVoiceIfRequested(meetingID: MeetingID) async {
        guard usesTemporaryMeetingStore,
              ProcessInfo.processInfo.arguments.contains(Self.seedAutoMergedVoiceArgument),
              let detail = try? await QueryMeetingLibrary.local(store: store).detail(meetingID),
              let primary = detail.speakers.first(where: { $0.label == "S1" })
        else { return }
        let fragment: Speaker
        if let existing = detail.speakers.first(where: { $0.label == "S2" }) {
            fragment = existing
        } else {
            fragment = Speaker(meetingID: meetingID, label: "S2")
            try? await store.save([fragment])
        }
        try? await store.save([230.0, 240.0, 250.0].map {
            TranscriptSegment(
                meetingID: meetingID, speakerID: fragment.id, channel: .system,
                text: "Okay, sure.", startTime: $0, endTime: $0 + 2, isFinal: true)
        })
        let merged = try? await makeVoiceMerger().execute(
            .init(meetingID: meetingID, action: .merge(voice: fragment.id, into: primary.id)))
        if (merged ?? 0) > 0 {
            try? await store.recordAutoMergedVoice(
                meetingID: meetingID, voiceID: fragment.id, intoID: primary.id)
        }
    }
}
