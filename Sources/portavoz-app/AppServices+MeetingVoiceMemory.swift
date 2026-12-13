import ApplicationKit
import DiarizationKit
import Foundation
import PortavozCore
import StorageKit

extension AppServices {
    func meetingDetailVoiceSuggestions(
        _ meetingID: MeetingID
    ) async throws -> [MeetingVoiceSuggestion] {
        guard case .suggestions(let raw) = try await meetingVoiceMemory.execute(
            .init(action: .suggestions(meetingID: meetingID)))
        else { return [] }
        let declined = (try? await store.declinedSpeakerNames(for: meetingID)) ?? []
        let suggestions = raw.filter { !SpeakerNameProposalPolicy.isDeclined($0.name, in: declined) }
        VoiceSuggestionLog.shown(suggestions)
        return suggestions
    }

    func meetingDetailVoiceMergeSuggestions(
        _ meetingID: MeetingID
    ) async throws -> [MeetingVoiceMergeSuggestion] {
        guard case .mergeSuggestions(let suggestions) = try await meetingVoiceMemory.execute(
            .init(action: .mergeSuggestions(meetingID: meetingID)))
        else { return [] }
        return suggestions
    }

    func canRememberMeetingDetailVoice(named name: String) async -> Bool {
        guard case .canRemember(let canRemember) = try? await meetingVoiceMemory.execute(
            .init(action: .canRemember(name: name)))
        else { return true }
        return canRemember
    }

    func rememberMeetingDetailVoice(
        meetingID: MeetingID,
        speakerID: SpeakerID
    ) async throws -> ManageMeetingVoiceMemoryResult {
        try await rememberMeetingDetailVoice(
            meetingID: meetingID,
            speakerID: speakerID,
            consentedAt: nil,
            consentNote: nil,
            expiresAt: nil)
    }

    func rememberMeetingDetailVoice(
        meetingID: MeetingID,
        speakerID: SpeakerID,
        consentedAt: Date?,
        consentNote: String?,
        expiresAt: Date?
    ) async throws -> ManageMeetingVoiceMemoryResult {
        if !usesTemporaryMeetingStore {
            VoiceAutoNamingPreference.latchIfUnset(existingVoiceGalleryExists: voiceGallery.exists)
        }
        return try await meetingVoiceMemory.execute(.init(
            action: .remember(
                meetingID: meetingID,
                speakerID: speakerID,
                consentedAt: consentedAt,
                consentNote: consentNote,
                expiresAt: expiresAt)))
    }

    var meetingVoiceMemory: ManageMeetingVoiceMemory {
        meetingVoiceMemory(for: .interactive)
    }

    func meetingVoiceMemory(for workload: SpeakerNamingWorkload) -> ManageMeetingVoiceMemory {
        if usesTemporaryMeetingStore, ProcessInfo.processInfo.arguments.contains(MeetingVoiceMatchFixture.argument) {
            return ManageMeetingVoiceMemory(
                library: .local(store: store),
                memory: MeetingVoiceMatchFixture(),
                extractor: MeetingVoiceMatchFixture())
        }
        if usesTemporaryMeetingStore, ProcessInfo.processInfo.arguments.contains(MeetingVoiceFragmentFixture.argument) {
            return ManageMeetingVoiceMemory(
                library: .local(store: store),
                memory: MeetingVoiceFragmentFixture(),
                extractor: MeetingVoiceFragmentFixture())
        }
        return ManageMeetingVoiceMemory(
            library: .local(store: store),
            memory: AppRememberedVoiceMemory(
                gallery: voiceGallery,
                disabled: ProcessInfo.processInfo.arguments.contains("-use-temp-store")),
            extractor: AppMeetingVoiceprintExtractor(services: self, workload: workload))
    }
}

private struct AppRememberedVoiceMemory: RememberedVoiceMemory {
    let gallery: VoiceGallery
    let disabled: Bool

    func rememberedVoices() async throws -> [RememberedVoice] {
        guard !disabled else { return [] }
        let gallery = gallery
        return try await Task.detached(priority: .utility) {
            try gallery.voices()
        }.value
    }

    func rememberVoice(_ voice: RememberedVoice) async throws {
        guard !disabled else { return }
        let gallery = gallery
        try await Task.detached(priority: .utility) {
            try gallery.remember(voice)
        }.value
    }
}

@MainActor
private final class AppMeetingVoiceprintExtractor: MeetingVoiceprintExtracting {
    private weak var services: AppServices?
    private let workload: SpeakerNamingWorkload

    init(services: AppServices, workload: SpeakerNamingWorkload) {
        self.services = services
        self.workload = workload
    }

    func extractVoiceprints(
        from detail: MeetingLibraryDetail,
        speakerLabels: [String]
    ) async throws -> [String: Voiceprint] {
        guard let services else { throw CancellationError() }
        guard let relative = detail.meeting.audioDirectory else { return [:] }
        let directory = RecordingsLocation.shared.resolve(relative)
        guard let systemURL = MeetingAudioLayout.channelFile(
            named: AudioChannel.system.rawValue,
            in: directory)
        else { return [:] }

        let labels = Set(speakerLabels)
        let labelsByID = Dictionary(
            uniqueKeysWithValues: detail.speakers.map { ($0.id, $0.label) })
        var ranges: [String: [ClosedRange<TimeInterval>]] = [:]
        for segment in detail.segments {
            guard segment.channel == .system,
                  segment.endTime > segment.startTime,
                  let speakerID = segment.speakerID,
                  let label = labelsByID[speakerID],
                  labels.contains(label)
            else { continue }
            ranges[label, default: []].append(segment.startTime...segment.endTime)
        }
        guard !ranges.isEmpty else { return [:] }

        try await services.waitForSpeakerNamingAdmission(workload, kind: .speakerDiarization)
        let runtime = try await services.acquireDiarizationRuntime(workloadClass: workload.workloadClass)
        defer {
            _ = services.finishDiarizationRuntime(runtime)
            services.scheduleRecordingEnginesRelease()
        }
        let diarizer = services.makeDiarizer(from: runtime)
        return try await diarizer.extractVoiceprints(
            fromFile: systemURL,
            rangesBySpeaker: ranges)
    }
}
