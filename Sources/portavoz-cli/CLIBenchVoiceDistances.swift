import DiarizationKit
import Foundation

/// `portavoz-cli bench-voice-distances --file <wav> [--models-dir <dir>]`
///
/// Calibrates `VoiceMergeAdvisor` without printing any content: per-voice
/// speech, pairwise voiceprint distances, and the merges it would offer.
enum BenchVoiceDistancesCommand {
    static func run(_ arguments: [String]) async {
        var file: String?
        var modelsDir: String?
        do {
            var index = 0
            while index < arguments.count {
                switch arguments[index] {
                case "--file":
                    file = try CLIOptionValue.string(arguments, index: &index, option: "--file")
                case "--models-dir":
                    modelsDir = try CLIOptionValue.string(arguments, index: &index, option: "--models-dir")
                default:
                    print("Unknown option: \(arguments[index])")
                    return
                }
                index += 1
            }
        } catch {
            print("error: \(error.localizedDescription)")
            return
        }
        guard let file else {
            print("Usage: portavoz-cli bench-voice-distances --file <wav> [--models-dir <dir>]")
            return
        }
        do {
            let url = URL(fileURLWithPath: file)
            let diarizer = try await PyannoteDiarizer.loadRecommended(
                store: CLISupport.modelStore(fromModelsDir: modelsDir))
            let turns = try await diarizer.diarizeFile(at: url)
            var ranges: [String: [ClosedRange<TimeInterval>]] = [:]
            for turn in turns where turn.voiceLabel != PyannoteDiarizer.enrolledLabel && turn.endTime > turn.startTime {
                ranges[turn.voiceLabel, default: []].append(turn.startTime...turn.endTime)
            }
            let speech = ranges.mapValues { $0.reduce(0) { $0 + $1.upperBound - $1.lowerBound } }
            let prints = try await diarizer.extractVoiceprints(fromFile: url, rangesBySpeaker: ranges)
                .mapValues(\.embedding)
            for label in speech.keys.sorted() {
                let turnCount = ranges[label]?.count ?? 0
                print(String(
                    format: "%@: %.1fs in %d turns%@", label, speech[label] ?? 0, turnCount,
                    prints[label] == nil ? " · no voiceprint" : ""))
            }
            for (first, second, distance) in VoiceMergeAdvisor.distances(voiceprints: prints) {
                print(String(format: "distance %@–%@: %.3f", first, second, distance))
            }
            for suggestion in VoiceMergeAdvisor.suggestions(voiceprints: prints, speechSeconds: speech) {
                print(String(
                    format: "suggest %@ → %@ (%.3f)", suggestion.voiceLabel, suggestion.intoLabel,
                    suggestion.distance))
            }
        } catch {
            print("error: \(error.localizedDescription)")
        }
    }
}
