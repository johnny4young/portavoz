import AVFoundation
import FluidAudio
import Foundation
import ModelStoreKit
import PortavozCore

/// Fail-closed errors for the research-only Cohere Transcribe 2.0 adapter.
public enum CohereTranscribe2Error: Error, Equatable, LocalizedError, Sendable {
    case unsupportedLanguage(String)
    case vocabularyUnsupported
    case invalidAudioChunk(index: Int)
    case invalidAudioFormat
    case invalidModelLayout(String)

    public var errorDescription: String? {
        switch self {
        case .unsupportedLanguage(let language):
            return "Cohere Transcribe 2.0 does not support language \(language)"
        case .vocabularyUnsupported:
            return "Cohere Transcribe 2.0 research adapter does not support vocabulary prompts"
        case .invalidAudioChunk(let index):
            return "invalid audio chunk at index \(index)"
        case .invalidAudioFormat:
            return "Cohere Transcribe 2.0 requires readable audio with a positive sample rate"
        case .invalidModelLayout(let path):
            return "unverified Cohere Transcribe 2.0 model layout entry: \(path)"
        }
    }
}

/// Cohere Transcribe 2.0 FP16 CoreML engine for high-accuracy batch
/// transcription (opt-in Refine/Import and `portavoz-cli bench-live`).
///
/// The model is window-based (35 s encoder), not true token-streaming:
/// `transcribe(_:hints:)` buffers the input stream until EOF and runs
/// `CoherePipeline.transcribeLong` with pause-aligned chunking and silence
/// skipping. Parakeet v3 remains the live engine and Whisper Turbo the default.
public final class CohereTranscribe2Engine: TranscriptionEngine, @unchecked Sendable {
    /// Opaque verified preparation evidence from `ModelStore`.
    public struct PreparedModel: Sendable {
        public let descriptorID: String
        fileprivate let modelLease: ModelStore.ModelLease
    }

    /// Progress reported while verifying or downloading the pinned FP16 bundle.
    public struct PreparationProgress: Sendable {
        public let completedBytes: Int
        public let totalBytes: Int
        public let currentPath: String
        public let isDownloading: Bool

        public var fraction: Double {
            totalBytes > 0 ? Double(completedBytes) / Double(totalBytes) : 0
        }
    }

    public let descriptor = EngineDescriptor(
        id: "cohere-transcribe-2.0-f16",
        displayName: "Cohere Transcribe 2.0 FP16",
        languages: CohereAsrConfig.Language.allCases.map(\.rawValue),
        realTimeFactor: 0.12,
        runsOnDevice: true,
        approximateMemoryMB: 4_100
    )

    private let pipeline: CoherePipeline
    private let models: CoherePipeline.LoadedModels
    private let installationLease: ModelStore.ModelLease?

    private init(
        pipeline: CoherePipeline,
        models: CoherePipeline.LoadedModels,
        installationLease: ModelStore.ModelLease? = nil
    ) {
        self.pipeline = pipeline
        self.models = models
        self.installationLease = installationLease
    }

    public static func load(
        fromVerifiedDirectory directory: URL,
        wordTimestamps: Bool = true
    ) async throws -> CohereTranscribe2Engine {
        try await load(
            directory: directory,
            installationLease: nil,
            wordTimestamps: wordTimestamps)
    }

    /// Verifies and downloads missing artifacts through `ModelStore` without
    /// allocating CoreML weights yet, so Settings and Refine share one task.
    public static func prepare(
        store: ModelStore,
        descriptor: ModelDescriptor = ModelCatalog.cohereTranscribe2,
        progress: (@Sendable (PreparationProgress) -> Void)? = nil
    ) async throws -> PreparedModel {
        let totalBytes = descriptor.totalSizeBytes
        _ = try await store.ensureAvailable(descriptor) { update in
            progress?(PreparationProgress(
                completedBytes: Int(Double(totalBytes) * update.fraction),
                totalBytes: totalBytes,
                currentPath: update.currentPath,
                isDownloading: update.totalBytes > 0))
        }
        let lease = try await store.lease(descriptor)
        progress?(PreparationProgress(
            completedBytes: totalBytes,
            totalBytes: totalBytes,
            currentPath: "",
            isDownloading: false))
        return PreparedModel(descriptorID: descriptor.id, modelLease: lease)
    }

    public static func loadPrepared(
        _ prepared: PreparedModel,
        wordTimestamps: Bool = true
    ) async throws -> CohereTranscribe2Engine {
        try await loadLeased(prepared.modelLease, wordTimestamps: wordTimestamps)
    }

    public static func loadLeased(
        _ installation: ModelStore.ModelLease,
        wordTimestamps: Bool = true
    ) async throws -> CohereTranscribe2Engine {
        try await load(
            directory: installation.directory,
            installationLease: installation,
            wordTimestamps: wordTimestamps)
    }

    private static func load(
        directory: URL,
        installationLease: ModelStore.ModelLease?,
        wordTimestamps: Bool
    ) async throws -> CohereTranscribe2Engine {
        try CohereTranscribe2ModelLayout.validate(directory: directory)
        let models = try await CoherePipeline.loadModels(
            encoderDir: directory,
            decoderDir: directory,
            vocabDir: directory,
            model: .transcribe2,
            decoderVariant: .v4,
            wordTimestamps: wordTimestamps)
        return CohereTranscribe2Engine(
            pipeline: CoherePipeline(),
            models: models,
            installationLease: installationLease)
    }

    /// Validates hints without downloading or loading model weights.
    /// A nil or empty language enables Cohere 2.0's `<|unklang|>` auto-detection.
    public static func validate(hints: TranscriptionHints) throws -> CohereAsrConfig.Language? {
        guard hints.vocabulary.isEmpty else {
            throw CohereTranscribe2Error.vocabularyUnsupported
        }
        return try resolveLanguage(hints.language)
    }

    static func resolveLanguage(_ raw: String?) throws -> CohereAsrConfig.Language? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        guard let code = LanguageCode(trimmed)?.identifier,
              let resolved = CohereAsrConfig.Language(rawValue: code)
        else {
            throw CohereTranscribe2Error.unsupportedLanguage(trimmed)
        }
        return resolved
    }

    public func transcribe(
        _ audio: AsyncStream<AudioChunk>,
        hints: TranscriptionHints
    ) -> AsyncThrowingStream<TranscriptSegment, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let language = try Self.validate(hints: hints)
                    let meetingID = MeetingID()
                    var collected: [Float] = []
                    var chunkChannel: AudioChannel = .microphone
                    var converter: AVAudioConverter?
                    var sourceRate: Double = 0
                    var index = 0
                    for await chunk in audio {
                        try Task.checkCancellation()
                        guard chunk.sampleRate.isFinite, chunk.sampleRate > 0,
                              chunk.timestamp.isFinite,
                              chunk.samples.allSatisfy(\.isFinite)
                        else {
                            throw CohereTranscribe2Error.invalidAudioChunk(index: index)
                        }
                        if index == 0 { chunkChannel = chunk.channel }
                        let resampled = try Self.resampleTo16k(
                            samples: chunk.samples,
                            sampleRate: chunk.sampleRate,
                            converter: &converter,
                            cachedRate: &sourceRate)
                        collected.append(contentsOf: resampled)
                        index += 1
                    }
                    collected.append(contentsOf: try Self.flushResampler(converter))
                    guard !collected.isEmpty else {
                        continuation.finish()
                        return
                    }
                    let duration = Double(collected.count) / Double(CohereAsrConfig.sampleRate)
                    let result = try await pipeline.transcribeLong(
                        audio: collected,
                        models: models,
                        language: language,
                        transcriptMode: .clean,
                        chunking: .pauseAligned(),
                        skipSilentWindows: true,
                        maxConcurrency: 1)
                    let segments = Self.segments(
                        from: result,
                        audioDuration: duration,
                        meetingID: meetingID,
                        channel: chunkChannel,
                        language: language?.rawValue)
                    for segment in segments {
                        continuation.yield(segment)
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// Batch transcription entry point for Refine and Import. Falls back to
    /// Cohere's `<|unklang|>` auto-detection when a user preference names a
    /// language outside Cohere's 14 supported languages.
    public func transcribeFile(
        at url: URL,
        hints: TranscriptionHints,
        channel: AudioChannel = .system
    ) async throws -> FileTranscription {
        let language = try? Self.resolveLanguage(hints.language)
        return try await transcribeFile(
            at: url,
            language: language?.rawValue,
            skipSilentWindows: true,
            pauseAligned: true,
            channel: channel,
            meetingID: hints.meetingID ?? MeetingID())
    }

    /// Runs `transcribeLong` over a file resampled to 16 kHz mono Float32.
    public func transcribeFile(
        at url: URL,
        language rawLanguage: String? = nil,
        skipSilentWindows: Bool = true,
        pauseAligned: Bool = true,
        channel: AudioChannel = .system,
        meetingID: MeetingID = MeetingID()
    ) async throws -> FileTranscription {
        let language = try Self.resolveLanguage(rawLanguage)
        let started = ContinuousClock.now
        let samples = try Self.loadMono16k(at: url)
        let duration = Double(samples.count) / Double(CohereAsrConfig.sampleRate)
        let result = try await pipeline.transcribeLong(
            audio: samples,
            models: models,
            language: language,
            transcriptMode: .clean,
            chunking: pauseAligned ? .pauseAligned() : .automatic,
            skipSilentWindows: skipSilentWindows,
            maxConcurrency: 1)
        let elapsed = started.duration(to: .now)
        let processingTime = Double(elapsed.components.seconds)
            + Double(elapsed.components.attoseconds) / 1e18
        let segments = Self.segments(
            from: result,
            audioDuration: duration,
            meetingID: meetingID,
            channel: channel,
            language: language?.rawValue)
        return FileTranscription(
            text: result.text,
            segments: segments,
            audioDuration: duration,
            processingTime: processingTime)
    }

    static func loadMono16k(at url: URL) throws -> [Float] {
        let file = try AVAudioFile(forReading: url)
        let format = file.processingFormat
        guard format.sampleRate.isFinite, format.sampleRate > 0, format.channelCount > 0 else {
            throw CohereTranscribe2Error.invalidAudioFormat
        }
        let targetRate = Double(CohereAsrConfig.sampleRate)
        let frameCap: AVAudioFrameCount = 65_536
        guard let readBuffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frameCap) else {
            throw CohereTranscribe2Error.invalidAudioFormat
        }
        var output: [Float] = []
        output.reserveCapacity(Int((Double(file.length) * targetRate / format.sampleRate).rounded(.up)))
        var converter: AVAudioConverter?
        var cachedRate: Double = 0
        while file.framePosition < file.length {
            try Task.checkCancellation()
            let remaining = AVAudioFrameCount(min(AVAudioFramePosition(frameCap), file.length - file.framePosition))
            try file.read(into: readBuffer, frameCount: remaining)
            guard readBuffer.frameLength > 0 else { break }
            let mono = monoSamples(from: readBuffer)
            let chunk = try resampleTo16k(
                samples: mono,
                sampleRate: format.sampleRate,
                converter: &converter,
                cachedRate: &cachedRate)
            output.append(contentsOf: chunk)
        }
        output.append(contentsOf: try flushResampler(converter))
        return output
    }

    private static func monoSamples(from buffer: AVAudioPCMBuffer) -> [Float] {
        let frames = Int(buffer.frameLength)
        guard frames > 0, let data = buffer.floatChannelData else { return [] }
        let channels = Int(buffer.format.channelCount)
        if channels == 1 {
            return Array(UnsafeBufferPointer(start: data[0], count: frames))
        }
        var out = [Float](repeating: 0, count: frames)
        for ch in 0..<channels {
            let ptr = data[ch]
            for i in 0..<frames { out[i] += ptr[i] }
        }
        let scale = 1 / Float(channels)
        for i in 0..<frames { out[i] *= scale }
        return out
    }

    private static func resampleTo16k(
        samples: [Float],
        sampleRate: Double,
        converter: inout AVAudioConverter?,
        cachedRate: inout Double
    ) throws -> [Float] {
        let targetRate = Double(CohereAsrConfig.sampleRate)
        guard !samples.isEmpty else { return [] }
        if sampleRate == targetRate { return samples }
        if converter == nil || cachedRate != sampleRate {
            guard let sourceFormat = AVAudioFormat(
                commonFormat: .pcmFormatFloat32, sampleRate: sampleRate, channels: 1, interleaved: false),
                let targetFormat = AVAudioFormat(
                    commonFormat: .pcmFormatFloat32, sampleRate: targetRate, channels: 1, interleaved: false),
                let created = AVAudioConverter(from: sourceFormat, to: targetFormat)
            else {
                throw CohereTranscribe2Error.invalidAudioFormat
            }
            converter = created
            cachedRate = sampleRate
        }
        guard let activeConverter = converter,
              let inputBuffer = AVAudioPCMBuffer(
                pcmFormat: activeConverter.inputFormat,
                frameCapacity: AVAudioFrameCount(samples.count))
        else { throw CohereTranscribe2Error.invalidAudioFormat }
        inputBuffer.frameLength = AVAudioFrameCount(samples.count)
        if let dst = inputBuffer.floatChannelData?[0] {
            samples.withUnsafeBufferPointer { src in
                guard let base = src.baseAddress else { return }
                dst.update(from: base, count: samples.count)
            }
        }
        let outCap = AVAudioFrameCount((Double(samples.count) * targetRate / sampleRate).rounded(.up) + 16)
        guard let outBuffer = AVAudioPCMBuffer(
            pcmFormat: activeConverter.outputFormat, frameCapacity: outCap)
        else { throw CohereTranscribe2Error.invalidAudioFormat }
        let fed = OneShotBufferBox(inputBuffer)
        var conversionError: NSError?
        let status = activeConverter.convert(to: outBuffer, error: &conversionError) { _, outStatus in
            // `.endOfStream` here would close the converter for every later chunk.
            guard let next = fed.take() else {
                outStatus.pointee = .noDataNow
                return nil
            }
            outStatus.pointee = .haveData
            return next
        }
        if status == .error {
            throw conversionError ?? CohereTranscribe2Error.invalidAudioFormat
        }
        return monoSamples(from: outBuffer)
    }

    /// Ends the stream once so the converter releases the frames it still holds.
    private static func flushResampler(_ converter: AVAudioConverter?) throws -> [Float] {
        guard let converter else { return [] }
        var output: [Float] = []
        while let buffer = AVAudioPCMBuffer(pcmFormat: converter.outputFormat, frameCapacity: 4_096) {
            var conversionError: NSError?
            let status = converter.convert(to: buffer, error: &conversionError) { _, outStatus in
                outStatus.pointee = .endOfStream
                return nil
            }
            if status == .error {
                throw conversionError ?? CohereTranscribe2Error.invalidAudioFormat
            }
            let samples = monoSamples(from: buffer)
            output.append(contentsOf: samples)
            if status != .haveData || samples.isEmpty { break }
        }
        return output
    }
}

extension CohereTranscribe2Engine {
    static func segments(
        from result: CoherePipeline.TranscriptionResult,
        audioDuration: TimeInterval,
        meetingID: MeetingID,
        channel: AudioChannel,
        language: String?
    ) -> [TranscriptSegment] {
        let covered = coveredTimings(
            result.text, timings: result.tokenTimings ?? [], audioDuration: audioDuration)
        return ParakeetSegmentMapper.segments(
            fromBatchText: result.text,
            tokenTimings: covered.timings,
            audioDuration: audioDuration,
            confidence: 1.0,
            meetingID: meetingID,
            channel: channel,
            language: language,
            interpolatedTokenIndices: covered.interpolatedIndices)
    }

    /// The mapper builds text from timings, so words the aligner left untimed
    /// (a window it could not align) get times spread between their timed
    /// neighbours. Lists that do not follow the text word for word, such as
    /// per-character Japanese or Chinese timings, pass through unchanged.
    /// `interpolatedIndices` marks the spread entries.
    private static let maxAlignmentDPCells = 2_000_000

    static func coveredTimings(
        _ text: String,
        timings: [TokenTiming],
        audioDuration: TimeInterval
    ) -> (timings: [TokenTiming], interpolatedIndices: Set<Int>) {
        guard !timings.isEmpty else { return (timings, []) }
        let words = text.split(whereSeparator: \.isWhitespace).map { "▁" + $0 }
        guard words.count > timings.count else { return (timings, []) }
        guard let matched = alignTimings(timings, to: words),
              matched.contains(where: { $0 == nil })
        else {
            return (timings, [])
        }
        var covered: [TokenTiming] = []
        var interpolatedIndices: Set<Int> = []
        var index = 0
        while index < matched.count {
            if let timing = matched[index] {
                covered.append(timing)
                index += 1
                continue
            }
            var end = index
            while end < matched.count, matched[end] == nil { end += 1 }
            let start = covered.last?.endTime ?? 0
            let stop = (end < matched.count ? matched[end] : nil)?.startTime ?? audioDuration
            let step = max(0, stop - start) / Double(end - index)
            for offset in index..<end {
                let wordStart = start + step * Double(offset - index)
                interpolatedIndices.insert(covered.count)
                covered.append(TokenTiming(
                    token: words[offset], tokenId: -1,
                    startTime: wordStart, endTime: wordStart + step, confidence: 0))
            }
            index = end
        }
        return (covered, interpolatedIndices)
    }

    private static let alignmentUnreachable = Int.min / 4

    /// Aligns timed tokens to whitespace-split words while maximizing contiguous
    /// runs, so a common word inside an earlier untimed window cannot steal the
    /// first token of a later aligned window. Bounded by `slack` and cell cap.
    private static func alignTimings(
        _ timings: [TokenTiming],
        to words: [String]
    ) -> [TokenTiming?]? {
        let count = timings.count
        let slack = words.count - count
        let stride = slack + 1
        guard count > 0, slack > 0 else { return nil }
        guard count <= maxAlignmentDPCells / stride else {
            return greedyAlignTimings(timings, to: words)
        }
        var prev = [Int](repeating: alignmentUnreachable, count: stride)
        var curr = [Int](repeating: alignmentUnreachable, count: stride)
        var back = [Int32](repeating: -1, count: count * stride)

        guard seedFirstAlignmentRow(timings[0].token, words: words, slack: slack, into: &prev) else {
            return nil
        }
        for timingIndex in 1..<count {
            let matchedRow = fillAlignmentRow(
                timingIndex: timingIndex,
                token: timings[timingIndex].token,
                words: words,
                slack: slack,
                prev: prev,
                curr: &curr,
                back: &back)
            guard matchedRow else { return nil }
            swap(&prev, &curr)
        }
        return reconstructAlignment(timings: timings, wordCount: words.count, prev: prev, back: back)
    }

    private static func seedFirstAlignmentRow(
        _ firstToken: String,
        words: [String],
        slack: Int,
        into prev: inout [Int]
    ) -> Bool {
        var anyFirst = false
        for skipped in 0...slack where words[skipped] == firstToken {
            prev[skipped] = 0
            anyFirst = true
        }
        return anyFirst
    }

    // swiftlint:disable:next function_parameter_count
    private static func fillAlignmentRow(
        timingIndex: Int,
        token: String,
        words: [String],
        slack: Int,
        prev: [Int],
        curr: inout [Int],
        back: inout [Int32]
    ) -> Bool {
        let rowOffset = timingIndex * (slack + 1)
        var bestPrefixScore = alignmentUnreachable
        var bestPrefixSkip: Int32 = -1
        var anyMatch = false

        for skipped in 0...slack {
            let prevScore = prev[skipped]
            var score = alignmentUnreachable
            var origin: Int32 = -1
            if words[timingIndex + skipped] == token {
                if prevScore != alignmentUnreachable {
                    score = prevScore + 1
                    origin = Int32(skipped)
                }
                if bestPrefixScore > score {
                    score = bestPrefixScore
                    origin = bestPrefixSkip
                }
                if score != alignmentUnreachable { anyMatch = true }
            }
            curr[skipped] = score
            back[rowOffset + skipped] = origin
            if prevScore > bestPrefixScore {
                bestPrefixScore = prevScore
                bestPrefixSkip = Int32(skipped)
            }
        }
        return anyMatch
    }

    private static func reconstructAlignment(
        timings: [TokenTiming],
        wordCount: Int,
        prev: [Int],
        back: [Int32]
    ) -> [TokenTiming?]? {
        let count = timings.count
        let slack = wordCount - count
        let stride = slack + 1
        var bestSkip = -1
        var bestScore = alignmentUnreachable
        for skipped in 0...slack where prev[skipped] > bestScore {
            bestScore = prev[skipped]
            bestSkip = skipped
        }
        guard bestSkip >= 0 else { return nil }

        var matched = [TokenTiming?](repeating: nil, count: wordCount)
        var skipped = bestSkip
        for timingIndex in Swift.stride(from: count - 1, through: 0, by: -1) {
            matched[timingIndex + skipped] = timings[timingIndex]
            if timingIndex > 0 {
                skipped = Int(back[timingIndex * stride + skipped])
            }
        }
        return matched
    }

    private static func greedyAlignTimings(
        _ timings: [TokenTiming],
        to words: [String]
    ) -> [TokenTiming?]? {
        var matched: [TokenTiming?] = []
        matched.reserveCapacity(words.count)
        var next = 0
        for word in words {
            if next < timings.count, timings[next].token == word {
                matched.append(timings[next])
                next += 1
            } else {
                matched.append(nil)
            }
        }
        return next == timings.count ? matched : nil
    }
}

private final class OneShotBufferBox: @unchecked Sendable {
    private var buffer: AVAudioPCMBuffer?

    init(_ buffer: AVAudioPCMBuffer) {
        self.buffer = buffer
    }

    func take() -> AVAudioPCMBuffer? {
        defer { buffer = nil }
        return buffer
    }
}

/// Exact directory fence around FluidAudio's fallback bundle lookup so legacy
/// fp16-pow exports (`v1`/`v2`/`v3` decoder) can never silently shadow `v3`/`v4`.
enum CohereTranscribe2ModelLayout {
    static func validate(
        directory: URL,
        descriptor: ModelDescriptor = ModelCatalog.cohereTranscribe2,
        fileManager: FileManager = .default
    ) throws {
        let rootValues = try directory.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard rootValues.isDirectory == true, rootValues.isSymbolicLink != true else {
            throw CohereTranscribe2Error.invalidModelLayout(".")
        }
        let expectedFiles = Set(descriptor.artifacts.map(\.path))
        let expectedDirectories = Set(expectedFiles.flatMap(parentDirectories))
        var discoveredFiles: Set<String> = []
        var pending = [directory]

        while let current = pending.popLast() {
            let entries = try fileManager.contentsOfDirectory(
                at: current,
                includingPropertiesForKeys: [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey],
                options: [.skipsHiddenFiles])
            for entry in entries {
                let relativePath = try relativePath(of: entry, under: directory)
                let values = try entry.resourceValues(forKeys: [
                    .isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey
                ])
                guard values.isSymbolicLink != true else {
                    throw CohereTranscribe2Error.invalidModelLayout(relativePath)
                }
                if values.isDirectory == true {
                    guard expectedDirectories.contains(relativePath) else {
                        throw CohereTranscribe2Error.invalidModelLayout(relativePath)
                    }
                    pending.append(entry)
                } else if values.isRegularFile == true {
                    guard expectedFiles.contains(relativePath) else {
                        throw CohereTranscribe2Error.invalidModelLayout(relativePath)
                    }
                    discoveredFiles.insert(relativePath)
                } else {
                    throw CohereTranscribe2Error.invalidModelLayout(relativePath)
                }
            }
        }

        if let missing = expectedFiles.subtracting(discoveredFiles).min() {
            throw CohereTranscribe2Error.invalidModelLayout(missing)
        }
    }

    private static func parentDirectories(of path: String) -> [String] {
        let components = path.split(separator: "/").map(String.init)
        guard components.count > 1 else { return [] }
        return (1..<components.count).map { components.prefix($0).joined(separator: "/") }
    }

    private static func relativePath(of url: URL, under directory: URL) throws -> String {
        let root = directory.standardizedFileURL.path
        let path = url.standardizedFileURL.path
        let prefix = root.hasSuffix("/") ? root : root + "/"
        guard path.hasPrefix(prefix) else {
            throw CohereTranscribe2Error.invalidModelLayout(url.lastPathComponent)
        }
        return String(path.dropFirst(prefix.count))
    }
}
