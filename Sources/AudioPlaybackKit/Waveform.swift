import Accelerate
import AVFoundation
import Foundation

/// Downsamples a meeting's audio into a fixed number of amplitude columns
/// for the scrubber waveform (M11/D27). Each column also records whether
/// the microphone (you) or the system channel (them) was louder there, so
/// the render can tint "who was talking" without full diarization.
public enum Waveform {
    public struct Bucket: Sendable, Equatable {
        /// Peak amplitude in this slice, normalized to 0…1 across the meeting.
        public let amplitude: Float
        /// True when your mic was louder than the system channel here.
        public let micDominant: Bool

        public init(amplitude: Float, micDominant: Bool) {
            self.amplitude = amplitude
            self.micDominant = micDominant
        }
    }

    /// Pure and synchronous — a long meeting reads a lot of frames, so call
    /// it from a background task. Returns `[]` when nothing is readable.
    public static func generate(micFile: URL?, systemFile: URL?, buckets: Int) -> [Bucket] {
        generate(
            micFile: micFile,
            systemFile: systemFile,
            buckets: buckets,
            cancellationCheck: {})
    }

    /// Task-scoped generation for interactive presentation. Cancellation of
    /// the caller stops the detached file reader at the next bounded chunk;
    /// finalized source audio is read-only and remains the authoritative
    /// evidence.
    public static func generateCancellable(
        micFile: URL?,
        systemFile: URL?,
        buckets: Int
    ) async throws -> [Bucket] {
        try Task.checkCancellation()
        let worker = Task.detached(priority: .userInitiated) {
            try generate(
                micFile: micFile,
                systemFile: systemFile,
                buckets: buckets,
                cancellationCheck: { try Task.checkCancellation() })
        }
        return try await withTaskCancellationHandler {
            try await worker.value
        } onCancel: {
            worker.cancel()
        }
    }

    /// Internal deterministic seam used to prove cancellation between bounded
    /// reads without relying on timing in tests.
    static func generate(
        micFile: URL?,
        systemFile: URL?,
        buckets: Int,
        cancellationCheck: () throws -> Void
    ) rethrows -> [Bucket] {
        try cancellationCheck()
        guard buckets > 0 else { return [] }
        let micAudio = readable(micFile)
        let systemAudio = readable(systemFile)
        // Playback starts both channels at zero, so a channel that stopped early
        // must end early here too instead of stretching over the whole scrubber.
        let timeline = max(duration(of: micAudio), duration(of: systemAudio))
        let mic = try envelope(
            of: micAudio,
            timeline: timeline,
            buckets: buckets,
            cancellationCheck: cancellationCheck)
        let system = try envelope(
            of: systemAudio,
            timeline: timeline,
            buckets: buckets,
            cancellationCheck: cancellationCheck)
        try cancellationCheck()
        guard !mic.isEmpty || !system.isEmpty else { return [] }

        var raw = [(amplitude: Float, micDominant: Bool)](
            repeating: (0, false), count: buckets)
        var peak: Float = 0
        for index in 0..<buckets {
            let m = index < mic.count ? mic[index] : 0
            let s = index < system.count ? system[index] : 0
            let amp = max(m, s)
            raw[index] = (amp, m >= s)
            peak = max(peak, amp)
        }
        let scale = peak > 0 ? 1 / peak : 1
        return raw.map { Bucket(amplitude: min(1, $0.amplitude * scale), micDominant: $0.micDominant) }
    }

    /// Peak amplitude below which a bucket counts as silence.
    public static let silenceThreshold: Float = 0.06

    /// Silent stretches (M11 skip-silence): runs of buckets under
    /// `threshold` lasting at least `minLength`, as second ranges over the
    /// meeting `duration`. Pure, so it's unit-tested.
    public static func silentRanges(
        _ buckets: [Bucket],
        duration: TimeInterval,
        threshold: Float = silenceThreshold,
        minLength: TimeInterval = 1.2
    ) -> [ClosedRange<TimeInterval>] {
        guard !buckets.isEmpty, duration > 0 else { return [] }
        let per = duration / Double(buckets.count)
        var ranges: [ClosedRange<TimeInterval>] = []
        var runStart: Int?
        func close(_ endIndex: Int, _ endTime: TimeInterval) {
            guard let start = runStart else { return }
            let startTime = Double(start) * per
            if endTime - startTime >= minLength { ranges.append(startTime...endTime) }
            runStart = nil
        }
        for (index, bucket) in buckets.enumerated() {
            if bucket.amplitude < threshold {
                if runStart == nil { runStart = index }
            } else {
                close(index, Double(index) * per)
            }
        }
        close(buckets.count, duration)
        return ranges
    }

    private static func readable(_ url: URL?) -> AVAudioFile? {
        guard let url, let file = try? AVAudioFile(forReading: url), file.length > 0 else { return nil }
        return file
    }

    private static func duration(of file: AVAudioFile?) -> TimeInterval {
        guard let file else { return 0 }
        return Double(file.length) / file.processingFormat.sampleRate
    }

    /// Per-bucket peak amplitude of one file over the shared `timeline`
    /// (empty when unreadable).
    private static func envelope(
        of file: AVAudioFile?,
        timeline: TimeInterval,
        buckets: Int,
        cancellationCheck: () throws -> Void
    ) rethrows -> [Float] {
        try cancellationCheck()
        guard let file else { return [] }
        let total = file.length
        // The longest channel keeps its exact frame count, so equal-length
        // channels bucket exactly as they did per file.
        let timelineFrames = duration(of: file) >= timeline
            ? total
            : max(total, AVAudioFramePosition((timeline * file.processingFormat.sampleRate).rounded()))

        let framesPerBucket = max(1, Int(timelineFrames) / buckets)
        var result = [Float](repeating: 0, count: buckets)
        let chunkCapacity = AVAudioFrameCount(min(Int(total), 1 << 16))
        guard
            let buffer = AVAudioPCMBuffer(
                pcmFormat: file.processingFormat, frameCapacity: chunkCapacity)
        else { return result }

        var frameIndex = 0
        while file.framePosition < total {
            try cancellationCheck()
            do { try file.read(into: buffer) } catch { break }
            try cancellationCheck()
            let count = Int(buffer.frameLength)
            guard count > 0, let channelData = buffer.floatChannelData else { break }
            let channels = Int(buffer.format.channelCount)
            var offset = 0
            while offset < count {
                let bucket = min(buckets - 1, (frameIndex + offset) / framesPerBucket)
                let endOffset = bucket == buckets - 1
                    ? count
                    : min(count, (bucket + 1) * framesPerBucket - frameIndex)
                let span = endOffset - offset
                guard span > 0 else { break }
                var peak: Float = 0
                for channel in 0..<channels {
                    var channelPeak: Float = 0
                    vDSP_maxmgv(
                        channelData[channel].advanced(by: offset),
                        1,
                        &channelPeak,
                        vDSP_Length(span))
                    peak = max(peak, channelPeak)
                }
                result[bucket] = max(result[bucket], peak)
                offset = endOffset
            }
            frameIndex += count
        }
        return result
    }
}
