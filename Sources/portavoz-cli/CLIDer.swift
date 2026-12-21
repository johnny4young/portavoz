import DiarizationKit
import Foundation
import ModelStoreKit

/// `portavoz-cli der --file <wav> --reference <rttm> [--threshold t]
///                   [--collar 0.25] [--models-dir <dir>]`
///
/// Diarizes the file and scores it against an RTTM reference — the M3
/// acceptance metric (DER < 15%) as a number instead of a hope.
enum DerCommand {
    private struct Options {
        var file: String?
        var reference: String?
        var threshold = PyannoteDiarizer.defaultClusteringThreshold
        var collar = DiarizationEvaluation.standardCollar
        var modelsDir: String?
        var consolidate = false
    }

    static func run(_ arguments: [String]) async -> Int32 {
        let options: Options
        switch parseOptions(arguments) {
        case .success(let parsed): options = parsed
        case .failure(let failure): return CLIDiagnostics.usage(failure.message)
        }
        guard let file = options.file, let reference = options.reference else {
            return CLIDiagnostics.usage(
                "Usage: portavoz-cli der --file <wav> --reference <rttm> [--threshold t] [--collar s] [--consolidate]")
        }
        if let inputStatus = validateInputs(file: file, reference: reference) {
            return inputStatus
        }

        do {
            let referenceTurns = (try? String(contentsOfFile: reference, encoding: .utf8))
                .map(DiarizationEvaluation.parseRTTM) ?? []
            guard !referenceTurns.isEmpty else {
                return CLIDiagnostics.input("error: no SPEAKER records in \(reference)")
            }

            let store = CLISupport.modelStore(fromModelsDir: options.modelsDir)
            // Evaluation is voiceprint-free on purpose: the metric scores
            // anonymous clustering, not the user's enrolled identity.
            let diarizer = try await PyannoteDiarizer.loadRecommended(
                store: store, clusteringThreshold: options.threshold)
            let rawHypothesis = try await diarizer.diarizeFile(at: URL(fileURLWithPath: file))
            let consolidated = options.consolidate
                ? SpeakerTurnConsolidator.consolidate(rawHypothesis)
                : SpeakerTurnConsolidator.Result(turns: rawHypothesis, islandsMerged: 0)
            let hypothesis = consolidated.turns

            let score = DiarizationEvaluation.score(
                reference: referenceTurns, hypothesis: hypothesis, collar: options.collar)

            let refSpeakers = Set(referenceTurns.map(\.voiceLabel)).count
            let hypSpeakers = Set(hypothesis.map(\.voiceLabel)).count
            print(String(
                format: "DER %.1f%% (miss %.1f%% · false alarm %.1f%% · confusion %.1f%%) — collar %.2fs",
                score.der * 100, score.miss * 100, score.falseAlarm * 100,
                score.confusion * 100, options.collar))
            if options.consolidate {
                print("consolidation: islandsMerged \(consolidated.islandsMerged)")
            }
            print("speakers: reference \(refSpeakers) · hypothesis \(hypSpeakers) · mapping \(score.mapping)")
            print(score.der < 0.15
                ? "M3: PASS ✓ (DER < 15%)"
                : "M3: FAIL ✗ (criterio: DER < 15%)")
            return CLIExitStatus.success
        } catch {
            return CLIDiagnostics.failure("error: \(error.localizedDescription)")
        }
    }

    private struct ParseFailure: Error { let message: String }

    private static func parseOptions(_ arguments: [String]) -> Result<Options, ParseFailure> {
        var options = Options()
        do {
            var index = 0
            while index < arguments.count {
                switch arguments[index] {
                case "--file":
                    options.file = try CLIOptionValue.string(arguments, index: &index, option: "--file")
                case "--reference":
                    options.reference = try CLIOptionValue.string(arguments, index: &index, option: "--reference")
                case "--threshold":
                    options.threshold = try CLIOptionValue.finiteFloat(
                        arguments, index: &index, option: "--threshold",
                        expected: "a finite number greater than 0 and less than 1",
                        accepting: CLIOptionBounds.acceptsDiarizationThreshold)
                case "--collar":
                    options.collar = try CLIOptionValue.finiteDouble(
                        arguments, index: &index, option: "--collar",
                        range: CLIOptionBounds.diarizationCollar)
                case "--models-dir":
                    options.modelsDir = try CLIOptionValue.string(arguments, index: &index, option: "--models-dir")
                case "--consolidate":
                    options.consolidate = true
                default:
                    return .failure(ParseFailure(message: "Unknown option: \(arguments[index])"))
                }
                index += 1
            }
            return .success(options)
        } catch {
            return .failure(ParseFailure(message: "error: \(error.localizedDescription)"))
        }
    }

    private static func validateInputs(file: String, reference: String) -> Int32? {
        if let status = CLIDiagnostics.rejectedAudio(atPath: file) { return status }
        guard CLISupport.isReadableRegularFile(atPath: reference) else {
            return CLIDiagnostics.input("error: cannot read RTTM file: \(reference)")
        }
        return nil
    }
}
