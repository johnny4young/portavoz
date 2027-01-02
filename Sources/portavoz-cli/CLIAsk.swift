import ApplicationKit
import Foundation
import PortavozCore

/// `portavoz-cli ask "what did we agree about the budget?" [--db <path>]`
///
/// Local RAG (M8): the same AskMeetings workflow used by the macOS surfaces
/// retrieves hybrid evidence and optionally answers on device.
enum AskCommand {
    static func run(
        _ arguments: [String],
        platform: CLIPlatformDependencies
    ) async -> Int32 {
        var positional: [String] = []
        var dbPath: String?
        var limit = 6

        do {
            var index = 0
            while index < arguments.count {
                switch arguments[index] {
                case "--db":
                    dbPath = try CLIOptionValue.string(
                        arguments,
                        index: &index,
                        option: "--db")
                case "--limit":
                    limit = try CLIOptionValue.integer(
                        arguments,
                        index: &index,
                        option: "--limit",
                        range: CLIOptionBounds.askLimit)
                default:
                    guard !arguments[index].hasPrefix("--") else {
                        return CLIDiagnostics.usage("Unknown option: \(arguments[index])")
                    }
                    positional.append(arguments[index])
                }
                index += 1
            }
        } catch {
            return CLIDiagnostics.usage("error: \(error.localizedDescription)")
        }

        let question = positional.joined(separator: " ")
        guard !question.isEmpty else {
            return CLIDiagnostics.usage("Usage: portavoz-cli ask \"<pregunta>\" [--db <path>] [--limit n]")
        }

        do {
            let application = try CLIComposition.open(
                dbPath: dbPath,
                platform: platform,
                readOnly: true)
            let result = try await application.ask.answer(
                question,
                source: .library,
                limit: limit)
            if let range = result.dateRange { print(dateFilterLine(range)) }
            guard !result.citations.isEmpty else {
                print("No encuentro nada relacionado en tus reuniones.")
                return CLIExitStatus.success
            }

            if let answer = result.generatedText {
                print(answer)
            } else {
                print("(Apple Intelligence unavailable — this is the most relevant context I found:)")
            }
            print("\nfuentes:")
            for (index, citation) in result.citations.enumerated() {
                print("  [\(index + 1)] \(citation.meetingTitle) · \(CLISupport.timestamp(citation.timestamp)) · \(citation.text.prefix(90))")
            }
            return CLIExitStatus.success
        } catch {
            return CLIDiagnostics.failure("error: \(error.localizedDescription)")
        }
    }

    /// Names the applied dates: this output has no chip to remove a misread range.
    static func dateFilterLine(_ range: AskDateRange, calendar: Calendar = .current) -> String {
        let last = range.end.addingTimeInterval(-1)
        return "Date filter: \(range.start.isoDay(in: calendar)) to \(last.isoDay(in: calendar))"
    }
}
