import ApplicationKit
import Foundation
import IntelligenceKit
import PortavozCore

/// `portavoz-cli meetings <list|show <id>|search <query>|refine <id>> [--db <path>]`
/// Browses the local library (SQLite + FTS5).
enum MeetingsCommand {
    // CLI de desarrollo: el parser de flags es un switch inherentemente largo.
    // swiftlint:disable:next cyclomatic_complexity function_body_length
    static func run(
        _ arguments: [String],
        platform: CLIPlatformDependencies
    ) async -> Int32 {
        var arguments = arguments
        guard let action = arguments.first else {
            return usageError()
        }
        arguments.removeFirst()
        if action == "refine" {
            return await RefineCommand.run(arguments, platform: platform)
        }

        var positional: [String] = []
        var dbPath: String?
        do {
            var index = 0
            while index < arguments.count {
                switch arguments[index] {
                case "--db":
                    dbPath = try CLIOptionValue.required(arguments, index: &index, option: "--db")
                default:
                    guard !arguments[index].hasPrefix("--") else {
                        return CLIDiagnostics.usage("Unknown option: \(arguments[index])")
                    }
                    positional.append(arguments[index])
                }
                index += 1
            }
        } catch {
            return CLIDiagnostics.usage(error.message)
        }

        // Usage errors are settled before the library is opened.
        var showID: MeetingID?
        switch action {
        case "list":
            guard positional.isEmpty else {
                return CLIDiagnostics.usage("Usage: portavoz-cli meetings list [--db <path>]")
            }
        case "show":
            guard positional.count == 1, let raw = positional.first, let uuid = UUID(uuidString: raw) else {
                return CLIDiagnostics.usage("Usage: portavoz-cli meetings show <meeting-uuid> [--db <path>]")
            }
            showID = MeetingID(rawValue: uuid)
        case "search":
            guard !positional.isEmpty else {
                return CLIDiagnostics.usage("Usage: portavoz-cli meetings search <query> [--db <path>]")
            }
        default:
            return usageError()
        }

        do {
            let application = try CLIComposition.open(
                dbPath: dbPath,
                platform: platform,
                readOnly: true)
            if let showID {
                return try await show(showID, library: application.library)
            }
            if action == "search" {
                let hits = try await application.library.search(
                    positional.joined(separator: " "))
                if hits.isEmpty {
                    print("No matches.")
                    return CLIExitStatus.success
                }
                for hit in hits {
                    print("[\(CLISupport.timestamp(hit.startTime))] \(hit.meetingTitle): \(hit.snippet)")
                    print("    meeting \(hit.meetingID.rawValue.uuidString)")
                }
                return CLIExitStatus.success
            }
            let meetings = try await application.library.meetings()
            if meetings.isEmpty {
                print("No meetings yet. Save one with: portavoz-cli summarize --file x.wav --save")
                return CLIExitStatus.success
            }
            let formatter = listingDateFormatter()
            for meeting in meetings {
                let language = meeting.language.map { " · \($0)" } ?? ""
                print("\(meeting.id.rawValue.uuidString)  \(formatter.string(from: meeting.startedAt))\(language)  \(meeting.title)")
            }
            return CLIExitStatus.success
        } catch {
            return CLIDiagnostics.failure("error: \(error.localizedDescription)")
        }
    }

    static func listingDateFormatter() -> DateFormatter {
        // Fixed digits and calendar; the local time zone stays for human display.
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        return formatter
    }

    private static func show(_ id: MeetingID, library: QueryMeetingLibrary) async throws -> Int32 {
        guard let detail = try await library.detail(id) else {
            return CLIDiagnostics.failure("No such meeting.")
        }
        print("\(detail.meeting.title)")
        print("speakers: \(detail.speakers.map { $0.displayName ?? $0.label }.joined(separator: ", "))")
        print("")
        // The same projection MCP and the app use: assigned names, lexical rows only.
        print(TranscriptFormatter.format(segments: detail.segments, speakers: detail.speakers))
        if let summary = detail.summary,
           let version = detail.summaryVersion {
            print("\n— summary v\(version) (\(summary.language)) —\n")
            print(summary.markdown)
        }
        return CLIExitStatus.success
    }

    static func usageError() -> Int32 {
        CLIDiagnostics.usage(
            """
            Usage:
              portavoz-cli meetings list [--db <path>]
              portavoz-cli meetings show <meeting-uuid> [--db <path>]
              portavoz-cli meetings search <query> [--db <path>]
              portavoz-cli meetings refine <meeting-uuid> [--file <wav>] [--language es] [--vocab a,b,c]
                                           [--threshold t] [--db <path>] [--models-dir <dir>]
            """
        )
    }
}
