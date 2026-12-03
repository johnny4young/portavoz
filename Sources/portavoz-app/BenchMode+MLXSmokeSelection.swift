import Foundation
import IntelligenceKit
import ModelStoreKit
import PortavozCore

extension BenchMode {
    enum MLXSmokeSelectionError: Error, Equatable {
        case conflictingModels
    }

    static func mlxSmokeDescriptor(
        arguments: [String]
    ) throws -> ModelDescriptor {
        let selections: [(String, ModelDescriptor)] = [
            ("qwen3", ModelCatalog.mlxQwen3),
            ("qwen35-0.8b", ModelCatalog.mlxQwen35Point8BChallenger),
            ("qwen35-2b", ModelCatalog.mlxQwen35TwoBChallenger),
            ("qwen35-4b", ModelCatalog.mlxQwen35),
            ("qwen35-9b", ModelCatalog.mlxQwen35NineB),
            ("gemma4-26b", ModelCatalog.mlxGemma4TwentySixB),
            ("qwen35-35b", ModelCatalog.mlxQwen35ThirtyFiveB)
        ]
        let requested = selections.filter { arguments.contains($0.0) }
        guard requested.count <= 1 else {
            throw MLXSmokeSelectionError.conflictingModels
        }
        return requested.first?.1 ?? ModelCatalog.mlxQwen35
    }

    enum MLXSmokeRealOptionsError: Error, Equatable, CustomStringConvertible {
        case unknownOption(String)
        case inlineValue(String)
        case missingValue(String)
        case invalidMeetingID(String)
        case conflictingDetails
        case requiresReal
        case missingDatabase

        var description: String {
            switch self {
            case .unknownOption(let option):
                "unknown option \(option); use --database <path> or --meeting <uuid>"
            case .inlineValue(let token):
                "\(token): write the value as a separate argument, without '='"
            case .missingValue(let option): "\(option) needs a value"
            case .invalidMeetingID(let value): "--meeting \(value) is not a full UUID"
            case .conflictingDetails: "choose one of brief, standard or detailed"
            case .requiresReal: "--database, --meeting and detail levels need `real`"
            case .missingDatabase:
                "real needs --database <path> to a read-only copy of the library"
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
        static func parse(arguments: [String]) throws -> MLXSmokeRealOptions? {
            let (positional, values) = try split(arguments)
            let details = SummaryDetail.allCases.filter { positional.contains($0.rawValue) }
            guard details.count <= 1 else { throw MLXSmokeRealOptionsError.conflictingDetails }
            guard positional.contains("real") else {
                guard values.isEmpty, details.isEmpty else { throw MLXSmokeRealOptionsError.requiresReal }
                return nil
            }
            guard let database = values["--database"] else { throw MLXSmokeRealOptionsError.missingDatabase }
            var meetingID: MeetingID?
            if let rawMeeting = values["--meeting"] {
                // A typo must fail instead of silently summarizing the newest meeting.
                guard let uuid = UUID(uuidString: rawMeeting) else {
                    throw MLXSmokeRealOptionsError.invalidMeetingID(rawMeeting)
                }
                meetingID = MeetingID(rawValue: uuid)
            }
            return MLXSmokeRealOptions(
                databaseURL: URL(fileURLWithPath: database),
                meetingID: meetingID,
                detail: details.first ?? .standard)
        }

        private static func split(
            _ arguments: [String]
        ) throws -> (positional: [String], values: [String: String]) {
            var positional: [String] = []
            var values: [String: String] = [:]
            var index = arguments.startIndex
            while index < arguments.endIndex {
                let token = arguments[index]
                guard token.hasPrefix("--") else {
                    positional.append(token)
                    index += 1
                    continue
                }
                guard !token.contains("=") else { throw MLXSmokeRealOptionsError.inlineValue(token) }
                guard valueOptions.contains(token) else { throw MLXSmokeRealOptionsError.unknownOption(token) }
                let valueIndex = index + 1
                guard valueIndex < arguments.endIndex, !arguments[valueIndex].hasPrefix("--") else {
                    throw MLXSmokeRealOptionsError.missingValue(token)
                }
                values[token] = arguments[valueIndex]
                index = valueIndex + 1
            }
            return (positional, values)
        }
    }
}
