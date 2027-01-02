import ApplicationKit
import Foundation
import PortavozCore

/// `portavoz-cli ask "what did we agree about the budget?" [--db <path>] [--all-dates]`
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
        var dates = AskDateScope.automatic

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
                case "--all-dates":
                    dates = .allDates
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
            return CLIDiagnostics.usage(
                "Usage: portavoz-cli ask \"<pregunta>\" [--db <path>] [--limit n] [--all-dates]")
        }

        do {
            let application = try CLIComposition.open(
                dbPath: dbPath,
                platform: platform,
                readOnly: true)
            let result = try await application.ask.answer(
                question,
                source: .library,
                limit: limit,
                dates: dates,
                onEvidence: { _ in },
                onAnswer: { _ in })
            report(result)
            return CLIExitStatus.success
        } catch {
            return CLIDiagnostics.failure("error: \(error.localizedDescription)")
        }
    }

    private static func report(_ result: AskMeetingAnswer) {
        print(dateFilterLines(result), terminator: "")
        guard !result.citations.isEmpty else {
            print("No encuentro nada relacionado en tus reuniones.")
            return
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
    }

    /// Names the applied dates: this output has no chip to remove a misread range.
    static func dateFilterLines(_ answer: AskMeetingAnswer, calendar: Calendar = .current) -> String {
        guard let range = answer.dateRange else { return "" }
        let last = range.end.addingTimeInterval(-1)
        let dates = "Date filter: \(range.start.isoDay(in: calendar)) to \(last.isoDay(in: calendar))\n"
        return answer.showsOtherMoments
            ? dates + "No passage matched the question; these are other moments of those dates.\n"
            : dates
    }
}
