import ApplicationKit
import Foundation
import IntelligenceKit
import PortavozCore

/// `portavoz-cli ask "what did we agree about the budget?" [--db <path>]`
///
/// Local RAG (M8): the same AskMeetings workflow used by the macOS surfaces
/// retrieves hybrid evidence and optionally answers on device.
enum AskCommand {
    private struct ParsedArgs {
        let question: String
        let dbPath: String?
        let limit: Int
    }

    private static func parseArguments(_ arguments: [String]) throws -> ParsedArgs {
        var positional: [String] = []
        var dbPath: String?
        var limit = 6
        var index = 0
        while index < arguments.count {
            switch arguments[index] {
            case "--db":
                dbPath = try CLIOptionValue.string(arguments, index: &index, option: "--db")
            case "--limit":
                limit = try CLIOptionValue.integer(
                    arguments,
                    index: &index,
                    option: "--limit",
                    range: CLIOptionBounds.askLimit)
            default:
                guard !arguments[index].hasPrefix("--") else {
                    throw NSError(
                        domain: "CLIAsk",
                        code: 1,
                        userInfo: [NSLocalizedDescriptionKey: "Unknown option: \(arguments[index])"])
                }
                positional.append(arguments[index])
            }
            index += 1
        }
        return ParsedArgs(question: positional.joined(separator: " "), dbPath: dbPath, limit: limit)
    }

    static func run(
        _ arguments: [String],
        platform: CLIPlatformDependencies
    ) async -> Int32 {
        let parsed: ParsedArgs
        do {
            parsed = try parseArguments(arguments)
        } catch {
            return CLIDiagnostics.usage("error: \(error.localizedDescription)")
        }

        guard !parsed.question.isEmpty else {
            return CLIDiagnostics.usage("Usage: portavoz-cli ask \"<pregunta>\" [--db <path>] [--limit n]")
        }

        do {
            let application = try CLIComposition.open(
                dbPath: parsed.dbPath,
                platform: platform,
                readOnly: true)
            let result = try await application.ask.answer(
                parsed.question,
                source: .library,
                limit: parsed.limit)
            let dateLine = result.appliedDateRange.map { Self.dateRangeLine($0) }
            guard !result.citations.isEmpty else {
                if let dateLine { print(dateLine) }
                print("No encuentro nada relacionado en tus reuniones.")
                return CLIExitStatus.success
            }

            if let dateLine { print(dateLine) }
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

    static func dateRangeLine(_ range: AskDateRange, calendar: Calendar = .current) -> String {
        let start = RAGAnswerPrompt.dayString(range.startInclusive, calendar: calendar)
        let end = RAGAnswerPrompt.dayString(range.endExclusive.addingTimeInterval(-1), calendar: calendar)
        return start == end
            ? "Date filter: \(start)"
            : "Date filter: \(start) to \(end)"
    }
}
