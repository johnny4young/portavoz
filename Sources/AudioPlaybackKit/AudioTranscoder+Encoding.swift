import AudioToolbox
import AVFoundation
import Foundation
import Synchronization

extension AudioTranscoder {
    /// Computes the Core Audio–admitted AAC-LC output profile for a source
    /// sample rate and channel count without constructing an encoder.
    public static func admittedAACProfile(
        sourceSampleRate: Double,
        channelCount: Int
    ) throws -> AACProfile {
        guard sourceSampleRate.isFinite, sourceSampleRate > 0 else {
            throw TranscodeError.exportFailed("source sample rate is invalid")
        }
        guard channelCount > 0 else {
            throw TranscodeError.exportFailed("source has no audio channels")
        }
        // Speech needs no surround: the PCM reader downmixes wider sources to stereo.
        let outputChannels = min(channelCount, 2)
        let targetBitrate = outputChannels == 1 ? monoTargetBitrate : stereoTargetBitrate

        let outputRate = admittedSampleRate(for: sourceSampleRate)
        guard let bitrate = admittedBitrate(
            sampleRate: outputRate,
            channelCount: outputChannels,
            targetBitrate: targetBitrate)
        else {
            throw TranscodeError.exportFailed(
                "no supported AAC bitrate for \(Int(outputRate)) Hz, \(outputChannels) ch")
        }
        return AACProfile(sampleRate: outputRate, channelCount: outputChannels, bitrate: bitrate)
    }

    /// Returns the highest Core Audio–supported AAC-LC encode bitrate at or
    /// below the speech target for the given sample rate and channel count.
    public static func admittedBitrate(
        sampleRate: Double,
        channelCount: Int,
        targetBitrate: Int? = nil
    ) -> Int? {
        guard sampleRate.isFinite, sampleRate > 0, channelCount == 1 || channelCount == 2 else {
            return nil
        }
        let outputRate = admittedSampleRate(for: sampleRate)
        let target = targetBitrate ?? (channelCount == 1 ? monoTargetBitrate : stereoTargetBitrate)
        let ranges = applicableAACBitrateRanges(sampleRate: outputRate, channelCount: channelCount)
        guard !ranges.isEmpty else { return nil }

        let targetDouble = Double(target)
        let capped = ranges
            .filter { $0.mMinimum > 0 && $0.mMinimum <= targetDouble && $0.mMaximum > 0 }
            .map { min(targetDouble, $0.mMaximum) }
        if let best = capped.max() {
            return Int(best.rounded())
        }
        if let floor = ranges.map(\.mMinimum).filter({ $0 > 0 }).min() {
            return Int(floor.rounded())
        }
        return nil
    }

    static func encodeAAC(source: URL, output: URL) async throws {
        let profile = try admittedSourceProfile(for: source)
        let asset = AVURLAsset(url: source)
        let tracks = try await asset.loadTracks(withMediaType: .audio)
        guard let track = tracks.first else {
            throw TranscodeError.exportFailed("source has no audio track")
        }

        let (reader, readerOutput) = try makePCMReader(asset: asset, track: track, profile: profile)
        let (writer, writerInput) = try makeAACWriter(output: output, profile: profile)

        guard reader.startReading() else {
            throw TranscodeError.exportFailed(
                reader.error?.localizedDescription ?? "reader failed to start")
        }
        guard writer.startWriting() else {
            reader.cancelReading()
            throw TranscodeError.exportFailed(
                writer.error?.localizedDescription ?? "writer failed to start")
        }
        writer.startSession(atSourceTime: .zero)

        let pump = SamplePump(reader: reader, readerOutput: readerOutput, writerInput: writerInput)
        try await withTaskCancellationHandler {
            try await pump.run()
        } onCancel: {
            pump.cancel()
        }

        if Task.isCancelled {
            reader.cancelReading()
            writer.cancelWriting()
            throw CancellationError()
        }

        await writer.finishWriting()
        if reader.status == .failed {
            throw TranscodeError.exportFailed(reader.error?.localizedDescription ?? "reader failed")
        }
        guard writer.status == .completed else {
            throw TranscodeError.exportFailed(
                writer.error?.localizedDescription ?? "writer status \(writer.status.rawValue)")
        }
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: output.path)
    }

    private static func admittedSourceProfile(for source: URL) throws -> AACProfile {
        guard FileManager.default.fileExists(atPath: source.path) else {
            throw TranscodeError.exportFailed("source audio is missing")
        }
        let sourceFile: AVAudioFile
        do {
            sourceFile = try AVAudioFile(forReading: source)
        } catch {
            throw TranscodeError.exportFailed(
                "source audio is unreadable: \(error.localizedDescription)")
        }
        return try admittedAACProfile(
            sourceSampleRate: sourceFile.fileFormat.sampleRate,
            channelCount: Int(sourceFile.fileFormat.channelCount))
    }

    private static func makePCMReader(
        asset: AVURLAsset,
        track: AVAssetTrack,
        profile: AACProfile
    ) throws -> (AVAssetReader, AVAssetReaderTrackOutput) {
        let reader: AVAssetReader
        do {
            reader = try AVAssetReader(asset: asset)
        } catch {
            throw TranscodeError.exportFailed(
                "could not create audio reader: \(error.localizedDescription)")
        }
        let readerSettings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: profile.sampleRate,
            AVNumberOfChannelsKey: profile.channelCount,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false
        ]
        let readerOutput = AVAssetReaderTrackOutput(track: track, outputSettings: readerSettings)
        readerOutput.alwaysCopiesSampleData = false
        guard reader.canAdd(readerOutput) else {
            throw TranscodeError.exportFailed("audio reader rejected PCM output settings")
        }
        reader.add(readerOutput)
        return (reader, readerOutput)
    }

    private static func makeAACWriter(
        output: URL,
        profile: AACProfile
    ) throws -> (AVAssetWriter, AVAssetWriterInput) {
        let writer: AVAssetWriter
        do {
            writer = try AVAssetWriter(outputURL: output, fileType: .m4a)
        } catch {
            throw TranscodeError.exportFailed(
                "could not create audio writer: \(error.localizedDescription)")
        }
        let writerSettings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: profile.sampleRate,
            AVNumberOfChannelsKey: profile.channelCount,
            AVEncoderBitRateKey: profile.bitrate
        ]
        guard writer.canApply(outputSettings: writerSettings, forMediaType: .audio) else {
            throw TranscodeError.exportFailed("audio writer rejected AAC output settings")
        }
        let writerInput = AVAssetWriterInput(mediaType: .audio, outputSettings: writerSettings)
        writerInput.expectsMediaDataInRealTime = false
        guard writer.canAdd(writerInput) else {
            throw TranscodeError.exportFailed("audio writer could not add AAC input")
        }
        writer.add(writerInput)
        return (writer, writerInput)
    }

    private static func admittedSampleRate(for sourceSampleRate: Double) -> Double {
        let clamped = min(sourceSampleRate, maximumAACSampleRate)
        return validAACSampleRates.first(where: { $0 >= clamped }) ?? maximumAACSampleRate
    }

    private static func applicableAACBitrateRanges(
        sampleRate: Double,
        channelCount: Int
    ) -> [AudioValueRange] {
        let channels = UInt32(channelCount)
        let bytesPerFrame = UInt32(MemoryLayout<Float>.size) * channels
        var inputASBD = AudioStreamBasicDescription(
            mSampleRate: sampleRate,
            mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
            mBytesPerPacket: bytesPerFrame,
            mFramesPerPacket: 1,
            mBytesPerFrame: bytesPerFrame,
            mChannelsPerFrame: channels,
            mBitsPerChannel: 32,
            mReserved: 0)
        var outputASBD = AudioStreamBasicDescription(
            mSampleRate: sampleRate,
            mFormatID: kAudioFormatMPEG4AAC,
            mFormatFlags: 0,
            mBytesPerPacket: 0,
            mFramesPerPacket: 1024,
            mBytesPerFrame: 0,
            mChannelsPerFrame: channels,
            mBitsPerChannel: 0,
            mReserved: 0)

        var converter: AudioConverterRef?
        guard AudioConverterNew(&inputASBD, &outputASBD, &converter) == noErr, let converter else {
            return []
        }
        defer { AudioConverterDispose(converter) }

        var propertySize: UInt32 = 0
        guard AudioConverterGetPropertyInfo(
            converter,
            kAudioConverterApplicableEncodeBitRates,
            &propertySize,
            nil) == noErr,
            propertySize >= UInt32(MemoryLayout<AudioValueRange>.stride)
        else { return [] }

        let count = Int(propertySize) / MemoryLayout<AudioValueRange>.stride
        var ranges = Array(repeating: AudioValueRange(), count: count)
        let readStatus = ranges.withUnsafeMutableBytes { buffer -> OSStatus in
            guard let baseAddress = buffer.baseAddress else { return kAudio_ParamError }
            return AudioConverterGetProperty(
                converter,
                kAudioConverterApplicableEncodeBitRates,
                &propertySize,
                baseAddress)
        }
        guard readStatus == noErr else { return [] }
        return ranges
    }
}

/// Pumps PCM buffers from an `AVAssetReaderTrackOutput` into an
/// `AVAssetWriterInput` exclusively on one serial queue.
private final class SamplePump: @unchecked Sendable {
    private let queue = DispatchQueue(label: "app.portavoz.audio-transcoder.pump", qos: .utility)
    private let reader: AVAssetReader
    private let readerOutput: AVAssetReaderTrackOutput
    private let writerInput: AVAssetWriterInput
    private let state = Mutex<State>(State())

    private struct State {
        var cancelled = false
        var finished = false
        var continuation: CheckedContinuation<Void, any Error>?
    }

    init(
        reader: AVAssetReader,
        readerOutput: AVAssetReaderTrackOutput,
        writerInput: AVAssetWriterInput
    ) {
        self.reader = reader
        self.readerOutput = readerOutput
        self.writerInput = writerInput
    }

    func run() async throws {
        try await withCheckedThrowingContinuation { continuation in
            let alreadyCancelled = state.withLock { current -> Bool in
                if current.cancelled {
                    current.finished = true
                    return true
                }
                current.continuation = continuation
                return false
            }
            if alreadyCancelled {
                reader.cancelReading()
                writerInput.markAsFinished()
                continuation.resume(throwing: CancellationError())
                return
            }
            writerInput.requestMediaDataWhenReady(on: queue) { [weak self] in
                self?.drainAvailableMedia()
            }
        }
    }

    func cancel() {
        let continuation = state.withLock { current -> CheckedContinuation<Void, any Error>? in
            current.cancelled = true
            guard !current.finished else { return nil }
            current.finished = true
            let pending = current.continuation
            current.continuation = nil
            return pending
        }
        queue.async { [self] in
            self.reader.cancelReading()
            self.writerInput.markAsFinished()
        }
        continuation?.resume(throwing: CancellationError())
    }

    private func drainAvailableMedia() {
        while writerInput.isReadyForMoreMediaData {
            let isCancelledOrDone = state.withLock { $0.cancelled || $0.finished }
            if isCancelledOrDone {
                reader.cancelReading()
                writerInput.markAsFinished()
                return
            }
            guard let sampleBuffer = readerOutput.copyNextSampleBuffer() else {
                writerInput.markAsFinished()
                finish(error: nil)
                return
            }
            if !writerInput.append(sampleBuffer) {
                reader.cancelReading()
                writerInput.markAsFinished()
                finish(error: AudioTranscoder.TranscodeError.exportFailed(
                    "writer rejected audio samples"))
                return
            }
        }
    }

    private func finish(error: (any Error)?) {
        let continuation = state.withLock { current -> CheckedContinuation<Void, any Error>? in
            guard !current.finished else { return nil }
            current.finished = true
            let pending = current.continuation
            current.continuation = nil
            return pending
        }
        guard let continuation else { return }
        if let error {
            continuation.resume(throwing: error)
        } else {
            continuation.resume()
        }
    }
}
