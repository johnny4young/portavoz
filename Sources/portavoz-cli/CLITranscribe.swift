import ApplicationKit
import Foundation

/// `portavoz-cli transcribe --file <wav> [--language es] [--models-dir <dir>]`
/// Batch transcription through the same pipeline the app will use.
enum TranscribeCommand {
    // CLI de desarrollo: el parser de flags es un switch inherentemente largo.
    // swiftlint:disable:next cyclomatic_complexity function_body_length
    static func run(
        _ arguments: [String],
        platform: CLIPlatformDependencies
    ) async -> Int32 {
        var file: String?
        var language: String?
        var modelsDir: String?
        var engineName = "parakeet"
        var vocabulary: [String] = []

        do {
            var index = 0
            while index < arguments.count {
                switch arguments[index] {
                case "--file":
                    file = try CLIOptionValue.required(arguments, index: &index, option: "--file")
                case "--engine":
                    engineName = try CLIOptionValue.required(arguments, index: &index, option: "--engine")
                case "--vocab":
                    let raw = try CLIOptionValue.required(arguments, index: &index, option: "--vocab")
                    vocabulary = raw
                        .split(separator: ",")
                        .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                        .filter { !$0.isEmpty }
                case "--language":
                    language = try CLIOptionValue.required(arguments, index: &index, option: "--language")
                case "--models-dir":
                    modelsDir = try CLIOptionValue.required(
                        arguments, index: &index, option: "--models-dir")
                default:
                    return CLIDiagnostics.usage("Unknown option: \(arguments[index])")
                }
                index += 1
            }
        } catch {
            return CLIDiagnostics.usage(error.message)
        }

        guard let file else {
            return CLIDiagnostics.usage(
                "Usage: portavoz-cli transcribe --file <wav> [--language es] [--models-dir <dir>]")
        }
        guard let engine = AudioAnalysisEngine(rawValue: engineName) else {
            return CLIDiagnostics.usage("error: unknown engine \(engineName) (parakeet|whisper)")
        }
        let url = URL(fileURLWithPath: file)
        if let status = CLIDiagnostics.rejectedAudio(atPath: url.path) { return status }

        do {
            let workflow = platform.transcribeAudio(
                modelsDirectory: modelsDir)
            let result = try await workflow.execute(.init(
                fileURL: url,
                engine: engine,
                language: language,
                vocabulary: vocabulary
            ) { progress in
                Self.printProgress(progress)
            })

            print("")
            for segment in result.segments {
                let start = CLISupport.timestamp(segment.startTime)
                let end = CLISupport.timestamp(segment.endTime)
                print("[\(start)–\(end)] \(segment.text)")
            }
            print("")
            print(String(
                format: "audio %.1fs · processed in %.1fs · %.0fx real time",
                result.audioDuration, result.processingTime, result.speedFactor
            ))
            if let detected = result.detectedSpeechSeconds {
                let transcribed = result.segments.reduce(0) { $0 + $1.endTime - $1.startTime }
                print(String(
                    format: "speech detected %.1fs · transcribed %.1fs", detected, transcribed))
            }
            return CLIExitStatus.success
        } catch {
            return CLIDiagnostics.analyzeAudioFailure(error)
        }
    }

    private static func printProgress(_ progress: AudioAnalysisProgress) {
        switch progress {
        case .transcribing(let fileName, let engine):
            print("Transcribing \(fileName) (\(engine?.rawValue ?? "parakeet"))…")
        case .downloadingModel(let name, let megabytes):
            print("Downloading \(name) (\(megabytes) MB, sha256-verified)…")
        case .downloadProgress(let percent, let path):
            print("\r  \(percent)% \(path)", terminator: percent == 100 ? "\n" : "")
            fflush(stdout)
        case .loadingTranscriptionModel:
            print("Loading models (first load compiles for the ANE; can take ~a minute)…")
        default:
            break
        }
    }
}
