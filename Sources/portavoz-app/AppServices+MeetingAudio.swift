import ApplicationKit
import Foundation
import PortavozCore
import PortavozFeatureKit
import StorageKit

extension AppServices {
    func canCompressMeetingDetailAudio(relativeAudioDirectory: String) async throws -> Bool {
        try await CheckMeetingAudioCompression(
            resolver: AppMeetingAudioChannelResolver(), admission: store).execute(relativeAudioDirectory)
    }

    func prepareMeetingDetailPlayback(
        _ request: PrepareMeetingPlaybackRequest
    ) async throws -> PreparedMeetingPlayback? {
        // Best effort: an interrupted compression heals before files are opened.
        try? await ReconcileMeetingAudio(
            resolver: AppMeetingAudioChannelResolver(),
            compressor: AudioTranscoderMeetingCompressor(),
            compressionAdmission: store,
            assetStore: store,
            storageMutex: recordingStorageMutex).execute(request.relativeAudioDirectory)
        try Task.checkCancellation()
        return try await PrepareMeetingPlayback(
            resolver: AppMeetingAudioChannelResolver(),
            compressionAdmission: store,
            telemetry: workloadTelemetry).execute(request)
    }

    func meetingDetailPlaybackPosition(_ meetingID: MeetingID) async throws -> MeetingPlaybackPosition? {
        try await store.playbackPositions(for: [meetingID])[meetingID]
    }

    func saveMeetingDetailPlaybackPosition(_ position: MeetingPlaybackPosition) async throws {
        try await store.savePlaybackPosition(position)
    }

    func acquireMeetingAudioPlaybackLease(
        relativeAudioDirectory: String
    ) -> OwnedMeetingAudioLease? {
        let registry = audioPlaybackLeases
        let token = registry.acquire(relativeAudioDirectory: relativeAudioDirectory)
        return OwnedMeetingAudioLease(token: token, release: { registry.release(token) })
    }

    func compressMeetingDetailAudio(
        _ request: CompressMeetingAudioRequest
    ) async throws -> MeetingAudioCompressionResult {
        try await CompressMeetingAudio(
            resolver: AppMeetingAudioChannelResolver(),
            compressor: AudioTranscoderMeetingCompressor(),
            compressionAdmission: store,
            assetStore: store,
            playbackLeases: audioPlaybackLeases,
            storageMutex: recordingStorageMutex,
            telemetry: workloadTelemetry).execute(request)
    }

    func trimMeetingDetailAudioTail(
        _ request: TrimMeetingAudioTailRequest
    ) async throws -> TimeInterval {
        if ProcessInfo.processInfo.arguments.contains("-use-temp-store") {
            try await UITestFeatureHandshake.pauseIfRequested(
                argument: "-simulate-audio-trim-handshake",
                readyEnvironmentKey: "PORTAVOZ_UI_TEST_AUDIO_TRIM_READY_PATH",
                continueEnvironmentKey: "PORTAVOZ_UI_TEST_AUDIO_TRIM_CONTINUE_PATH")
        }
        return try await TrimMeetingAudioTail(
            resolver: AppMeetingAudioChannelResolver(),
            trimmer: AudioFileTailTrimmer(),
            store: store,
            compressor: AudioTranscoderMeetingCompressor(),
            assetStore: store,
            storageMutex: recordingStorageMutex).execute(request)
    }

    func exportMeetingDetailAudioClip(
        _ request: ExportMeetingAudioClipRequest
    ) async throws {
        try await ExportMeetingAudioClip(
            resolver: AppMeetingAudioChannelResolver(),
            telemetry: workloadTelemetry).execute(request)
    }
}

struct AppMeetingAudioChannelResolver: MeetingAudioChannelResolving {
    private let location: RecordingsLocation

    init(location: RecordingsLocation = RecordingsLocation.shared) {
        self.location = location
    }

    func resolve(relativeAudioDirectory: String) throws -> MeetingAudioChannels {
        let directory = location.resolve(relativeAudioDirectory)
        return MeetingAudioChannels(
            system: MeetingAudioLayout.channelFile(named: "system", in: directory),
            microphone: MeetingAudioLayout.channelFile(named: "microphone", in: directory))
    }

    func resolveDirectory(relativeAudioDirectory: String) throws -> URL? {
        location.resolve(relativeAudioDirectory)
    }
}
