import AVFoundation
import ApplicationKit
import Foundation
import PortavozCore
import Testing
import TranscriptionKit

@testable import AudioPlaybackKit
@testable import portavoz_app
@testable import StorageKit

struct AudioCompressionRefineCharacterizationTests {
    @Test
    func refineTrustsCompressedAssetDigestUpdatesFingerprintAndLeavesPriorWorkAndJobsIntact() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("pv-refine-compress-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let meetingID = MeetingID()
        let relativeDirectory = "Audio/\(meetingID.rawValue.uuidString)"
        let directory = root.appendingPathComponent(relativeDirectory, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        let systemCAF = directory.appendingPathComponent("system.caf")
        try writeMonoCAF(to: systemCAF, sampleRate: 48_000, seconds: 3)
        let captureInfo = try AudioTranscoder.inspectAudio(at: systemCAF)

        let store = try MeetingStore.inMemory()
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        let meeting = Meeting(
            id: meetingID,
            title: "Refined meeting",
            startedAt: start,
            endedAt: start.addingTimeInterval(3),
            audioDirectory: relativeDirectory,
            lifecycleState: .ready,
            transcriptRevision: 2)
        let captureAsset = AudioAsset(
            meetingID: meetingID, channel: .system, role: .capture,
            relativePath: "\(relativeDirectory)/system.caf",
            container: "caf", codec: "pcm-s16le",
            sampleRate: captureInfo.sampleRate, channelCount: 1,
            durationSeconds: captureInfo.durationSeconds, byteCount: captureInfo.byteCount,
            sha256: captureInfo.sha256, healthStatus: .healthy)

        try await store.save(meeting)
        try await store.database.write { db in
            try AudioAssetRecord(captureAsset).insert(db)
        }
        let speaker = Speaker(meetingID: meetingID, label: "S1", isMe: false)
        let segment = TranscriptSegment(
            meetingID: meetingID, speakerID: speaker.id, channel: .system,
            text: "Refined transcript line", startTime: 0.1, endTime: 2.5, isFinal: true)
        try await store.save([speaker])
        try await store.save([segment])
        _ = try await store.saveSummary(SummaryDraft(
            meetingID: meetingID,
            recipeID: "general",
            language: "en",
            markdown: "Existing summary",
            actionItems: []))

        let location = RecordingsLocation(
            defaultRoot: root,
            markerURL: root.appendingPathComponent("recordings-root.txt"))
        let refineAudioFiles = AppRefineMeetingAudioFiles(store: store, location: location)

        let beforeRefineAudio = try await refineAudioFiles.resolveRefineAudio(
            relativeDirectory, meetingID: meetingID)
        let beforeChannel = try #require(beforeRefineAudio.system)
        #expect(beforeChannel.contentFingerprint == captureInfo.sha256)

        // Compress the meeting audio via the real workflow + transcoder.
        let compressor = AppTestAudioCompressor()
        let resolver = AppTestChannelResolver(location: location)
        _ = try await CompressMeetingAudio(
            resolver: resolver,
            compressor: compressor,
            compressionAdmission: store,
            assetStore: store
        ).execute(CompressMeetingAudioRequest(relativeAudioDirectory: relativeDirectory))

        // Verify Refine resolves the compressed .m4a and updates the operation fingerprint.
        let afterRefineAudio = try await refineAudioFiles.resolveRefineAudio(
            relativeDirectory, meetingID: meetingID)
        let afterChannel = try #require(afterRefineAudio.system)
        #expect(afterChannel.fileURL.pathExtension == "m4a")
        #expect(afterChannel.contentFingerprint != beforeChannel.contentFingerprint)

        let beforeFP = RefineTranscriptionOperationFingerprint.compute(
            RefineTranscriptionOperationInput(
                meetingID: meetingID,
                sourceTranscriptRevision: 2,
                providerID: "whisperkit/coreml",
                modelID: "whisper-large-v3-turbo",
                modelRevision: "r1",
                languageHint: nil,
                vocabulary: [],
                channels: [
                    RefineTranscriptionChannelEvidence(
                        channel: .system,
                        contentFingerprint: beforeChannel.contentFingerprint)
                ]))
        let afterFP = RefineTranscriptionOperationFingerprint.compute(
            RefineTranscriptionOperationInput(
                meetingID: meetingID,
                sourceTranscriptRevision: 2,
                providerID: "whisperkit/coreml",
                modelID: "whisper-large-v3-turbo",
                modelRevision: "r1",
                languageHint: nil,
                vocabulary: [],
                channels: [
                    RefineTranscriptionChannelEvidence(
                        channel: .system,
                        contentFingerprint: afterChannel.contentFingerprint)
                ]))
        #expect(beforeFP != afterFP)

        // Prove Refine actually trusts the persisted `.compressed` sha256 without re-hashing
        // by substituting a known 64-hex sentinel on the matching byteCount row.
        let sentinelDigest = String(repeating: "a", count: 64)
        let compressedRow = try #require(
            try await store.audioAssets(for: meetingID).first { $0.role == .compressed })
        try await store.recordCompressedAudioAssets([
            CompressedAudioAssetMetadata(
                channel: .system,
                relativePath: compressedRow.relativePath,
                sampleRate: compressedRow.sampleRate ?? 48_000,
                channelCount: compressedRow.channelCount ?? 1,
                durationSeconds: compressedRow.durationSeconds ?? 3,
                byteCount: compressedRow.byteCount ?? 0,
                sha256: sentinelDigest)
        ], forRelativeAudioDirectory: relativeDirectory)

        let trustedAudio = try await refineAudioFiles.resolveRefineAudio(
            relativeDirectory, meetingID: meetingID)
        #expect(trustedAudio.system?.contentFingerprint == sentinelDigest)

        // Prior transcript, summaries, and job queue remain intact with zero duplicate jobs.
        let detail = try #require(try await store.detail(meetingID))
        #expect(detail.meeting.transcriptRevision == 2)
        #expect(detail.segments.map(\.text) == ["Refined transcript line"])
        #expect(detail.summaries.count == 1)
        #expect(try await store.processingJobs(for: meetingID).isEmpty)
    }

    private func writeMonoCAF(to url: URL, sampleRate: Double, seconds: Double) throws {
        let format = try #require(AVAudioFormat(
            commonFormat: .pcmFormatFloat32, sampleRate: sampleRate, channels: 1, interleaved: false))
        let frames = AVAudioFrameCount(sampleRate * seconds)
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames))
        buffer.frameLength = frames
        if let samples = buffer.floatChannelData?[0] {
            for idx in 0..<Int(frames) {
                samples[idx] = Float(sin(2 * Double.pi * 260 * Double(idx) / sampleRate) * 0.15)
            }
        }
        let file = try AVAudioFile(forWriting: url, settings: [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false
        ])
        try file.write(from: buffer)
    }
}

private struct AppTestChannelResolver: MeetingAudioChannelResolving {
    let location: RecordingsLocation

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

private struct AppTestAudioCompressor: MeetingAudioCompressing {
    func totalBytes(of files: [URL]) -> Int64 { AudioTranscoder.totalBytes(of: files) }
    func compress(_ sources: [URL]) async throws -> [URL] {
        try await AudioTranscoder.toAAC(sources: sources, deleteSources: true)
    }
    func compress(
        _ sources: [URL],
        beforePublish: AudioTranscoder.BeforePublishHook?,
        onPublished: AudioTranscoder.PublishedChannelsHook?
    ) async throws -> [URL] {
        try await AudioTranscoder.toAAC(
            sources: sources, deleteSources: true,
            beforePublish: beforePublish, onPublished: onPublished)
    }
    func removeAbandonedStagingFiles(in directory: URL) {
        AudioTranscoder.removeAbandonedStagingFiles(in: directory)
    }
    func reconcileSettledDirectory(
        _ directory: URL, losslessExtensions: Set<String>
    ) throws -> AudioTranscoder.DirectoryReconciliation? {
        try AudioTranscoder.reconcileSettledDirectory(directory, losslessExtensions: losslessExtensions)
    }
    func losslessChannelFiles(in directory: URL, losslessExtensions: Set<String>) -> [URL] {
        AudioTranscoder.losslessChannelFiles(in: directory, losslessExtensions: losslessExtensions)
    }
    func removeFiles(_ urls: [URL]) {
        AudioTranscoder.removeFiles(urls)
    }
}
