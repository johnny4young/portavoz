import Foundation
import PortavozCore

extension AppServices {
    /// Ten more remote voices (two unnamed) so the meeting has twelve and the
    /// cast folds six of them into "Others · 6".
    func seedManyVoicesIfRequested(meetingID: MeetingID) async {
        guard ProcessInfo.processInfo.arguments.contains("-seed-many-voices") else { return }
        let voices: [(name: String?, seconds: TimeInterval)] = [
            ("Marta", 30), ("Diego", 26), ("Ilarion", 22), ("Nora", 18), ("Carla", 14),
            ("Elena", 4.5), ("Bruno", 4), (nil, 3.5), ("Pablo", 3), (nil, 2.5)
        ]
        var start: TimeInterval = 230
        var speakers: [Speaker] = []
        var segments: [TranscriptSegment] = []
        for (index, voice) in voices.enumerated() {
            let speaker = Speaker(meetingID: meetingID, label: "S\(index + 2)", displayName: voice.name)
            speakers.append(speaker)
            segments.append(TranscriptSegment(
                meetingID: meetingID, speakerID: speaker.id, channel: .system,
                text: "Turno de prueba \(index + 2).",
                startTime: start, endTime: start + voice.seconds, isFinal: true))
            start += voice.seconds + 1
        }
        try? await store.save(speakers)
        try? await store.save(segments)
    }

    /// An earlier meeting whose voice carries a name the rename sheet offers.
    func seedKnownSpeakerNamesIfRequested(before date: Date) async {
        guard ProcessInfo.processInfo.arguments.contains("-seed-known-speaker-names") else { return }
        let earlier = Meeting(
            title: "Planning", startedAt: date.addingTimeInterval(-86_400),
            endedAt: date.addingTimeInterval(-84_600), language: "es")
        try? await store.save(earlier)
        try? await store.save([Speaker(meetingID: earlier.id, label: "S1", displayName: "Alejandro Gonzalez")])
    }
}
