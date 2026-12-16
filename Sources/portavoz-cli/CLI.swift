import AudioCaptureKit
import Darwin
import Foundation

/// Dev harness. M1: dual-channel recording. M2: transcription — live
/// (sliding-window Parakeet), batch files, verified model downloads, and
/// the live-vs-batch acceptance bench.
///
/// The first run prompts for microphone (and audio-recording) permission on
/// behalf of the terminal.
public enum PortavozCLI {
    public static func main() async -> Int32 {
        signal(SIGPIPE, SIG_IGN)
        return await dispatch(arguments: Array(CommandLine.arguments.dropFirst()))
    }

    // The development dispatcher is inherently one branch per subcommand.
    @MainActor
    // swiftlint:disable:next cyclomatic_complexity function_body_length
    static func dispatch(arguments: [String]) async -> Int32 {
        let platform = CLIPlatformDependencies()
        var arguments = arguments
        guard let command = arguments.first else {
            return CLIDiagnostics.usage(usage)
        }
        arguments.removeFirst()
        if CLISupport.usesModels(command: command, arguments: arguments) {
            await CLISupport.collectUnusedModels(arguments: arguments)
        }

        switch command {
        case "help", "--help", "-h":
            printUsage()
        case "devices":
            guard arguments.isEmpty else {
                return CLIDiagnostics.usage("Usage: portavoz-cli devices")
            }
            return listDevices()
        case "record":
            return await RecordCommand.run(arguments)
        case "transcribe":
            return await TranscribeCommand.run(arguments, platform: platform)
        case "diarize":
            return await DiarizeCommand.run(arguments, platform: platform)
        case "summarize":
            return await SummarizeCommand.run(arguments, platform: platform)
        case "meetings":
            return await MeetingsCommand.run(arguments, platform: platform)
        case "export":
            return await ExportCommand.run(arguments, platform: platform)
        case "secrets":
            return await SecretsCommand.run(arguments, platform: platform)
        case "voice":
            return await VoiceCommand.run(arguments, platform: platform)
        case "der":
            return await DerCommand.run(arguments)
        case "bench-voice-distances":
            return await BenchVoiceDistancesCommand.run(arguments)
        case "mcp":
            return await McpCommand.run(arguments, platform: platform)
        case "ask":
            return await AskCommand.run(arguments, platform: platform)
        case "issues":
            return await IssuesCommand.run(arguments, platform: platform)
        case "models":
            return await ModelsCommand.run(arguments, platform: platform)
        case "bench-live":
            return await BenchLiveCommand.run(arguments)
        case "bench-m2":
            return await BenchCommand.run(arguments)
        case "bench-fts":
            return await BenchFTSCommand.run(arguments)
        case "bench-scale":
            return await BenchScaleCommand.run(arguments)
        case "bench-semantic":
            return await BenchSemanticCommand.run(arguments)
        case "bench-waveform":
            return await BenchWaveformCommand.run(arguments)
        case "bench-spotlight":
            return await BenchSpotlightCommand.run(arguments)
        case "bench-capture":
            return await BenchCaptureCommand.run(arguments)
        case "bench-ask-quality":
            return await BenchAskQualityCommand.run(arguments)
        case "bench-ask-attribution":
            return await BenchAskQualityCommand.run(arguments, attribution: true)
        case "bench-retrieval-chunks":
            return await BenchRetrievalChunkEvidenceCommand.run(arguments)
        case "bench-commitment-link-quality":
            return await BenchCommitmentLinkQualityCommand.run(arguments)
        case "bench-commitment-link-similarity":
            return await BenchCommitmentLinkSimilarityCommand.run(arguments)
        case "bench-private-commitment-link-similarity":
            return await BenchPrivateLinkSimilarityCommand.run(arguments)
        default:
            return CLIDiagnostics.usage("Unknown command: \(command)\n\n\(usage)")
        }
        return CLIExitStatus.success
    }

    static func printUsage() {
        print(usage)
    }

    static let usage =
        """
            Portavoz dev CLI

            Usage:
              portavoz-cli devices
              portavoz-cli record [--seconds N] [--mic <name-or-uid>] [--pid <pid> ...] [--system]
                                  [--out <dir>] [--transcribe] [--language es] [--models-dir <dir>]
                                  [--aec | --no-aec]
              portavoz-cli transcribe --file <wav> [--engine parakeet|whisper] [--vocab a,b,c]
                                      [--language es] [--models-dir <dir>]
              portavoz-cli bench-live --file <wav|caf>
                                      [--engine parakeet|speech|nemotron-latin-1120]
                                      [--seconds N] [--language es] [--reference <txt>]
                                      [--output <json>] [--models-dir <dir>]
              portavoz-cli bench-fts [--meetings N] [--segments-per-meeting N]
              portavoz-cli bench-scale [--library-sizes 1000,10000,50000,100000]
                                        [--meeting-minutes 30,120,480] [--runs 20] [--output <json>]
              portavoz-cli bench-semantic [--segments 100000] [--runs 20] [--variants 1] [--output <json>]
              portavoz-cli bench-waveform [--mic <audio>] [--system <audio>]
                                          [--buckets 600] [--runs 20] [--output <json>]
              portavoz-cli bench-spotlight [--mode legacy|snapshot] [--meetings 100000]
                                          [--runs 3] [--delivery-items 1000] [--output <json>]
              portavoz-cli bench-capture [--duration-seconds 10800] [--chunk-frames 4800]
                                         [--source-commit <sha>] [--output <json>]
              portavoz-cli bench-ask-quality --fixture <json> --output <json>
                                              --build <id> --commit <sha>
                                              [--retrieval-unit <unit>]
                                              [--asset-download never|if-needed]
                units: segment, speaker-turn, conversation-window,
                       semantic-boundary
              portavoz-cli bench-ask-attribution --fixture <json> --output <json>
                                                  --build <id> --commit <sha>
                                                  [--retrieval-unit <unit>]
                uses installed assets only; stage evidence, not serving approval
              portavoz-cli bench-retrieval-chunks --fixture <json> --output <json>
                                                  --build <id> --commit <sha>
                                                  --fixture-sha256 <sha256>
                                                  --toolchain-sha256 <sha256>
                                                  --host-profile <profile>
                                                  --retrieval-unit <unit>
                units: segment, speaker-turn, conversation-window,
                       semantic-boundary
              portavoz-cli bench-commitment-link-quality --fixture <json> --output <json>
                                                         [--asset-download never|if-needed]
              portavoz-cli bench-commitment-link-similarity --fixture <json> --output <json>
                                                            --build <id> --commit <sha>
                                                            [--asset-download never|if-needed]
              portavoz-cli bench-private-commitment-link-similarity --fixture <json> --output <json>
                                                                    --build <id> --commit <sha>
                                                                    [--asset-download never|if-needed]
              portavoz-cli diarize --file <wav> [--attribute] [--threshold t] [--language es]
                                   [--models-dir <dir>]
              portavoz-cli summarize --file <wav> [--language en] [--out-language es] [--glossary a,b,c]
                                     [--byok <endpoint> --byok-model <model>] [--save] [--db <path>]
                                     [--models-dir <dir>]
              portavoz-cli meetings <list|show <id>|search <query>> [--db <path>]
              portavoz-cli meetings refine <id> [--file <wav>] [--language es] [--vocab a,b,c]
                                   [--threshold t] [--db <path>] [--models-dir <dir>]
              portavoz-cli ask "<question>" [--limit n] [--db <path>]
              portavoz-cli export --meeting <uuid> [--format md|pdf|srt|vtt] [--out <path>]
                                  [--correction-provenance] [--gist [--public]] [--db <path>]
              portavoz-cli issues --meeting <uuid> (--github <owner/repo> | --linear-team <id>) [--db <path>]
              portavoz-cli secrets <set-github-token|clear-github-token|set-linear-token|clear-linear-token>
                                   (set-*-token reads the token from stdin)
              portavoz-cli voice <enroll --file <wav>|status|delete> [--models-dir <dir>]
              portavoz-cli bench-voice-distances --file <wav> [--models-dir <dir>]
              portavoz-cli der --file <wav> --reference <rttm> [--threshold t] [--collar s]
                               [--models-dir <dir>]
              portavoz-cli mcp [--db <path>]     (register: claude mcp add portavoz -- portavoz-cli mcp)
              portavoz-cli models <download|verify|path> [--models-dir <dir>]
              portavoz-cli bench-m2 --batch-file <wav> [--seconds N] [--mic <name>] [--language es]
                                    [--models-dir <dir>]

            Options:
              --seconds N        Recording length (default 8; bench default 60)
              --mic <name|uid>   Input device to use (default: system default; see `devices`)
              --pid <pid>        Also capture the audio output of this process (repeatable)
              --system           Also capture all system audio
              --out <dir>        Output directory (default: current directory)
              --transcribe       Live-transcribe every captured channel while recording
              --language <tag>   Language hint, e.g. "es" or "en" (default: auto-detect)
              --models-dir <dir> Model store root (default: ~/Library/Application Support/com.johnny4young.local-models)

            Exit codes:
              0   Success
              1   Runtime failure
              64  Usage or invalid argument error
              65  Unreadable or invalid input file
              69  Unavailable local capability or service
            """

    static func listDevices() -> Int32 {
        #if os(macOS)
        do {
            let devices = try AudioDeviceCatalog.inputDevices()
            if devices.isEmpty {
                print("No input devices found.")
                return CLIExitStatus.success
            }
            print("Input devices:")
            for device in devices {
                print("  \(device.name)  [uid: \(device.uid)]")
            }
            return CLIExitStatus.success
        } catch {
            return CLIDiagnostics.failure("error: \(error)")
        }
        #else
        return CLIDiagnostics.failure("Device listing is only implemented on macOS for now.")
        #endif
    }
}
