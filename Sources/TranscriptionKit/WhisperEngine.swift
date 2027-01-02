import AVFoundation
import Foundation
import ModelStoreKit
import PortavozCore
import WhisperKit

/// Whisper large-v3-turbo via WhisperKit — the quality re-pass (D7:
/// `finalTranscription`). Slower and heavier than Parakeet on purpose:
/// it runs once, after the meeting, and replaces the live transcript.
///
/// Both the CoreML model and the tokenizer load from directories the
/// `ModelStore` verified; WhisperKit is configured to never download.
public actor WhisperEngine {
    /// Opaque evidence that both the selected model and shared tokenizer were
    /// downloaded through ModelStore and passed their pinned integrity checks.
    /// Only TranscriptionKit can construct this token, so loading can never
    /// bypass verified preparation.
    public struct PreparedModel: Sendable {
        public let descriptorID: String
        fileprivate let modelLease: ModelStore.ModelLease
        fileprivate let tokenizerLease: ModelStore.ModelLease

        fileprivate var modelDirectory: URL { modelLease.directory }
        fileprivate var tokenizerDirectory: URL { tokenizerLease.directory }
    }

    /// One progress domain across the model and tokenizer downloads. This
    /// prevents progress from jumping back to zero between the two stores.
    public struct PreparationProgress: Sendable {
        public let completedBytes: Int
        public let totalBytes: Int
        public let currentPath: String
        /// True only when ModelStore found missing or corrupt artifacts that
        /// are actively being fetched. Re-hashing files already on disk is
        /// verification, not a download.
        public let isDownloading: Bool

        public var fraction: Double {
            totalBytes > 0 ? Double(completedBytes) / Double(totalBytes) : 0
        }
    }

    private let pipe: WhisperKit
    private let installationLeases: [ModelStore.ModelLease]

    private init(pipe: WhisperKit, installationLeases: [ModelStore.ModelLease]) {
        self.pipe = pipe
        self.installationLeases = installationLeases
    }

    /// Ensures model + tokenizer are downloaded/verified, then loads. The
    /// descriptor selects the quality vs. disk trade-off (turbo 1.6 GB vs.
    /// the 626 MB compact variant, M12).
    public static func loadRecommended(
        store: ModelStore,
        descriptor: ModelDescriptor = ModelCatalog.whisperLargeV3Turbo,
        progress: (@Sendable (PreparationProgress) -> Void)? = nil
    ) async throws -> WhisperEngine {
        let prepared = try await prepare(
            store: store,
            descriptor: descriptor,
            progress: progress)
        return try await loadPrepared(prepared)
    }

    /// Downloads and verifies without allocating Whisper's model runtime. The
    /// returned token can be retained by an app-scoped coordinator and joined
    /// later by Refine or Import.
    public static func prepare(
        store: ModelStore,
        descriptor: ModelDescriptor = ModelCatalog.whisperLargeV3Turbo,
        progress: (@Sendable (PreparationProgress) -> Void)? = nil
    ) async throws -> PreparedModel {
        let tokenizer = ModelCatalog.whisperTokenizer
        let modelBytes = descriptor.totalSizeBytes
        let tokenizerBytes = tokenizer.totalSizeBytes
        let totalBytes = modelBytes + tokenizerBytes
        _ = try await store.ensureAvailable(descriptor) { update in
            progress?(PreparationProgress(
                completedBytes: Int(Double(modelBytes) * update.fraction),
                totalBytes: totalBytes,
                currentPath: update.currentPath,
                isDownloading: update.totalBytes > 0))
        }
        let modelLease = try await store.lease(descriptor)
        progress?(PreparationProgress(
            completedBytes: modelBytes,
            totalBytes: totalBytes,
            currentPath: "",
            isDownloading: false))
        _ = try await store.ensureAvailable(tokenizer) { update in
            progress?(PreparationProgress(
                completedBytes: modelBytes
                    + Int(Double(tokenizerBytes) * update.fraction),
                totalBytes: totalBytes,
                currentPath: update.currentPath,
                isDownloading: update.totalBytes > 0))
        }
        let tokenizerLease = try await store.lease(tokenizer)
        progress?(PreparationProgress(
            completedBytes: totalBytes,
            totalBytes: totalBytes,
            currentPath: "",
            isDownloading: false))
        return PreparedModel(
            descriptorID: descriptor.id,
            modelLease: modelLease,
            tokenizerLease: tokenizerLease)
    }

    /// Loads only from opaque verified preparation evidence. A failed load
    /// retries exactly once on CPU-only compute — accelerator context
    /// creation is the recurring field failure class (ANE/GPU contention,
    /// stale Metal contexts), and slow refine beats no refine. A cancel
    /// never triggers the second load.
    public static func loadPrepared(_ prepared: PreparedModel) async throws -> WhisperEngine {
        try await AcceleratorFallback.run {
            try await load(prepared, computeOptions: nil)
        } cpuFallback: {
            try await load(
                prepared,
                computeOptions: ModelComputeOptions(
                    melCompute: .cpuOnly,
                    audioEncoderCompute: .cpuOnly,
                    textDecoderCompute: .cpuOnly))
        }
    }

    private static func load(
        _ prepared: PreparedModel,
        computeOptions: ModelComputeOptions?
    ) async throws -> WhisperEngine {
        let config = WhisperKitConfig(
            modelFolder: prepared.modelDirectory.path,
            tokenizerFolder: prepared.tokenizerDirectory,
            computeOptions: computeOptions,
            verbose: false,
            load: true,
            download: false
        )
        let pipe = try await WhisperKit(config)
        // After loading: WhisperKit only loads and unloads its own decoder class.
        pipe.textDecoder = WindowScoringTextDecoder(
            pipe.textDecoder, firstTokenLogProbThreshold: firstTokenLogProbThreshold)
        return WhisperEngine(
            pipe: pipe,
            installationLeases: [prepared.modelLease, prepared.tokenizerLease])
    }

    /// Default word-timestamp extraction policy (gated by paired Apple Silicon benchmark, D728).
    public static let defaultWordTimestamps = false

    /// Batch quality transcription. Segments come out sentence-sized with
    /// Whisper's native punctuation and timestamps.
    ///
    /// With a `speechDetector`, only detected speech is decoded, window by
    /// window, each with one language from the supported set. Without one, or
    /// when detection fails, the whole file goes through WhisperKit's chunker.
    public func transcribeFile(
        at url: URL,
        hints: TranscriptionHints = TranscriptionHints(),
        channel: AudioChannel = .system,
        speechDetector: (any SpeechRegionDetecting)? = nil,
        discontinuities: [Range<TimeInterval>] = [],
        wordTimestamps: Bool = WhisperEngine.defaultWordTimestamps
    ) async throws -> FileTranscription {
        // Domain vocabulary rides in as conditioning context (biasing, not
        // forcing); WhisperKit filters special tokens out of the prompt.
        var promptTokens: [Int]?
        if let language = hints.language,
            let prompt = VocabularyPrompt.text(hints.vocabulary, language: language),
            let tokenizer = pipe.tokenizer {
            promptTokens = tokenizer.encode(text: " " + prompt)
        }
        let options = Self.decodingOptions(
            for: hints, promptTokens: promptTokens, wordTimestamps: wordTimestamps)
        let started = Date()
        // Load + peak-normalize ourselves: WhisperKit's energy VAD has an
        // absolute threshold and quiet meetings sit right at it.
        var samples = try AudioProcessor.loadAudioAsFloatArray(fromPath: url.path)
        AudioLevel.normalizePeak(&samples)
        let meetingID = hints.meetingID ?? MeetingID()

        let fileDuration = Double(samples.count) / Double(WhisperKit.sampleRate)
        var regions: [ClosedRange<TimeInterval>]?
        if let speechDetector {
            regions = try? await speechDetector.speechRegions(in: samples)
            try Task.checkCancellation()
        }
        var segments: [TranscriptSegment]
        if let regions {
            segments = Self.postprocessSegments(try await transcribeSpeech(
                samples,
                windows: SpeechDecodeWindows.plan(
                    regions, duration: fileDuration, discontinuities: discontinuities),
                options: options,
                meetingID: meetingID,
                channel: channel))
        } else {
            segments = try await transcribeWholeFile(
                samples, options: options, meetingID: meetingID, channel: channel,
                language: hints.language)
        }
        let processingTime = Date().timeIntervalSince(started)

        // timings.inputAudioSeconds under-reports with VAD chunking; the
        // file itself is the truth.
        var duration: TimeInterval = 0
        if let audioFile = try? AVAudioFile(forReading: url) {
            duration = Double(audioFile.length) / audioFile.processingFormat.sampleRate
        }
        let faint = FaintSpeechFilter.filter(segments, samples: samples, sampleRate: Double(WhisperKit.sampleRate))
        segments = faint.kept
        segments.sort { $0.startTime < $1.startTime }
        let text = segments.map(\.text).joined(separator: " ")

        return FileTranscription(
            text: text,
            segments: segments,
            audioDuration: duration,
            processingTime: processingTime,
            // Rows rejected as room noise are not speech Refine lost.
            detectedSpeechSeconds: regions.map {
                max(0, $0.reduce(0) { $0 + $1.upperBound - $1.lowerBound } - faint.droppedSeconds)
            }
        )
    }

    static let firstTokenLogProbThreshold: Float = -1.5

    static func decodingOptions(
        for hints: TranscriptionHints, promptTokens: [Int]?, wordTimestamps: Bool
    ) -> DecodingOptions {
        DecodingOptions(
            task: .transcribe,
            language: hints.language,
            temperature: 0,
            // WhisperKit defaults `detectLanguage` to false while prefill is
            // enabled. With a nil language that silently prefills English,
            // which can turn Spanish turns into English-looking output.
            // Explicit automatic detection makes each VAD chunk choose its
            // spoken language while `.transcribe` preserves that language.
            detectLanguage: Self.shouldDetectLanguage(for: hints),
            wordTimestamps: wordTimestamps,
            // A phrase after a long silence keeps its real start time.
            maxInitialTimestamp: nil,
            promptTokens: promptTokens,
            firstTokenLogProbThreshold: firstTokenLogProbThreshold,
            // The no-speech checks can erase a quiet one-word reply that the
            // speech detector already accepted.
            noSpeechThreshold: nil,
            // The default (16!) races the workers over shared decoder state
            // and chunks vanish SILENTLY: a real 482 s meeting collapsed to
            // 3 segments, non-deterministically, with zero errors surfaced.
            // One worker is correct and cheap — the ANE serializes anyway.
            concurrentWorkerCount: 1,
            chunkingStrategy: .vad
        )
    }

    /// Languages automatic detection may choose for a decoding window.
    static let automaticLanguages: Set<String> = ["en", "es"]

    /// Minimum post-normalization peak amplitude required before retrying a
    /// low-coverage whole-file decode sequentially; digital silence skips retry.
    static let minimumAudiblePeak: Float = 0.01

    static func windowSampleRange(
        for window: Range<TimeInterval>,
        sampleRate: Double,
        sampleCount: Int
    ) -> Range<Int> {
        let lower = max(0, min(sampleCount, Int(window.lowerBound * sampleRate)))
        let upper = max(lower, min(sampleCount, Int(window.upperBound * sampleRate)))
        return lower..<upper
    }

    static func hasAudibleSignal(in samples: [Float]) -> Bool {
        for sample in samples where abs(sample) >= minimumAudiblePeak {
            return true
        }
        return false
    }

    private func transcribeSpeech(
        _ samples: [Float],
        windows: [Range<TimeInterval>],
        options: DecodingOptions,
        meetingID: MeetingID,
        channel: AudioChannel
    ) async throws -> [TranscriptSegment] {
        let rate = Double(WhisperKit.sampleRate)
        let ranges = windows.map {
            Self.windowSampleRange(for: $0, sampleRate: rate, sampleCount: samples.count)
        }
        var languages: [String?] = Array(repeating: options.language, count: windows.count)
        if options.language == nil {
            var detected: [String?] = []
            detected.reserveCapacity(ranges.count)
            for range in ranges {
                let slice = Array(samples[range])
                detected.append(try? await pipe.detectLangauge(audioArray: slice).language)
                try Task.checkCancellation()
            }
            languages = SpeechDecodeWindows.languages(
                detected: detected, allowed: Self.automaticLanguages)
        }

        var segments: [TranscriptSegment] = []
        for (index, range) in ranges.enumerated() {
            var windowOptions = options
            windowOptions.language = languages[index]
            windowOptions.detectLanguage = languages[index] == nil
            windowOptions.chunkingStrategy = nil
            let slice = Array(samples[range])
            let results = try await pipe.transcribe(audioArray: slice, decodeOptions: windowOptions)
            let offset = windows[index].lowerBound
            segments += Self.buildSegments(
                from: results,
                meetingID: meetingID,
                channel: channel,
                language: languages[index],
                includeWordTimings: windowOptions.wordTimestamps,
                audioSampleCount: slice.count
            ).map { $0.shifted(by: offset) }
            try Task.checkCancellation()
        }
        return segments
    }

    private func transcribeWholeFile(
        _ samples: [Float],
        options: DecodingOptions,
        meetingID: MeetingID,
        channel: AudioChannel,
        language: String?
    ) async throws -> [TranscriptSegment] {
        func decode(_ options: DecodingOptions) async throws -> [TranscriptSegment] {
            Self.postprocessSegments(Self.buildSegments(
                from: try await pipe.transcribe(audioArray: samples, decodeOptions: options),
                meetingID: meetingID,
                channel: channel,
                language: language,
                includeWordTimings: options.wordTimestamps,
                audioSampleCount: samples.count))
        }
        return try await Self.retryingSparseDecode(
            fileDuration: Double(samples.count) / Double(WhisperKit.sampleRate),
            hasAudibleSignal: { Self.hasAudibleSignal(in: samples) },
            chunked: { try await decode(options) },
            sequential: {
                var sequential = options
                sequential.chunkingStrategy = nil
                sequential.promptTokens = nil
                return try await decode(sequential)
            })
    }

    /// The VAD-chunked path only throws when EVERY chunk fails; a partial
    /// failure still returns the surviving chunks, so it looks like a mostly
    /// silent meeting — a real 482 s recording came back as 3 segments.
    /// Coverage must be measured on the CLEANED segments: poisoned chunks
    /// return valid-looking timespans whose text cleans to nothing. When the
    /// fast path fails or covers suspiciously little of an audible file, redo
    /// it sequentially without the vocabulary prompt. A cancel never retries.
    static func retryingSparseDecode(
        isolation: isolated (any Actor)? = #isolation,
        fileDuration: TimeInterval,
        hasAudibleSignal: () -> Bool,
        chunked: () async throws -> [TranscriptSegment],
        sequential: () async throws -> [TranscriptSegment]
    ) async throws -> [TranscriptSegment] {
        var segments: [TranscriptSegment] = []
        var failure: (any Error)?
        do {
            segments = try await chunked()
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            failure = error
        }
        // The chunker returns partial results, or another chunk's error, when cancelled.
        try Task.checkCancellation()
        guard fileDuration > 60,
              coverage(of: segments) < fileDuration * 0.2,
              hasAudibleSignal()
        else {
            if let failure { throw failure }
            return segments
        }
        let retried = try await sequential()
        if coverage(of: retried) > coverage(of: segments) { return retried }
        if let failure { throw failure }
        return segments
    }

    static func shouldDetectLanguage(for hints: TranscriptionHints) -> Bool {
        hints.language == nil
    }

    static func buildSegments(
        from results: [TranscriptionResult],
        meetingID: MeetingID,
        channel: AudioChannel,
        language: String?,
        includeWordTimings: Bool = true,
        audioSampleCount: Int = .max
    ) -> [TranscriptSegment] {
        var segments: [TranscriptSegment] = []
        for result in results {
            for segment in result.segments
            where !isGuessFromBriefSound(segment, audioSampleCount: audioSampleCount) {
                let rawCleaned = Self.cleanSegmentText(segment.text)
                let text = TranscriptionTextFilter.strippingCaptionMarkers(rawCleaned)
                guard TranscriptContentPolicy.hasLexicalContent(text) else { continue }
                let strippedPrefix = String(rawCleaned.prefix(rawCleaned.count - text.count))
                let words = includeWordTimings
                    ? Self.mapWordTimings(
                        segment.words,
                        cleanedSegmentText: text,
                        strippedPrefix: strippedPrefix)
                    : nil
                segments.append(
                    TranscriptSegment(
                        meetingID: meetingID,
                        channel: channel,
                        text: text,
                        language: language ?? result.language,
                        startTime: TimeInterval(segment.start),
                        endTime: TimeInterval(segment.end),
                        confidence: min(1, Double(exp(segment.avgLogprob))),
                        isFinal: true,
                        words: words
                    ))
            }
        }
        return segments
    }

    /// Lowest average log probability, over sampled tokens only, that a brief
    /// window needs when its text is not a known short reply.
    static let briefSoundLogProbThreshold: Float = -0.5

    /// A cough or click in a window of at most a second decodes as "Bye." or
    /// "you", and `avgLogprob` counts prompt tokens as certain. Real replies
    /// decode at temperature 0, and known ones ("no", "ok") need no score.
    static func isGuessFromBriefSound(
        _ segment: TranscriptionSegment, audioSampleCount: Int
    ) -> Bool {
        guard audioSampleCount - segment.seek <= WhisperKit.sampleRate else { return false }
        if segment.temperature > 0 { return true }
        let words = cleanSegmentText(segment.text).split(whereSeparator: \.isWhitespace)
        guard !TranscriptNoiseFilter.isShortReply(words) else { return false }
        let sampled = segment.tokenLogProbs.flatMap(\.values).drop { $0 == 0 }
        return sampled.reduce(0, +) < briefSoundLogProbThreshold * Float(sampled.count)
    }

    static func postprocessSegments(_ segments: [TranscriptSegment]) -> [TranscriptSegment] {
        let repeatedHallucinations = TranscriptionTextFilter.repeatedSilenceHallucinationPhrases(
            in: segments)
        guard !repeatedHallucinations.isEmpty else { return segments }
        return segments.filter { segment in
            !(segment.channel == .microphone
                && repeatedHallucinations.contains(
                    TranscriptionTextFilter.normalizedPhrase(segment.text)))
        }
    }

    static func coverage(of segments: [TranscriptSegment]) -> Double {
        segments.reduce(0.0) { $0 + ($1.endTime - $1.startTime) }
    }

    /// Whisper segment text carries special tokens like `<|0.00|>`.
    static func cleanSegmentText(_ text: String) -> String {
        var cleaned = text
        while let start = cleaned.range(of: "<|"), let end = cleaned.range(of: "|>") {
            guard start.lowerBound < end.upperBound else { break }
            cleaned.removeSubrange(start.lowerBound..<end.upperBound)
        }
        return cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

extension WhisperEngine {
    /// Maps WhisperKit `WordTiming` entries onto `cleanedSegmentText` by matching
    /// the whitespace-free Unicode scalar stream and deriving `hasLeadingSpace`
    /// directly from `cleanedSegmentText`. Returns `nil` unless the mapped words
    /// reproduce `cleanedSegmentText`'s trimmed UTF-8 bytes exactly.
    static func mapWordTimings(
        _ wordTimings: [WordTiming]?,
        cleanedSegmentText: String,
        strippedPrefix: String = ""
    ) -> [TimedWord]? {
        guard let wordTimings, !wordTimings.isEmpty else { return nil }
        let trimmed = cleanedSegmentText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let prefixScalars = Array(strippedPrefix.unicodeScalars.filter { !isTrimmedWhitespace($0) })
        var prefixOffset = 0
        let scalars = trimmed.unicodeScalars
        var cursor = scalars.startIndex
        var mapped: [TimedWord] = []
        mapped.reserveCapacity(wordTimings.count)

        for timing in wordTimings {
            let cleanedWord = Self.cleanSegmentText(timing.word)
            let rawScalars = Array(cleanedWord.unicodeScalars.filter { !isTrimmedWhitespace($0) })
            guard !rawScalars.isEmpty else { continue }
            guard let wordScalars = consumeStrippedPrefix(
                from: rawScalars,
                prefix: prefixScalars,
                offset: &prefixOffset)
            else { return nil }
            guard !wordScalars.isEmpty else { continue }

            let start = TimeInterval(timing.start)
            let end = TimeInterval(timing.end)
            guard start.isFinite, end.isFinite, start >= 0, end >= 0 else { return nil }

            guard let match = matchWordScalars(
                wordScalars,
                in: scalars,
                cursor: &cursor,
                isFirstWord: mapped.isEmpty)
            else { return nil }
            mapped.append(TimedWord(
                text: match.text,
                startTime: start,
                endTime: max(start, end),
                hasLeadingSpace: match.hasLeadingSpace,
                isInterpolated: false))
        }

        guard prefixOffset == prefixScalars.count,
              cursor == scalars.endIndex,
              !mapped.isEmpty,
              TimedWord.joinedText(mapped).utf8.elementsEqual(trimmed.utf8)
        else { return nil }
        return mapped
    }

    private static func consumeStrippedPrefix(
        from wordScalars: [Unicode.Scalar],
        prefix: [Unicode.Scalar],
        offset: inout Int
    ) -> [Unicode.Scalar]? {
        var consumed = 0
        while offset < prefix.count && consumed < wordScalars.count {
            guard wordScalars[consumed] == prefix[offset] else { return nil }
            offset += 1
            consumed += 1
        }
        return consumed > 0 ? Array(wordScalars.dropFirst(consumed)) : wordScalars
    }

    private static func matchWordScalars(
        _ wordScalars: [Unicode.Scalar],
        in scalars: String.UnicodeScalarView,
        cursor: inout String.UnicodeScalarView.Index,
        isFirstWord: Bool
    ) -> (text: String, hasLeadingSpace: Bool)? {
        let beforeSkip = cursor
        while cursor < scalars.endIndex, isTrimmedWhitespace(scalars[cursor]) {
            cursor = scalars.index(after: cursor)
        }
        let sawLeadingSpace = !isFirstWord && cursor > beforeSkip
        let tokenStart = cursor
        for (index, expected) in wordScalars.enumerated() {
            if index > 0 {
                while cursor < scalars.endIndex, isTrimmedWhitespace(scalars[cursor]) {
                    cursor = scalars.index(after: cursor)
                }
            }
            guard cursor < scalars.endIndex, scalars[cursor] == expected else { return nil }
            cursor = scalars.index(after: cursor)
        }
        return (String(scalars[tokenStart..<cursor]), sawLeadingSpace)
    }

    private static func isTrimmedWhitespace(_ scalar: Unicode.Scalar) -> Bool {
        CharacterSet.whitespacesAndNewlines.contains(scalar)
    }
}

extension TranscriptSegment {
    func shifted(by offset: TimeInterval) -> TranscriptSegment {
        guard offset.isFinite else { return self }
        return TranscriptSegment(
            id: id,
            meetingID: meetingID,
            speakerID: speakerID,
            channel: channel,
            text: text,
            rawText: rawText,
            language: language,
            startTime: startTime + offset,
            endTime: endTime + offset,
            confidence: confidence,
            isFinal: isFinal,
            liveUpdateMode: liveUpdateMode,
            words: words?.map { word in
                TimedWord(
                    text: word.text,
                    startTime: word.startTime + offset,
                    endTime: word.endTime + offset,
                    hasLeadingSpace: word.hasLeadingSpace,
                    isInterpolated: word.isInterpolated)
            })
    }
}
