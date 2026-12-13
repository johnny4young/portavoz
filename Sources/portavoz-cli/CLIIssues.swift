import ApplicationKit
import Foundation
import PortavozCore

/// `portavoz-cli issues --meeting <uuid> (--github <owner/repo> | --linear-team <id>)
///                      [--db <path>]`
///
/// Publishes the PENDING action items of the meeting's latest summary as
/// tracker issues. Explicit off-device action (D8). Tokens come from the
/// Keychain (`secrets set-github-token` / `set-linear-token`) or the
/// PORTAVOZ_GITHUB_TOKEN / PORTAVOZ_LINEAR_TOKEN environment variables.
enum IssuesCommand {
    private struct Options {
        var meetingRaw: String?
        var githubRepo: String?
        var linearTeam: String?
        var dbPath: String?

        static func parse(_ arguments: [String]) throws(CLIUsageError) -> Self {
            var options = Self()
            var index = 0
            while index < arguments.count {
                let option = arguments[index]
                switch option {
                case "--meeting":
                    options.meetingRaw = try CLIOptionValue.required(arguments, index: &index, option: option)
                case "--github":
                    options.githubRepo = try CLIOptionValue.required(arguments, index: &index, option: option)
                case "--linear-team":
                    options.linearTeam = try CLIOptionValue.required(arguments, index: &index, option: option)
                case "--db":
                    options.dbPath = try CLIOptionValue.required(arguments, index: &index, option: option)
                default:
                    throw CLIUsageError("Unknown option: \(option)")
                }
                index += 1
            }
            if options.githubRepo != nil, options.linearTeam != nil {
                throw CLIUsageError("error: choose either --github or --linear-team, not both")
            }
            return options
        }

        var meetingID: MeetingID? {
            meetingRaw
                .flatMap(UUID.init(uuidString:))
                .map(MeetingID.init(rawValue:))
        }

        var destination: CLIIssueDestination? {
            if let githubRepo {
                return .github(repository: githubRepo)
            }
            if let linearTeam {
                return .linear(teamID: linearTeam)
            }
            return nil
        }
    }

    static func run(
        _ arguments: [String],
        platform: CLIPlatformDependencies
    ) async -> Int32 {
        let options: Options
        do {
            options = try Options.parse(arguments)
        } catch {
            return CLIDiagnostics.usage(error.message)
        }
        guard let meetingID = options.meetingID,
              let destination = options.destination
        else {
            return CLIDiagnostics.usage(
                "Usage: portavoz-cli issues --meeting <uuid> (--github <owner/repo> | --linear-team <id>)")
        }

        do {
            let application = try CLIComposition.open(
                dbPath: options.dbPath,
                platform: platform)
            let workflow = application.publishMeetingActionItems(
                destination: destination)
            let result = try await workflow.execute(.init(meetingID: meetingID) { progress in
                if case .publishing(let count) = progress {
                    print("⚠️ Publishing \(count) action item(s) OUTSIDE the device.")
                }
            })
            present(result)
            return CLIExitStatus.success
        } catch {
            return CLIDiagnostics.failure("error: \(error.localizedDescription)")
        }
    }

    private static func present(_ result: PublishMeetingActionItemsResult) {
        switch result {
        case .noPendingItems:
            print("There are no pending action items in the latest summary.")
        case .published(let items):
            for item in items {
                print("  ✓ \(item.text) → \(item.url.absoluteString)")
            }
        }
    }
}
