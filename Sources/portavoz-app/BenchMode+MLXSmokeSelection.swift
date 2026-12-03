import Foundation
import IntelligenceKit
import ModelStoreKit
import PortavozCore
import StorageKit

extension BenchMode {
    private static let mlxSmokeSelections: [(String, ModelDescriptor)] = [
        ("qwen3", ModelCatalog.mlxQwen3),
        ("qwen35-0.8b", ModelCatalog.mlxQwen35Point8BChallenger),
        ("qwen35-2b", ModelCatalog.mlxQwen35TwoBChallenger),
        ("qwen35-4b", ModelCatalog.mlxQwen35),
        ("qwen35-9b", ModelCatalog.mlxQwen35NineB),
        ("gemma4-26b", ModelCatalog.mlxGemma4TwentySixB),
        ("qwen35-35b", ModelCatalog.mlxQwen35ThirtyFiveB)
    ]

    enum MLXSmokeSelectionError: Error, Equatable, CustomStringConvertible {
        case conflictingModels
        case unknownToken(String)

        var description: String {
            switch self {
            case .conflictingModels: "choose exactly one model"
            case .unknownToken(let token): "unknown smoke argument \(token)"
            }
        }
    }

    static func mlxSmokeDescriptor(
        arguments: [String]
    ) throws -> ModelDescriptor {
        let nonModel = Set(["real"] + SummaryDetail.allCases.map(\.rawValue))
        let modelNames = Set(mlxSmokeSelections.map(\.0))
        if let unknown = arguments.first(where: { !nonModel.contains($0) && !modelNames.contains($0) }) {
            throw MLXSmokeSelectionError.unknownToken(unknown)
        }
        let requested = mlxSmokeSelections.filter { arguments.contains($0.0) }
        guard requested.count <= 1 else {
            throw MLXSmokeSelectionError.conflictingModels
        }
        return requested.first?.1 ?? ModelCatalog.mlxQwen35
    }

    enum MLXSmokeRealOptionsError: Error, Equatable, CustomStringConvertible {
        case unknownOption(String)
        case duplicateOption(String)
        case inlineValue(String)
        case missingValue(String)
        case invalidMeetingID(String)
        case conflictingDetails
        case requiresReal
        case missingDatabase
        case liveDatabase
        case unreadableDatabase(String)

        var description: String {
            switch self {
            case .unknownOption(let option):
                "unknown option \(option); use --database <path> or --meeting <uuid>"
            case .duplicateOption(let option):
                "duplicate option \(option)"
            case .inlineValue(let token):
                "\(token): write the value as a separate argument, without '='"
            case .missingValue(let option): "\(option) needs a value"
            case .invalidMeetingID(let value): "--meeting \(value) is not a full UUID"
            case .conflictingDetails: "choose one of brief, standard or detailed"
            case .requiresReal: "--database, --meeting and detail levels need `real`"
            case .missingDatabase:
                "real needs --database <path> to a read-only copy of the library"
            case .liveDatabase:
                "--database must be a scratch copy, never the live library"
            case .unreadableDatabase(let path):
                "--database \(path) is not an existing file"
            }
        }
    }

    /// Options of `--mlx-smoke real`: `--database <path>` (required, so the
    /// harness never opens the live library), `--meeting <uuid>`, and a
    /// positional `brief|standard|detailed` token.
    struct MLXSmokeRealOptions: Equatable {
        static let valueOptions: Set<String> = ["--database", "--meeting"]

        var databaseURL: URL
        var meetingID: MeetingID?
        var detail: SummaryDetail

        /// Tokens that are neither an option nor an option's value, so a model
        /// or detail name inside a path or id never counts as a choice.
        static func positionalTokens(in arguments: [String]) throws -> [String] {
            try split(arguments).positional
        }

        /// nil when neither `real` nor any real-meeting option was given.
        static func parse(
            arguments: [String],
            liveDatabaseURL: URL = MeetingStore.defaultDatabaseURL
        ) throws -> MLXSmokeRealOptions? {
            let (positional, values) = try split(arguments)
            let details = positional.compactMap(SummaryDetail.init(rawValue:))
            guard details.count <= 1 else { throw MLXSmokeRealOptionsError.conflictingDetails }
            guard positional.contains("real") else {
                guard values.isEmpty, details.isEmpty else { throw MLXSmokeRealOptionsError.requiresReal }
                return nil
            }
            guard let database = values["--database"] else { throw MLXSmokeRealOptionsError.missingDatabase }
            let databaseURL = URL(fileURLWithPath: database)
            try validateNotLiveLibrary(databaseURL, liveDatabaseURL: liveDatabaseURL)
            var meetingID: MeetingID?
            if let rawMeeting = values["--meeting"] {
                // A typo must fail instead of silently summarizing the newest meeting.
                guard let uuid = UUID(uuidString: rawMeeting) else {
                    throw MLXSmokeRealOptionsError.invalidMeetingID(rawMeeting)
                }
                meetingID = MeetingID(rawValue: uuid)
            }
            return MLXSmokeRealOptions(
                databaseURL: databaseURL,
                meetingID: meetingID,
                detail: details.first ?? .standard)
        }

        func validateDatabaseFile(
            liveDatabaseURL: URL = MeetingStore.defaultDatabaseURL
        ) throws {
            try Self.validateNotLiveLibrary(databaseURL, liveDatabaseURL: liveDatabaseURL)
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: databaseURL.path, isDirectory: &isDirectory),
                  !isDirectory.boolValue
            else {
                throw MLXSmokeRealOptionsError.unreadableDatabase(databaseURL.path)
            }
        }

        private static func validateNotLiveLibrary(_ url: URL, liveDatabaseURL: URL) throws {
            let candidate = url.resolvingSymlinksInPath().standardizedFileURL
            let liveFile = liveDatabaseURL.resolvingSymlinksInPath().standardizedFileURL
            let liveRoot = liveDatabaseURL.deletingLastPathComponent()
                .resolvingSymlinksInPath().standardizedFileURL
            let rootPrefix = liveRoot.path.hasSuffix("/") ? liveRoot.path : liveRoot.path + "/"
            if candidate == liveFile || candidate.path == liveRoot.path || candidate.path.hasPrefix(rootPrefix) {
                throw MLXSmokeRealOptionsError.liveDatabase
            }
            if let candidateID = try? url.resourceValues(forKeys: [.fileResourceIdentifierKey]).fileResourceIdentifier,
               let liveID = try? liveDatabaseURL.resourceValues(
                   forKeys: [.fileResourceIdentifierKey]
               ).fileResourceIdentifier,
               candidateID.isEqual(liveID) {
                throw MLXSmokeRealOptionsError.liveDatabase
            }
        }

        private static func split(
            _ arguments: [String]
        ) throws -> (positional: [String], values: [String: String]) {
            var positional: [String] = []
            var values: [String: String] = [:]
            var index = arguments.startIndex
            while index < arguments.endIndex {
                let token = arguments[index]
                guard token.hasPrefix("-") else {
                    positional.append(token)
                    index += 1
                    continue
                }
                guard !token.contains("=") else { throw MLXSmokeRealOptionsError.inlineValue(token) }
                guard valueOptions.contains(token) else { throw MLXSmokeRealOptionsError.unknownOption(token) }
                guard values[token] == nil else { throw MLXSmokeRealOptionsError.duplicateOption(token) }
                let valueIndex = index + 1
                guard valueIndex < arguments.endIndex,
                      !arguments[valueIndex].isEmpty,
                      !arguments[valueIndex].hasPrefix("-")
                else {
                    throw MLXSmokeRealOptionsError.missingValue(token)
                }
                values[token] = arguments[valueIndex]
                index = valueIndex + 1
            }
            return (positional, values)
        }
    }
}
