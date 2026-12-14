import DiarizationKit
import Foundation
import ModelStoreKit

/// `portavoz-cli der --file <wav> --reference <rttm> [--threshold t]
///                   [--collar 0.25] [--models-dir <dir>]`
///
/// Diarizes the file and scores it against an RTTM reference — the M3
/// acceptance metric (DER < 15%) as a number instead of a hope.
enum DerCommand {
    // The development CLI keeps parsing and execution together for a single
    // fail-closed command boundary.
    // swiftlint:disable:next function_body_length
    static func run(_ arguments: [String]) async -> Int32 {
        var file: String?
        var reference: String?
        var threshold = PyannoteDiarizer.defaultClusteringThreshold
        var collar = DiarizationEvaluation.standardCollar
        var modelsDir: String?

        do {
            var index = 0
            while index < arguments.count {
                switch arguments[index] {
                case "--file":
                    file = try CLIOptionValue.string(
                        arguments, index: &index, option: "--file")
                case "--reference":
                    reference = try CLIOptionValue.string(
                        arguments, index: &index, option: "--reference")
                case "--threshold":
                    threshold = try CLIOptionValue.finiteFloat(
                        arguments,
                        index: &index,
                        option: "--threshold",
                        expected: "a finite number greater than 0 and less than 1",
                        accepting: CLIOptionBounds.acceptsDiarizationThreshold)
                case "--collar":
                    collar = try CLIOptionValue.finiteDouble(
                        arguments,
                        index: &index,
                        option: "--collar",
                        range: CLIOptionBounds.diarizationCollar)
                case "--models-dir":
                    modelsDir = try CLIOptionValue.string(
                        arguments, index: &index, option: "--models-dir")
                default:
                    return CLIDiagnostics.usage("Unknown option: \(arguments[index])")
                }
                index += 1
            }
        } catch {
            return CLIDiagnostics.usage("error: \(error.localizedDescription)")
        }

        guard let file, let reference else {
            return CLIDiagnostics.usage(
                "Usage: portavoz-cli der --file <wav> --reference <rttm> [--threshold t] [--collar s]")
        }
        if let inputStatus = validateInputs(file: file, reference: reference) {
            return inputStatus
        }

        do {
            let referenceTurns = DiarizationEvaluation.parseRTTM(
                try String(contentsOfFile: reference, encoding: .utf8))
            guard !referenceTurns.isEmpty else {
                return CLIDiagnostics.input("error: no SPEAKER records in \(reference)")
            }

            let store = CLISupport.modelStore(fromModelsDir: modelsDir)
            // Evaluation is voiceprint-free on purpose: the metric scores
            // anonymous clustering, not the user's enrolled identity.
            let diarizer = try await PyannoteDiarizer.loadRecommended(
                store: store, clusteringThreshold: threshold)
            let hypothesis = try await diarizer.diarizeFile(at: URL(fileURLWithPath: file))

            let score = DiarizationEvaluation.score(
                reference: referenceTurns, hypothesis: hypothesis, collar: collar)

            let refSpeakers = Set(referenceTurns.map(\.voiceLabel)).count
            let hypSpeakers = Set(hypothesis.map(\.voiceLabel)).count
            print(String(
                format: "DER %.1f%% (miss %.1f%% · false alarm %.1f%% · confusion %.1f%%) — collar %.2fs",
                score.der * 100, score.miss * 100, score.falseAlarm * 100,
                score.confusion * 100, collar))
            print("speakers: reference \(refSpeakers) · hypothesis \(hypSpeakers) · mapping \(score.mapping)")
            print(score.der < 0.15
                ? "M3: PASS ✓ (DER < 15%)"
                : "M3: FAIL ✗ (criterio: DER < 15%)")
            return CLIExitStatus.success
        } catch {
            return CLIDiagnostics.failure("error: \(error.localizedDescription)")
        }
    }

    private static func validateInputs(file: String, reference: String) -> Int32? {
        guard CLISupport.isReadableRegularFile(atPath: file) else {
            return CLIDiagnostics.input("error: cannot read audio file: \(file)")
        }
        guard CLISupport.isReadableRegularFile(atPath: reference) else {
            return CLIDiagnostics.input("error: cannot read RTTM file: \(reference)")
        }
        return nil
    }
}
