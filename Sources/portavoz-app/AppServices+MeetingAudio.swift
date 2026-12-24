import ApplicationKit
import Foundation
import PortavozCore
import StorageKit

extension AppServices {
    func canCompressMeetingDetailAudio(relativeAudioDirectory: String) async throws -> Bool {
        try await CheckMeetingAudioCompression(
            resolver: AppMeetingAudioChannelResolver(location: recordingsLocation), admission: store)
            .execute(relativeAudioDirectory)
    }

    func prepareMeetingDetailPlayback(
        _ request: PrepareMeetingPlaybackRequest
    ) async throws -> PreparedMeetingPlayback? {
        let resolver = AppMeetingAudioChannelResolver(location: recordingsLocation)
        // Best effort: an interrupted compression heals before files are opened.
        try? await ReconcileMeetingAudio(
            resolver: resolver,
            compressor: AudioTranscoderMeetingCompressor(),
            compressionAdmission: store,
            assetStore: store,
            storageMutex: recordingStorageMutex).execute(request.relativeAudioDirectory)
        try Task.checkCancellation()
        return try await PrepareMeetingPlayback(
            resolver: resolver,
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
    ) throws -> OwnedMeetingAudioLease? {
        try OwnedMeetingAudioLease.acquire(
            from: audioPlaybackLeases,
            relativeAudioDirectory: relativeAudioDirectory)
    }

    func compressMeetingDetailAudio(
        _ request: CompressMeetingAudioRequest
    ) async throws -> MeetingAudioCompressionResult {
        try await CompressMeetingAudio(
            resolver: AppMeetingAudioChannelResolver(location: recordingsLocation),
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
            resolver: AppMeetingAudioChannelResolver(location: recordingsLocation),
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
            resolver: AppMeetingAudioChannelResolver(location: recordingsLocation),
            telemetry: workloadTelemetry).execute(request)
    }

    func meetingDetailMergeCandidate(_ meetingID: MeetingID) async throws -> MeetingMergeCandidate? {
        guard let inputs = try await store.mergeCandidateInputs(
            around: meetingID, syncExposure: await meetingSync.exposure())
        else { return nil }
        return MeetingMergeCandidatePolicy.suggestedCandidate(
            for: inputs.subject,
            from: inputs.peers,
            dismissedPairKeys: inputs.dismissedPairKeys)
    }

    func meetingDetailMergePeers(_ meetingID: MeetingID) async throws -> [MeetingMergeCandidateInput] {
        guard let inputs = try await store.mergeCandidateInputs(
            around: meetingID, syncExposure: await meetingSync.exposure())
        else { return [] }
        return inputs.peers.filter {
            $0.lifecycleState == .ready || $0.lifecycleState == .needsAttention
        }
    }

    func dismissMeetingDetailMergeSuggestion(firstID: MeetingID, secondID: MeetingID) async throws {
        try await store.dismissMergeSuggestion(between: firstID, and: secondID)
    }

    func meetingDetailMergePreflight(
        firstID: MeetingID,
        secondID: MeetingID
    ) async throws -> MeetingMergePreflightSummary {
        do {
            return try await store.mergePreflightSummary(
                firstID: firstID, secondID: secondID, syncExposure: await meetingSync.exposure())
        } catch {
            throw MergeMeetings.mapStorageError(error)
        }
    }

    func mergeMeetings(
        firstID: MeetingID,
        secondID: MeetingID
    ) async throws -> MeetingMergeResult {
        let result = try await MergeMeetings(
            store: store,
            resolver: AppMeetingAudioChannelResolver(location: recordingsLocation),
            audioRoot: RecordingsLocationMergeAudioRoot(location: recordingsLocation),
            compressor: AudioTranscoderMeetingCompressor(),
            assetStore: store,
            playbackLeases: audioPlaybackLeases,
            storageMutex: recordingStorageMutex,
            syncExposure: { [meetingSync] in await meetingSync.exposure() },
            continuityNote: {
                L10n.format("Session resumed after a gap of %@", MeetingMergeTimeline.gapDescription($0))
            }
        ).execute(MergeMeetingsRequest(firstMeetingID: firstID, secondMeetingID: secondID))
        // The merge is committed: without a summary provider the old one stays
        // and Regenerate writes the new one.
        _ = try? await requeueSummary(of: result.targetMeetingID)
        return result
    }
}

struct AppMeetingAudioChannelResolver: MeetingAudioChannelResolving {
    private let location: RecordingsLocation

    init(location: RecordingsLocation) {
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
