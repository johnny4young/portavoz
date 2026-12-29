import ApplicationKit
import AVFoundation
import Foundation
import IntelligenceKit
import ModelStoreKit
import PortavozCore
import TranscriptionKit

/// Shared bits for the hand-rolled argument parsing: no dependency on
/// swift-argument-parser while the CLI is still a dev harness.
enum CLISupport {
    /// True only when `path` exists as a non-directory regular file the process can read.
    static func isReadableRegularFile(atPath path: String) -> Bool {
        var isDirectory = ObjCBool(false)
        return FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory)
            && !isDirectory.boolValue
            && FileManager.default.isReadableFile(atPath: path)
    }

    /// Opens the header the way every engine does, so bad audio is refused before a model loads.
    static func isDecodableAudio(atPath path: String) -> Bool {
        (try? AVAudioFile(forReading: URL(fileURLWithPath: path))) != nil
    }

    static func modelStore(fromModelsDir path: String?) -> ModelStore {
        guard let path else { return .userLibrary(consumer: consumer) }
        // A folder from before the shared store keeps its models: they seed the new layout.
        let root = URL(fileURLWithPath: path, isDirectory: true)
        return ModelStore(rootDirectory: root, consumer: consumer, legacyRoot: root)
    }

    private static let consumer = ModelStore.Consumer(identifier: "app.portavoz.cli", displayName: "Portavoz CLI")

    /// The app does this for its own claims; nothing else would for the CLI's.
    static func collectUnusedModels(arguments: [String]) async {
        guard let store = collectionStoreIfValid(arguments: arguments) else { return }
        try? await store.collectUnused(keeping: ModelCatalog.all)
    }

    /// Collection runs only where models load, so library, export, secrets
    /// and MCP startup do no model-store filesystem work.
    static func usesModels(command: String, arguments: [String]) -> Bool {
        if command == "meetings" { return arguments.first == "refine" }
        return modelCommands.contains(command)
    }

    private static let modelCommands: Set<String> = [
        "record", "transcribe", "diarize", "summarize", "voice", "models",
        "der", "bench-voice-distances", "bench-live", "bench-m2"
    ]

    /// A run pointed at its own folder must leave the shared store alone.
    static func collectionStore(arguments: [String]) -> ModelStore {
        collectionStoreIfValid(arguments: arguments) ?? modelStore(fromModelsDir: nil)
    }

    /// Returns `nil` when `--models-dir` is malformed so pre-parse cleanup
    /// never touches the user's shared library before the parser rejects it.
    static func collectionStoreIfValid(arguments: [String]) -> ModelStore? {
        guard let flag = arguments.firstIndex(of: "--models-dir") else {
            return modelStore(fromModelsDir: nil)
        }
        guard arguments.indices.contains(flag + 1) else { return nil }
        let path = arguments[flag + 1]
        guard !path.isEmpty, !path.hasPrefix("--") else { return nil }
        return modelStore(fromModelsDir: path)
    }

    /// Downloads/verifies the recommended model (printing progress) and
    /// loads the engine.
    static func loadEngine(store: ModelStore) async throws -> ParakeetEngine {
        guard let descriptor = ModelCatalog.recommended(for: .liveTranscription) else {
            throw ModelStore.ModelStoreError.notInstalled(
                missing: ["no recommended live-transcription model"],
                corrupted: [])
        }
        _ = try await ensureModel(descriptor, store: store)
        let installation = try await store.lease(descriptor)
        return try await ParakeetEngine.load(fromLeasedInstallation: installation)
    }

    static func loadNemotronResearchEngine(
        store: ModelStore
    ) async throws -> NemotronLatin1120Engine {
        let descriptor = ModelCatalog.nemotronLatin1120
        _ = try await ensureModel(descriptor, store: store)
        let installation = try await store.lease(descriptor)
        return try await NemotronLatin1120Engine.loadLeased(installation)
    }

    static func loadCohere2ResearchEngine(
        store: ModelStore,
        directDirectory: String? = nil
    ) async throws -> CohereTranscribe2Engine {
        if let directDirectory {
            return try await CohereTranscribe2Engine.load(
                fromVerifiedDirectory: URL(fileURLWithPath: directDirectory, isDirectory: true))
        }
        let descriptor = ModelCatalog.cohereTranscribe2
        _ = try await ensureModel(descriptor, store: store)
        let installation = try await store.lease(descriptor)
        return try await CohereTranscribe2Engine.loadLeased(installation)
    }

    private static func ensureModel(
        _ descriptor: ModelDescriptor,
        store: ModelStore
    ) async throws -> URL {
        if await store.needsDownload(descriptor) {
            let megabytes = descriptor.totalSizeBytes / 1_000_000
            print("Downloading \(descriptor.displayName) (\(megabytes) MB, sha256-verified)…")
        }
        let directory = try await store.ensureAvailable(descriptor) { progress in
            guard progress.totalBytes > 0 else { return }
            let percent = Int(progress.fraction * 100)
            print("\r  \(percent)% \(progress.currentPath)", terminator: percent == 100 ? "\n" : "")
            fflush(stdout)
        }
        print("Loading models (first load compiles for the ANE; can take ~a minute)…")
        return directory
    }

    static func timestamp(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds.rounded()))
        return String(format: "%02d:%02d", total / 60, total % 60)
    }

    static func percentile(_ sorted: [Double], _ p: Double) -> Double {
        guard !sorted.isEmpty else { return 0 }
        let rank = Int((Double(sorted.count - 1) * p).rounded())
        return sorted[rank]
    }

    static func deterministicUUID(namespace: String, identifier: String) -> UUID? {
        let digest = OperationFingerprint.make(version: namespace, components: [identifier])
        let compact = String(digest.prefix(32))
        let value = [
            compact.prefix(8),
            compact.dropFirst(8).prefix(4),
            compact.dropFirst(12).prefix(4),
            compact.dropFirst(16).prefix(4),
            compact.dropFirst(20).prefix(12)
        ].map(String.init).joined(separator: "-")
        return UUID(uuidString: value)
    }

    static func withTemporaryDirectory<Value>(
        prefix: String,
        operation: (URL) async throws -> Value
    ) async throws -> Value {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        return try await operation(directory)
    }

    /// Prints model download/load progress common to CLI audio analysis commands.
    /// Returns `true` when the progress event was handled.
    @discardableResult
    static func printSharedModelProgress(_ progress: AudioAnalysisProgress) -> Bool {
        switch progress {
        case .downloadingModel(let name, let megabytes):
            print("Downloading \(name) (\(megabytes) MB, sha256-verified)…")
            return true
        case .downloadProgress(let percent, let path):
            print("\r  \(percent)% \(path)", terminator: percent == 100 ? "\n" : "")
            fflush(stdout)
            return true
        case .loadingTranscriptionModel:
            print("Loading models (first load compiles for the ANE; can take ~a minute)…")
            return true
        default:
            return false
        }
    }
}

extension ProcessInfo {
    var cliMachineArchitecture: String {
        var system = utsname()
        uname(&system)
        return withUnsafePointer(to: &system.machine) { pointer in
            pointer.withMemoryRebound(to: CChar.self, capacity: 1) {
                String(cString: $0)
            }
        }
    }
}

/// Shared resource bounds for the original hand-written CLI commands. Newer
/// evidence commands already own equivalent typed option structs; these values
/// keep legacy commands from turning malformed terminal input into traps or
/// unbounded work.
enum CLIOptionBounds {
    static let durationSeconds = 1...86_400
    static let askLimit = 1...50
    static let benchmarkMeetings = 1...100_000
    static let segmentsPerMeeting = 1...10_000
    static let maximumFTSSegments = 1_000_000
    static let processID = 1...Int(Int32.max)
    static let diarizationCollar: ClosedRange<Double> = 0...60

    static func acceptsDiarizationThreshold(_ value: Float) -> Bool {
        value > 0 && value < 1
    }

    static func ftsSegmentCount(meetings: Int, segmentsPerMeeting: Int) -> Int? {
        let product = meetings.multipliedReportingOverflow(by: segmentsPerMeeting)
        guard !product.overflow, product.partialValue <= maximumFTSSegments else {
            return nil
        }
        return product.partialValue
    }
}

/// Standard sysexits-aligned codes shared across all CLI commands:
/// 0 success, 1 runtime failure, 64 EX_USAGE, 65 EX_DATAERR, 69 EX_UNAVAILABLE.
enum CLIExitStatus {
    static let success: Int32 = 0
    static let failure: Int32 = 1
    static let usage: Int32 = 64
    static let input: Int32 = 65
    static let unavailable: Int32 = 69
}

/// Diagnostics go to stderr so a redirected stdout carries only the result.
enum CLIDiagnostics {
    static func usage(_ message: String) -> Int32 {
        write(message)
        return CLIExitStatus.usage
    }

    static func input(_ message: String) -> Int32 {
        write(message)
        return CLIExitStatus.input
    }

    static func unavailable(_ message: String) -> Int32 {
        write(message)
        return CLIExitStatus.unavailable
    }

    static func failure(_ message: String) -> Int32 {
        write(message)
        return CLIExitStatus.failure
    }

    /// The input status for a file no audio command can use, or nil when it opens as audio.
    static func rejectedAudio(atPath path: String) -> Int32? {
        guard CLISupport.isReadableRegularFile(atPath: path) else {
            return input("error: cannot read audio file: \(path)")
        }
        guard CLISupport.isDecodableAudio(atPath: path) else {
            return input("error: not a supported audio file: \(path)")
        }
        return nil
    }

    /// Missing Apple embedding assets are an unavailable capability, not a runtime failure.
    static func embeddingFailure(_ error: any Error, command: String, detail: String? = nil) -> Int32 {
        switch error {
        case is SentenceEmbedder.EmbedderError, is CLIAppleSentenceBoundaryEmbeddingError,
            RetrievalChunkEvidenceError.semanticEmbeddingUnavailable:
            unavailable("\(command) error: \(error.localizedDescription)")
        default:
            failure("\(command) error: \(detail ?? error.localizedDescription)")
        }
    }

    static func analyzeAudioFailure(_ error: Error) -> Int32 {
        if case AnalyzeAudioFileError.inputFileUnreadable = error {
            return input("error: \(error.localizedDescription)")
        }
        return failure("error: \(error.localizedDescription)")
    }

    static func write(_ message: String) {
        try? FileHandle.standardError.write(contentsOf: Data((message + "\n").utf8))
    }
}

/// A parse failure whose message is printed as-is with the usage status.
struct CLIUsageError: Error, Equatable {
    let message: String

    init(_ message: String) {
        self.message = message
    }
}

enum CLIArgumentError: Error, Equatable, LocalizedError, CustomStringConvertible {
    case missingValue(option: String)
    case invalidValue(option: String, value: String, expected: String)

    var errorDescription: String? {
        switch self {
        case .missingValue(let option):
            "missing value after \(option)"
        case .invalidValue(let option, let value, let expected):
            "\(option) expects \(expected); got \(value)"
        }
    }

    var description: String { errorDescription ?? "invalid CLI argument" }
}

/// Strict numeric option reader for the legacy development commands. It moves
/// `index` to the consumed value and refuses a missing value, another option,
/// malformed text, non-finite floating point, or a value outside its bound.
enum CLIOptionValue {
    static func string(
        _ arguments: [String],
        index: inout Int,
        option: String
    ) throws -> String {
        let raw = try rawValue(arguments, index: &index, option: option)
        guard !raw.isEmpty else {
            throw CLIArgumentError.invalidValue(
                option: option,
                value: raw,
                expected: "a non-empty value")
        }
        return raw
    }

    /// The value after `option` for parsers that report usage errors; a
    /// missing value must never fall back to a default such as the library.
    static func required(
        _ arguments: [String],
        index: inout Int,
        option: String
    ) throws(CLIUsageError) -> String {
        do {
            let value = try rawValue(arguments, index: &index, option: option)
            guard !value.isEmpty else {
                throw CLIUsageError("error: \(option) needs a value")
            }
            return value
        } catch let error as CLIUsageError {
            throw error
        } catch {
            throw CLIUsageError("error: \(option) needs a value")
        }
    }

    static func integer(
        _ arguments: [String],
        index: inout Int,
        option: String,
        range: ClosedRange<Int>
    ) throws -> Int {
        let raw = try rawValue(arguments, index: &index, option: option)
        guard let value = Int(raw), range.contains(value) else {
            throw CLIArgumentError.invalidValue(
                option: option,
                value: raw,
                expected: "an integer from \(range.lowerBound) through \(range.upperBound)")
        }
        return value
    }

    static func finiteFloat(
        _ arguments: [String],
        index: inout Int,
        option: String,
        expected: String,
        accepting: (Float) -> Bool
    ) throws -> Float {
        let raw = try rawValue(arguments, index: &index, option: option)
        guard let value = Float(raw), value.isFinite, accepting(value) else {
            throw CLIArgumentError.invalidValue(
                option: option,
                value: raw,
                expected: expected)
        }
        return value
    }

    static func finiteDouble(
        _ arguments: [String],
        index: inout Int,
        option: String,
        range: ClosedRange<Double>
    ) throws -> Double {
        let raw = try rawValue(arguments, index: &index, option: option)
        guard let value = Double(raw), value.isFinite, range.contains(value) else {
            throw CLIArgumentError.invalidValue(
                option: option,
                value: raw,
                expected: "a finite number from \(range.lowerBound) through \(range.upperBound)")
        }
        return value
    }

    private static func rawValue(
        _ arguments: [String],
        index: inout Int,
        option: String
    ) throws -> String {
        let valueIndex = index + 1
        guard arguments.indices.contains(valueIndex),
            !arguments[valueIndex].hasPrefix("--")
        else {
            throw CLIArgumentError.missingValue(option: option)
        }
        index = valueIndex
        return arguments[valueIndex]
    }
}
