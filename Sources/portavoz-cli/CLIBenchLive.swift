import Foundation
import ModelStoreKit
import PortavozCore
import TranscriptionKit

/// `portavoz-cli bench-live --file <wav|caf>
///                          [--engine parakeet|speech|nemotron-latin-1120|cohere-2]
///                          [--seconds N] [--language es] [--vocab "a,b"]
///                          [--models-dir <dir>] [--model-dir <dir>]
///                          [--reference <txt>] [--output <json>]`
///
/// Thin CLI front for `LiveTranscriptionBench` (TranscriptionKit). NOTE:
/// `--engine speech` only works INSIDE the app bundle (Speech daemon won't
/// answer an unbundled process — spike finding); use
/// `Portavoz.app/Contents/MacOS/portavoz-app --bench-live …` for that.
/// `--reference` scores WER/CER against a plain-text transcript;
/// `--output` writes the whole run as JSON like the scale benches, so
/// engine comparisons leave a committed evidence artifact instead of prose.
enum BenchLiveCommand {
    // CLI de desarrollo: el parser de flags es un switch inherentemente largo.
    // swiftlint:disable:next cyclomatic_complexity function_body_length
    static func run(_ arguments: [String]) async -> Int32 {
        var file: String?
        var engineName = BenchLiveEngineChoice.parakeet.rawValue
        var seconds = 60
        var language: String?
        var vocabulary: [String] = []
        var modelsDir: String?
        var directModelDir: String?
        var referencePath: String?
        var outputPath: String?

        do {
            var index = 0
            while index < arguments.count {
                switch arguments[index] {
                case "--file":
                    file = try CLIOptionValue.string(
                        arguments, index: &index, option: "--file")
                case "--engine":
                    engineName = try CLIOptionValue.string(
                        arguments, index: &index, option: "--engine")
                case "--seconds":
                    seconds = try CLIOptionValue.integer(
                        arguments,
                        index: &index,
                        option: "--seconds",
                        range: CLIOptionBounds.durationSeconds)
                case "--language":
                    language = try CLIOptionValue.string(
                        arguments, index: &index, option: "--language")
                case "--vocab":
                    let raw = try CLIOptionValue.string(
                        arguments, index: &index, option: "--vocab")
                    vocabulary = VocabularyPrompt.parse(raw)
                case "--models-dir":
                    modelsDir = try CLIOptionValue.string(
                        arguments, index: &index, option: "--models-dir")
                case "--model-dir":
                    directModelDir = try CLIOptionValue.string(
                        arguments, index: &index, option: "--model-dir")
                case "--reference":
                    referencePath = try CLIOptionValue.string(
                        arguments, index: &index, option: "--reference")
                case "--output":
                    outputPath = try CLIOptionValue.string(
                        arguments, index: &index, option: "--output")
                default:
                    return CLIDiagnostics.usage("Unknown option: \(arguments[index])")
                }
                index += 1
            }
        } catch {
            return CLIDiagnostics.usage("error: \(error.localizedDescription)")
        }

        guard let file else {
            return CLIDiagnostics.usage(
                // One-line usage text.
                // swiftlint:disable:next line_length
                "Usage: portavoz-cli bench-live --file <wav|caf> [--engine parakeet|speech|nemotron-latin-1120|cohere-2] [--seconds N] [--language es] [--vocab \"a,b\"] [--models-dir <dir>] [--model-dir <dir>] [--reference <txt>] [--output <json>]"
            )
        }

        guard let engineChoice = BenchLiveEngineChoice(rawValue: engineName) else {
            return CLIDiagnostics.usage("error: unknown engine \(engineName) (\(BenchLiveEngineChoice.usage))")
        }

        do {
            let hints = TranscriptionHints(language: language, vocabulary: vocabulary)
            switch engineChoice {
            case .parakeet:
                break
            case .speech:
                #if canImport(Speech)
                guard #available(macOS 26.0, *) else {
                    return CLIDiagnostics.unavailable("error: --engine speech requires macOS 26")
                }
                guard SpeechAnalyzerEngine.isAvailable else {
                    return CLIDiagnostics.unavailable("error: SpeechTranscriber is not available on this device")
                }
                #else
                return CLIDiagnostics.unavailable("error: --engine speech requires macOS 26")
                #endif
            case .nemotronLatin1120:
                _ = try NemotronLatin1120Engine.validate(hints: hints)
            case .cohere2:
                _ = try CohereTranscribe2Engine.validate(hints: hints)
            }
            if let status = CLIDiagnostics.rejectedAudio(atPath: file) { return status }
            let reference = referencePath.flatMap { try? String(contentsOfFile: $0, encoding: .utf8) }
            if let referencePath, reference == nil {
                return CLIDiagnostics.input("error: reference transcript is not readable: \(referencePath)")
            }
            print("bench-live · \(engineName) · \(seconds)s de \(file)")

            let result: LiveTranscriptionBench.Result
            switch engineChoice {
            case .parakeet:
                let store = CLISupport.modelStore(fromModelsDir: modelsDir)
                let engine = try await CLISupport.loadEngine(store: store)
                result = try await LiveTranscriptionBench.run(
                    file: URL(fileURLWithPath: file), seconds: seconds,
                    transcribe: { engine.transcribe($0, hints: hints) },
                    log: { print($0) })
            case .speech:
                #if canImport(Speech)
                guard #available(macOS 26.0, *) else {
                    return CLIDiagnostics.unavailable("error: --engine speech requires macOS 26")
                }
                let locale = try await SpeechAnalyzerEngine.ensureAssets(
                    language: language) { print($0) }
                print("locale: \(locale.identifier)")
                result = try await LiveTranscriptionBench.run(
                    file: URL(fileURLWithPath: file), seconds: seconds,
                    transcribe: {
                        SpeechAnalyzerEngine().transcribe($0, hints: hints, locale: locale)
                    },
                    log: { print($0) })
                #else
                return CLIDiagnostics.unavailable("error: --engine speech requires macOS 26")
                #endif
            case .nemotronLatin1120:
                let store = CLISupport.modelStore(fromModelsDir: modelsDir)
                let engine = try await CLISupport.loadNemotronResearchEngine(
                    store: store)
                result = try await LiveTranscriptionBench.run(
                    file: URL(fileURLWithPath: file), seconds: seconds,
                    transcribe: { engine.transcribe($0, hints: hints) },
                    log: { print($0) })
            case .cohere2:
                let store = CLISupport.modelStore(fromModelsDir: modelsDir)
                let engine = try await CLISupport.loadCohere2ResearchEngine(
                    store: store, directDirectory: directModelDir)
                result = try await LiveTranscriptionBench.run(
                    file: URL(fileURLWithPath: file), seconds: seconds,
                    transcribe: { engine.transcribe($0, hints: hints) },
                    log: { print($0) })
            }

            print("")
            print(result.report)

            var accuracy: TranscriptionAccuracy.Report?
            if let reference {
                let report = TranscriptionAccuracy.report(
                    reference: reference, hypothesis: result.hypothesis)
                accuracy = report
                print(String(
                    format: "Final-only WER %.1f%% · CER %.1f%% · ref %d words · hyp %d words",
                    report.wordErrorRate * 100, report.characterErrorRate * 100,
                    report.referenceWords, report.hypothesisWords))
            }
            if let outputPath {
                try writeJSON(
                    to: outputPath,
                    run: RunContext(
                        engine: engineName, file: file,
                        seconds: seconds, language: language),
                    result: result,
                    accuracy: accuracy)
                print("json: \(outputPath)")
            }
            return CLIExitStatus.success
        } catch let error as NemotronLatin1120Error where isUsageError(error) {
            return CLIDiagnostics.usage("error: \(error.localizedDescription)")
        } catch let error as CohereTranscribe2Error where isUsageError(error) {
            return CLIDiagnostics.usage("error: \(error.localizedDescription)")
        } catch {
            return CLIDiagnostics.failure("error: \(error.localizedDescription)")
        }
    }

    private static func isUsageError(_ error: NemotronLatin1120Error) -> Bool {
        switch error {
        case .languageRequired, .unsupportedLanguage, .vocabularyUnsupported:
            return true
        case .invalidAudioChunk, .invalidModelLayout, .invalidTokenTiming, .timingCursorRegressed:
            return false
        }
    }

    private static func isUsageError(_ error: CohereTranscribe2Error) -> Bool {
        switch error {
        case .unsupportedLanguage, .vocabularyUnsupported:
            return true
        case .invalidAudioChunk, .invalidAudioFormat, .invalidModelLayout:
            return false
        }
    }

    private struct RunContext {
        let engine: String
        let file: String
        let seconds: Int
        let language: String?
    }

    /// Same convention as the scale benches: one JSON artifact per run so
    /// docs/evidence can carry the comparison instead of prose tables.
    private static func writeJSON(
        to path: String,
        run: RunContext,
        result: LiveTranscriptionBench.Result,
        accuracy: TranscriptionAccuracy.Report?
    ) throws {
        var payload: [String: Any] = [
            "bench": "bench-live",
            "engine": run.engine,
            "file": (run.file as NSString).lastPathComponent,
            "seconds": run.seconds,
            "finals": result.finals,
            "volatiles": result.volatiles,
            "characters": result.characters,
            "lag_p50_s": result.percentile(0.5),
            "lag_p95_s": result.percentile(0.95),
            "lag_max_s": result.lags.last ?? 0
        ]
        if let language = run.language { payload["language"] = language }
        if let firstResultAt = result.firstResultAt {
            payload["first_result_s"] = firstResultAt
        }
        if let accuracy {
            payload["wer_source"] = "final-only"
            payload["wer"] = accuracy.wordErrorRate
            payload["cer"] = accuracy.characterErrorRate
            payload["reference_words"] = accuracy.referenceWords
            payload["hypothesis_words"] = accuracy.hypothesisWords
        }
        let data = try JSONSerialization.data(
            withJSONObject: payload, options: [.prettyPrinted, .sortedKeys])
        try data.write(to: URL(fileURLWithPath: path))
    }
}

enum BenchLiveEngineChoice: String, CaseIterable {
    case parakeet
    case speech
    case nemotronLatin1120 = "nemotron-latin-1120"
    case cohere2 = "cohere-2"

    static var usage: String {
        allCases.map(\.rawValue).joined(separator: "|")
    }
}
