import ApplicationKit
import Foundation
import PortavozCore

/// `portavoz-cli meetings <list|show <id>|search <query>> [--db <path>]`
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

        var positional: [String] = []
        var dbPath: String?
        var index = 0
        while index < arguments.count {
            if arguments[index] == "--db", index + 1 < arguments.count {
                dbPath = arguments[index + 1]
                index += 1
            } else {
                positional.append(arguments[index])
            }
            index += 1
        }

        if action == "refine" {
            guard let raw = positional.first else {
                return CLIDiagnostics.usage(
                    "Usage: portavoz-cli meetings refine <meeting-uuid> [--file <wav>] [--threshold 0.45]")
            }
            return await RefineCommand.run(
                meetingRaw: raw,
                Array(arguments.dropFirst()),
                platform: platform)
        }

        // Usage errors are settled before the library is opened.
        var showID: MeetingID?
        switch action {
        case "list":
            break
        case "show":
            guard let raw = positional.first, let uuid = UUID(uuidString: raw) else {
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
                platform: platform)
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
            let formatter = DateFormatter()
            formatter.dateFormat = "yyyy-MM-dd HH:mm"
            for meeting in meetings {
                let language = meeting.language.map { " · \($0)" } ?? ""
                print("\(meeting.id.rawValue.uuidString)  \(formatter.string(from: meeting.startedAt))\(language)  \(meeting.title)")
            }
            return CLIExitStatus.success
        } catch {
            return CLIDiagnostics.failure("error: \(error.localizedDescription)")
        }
    }

    private static func show(_ id: MeetingID, library: QueryMeetingLibrary) async throws -> Int32 {
        guard let detail = try await library.detail(id) else {
            return CLIDiagnostics.failure("No such meeting.")
        }
        print("\(detail.meeting.title)")
        print("speakers: \(detail.speakers.map(\.label).joined(separator: ", "))")
        let labelsByID = Dictionary(
            uniqueKeysWithValues: detail.speakers.map { ($0.id, $0.label) })
        print("")
        for segment in detail.segments {
            let label = segment.speakerID.flatMap { labelsByID[$0] } ?? "?"
            print("[\(CLISupport.timestamp(segment.startTime))] \(label): \(segment.text)")
        }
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
            """
        )
    }
}
