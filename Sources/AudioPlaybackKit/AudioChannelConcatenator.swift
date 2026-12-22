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

    public init(
        url: URL,
        filename: String,
        sampleRate: Double,
        channelCount: Int,
        durationSeconds: TimeInterval,
        byteCount: Int64
    ) {
        self.url = url
        self.filename = filename
        self.sampleRate = sampleRate
        self.channelCount = channelCount
        self.durationSeconds = durationSeconds
        self.byteCount = byteCount
    }
}

/// Concatenates per-channel audio files across `.caf`, `.m4a`, `.wav`, and
/// mixed inputs into crash-safe `.caf` files, padding each earlier channel with
/// silence to `offsetSeconds` so both channels stay aligned with shifted
/// transcript timestamps.
public enum AudioChannelConcatenator {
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
        guard earlier != nil || later != nil else { return nil }
        try Task.checkCancellation()

        let earlierFile = try earlier.map { try AVAudioFile(forReading: $0) }
        let laterFile = try later.map { try AVAudioFile(forReading: $0) }
        let targetSampleRate = earlierFile?.processingFormat.sampleRate
            ?? laterFile?.processingFormat.sampleRate
            ?? 48_000
        let targetChannels = max(
            earlierFile?.processingFormat.channelCount ?? 1,
            laterFile?.processingFormat.channelCount ?? 1)
        guard let outputFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: targetSampleRate,
            channels: targetChannels,
            interleaved: false)
        else {
            throw AudioChannelConcatenatorError.unsupportedFormat(channelName)
        }

        let filename = "\(channelName).caf"
        let destination = outputDirectory.appendingPathComponent(filename)
        try FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)

        let expectedDuration = try writeCombinedChannel(
            earlierFile: earlierFile,
            laterFile: laterFile,
            offsetSeconds: max(0, offsetSeconds),
            destination: destination,
            outputFormat: outputFormat)

        return try finalizeOutput(
            at: destination,
            filename: filename,
            expectedDuration: expectedDuration,
            format: outputFormat)
    }

    private static func writeCombinedChannel(
        earlierFile: AVAudioFile?,
        laterFile: AVAudioFile?,
        offsetSeconds: TimeInterval,
        destination: URL,
        outputFormat: AVAudioFormat
    ) throws -> TimeInterval {
        let outputSettings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: outputFormat.sampleRate,
            AVNumberOfChannelsKey: Int(outputFormat.channelCount),
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false
        ]
        var writtenEarlierFrames: AVAudioFramePosition = 0
        var writtenLaterFrames: AVAudioFramePosition = 0

        do {
            let outputFile = try AVAudioFile(
                forWriting: destination,
                settings: outputSettings,
                commonFormat: outputFormat.commonFormat,
                interleaved: outputFormat.isInterleaved)
            if let earlierFile {
                writtenEarlierFrames = try writeConverted(
                    from: earlierFile, to: outputFile, outputFormat: outputFormat)
            }
            let targetOffsetFrames = AVAudioFramePosition((offsetSeconds * outputFormat.sampleRate).rounded())
            if writtenEarlierFrames < targetOffsetFrames {
                try writeSilence(
                    frames: targetOffsetFrames - writtenEarlierFrames, to: outputFile, format: outputFormat)
            }
            if let laterFile {
                writtenLaterFrames = try writeConverted(
                    from: laterFile, to: outputFile, outputFormat: outputFormat)
            }
        } catch {
            try? FileManager.default.removeItem(at: destination)
            throw error
        }

        let expectedEarlier = max(Double(writtenEarlierFrames) / outputFormat.sampleRate, offsetSeconds)
        return expectedEarlier + (Double(writtenLaterFrames) / outputFormat.sampleRate)
    }

    private static func finalizeOutput(
        at destination: URL,
        filename: String,
        expectedDuration: TimeInterval,
        format: AVAudioFormat
    ) throws -> ConcatenatedChannelOutput {
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: destination.path)
        guard let actualDuration = AudioFileDuration.seconds(of: destination),
              actualDuration.isFinite,
              actualDuration > 0,
              abs(actualDuration - expectedDuration) <= 0.5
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
            byteCount: byteCount)
    }

    private static func writeConverted(
        from input: AVAudioFile,
        to output: AVAudioFile,
        outputFormat: AVAudioFormat
    ) throws -> AVAudioFramePosition {
        let inputFormat = input.processingFormat
        if matchesFormat(inputFormat, outputFormat) {
            return try copyUnconverted(from: input, to: output)
        }
        return try convertAndWrite(from: input, to: output, outputFormat: outputFormat)
    }

    private static func matchesFormat(_ lhs: AVAudioFormat, _ rhs: AVAudioFormat) -> Bool {
        lhs.sampleRate == rhs.sampleRate
            && lhs.channelCount == rhs.channelCount
            && lhs.commonFormat == rhs.commonFormat
            && lhs.isInterleaved == rhs.isInterleaved
    }

    private static func copyUnconverted(
        from input: AVAudioFile,
        to output: AVAudioFile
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
            try output.write(from: buffer)
            total += AVAudioFramePosition(buffer.frameLength)
        }
        return total
    }

    private static func convertAndWrite(
        from input: AVAudioFile,
        to output: AVAudioFile,
        outputFormat: AVAudioFormat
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

        var total: AVAudioFramePosition = 0
        while true {
            try Task.checkCancellation()
            var readError: (any Error)?
            var didExhaust = false
            outputBuffer.frameLength = 0
            let status = converter.convert(to: outputBuffer, error: nil) { _, outStatus in
                Self.supplyInputBuffer(
                    input: input, buffer: inputBuffer,
                    outStatus: outStatus, didExhaust: &didExhaust, readError: &readError)
            }
            if let readError { throw readError }
            if outputBuffer.frameLength > 0 {
                try output.write(from: outputBuffer)
                total += AVAudioFramePosition(outputBuffer.frameLength)
            }
            if status == .endOfStream || status == .error || (didExhaust && outputBuffer.frameLength == 0) {
                return total
            }
        }
    }

    private static func supplyInputBuffer(
        input: AVAudioFile,
        buffer: AVAudioPCMBuffer,
        outStatus: UnsafeMutablePointer<AVAudioConverterInputStatus>,
        didExhaust: inout Bool,
        readError: inout (any Error)?
    ) -> AVAudioBuffer? {
        if input.framePosition >= input.length {
            didExhaust = true
            outStatus.pointee = .endOfStream
            return nil
        }
        do {
            buffer.frameLength = 0
            try input.read(into: buffer, frameCount: readCapacity)
            guard buffer.frameLength > 0 else {
                didExhaust = true
                outStatus.pointee = .endOfStream
                return nil
            }
            outStatus.pointee = .haveData
            return buffer
        } catch {
            readError = error
            outStatus.pointee = .noDataNow
            return nil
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
