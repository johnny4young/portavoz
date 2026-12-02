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

    /// Options of `--mlx-smoke real`: `--database <path>` reads a copy instead
    /// of the library, `--meeting <uuid>` picks one meeting, and a bare
    /// `brief|standard|detailed` token picks the detail level.
    struct MLXSmokeRealOptions: Equatable {
        enum ParseError: Error, Equatable {
            case missingValue(String)
            case invalidMeetingID(String)
            case conflictingDetails
        }

        var databaseURL: URL?
        var meetingID: MeetingID?
        var detail: SummaryDetail

        init(arguments: [String]) throws {
            func value(after option: String) throws -> String? {
                guard let index = arguments.firstIndex(of: option) else { return nil }
                guard arguments.indices.contains(index + 1),
                    !arguments[index + 1].hasPrefix("--")
                else { throw ParseError.missingValue(option) }
                return arguments[index + 1]
            }
            databaseURL = try value(after: "--database").map { URL(fileURLWithPath: $0) }
            if let rawMeeting = try value(after: "--meeting") {
                // A typo must fail instead of silently summarizing the newest meeting.
                guard let uuid = UUID(uuidString: rawMeeting) else {
                    throw ParseError.invalidMeetingID(rawMeeting)
                }
                meetingID = MeetingID(rawValue: uuid)
            }
            let details = SummaryDetail.allCases.filter { arguments.contains($0.rawValue) }
            guard details.count <= 1 else { throw ParseError.conflictingDetails }
            detail = details.first ?? .standard
        }
    }
}
