import ApplicationKit
import Foundation

/// `portavoz-cli models <download|verify|path> [--models-dir <dir>]`
/// Operates on every model in the curated catalog.
enum ModelsCommand {
    // CLI de desarrollo: el parser de flags es un switch inherentemente largo.
    // swiftlint:disable:next cyclomatic_complexity
    static func run(
        _ arguments: [String],
        platform: CLIPlatformDependencies
    ) async -> Int32 {
        var arguments = arguments
        guard let action = arguments.first else {
            return CLIDiagnostics.usage("Usage: portavoz-cli models <download|verify|path> [--models-dir <dir>]")
        }
        arguments.removeFirst()

        let modelsDir: String?
        do {
            modelsDir = try parseModelsDirectory(arguments)
        } catch {
            return CLIDiagnostics.usage(error.message)
        }

        let workflow = platform.localModels(modelsDirectory: modelsDir)

        switch action {
        case "path":
            do {
                guard case .inspected(let reports) = try await workflow.execute(.init(
                    action: .paths))
                else { return CLIExitStatus.failure }
                for report in reports {
                    print("\(report.descriptor.displayName)")
                    print("  revision:  \(report.descriptor.revision)")
                    print("  directory: \(report.directory.path)")
                    print("  status:    \(report.isComplete ? "installed & verified" : "not installed")")
                }
            } catch {
                return CLIDiagnostics.failure("error: \(error.localizedDescription)")
            }

        case "verify":
            do {
                guard case .inspected(let reports) = try await workflow.execute(.init(
                    action: .verify))
                else { return CLIExitStatus.failure }
                for report in reports {
                    let descriptor = report.descriptor
                    print("\(descriptor.displayName): \(report.verifiedArtifactCount)/\(descriptor.artifactCount) artifacts verified")
                    for path in report.missing { print("  missing:   \(path)") }
                    for path in report.corrupted { print("  CORRUPTED: \(path)") }
                    if report.isComplete {
                        print("  all sha256 hashes match the pinned registry ✓")
                    }
                }
                // Scripts chain on the status, so a damaged store must not exit 0.
                guard reports.allSatisfy(\.isComplete) else {
                    return CLIDiagnostics.failure("error: model store verification failed")
                }
            } catch {
                return CLIDiagnostics.failure("error: \(error.localizedDescription)")
            }

        case "download":
            do {
                _ = try await workflow.execute(.init(action: .download) { progress in
                    Self.printProgress(progress)
                })
            } catch {
                return CLIDiagnostics.failure("error: \(error.localizedDescription)")
            }

        default:
            return CLIDiagnostics.usage("Unknown models action: \(action)")
        }
        return CLIExitStatus.success
    }

    private static func parseModelsDirectory(_ arguments: [String]) throws(CLIUsageError) -> String? {
        var modelsDir: String?
        var index = 0
        while index < arguments.count {
            switch arguments[index] {
            case "--models-dir":
                modelsDir = try CLIOptionValue.required(
                    arguments, index: &index, option: "--models-dir")
            default:
                throw CLIUsageError("Unknown option: \(arguments[index])")
            }
            index += 1
        }
        return modelsDir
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
        case .installedModel(let name):
            print("\(name): installed, verified and loadable ✓")
        default:
            break
        }
    }
}
