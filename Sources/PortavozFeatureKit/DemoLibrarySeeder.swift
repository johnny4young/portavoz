import AVFoundation
import Foundation
import PortavozCore
import StorageKit

/// Deterministic bilingual seed shared by macOS and iOS UI automation (`-seed-demo`)
/// and interactive tutorial flows (D732). Keeps audio synthesis, transcript, context,
/// companion cards, and core summary fixtures in one portable source of truth.
public enum DemoLibrarySeeder {
    public static let citedSegmentID = UUID(uuidString: "B5B00000-0000-4000-8000-000000000002")!
    public static let companionQuestionID = UUID(uuidString: "B5F00000-0000-4000-8000-000000000001")!
    public static let companionCardID = UUID(uuidString: "B5F00000-0000-4000-8000-000000000002")!
    public static let actionItemID = UUID(uuidString: "B5E00000-0000-4000-8000-000000000001")!
    public static let decisionObservationID = SummaryDecisionID(
        rawValue: UUID(uuidString: "B5D40000-0000-4000-8000-000000000001")!)
    public static let citedSegmentText = "El rollout del modelo queda para el viernes."

    public struct SeededDemoMeeting: Sendable {
        public let meeting: Meeting
        public let me: Speaker
        public let remote: Speaker
        public let audioDirectory: String?

        public init(meeting: Meeting, me: Speaker, remote: Speaker, audioDirectory: String?) {
            self.meeting = meeting
            self.me = me
            self.remote = remote
            self.audioDirectory = audioDirectory
        }
    }

    /// Seeds the base deterministic demo meeting (meeting row, speakers, bilingual
    /// transcript, context note, companion cards, and optional audio + summary).
    /// Returns `nil` when the store already contains meetings or persistence fails.
    @discardableResult
    public static func seedBaseDemo(
        into store: MeetingStore,
        audioRoot: URL,
        title: String = "Test meeting",
        unnamedRemoteSpeaker: Bool = false,
        includeSummary: Bool = true,
        includeAudio: Bool = true
    ) async -> SeededDemoMeeting? {
        guard let existing = try? await store.meetings(), existing.isEmpty else { return nil }

        let audioDirectory = includeAudio ? prepareSeedAudio(in: audioRoot) : nil
        let meeting = Meeting(
            title: title,
            startedAt: Date(timeIntervalSince1970: 1_700_000_000),
            endedAt: Date(timeIntervalSince1970: 1_700_001_800),
            language: "es",
            audioDirectory: audioDirectory)
        let me = Speaker(meetingID: meeting.id, label: "Me", isMe: true)
        let remote = Speaker(
            meetingID: meeting.id,
            label: "S1",
            displayName: unnamedRemoteSpeaker ? nil : "Ana")
        let segments = makeTranscript(
            meetingID: meeting.id,
            meID: me.id,
            remoteID: remote.id,
            citedSegmentID: citedSegmentID,
            companionQuestionID: companionQuestionID)

        do {
            try await store.save(meeting)
            try await store.save([me, remote])
            try await store.save(segments)
            try await store.save([ContextItem(
                meetingID: meeting.id,
                kind: .note,
                content: "revisar budget Q3",
                timestamp: 12)])
            try await store.save(
                makeCompanionCards(
                    questionSegmentID: companionQuestionID,
                    answerSegmentID: citedSegmentID),
                for: meeting.id)
            if includeSummary {
                _ = try await store.saveSummary(
                    makeBaseSummary(meetingID: meeting.id, ownerID: remote.id))
            }
        } catch {
            return nil
        }

        return SeededDemoMeeting(
            meeting: meeting,
            me: me,
            remote: remote,
            audioDirectory: audioDirectory)
    }

    public static func makeBaseSummary(
        meetingID: MeetingID,
        ownerID: SpeakerID
    ) -> SummaryDraft {
        SummaryDraft(
            meetingID: meetingID,
            recipeID: Recipe.general.id,
            language: "es",
            markdown: """
                El equipo revisó el presupuesto y fijó el rollout.

                ## Decisiones
                - ▸ El rollout del modelo queda para el viernes.
                - Se revisará el presupuesto de transcripción.

                ## Pendientes
                - [ ] Prepare the rollout — S1
                """,
            actionItems: [ActionItem(
                id: actionItemID,
                text: "Prepare the rollout",
                ownerSpeakerID: ownerID,
                deadlineText: "Friday")],
            claims: [SummaryClaim(
                kind: .overview,
                evidenceSegmentIDs: [citedSegmentID])],
            decisionEvidence: [SummaryDecisionEvidence(
                id: decisionObservationID,
                sectionOrdinal: 0,
                bulletOrdinal: 0,
                evidenceSegmentIDs: [citedSegmentID])],
            actionItemEvidence: [SummaryActionItemEvidence(
                actionItemID: actionItemID,
                evidenceSegmentIDs: [citedSegmentID])])
    }

    public static func makeTranscript(
        meetingID: MeetingID,
        meID: SpeakerID,
        remoteID: SpeakerID,
        citedSegmentID: UUID = citedSegmentID,
        citedSegmentText: String = citedSegmentText,
        companionQuestionID: UUID = companionQuestionID
    ) -> [TranscriptSegment] {
        [
            TranscriptSegment(
                meetingID: meetingID, speakerID: meID, channel: .microphone,
                text: "Revisemos el presupuesto de transcripción.",
                startTime: 0, endTime: 3, isFinal: true),
            TranscriptSegment(
                id: citedSegmentID,
                meetingID: meetingID, speakerID: remoteID, channel: .system,
                text: citedSegmentText,
                startTime: 3, endTime: 6, isFinal: true),
            TranscriptSegment(
                id: companionQuestionID,
                meetingID: meetingID, speakerID: remoteID, channel: .system,
                text: "¿Cuándo es el rollout?",
                startTime: 6, endTime: 8, isFinal: true),
            TranscriptSegment(
                meetingID: meetingID, speakerID: meID, channel: .microphone,
                text: "Cerremos con los próximos pasos del rollout.",
                startTime: 200, endTime: 205, isFinal: true)
        ]
    }

    public static func makeCompanionCards(
        questionSegmentID: UUID = companionQuestionID,
        answerSegmentID: UUID = citedSegmentID
    ) -> [CompanionCard] {
        [
            CompanionCard(
                id: companionCardID,
                question: "¿Cuándo es el rollout?",
                answer: "El rollout queda para el viernes.",
                kind: .context,
                source: "on-device",
                askedAt: 6,
                evidence: CompanionCardEvidence(
                    cardID: companionCardID,
                    questionSegmentIDs: [questionSegmentID],
                    answerSegmentIDs: [answerSegmentID])),
            CompanionCard(
                question: "Ana, ¿te encargas del presupuesto?",
                answer: "",
                kind: .context,
                source: "on-device",
                directed: true,
                askedAt: 200)
        ]
    }

    /// Adopts isolated real audio when supplied; otherwise creates a short
    /// deterministic two-channel waveform for UI coverage.
    public static func prepareSeedAudio(in audioRoot: URL) -> String? {
        let manager = FileManager.default
        let audioBase = audioRoot.appendingPathComponent("Audio", isDirectory: true)
        if let existing = try? manager.contentsOfDirectory(
            at: audioBase, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]),
           let dir = existing.first(where: { url in
               ["microphone.caf", "microphone.wav", "system.caf", "system.wav"]
                   .contains { manager.fileExists(atPath: url.appendingPathComponent($0).path) }
           }) {
            return "Audio/\(dir.lastPathComponent)"
        }

        let uuid = UUID().uuidString
        let dir = audioBase.appendingPathComponent(uuid, isDirectory: true)
        guard (try? manager.createDirectory(at: dir, withIntermediateDirectories: true)) != nil
        else { return nil }
        let ok =
            writeTone(dir.appendingPathComponent("microphone.wav"), frequency: 220, activeHalf: .first)
            && writeTone(dir.appendingPathComponent("system.wav"), frequency: 440, activeHalf: .second)
        return ok ? "Audio/\(uuid)" : nil
    }

    private enum ActiveHalf { case first, second }

    private static func writeTone(_ url: URL, frequency: Double, activeHalf: ActiveHalf) -> Bool {
        let rate = 16_000.0
        guard
            let format = AVAudioFormat(
                commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 1, interleaved: false),
            let file = try? AVAudioFile(forWriting: url, settings: format.settings),
            let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(rate * 6))
        else { return false }
        let frames = Int(rate * 6)
        buffer.frameLength = AVAudioFrameCount(frames)
        guard let samples = buffer.floatChannelData?[0] else { return false }
        let half = frames / 2
        for index in 0..<frames {
            let active = activeHalf == .first ? index < half : index >= half
            samples[index] = active
                ? 0.5 * Float(sin(2 * Double.pi * frequency * Double(index) / rate))
                : 0
        }
        return (try? file.write(from: buffer)) != nil
    }
}
