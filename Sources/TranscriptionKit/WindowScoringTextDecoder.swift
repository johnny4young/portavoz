import CoreML
import WhisperKit

/// Averages each window's log probability over all its tokens, counting the
/// prompt and end of text as certain. WhisperKit averages sampled tokens only,
/// so a short quiet phrase would be redecoded at a high temperature and would
/// score below `TranscriptNoiseFilter`'s floor.
struct WindowScoringTextDecoder: TextDecoding {
    private var base: any TextDecoding
    private let firstTokenLogProbThreshold: Float?

    init(_ base: any TextDecoding, firstTokenLogProbThreshold: Float?) {
        self.base = base
        self.firstTokenLogProbThreshold = firstTokenLogProbThreshold
    }

    static func rescored(
        _ result: DecodingResult, endToken: Int, options: DecodingOptions
    ) -> DecodingResult {
        guard !result.tokenLogProbs.isEmpty else { return result }
        let sum = result.tokenLogProbs.reduce(Float(0)) { sum, token in
            token.reduce(sum) { $1.key == endToken ? $0 : $0 + $1.value }
        }
        var rescored = result
        rescored.avgLogProb = sum / Float(result.tokenLogProbs.count)
        rescored.fallback = DecodingFallback(
            options: options,
            isFirstTokenLogProbTooLow: result.fallback?.fallbackReason == "firstTokenLogProbThreshold",
            noSpeechProb: result.noSpeechProb,
            compressionRatio: result.compressionRatio,
            avgLogProb: rescored.avgLogProb)
        return rescored
    }

    func decodeText(
        from encoderOutput: any AudioEncoderOutputType,
        using decoderInputs: any DecodingInputsType,
        sampler tokenSampler: TokenSampling,
        options decoderOptions: DecodingOptions,
        callback: TranscriptionCallback?
    ) async throws -> DecodingResult {
        // WhisperKit drops this threshold for the last, hottest attempt, which
        // would turn a window it kept rejecting into random text.
        var options = decoderOptions
        options.firstTokenLogProbThreshold = firstTokenLogProbThreshold
        let result = try await base.decodeText(
            from: encoderOutput, using: decoderInputs, sampler: tokenSampler,
            options: options, callback: callback)
        guard let endToken = tokenizer?.specialTokens.endToken else { return result }
        return Self.rescored(result, endToken: endToken, options: options)
    }

    // MARK: - Forwarding

    var tokenizer: WhisperTokenizer? {
        get { base.tokenizer }
        set { base.tokenizer = newValue }
    }
    var isModelMultilingual: Bool {
        get { base.isModelMultilingual }
        set { base.isModelMultilingual = newValue }
    }
    var logitsFilters: [any LogitsFiltering]? {
        get { base.logitsFilters }
        set { base.logitsFilters = newValue }
    }
    var supportsWordTimestamps: Bool { base.supportsWordTimestamps }
    var logitsSize: Int? { base.logitsSize }
    var kvCacheEmbedDim: Int? { base.kvCacheEmbedDim }
    var kvCacheMaxSequenceLength: Int? { base.kvCacheMaxSequenceLength }
    var windowSize: Int? { base.windowSize }
    var embedSize: Int? { base.embedSize }

    func predictLogits(_ inputs: any TextDecoderInputType) async throws -> TextDecoderOutputType? {
        try await base.predictLogits(inputs)
    }

    func prepareDecoderInputs(withPrompt initialPrompt: [Int]) throws -> any DecodingInputsType {
        try base.prepareDecoderInputs(withPrompt: initialPrompt)
    }

    func prefillDecoderInputs(
        _ decoderInputs: any DecodingInputsType,
        withOptions options: DecodingOptions?
    ) async throws -> any DecodingInputsType {
        try await base.prefillDecoderInputs(decoderInputs, withOptions: options)
    }

    func detectLanguage(
        from encoderOutput: any AudioEncoderOutputType,
        using decoderInputs: any DecodingInputsType,
        sampler tokenSampler: TokenSampling,
        options: DecodingOptions,
        temperature: FloatType
    ) async throws -> DecodingResult {
        try await base.detectLanguage(
            from: encoderOutput, using: decoderInputs, sampler: tokenSampler,
            options: options, temperature: temperature)
    }
}
