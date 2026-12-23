import AVFoundation
import Foundation

public enum AudioChannelConcatenatorError: Error, Equatable, Sendable {
    case unsupportedFormat(String)
    case verificationFailed(String)
    case missingAudio
}

/// Result of concatenating one audio channel into a crash-safe CAF output.
public struct ConcatenatedChannelOutput: Equatable, Sendable {
    public let url: URL
    public let filename: String
    public let sampleRate: Double
    public let channelCount: Int
    public let durationSeconds: TimeInterval
    public let byteCount: Int64
    public let sha256: String
    /// Digital silence from end to end: no part of this channel recorded anything.
    public let isSilent: Bool

    public init(
        url: URL,
        filename: String,
        sampleRate: Double,
        channelCount: Int,
        durationSeconds: TimeInterval,
        byteCount: Int64,
        sha256: String,
        isSilent: Bool
    ) {
        self.url = url
        self.filename = filename
        self.sampleRate = sampleRate
        self.channelCount = channelCount
        self.durationSeconds = durationSeconds
        self.byteCount = byteCount
        self.sha256 = sha256
        self.isSilent = isSilent
    }
}

/// Concatenates per-channel audio files across `.caf`, `.m4a`, `.wav`, and
/// mixed inputs into crash-safe `.caf` files, padding each earlier channel with
/// silence to `offsetSeconds` so both channels stay aligned with shifted
/// transcript timestamps.
public enum AudioChannelConcatenator {
    /// One conversion pass; tests replace it to make Core Audio fail midway.
    typealias ConvertStep = (AVAudioConverter, AVAudioPCMBuffer, ConverterInput)
        -> (status: AVAudioConverterOutputStatus, error: NSError?)

    /// Seconds an output may differ from its inputs: resampler rounding, not lost audio.
    private static let durationTolerance: TimeInterval = 0.1
    private static let readCapacity: AVAudioFrameCount = 1 << 15
    private static let silenceChunkFrames: AVAudioFrameCount = 1 << 15

    public static func maxChannelDuration(microphone: URL?, system: URL?) -> TimeInterval? {
        let durations = [microphone, system]
            .compactMap { $0.flatMap { AudioFileDuration.seconds(of: $0) } }
            .filter { $0.isFinite && $0 > 0 }
        return durations.max()
    }

    public static func discardDirectory(_ url: URL) {
        try? FileManager.default.removeItem(at: url)
    }

    public static func concatenateChannel(
        earlier: URL?,
        later: URL?,
        padEarlierTo offsetSeconds: TimeInterval,
        outputDirectory: URL,
        channelName: String
    ) async throws -> ConcatenatedChannelOutput? {
        try await concatenateChannel(
            earlier: earlier, later: later, padEarlierTo: offsetSeconds,
            outputDirectory: outputDirectory, channelName: channelName, convertStep: convert)
    }

    /// Upper bound of the bytes `concatenateChannel` writes for one channel.
    public static func estimatedByteCount(
        earlier: URL?,
        later: URL?,
        padEarlierTo offsetSeconds: TimeInterval
    ) throws -> Int64 {
        let files = try [earlier, later].map { try $0.map { try AVAudioFile(forReading: $0) } }
        let inputs = files.compactMap { $0 }
        guard !inputs.isEmpty else { return 0 }
        let channels = inputs.map(\.processingFormat.channelCount).max() ?? 1
        let seconds = expectedDuration(earlier: files[0], later: files[1], offsetSeconds: offsetSeconds)
        let bytesPerFrame = Double(channels) * Double(outputBitDepth(for: inputs) / 8)
        return Int64((seconds * outputSampleRate(for: inputs) * bytesPerFrame).rounded(.up))
    }

    static func concatenateChannel(
        earlier: URL?,
        later: URL?,
        padEarlierTo offsetSeconds: TimeInterval,
        outputDirectory: URL,
        channelName: String,
        convertStep: ConvertStep
    ) async throws -> ConcatenatedChannelOutput? {
        guard earlier != nil || later != nil else { return nil }
        try Task.checkCancellation()

        let earlierFile = try earlier.map { try AVAudioFile(forReading: $0) }
        let laterFile = try later.map { try AVAudioFile(forReading: $0) }
        let inputs = [earlierFile, laterFile].compactMap { $0 }
        guard let outputFormat = outputFormat(
            sampleRate: outputSampleRate(for: inputs),
            channels: inputs.map(\.processingFormat.channelCount).max() ?? 1)
        else {
            throw AudioChannelConcatenatorError.unsupportedFormat(channelName)
        }

        let filename = "\(channelName).caf"
        let destination = outputDirectory.appendingPathComponent(filename)
        try FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)

        // The originals are deleted later, so the output is checked against them.
        let expectedDuration = expectedDuration(
            earlier: earlierFile, later: laterFile, offsetSeconds: offsetSeconds)
        let hasSignal = try writeCombinedChannel(
            earlierFile: earlierFile,
            laterFile: laterFile,
            offsetSeconds: max(0, offsetSeconds),
            destination: destination,
            outputFormat: outputFormat,
            convertStep: convertStep)

        return try finalizeOutput(
            at: destination,
            filename: filename,
            expectedDuration: expectedDuration,
            format: outputFormat,
            isSilent: !hasSignal)
    }

    private static func expectedDuration(
        earlier: AVAudioFile?,
        later: AVAudioFile?,
        offsetSeconds: TimeInterval
    ) -> TimeInterval {
        func seconds(_ file: AVAudioFile?) -> TimeInterval {
            file.map { Double($0.length) / $0.processingFormat.sampleRate } ?? 0
        }
        return max(seconds(earlier), offsetSeconds, 0) + seconds(later)
    }

    /// The higher rate of the two: a lower one would cut speech out of the only copy kept.
    private static func outputSampleRate(for inputs: [AVAudioFile]) -> Double {
        inputs.map(\.processingFormat.sampleRate).max() ?? 48_000
    }

    /// Core Audio only accepts more than two channels with an explicit layout.
    private static func outputFormat(sampleRate: Double, channels: AVAudioChannelCount) -> AVAudioFormat? {
        guard channels > 2 else {
            return AVAudioFormat(
                commonFormat: .pcmFormatFloat32, sampleRate: sampleRate, channels: channels, interleaved: false)
        }
        return AVAudioChannelLayout(layoutTag: kAudioChannelLayoutTag_DiscreteInOrder | channels).map {
            AVAudioFormat(
                commonFormat: .pcmFormatFloat32, sampleRate: sampleRate, interleaved: false, channelLayout: $0)
        }
    }

    /// Captures are 16-bit; only a deeper PCM import needs the full float width.
    private static func outputBitDepth(for inputs: [AVAudioFile]) -> Int {
        inputs.contains { $0.fileFormat.streamDescription.pointee.mBitsPerChannel > 16 } ? 32 : 16
    }

    private static func writeCombinedChannel(
        earlierFile: AVAudioFile?,
        laterFile: AVAudioFile?,
        offsetSeconds: TimeInterval,
        destination: URL,
        outputFormat: AVAudioFormat,
        convertStep: ConvertStep
    ) throws -> Bool {
        let bitDepth = outputBitDepth(for: [earlierFile, laterFile].compactMap { $0 })
        var outputSettings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: outputFormat.sampleRate,
            AVNumberOfChannelsKey: Int(outputFormat.channelCount),
            AVLinearPCMBitDepthKey: bitDepth,
            AVLinearPCMIsFloatKey: bitDepth == 32,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false
        ]
        if outputFormat.channelCount > 2, let layout = outputFormat.channelLayout {
            outputSettings[AVChannelLayoutKey] = Data(
                bytes: layout.layout, count: MemoryLayout<AudioChannelLayout>.size)
        }
        var writtenEarlierFrames: AVAudioFramePosition = 0
        var hasSignal = false

        do {
            let outputFile = try AVAudioFile(
                forWriting: destination,
                settings: outputSettings,
                commonFormat: outputFormat.commonFormat,
                interleaved: outputFormat.isInterleaved)
            if let earlierFile {
                writtenEarlierFrames = try writeConverted(
                    from: earlierFile, to: outputFile, outputFormat: outputFormat, convertStep: convertStep,
                    hasSignal: &hasSignal)
            }
            let targetOffsetFrames = AVAudioFramePosition((offsetSeconds * outputFormat.sampleRate).rounded())
            if writtenEarlierFrames < targetOffsetFrames {
                try writeSilence(
                    frames: targetOffsetFrames - writtenEarlierFrames, to: outputFile, format: outputFormat)
            }
            if let laterFile {
                _ = try writeConverted(
                    from: laterFile, to: outputFile, outputFormat: outputFormat, convertStep: convertStep,
                    hasSignal: &hasSignal)
            }
            return hasSignal
        } catch {
            try? FileManager.default.removeItem(at: destination)
            throw error
        }
    }

    private static func finalizeOutput(
        at destination: URL,
        filename: String,
        expectedDuration: TimeInterval,
        format: AVAudioFormat,
        isSilent: Bool
    ) throws -> ConcatenatedChannelOutput {
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: destination.path)
        guard let actualDuration = AudioFileDuration.seconds(of: destination),
              actualDuration.isFinite,
              actualDuration > 0,
              abs(actualDuration - expectedDuration) <= durationTolerance
        else {
            try? FileManager.default.removeItem(at: destination)
            throw AudioChannelConcatenatorError.verificationFailed(filename)
        }
        let attrs = try? FileManager.default.attributesOfItem(atPath: destination.path)
        let byteCount = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
        return ConcatenatedChannelOutput(
            url: destination,
            filename: filename,
            sampleRate: format.sampleRate,
            channelCount: Int(format.channelCount),
            durationSeconds: actualDuration,
            byteCount: byteCount,
            sha256: try AudioTranscoder.sha256(of: destination),
            isSilent: isSilent)
    }

    private static func writeConverted(
        from input: AVAudioFile,
        to output: AVAudioFile,
        outputFormat: AVAudioFormat,
        convertStep: ConvertStep,
        hasSignal: inout Bool
    ) throws -> AVAudioFramePosition {
        let inputFormat = input.processingFormat
        let written = matchesFormat(inputFormat, outputFormat)
            ? try copyUnconverted(from: input, to: output, hasSignal: &hasSignal)
            : try convertAndWrite(
                from: input, to: output, outputFormat: outputFormat, convertStep: convertStep,
                hasSignal: &hasSignal)
        // Checked per input: silence would pad a short one to the right total.
        let missing = Double(input.length) / inputFormat.sampleRate - Double(written) / outputFormat.sampleRate
        guard abs(missing) <= durationTolerance else {
            throw AudioChannelConcatenatorError.verificationFailed(output.url.lastPathComponent)
        }
        return written
    }

    /// A buffer that cannot be inspected counts as sound: silence skips transcription.
    private static func containsSignal(_ buffer: AVAudioPCMBuffer) -> Bool {
        guard let channels = buffer.floatChannelData, !buffer.format.isInterleaved else { return true }
        return (0..<Int(buffer.format.channelCount)).contains { channel in
            UnsafeBufferPointer(start: channels[channel], count: Int(buffer.frameLength)).contains { $0 != 0 }
        }
    }

    private static func matchesFormat(_ lhs: AVAudioFormat, _ rhs: AVAudioFormat) -> Bool {
        lhs.sampleRate == rhs.sampleRate
            && lhs.channelCount == rhs.channelCount
            && lhs.commonFormat == rhs.commonFormat
            && lhs.isInterleaved == rhs.isInterleaved
    }

    private static func copyUnconverted(
        from input: AVAudioFile,
        to output: AVAudioFile,
        hasSignal: inout Bool
    ) throws -> AVAudioFramePosition {
        guard let buffer = AVAudioPCMBuffer(pcmFormat: input.processingFormat, frameCapacity: readCapacity) else {
            throw AudioChannelConcatenatorError.unsupportedFormat(input.url.lastPathComponent)
        }
        var total: AVAudioFramePosition = 0
        while input.framePosition < input.length {
            try Task.checkCancellation()
            buffer.frameLength = 0
            try input.read(into: buffer, frameCount: readCapacity)
            guard buffer.frameLength > 0 else { break }
            hasSignal = hasSignal || containsSignal(buffer)
            try output.write(from: buffer)
            total += AVAudioFramePosition(buffer.frameLength)
        }
        return total
    }

    private static func convertAndWrite(
        from input: AVAudioFile,
        to output: AVAudioFile,
        outputFormat: AVAudioFormat,
        convertStep: ConvertStep,
        hasSignal: inout Bool
    ) throws -> AVAudioFramePosition {
        let inputFormat = input.processingFormat
        guard let converter = AVAudioConverter(from: inputFormat, to: outputFormat) else {
            throw AudioChannelConcatenatorError.unsupportedFormat(input.url.lastPathComponent)
        }
        let ratio = outputFormat.sampleRate / max(1, inputFormat.sampleRate)
        let outCapacity = AVAudioFrameCount(max(Double(readCapacity) * ratio + 64, 4_096))
        guard let inputBuffer = AVAudioPCMBuffer(pcmFormat: inputFormat, frameCapacity: readCapacity),
              let outputBuffer = AVAudioPCMBuffer(pcmFormat: outputFormat, frameCapacity: outCapacity)
        else {
            throw AudioChannelConcatenatorError.unsupportedFormat(input.url.lastPathComponent)
        }

        let source = ConverterInput(file: input, buffer: inputBuffer)
        var total: AVAudioFramePosition = 0
        while true {
            try Task.checkCancellation()
            outputBuffer.frameLength = 0
            let result = convertStep(converter, outputBuffer, source)
            if let readError = source.readError { throw readError }
            if result.status == .error {
                throw result.error ?? AudioChannelConcatenatorError.verificationFailed(input.url.lastPathComponent)
            }
            if outputBuffer.frameLength > 0 {
                hasSignal = hasSignal || containsSignal(outputBuffer)
                try output.write(from: outputBuffer)
                total += AVAudioFramePosition(outputBuffer.frameLength)
            }
            if result.status == .endOfStream || (source.didExhaust && outputBuffer.frameLength == 0) {
                return total
            }
        }
    }

    static func convert(
        _ converter: AVAudioConverter,
        into output: AVAudioPCMBuffer,
        from source: ConverterInput
    ) -> (status: AVAudioConverterOutputStatus, error: NSError?) {
        var error: NSError?
        let status = converter.convert(to: output, error: &error) { _, inputStatus in
            source.next(inputStatus)
        }
        return (status, error)
    }

    /// `AVAudioConverter` calls its input block synchronously inside `convert`,
    /// so this state never crosses threads despite the block's Sendable type.
    final class ConverterInput: @unchecked Sendable {
        private let file: AVAudioFile
        private let buffer: AVAudioPCMBuffer
        private(set) var didExhaust = false
        private(set) var readError: (any Error)?

        init(file: AVAudioFile, buffer: AVAudioPCMBuffer) {
            self.file = file
            self.buffer = buffer
        }

        func next(_ status: UnsafeMutablePointer<AVAudioConverterInputStatus>) -> AVAudioBuffer? {
            buffer.frameLength = 0
            do {
                if file.framePosition < file.length { try file.read(into: buffer) }
            } catch {
                readError = error
                status.pointee = .noDataNow
                return nil
            }
            guard buffer.frameLength > 0 else {
                didExhaust = true
                status.pointee = .endOfStream
                return nil
            }
            status.pointee = .haveData
            return buffer
        }
    }

    private static func writeSilence(
        frames: AVAudioFramePosition,
        to output: AVAudioFile,
        format: AVAudioFormat
    ) throws {
        var remaining = frames
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: silenceChunkFrames) else {
            throw AudioChannelConcatenatorError.unsupportedFormat("silence")
        }
        while remaining > 0 {
            try Task.checkCancellation()
            let count = AVAudioFrameCount(min(remaining, Int64(silenceChunkFrames)))
            buffer.frameLength = count
            if let channelData = buffer.floatChannelData {
                for ch in 0..<Int(format.channelCount) {
                    channelData[ch].initialize(repeating: 0, count: Int(count))
                }
            }
            try output.write(from: buffer)
            remaining -= AVAudioFramePosition(count)
        }
    }
}
