import ApplicationKit
import Foundation

/// `portavoz-cli summarize --file <wav> [--out-language es] [--glossary a,b,c]
///                         [--language en] [--models-dir <dir>]
///                         [--byok <endpoint> --byok-model <model>] [--save] [--db <path>]`
///
/// The whole M4 pipeline: transcribe → diarize → attribute → structured
/// summary. Default provider is Apple Foundation Models (on-device, D8);
/// `--byok` opts into an OpenAI-compatible cloud endpoint, key read from
/// the PORTAVOZ_BYOK_API_KEY environment variable.
enum SummarizeCommand {
    // CLI de desarrollo: el parser de flags es un switch inherentemente largo.
    // swiftlint:disable:next cyclomatic_complexity function_body_length
    static func run(
        _ arguments: [String],
        platform: CLIPlatformDependencies,
        savedBYOKModel: @escaping @Sendable () -> String? = { CLISummaryProviderConfiguration.savedBYOKModel() }
    ) async -> Int32 {
        var file: String?
        var outLanguage = "en"
        var glossary: [String] = []
        var language: String?
        var modelsDir: String?
        var byokEndpoint: String?
        var byokModel: String?
        var save = false
        var dbPath: String?

        do {
            var index = 0
            while index < arguments.count {
                switch arguments[index] {
                case "--file":
                    file = try CLIOptionValue.required(arguments, index: &index, option: "--file")
                case "--out-language":
                    outLanguage = try CLIOptionValue.required(
                        arguments, index: &index, option: "--out-language")
                case "--glossary":
                    let raw = try CLIOptionValue.required(arguments, index: &index, option: "--glossary")
                    glossary = raw.split(separator: ",").map {
                        $0.trimmingCharacters(in: .whitespaces)
                    }
                case "--language":
                    language = try CLIOptionValue.required(arguments, index: &index, option: "--language")
                case "--models-dir":
                    modelsDir = try CLIOptionValue.required(
                        arguments, index: &index, option: "--models-dir")
                case "--byok":
                    byokEndpoint = try CLIOptionValue.required(arguments, index: &index, option: "--byok")
                case "--byok-model":
                    byokModel = try CLIOptionValue.required(
                        arguments, index: &index, option: "--byok-model")
                case "--save":
                    save = true
                case "--db":
                    dbPath = try CLIOptionValue.required(arguments, index: &index, option: "--db")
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
                // One-line usage text.
                // swiftlint:disable:next line_length
                "Usage: portavoz-cli summarize --file <wav> [--out-language es] [--glossary a,b,c] [--byok <endpoint> --byok-model <model>]"
            )
        }
        let url = URL(fileURLWithPath: file)
        let application: CLIComposition?
        do {
            application = save
                ? try CLIComposition.open(dbPath: dbPath, platform: platform)
                : nil
        } catch {
            return CLIDiagnostics.failure("error: \(error.localizedDescription)")
        }

        // Resolve the provider before doing any heavy work.
        let provider: CLISummaryProviderConfiguration
        if let byokEndpoint {
            guard let endpoint = CLISummaryProviderConfiguration.byokEndpoint(from: byokEndpoint) else {
                return CLIDiagnostics.usage("error: --byok needs an https:// endpoint (http:// only for loopback)")
            }
            let effectiveModel: String?
            if let explicitModel = byokModel {
                let trimmed = explicitModel.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else {
                    return CLIDiagnostics.usage("error: --byok-model requires a non-empty model identifier")
                }
                effectiveModel = trimmed
            } else {
                effectiveModel = savedBYOKModel()?.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            guard let model = effectiveModel, !model.isEmpty else {
                return CLIDiagnostics.usage(
                    "error: --byok requires --byok-model <model> (or a model saved in Portavoz Settings)")
            }
            guard let key = ProcessInfo.processInfo.environment["PORTAVOZ_BYOK_API_KEY"] else {
                return CLIDiagnostics.failure("error: --byok requires the PORTAVOZ_BYOK_API_KEY environment variable")
            }
            print("⚠️ BYOK: the transcript WILL be sent to \(endpoint.host ?? byokEndpoint) (model \(model)).")
            provider = .byok(endpoint: endpoint, model: model, apiKey: key)
        } else {
            provider = .onDevice
        }
        guard CLISupport.isReadableRegularFile(atPath: url.path) else {
            return CLIDiagnostics.input("error: cannot read audio file: \(url.path)")
        }

        do {
            let workflow = try application.map {
                try $0.summarizeAudio(
                    modelsDirectory: modelsDir,
                    provider: provider)
            } ?? platform.summarizeAudio(
                modelsDirectory: modelsDir,
                provider: provider,
                store: nil)
            let result = try await workflow.execute(.init(
                fileURL: url,
                spokenLanguage: language,
                outputLanguage: outLanguage,
                glossary: glossary
            ) { progress in
                Self.printProgress(progress)
            })

            print("")
            print(result.draft.markdown)
            print("")
            let labelsByID = Dictionary(
                uniqueKeysWithValues: result.attribution.speakers.map { ($0.id, $0.label) })
            if !result.draft.actionItems.isEmpty {
                print("action items (\(result.draft.actionItems.count)):")
                for item in result.draft.actionItems {
                    let owner = item.ownerSpeakerID.flatMap { labelsByID[$0] } ?? "—"
                    print("  • \(item.text)  [\(owner)]")
                }
            }
            print(String(
                format: "summary generated in %.1fs (M4 target: < 30 s) — language %@, %d segment(s)",
                result.elapsed, result.draft.language, result.attribution.segments.count
            ))

            if let version = result.savedVersion {
                print("saved meeting \(result.meetingID.rawValue.uuidString) (summary v\(version))")
                print("browse it with: portavoz-cli meetings show \(result.meetingID.rawValue.uuidString)")
            }
            return CLIExitStatus.success
        } catch let error as CLISummaryProviderConfigurationError {
            CLIDiagnostics.write("error: \(error.localizedDescription)")
            if case .unavailable = error {
                CLIDiagnostics.write("tip: use --byok <endpoint> --byok-model <model> as an explicit cloud fallback")
                return CLIExitStatus.unavailable
            }
            return CLIExitStatus.failure
        } catch {
            return CLIDiagnostics.analyzeAudioFailure(error)
        }
    }

    private static func printProgress(_ progress: AudioAnalysisProgress) {
        switch progress {
        case .downloadingModel(let name, let megabytes):
            print("Downloading \(name) (\(megabytes) MB, sha256-verified)…")
        case .downloadProgress(let percent, let path):
            print("\r  \(percent)% \(path)", terminator: percent == 100 ? "\n" : "")
            fflush(stdout)
        case .loadingTranscriptionModel:
            print("Loading models (first load compiles for the ANE; can take ~a minute)…")
        case .installedModel:
            break
        case .transcribing(let fileName, _):
            print("Transcribing \(fileName)…")
        case .diarizing:
            print("Diarizing…")
        case .summarizing(let language):
            print("Summarizing (\(language))…")
        case .transcribingForAttribution:
            break
        }
    }
}
