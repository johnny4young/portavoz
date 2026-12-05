import ApplicationKit
import Foundation
import PortavozCore

/// `portavoz-cli export --meeting <uuid> [--format md|pdf|srt|vtt] [--out <path>]
///                      [--correction-provenance] [--gist [--public]] [--db <path>]`
///
/// Markdown prints to stdout unless --out is given; every other format
/// requires --out.
/// --gist publishes OFF-device (explicit opt-in, D8) using the token from
/// the Keychain (`secrets set-github-token`) or PORTAVOZ_GITHUB_TOKEN.
enum ExportCommand {
    struct Options: Equatable {
        var meetingID: MeetingID
        var format: MeetingDocumentFormat
        var out: String?
        var gist = false
        var isPublic = false
        var includeCorrectionProvenance = false
        var dbPath: String?

        // CLI de desarrollo: el parser de flags es un switch inherentemente largo.
        // swiftlint:disable:next cyclomatic_complexity
        static func parse(_ arguments: [String]) throws(CLIUsageError) -> Options {
            var meetingRaw: String?
            var formatName: String?
            var out: String?
            var gist = false
            var isPublic = false
            var includeCorrectionProvenance = false
            var dbPath: String?

            var index = 0
            while index < arguments.count {
                switch arguments[index] {
                case "--meeting":
                    index += 1
                    if index < arguments.count { meetingRaw = arguments[index] }
                case "--format":
                    index += 1
                    if index < arguments.count { formatName = arguments[index] }
                case "--out":
                    index += 1
                    if index < arguments.count { out = arguments[index] }
                case "--gist":
                    gist = true
                case "--public":
                    isPublic = true
                case "--correction-provenance":
                    includeCorrectionProvenance = true
                case "--db":
                    index += 1
                    if index < arguments.count { dbPath = arguments[index] }
                default:
                    throw CLIUsageError("Unknown option: \(arguments[index])")
                }
                index += 1
            }

            guard let meetingRaw, let uuid = UUID(uuidString: meetingRaw) else {
                throw CLIUsageError(
                    "Usage: portavoz-cli export --meeting <uuid> "
                        + "[--format md|pdf|srt|vtt] [--out <path>] "
                        + "[--correction-provenance] [--gist [--public]]")
            }
            // A gist is always Markdown and never a local file; refusing the
            // combination beats publishing something the user did not ask for.
            if gist, let formatName, formatName != "md" {
                throw CLIUsageError("error: --gist publishes Markdown only; drop --format \(formatName)")
            }
            if gist, out != nil {
                throw CLIUsageError("error: --gist publishes online; it cannot be combined with --out")
            }
            if isPublic, !gist {
                throw CLIUsageError("error: --public only applies to --gist")
            }
            let name = formatName ?? "md"
            guard let format = MeetingDocumentFormat(fileExtension: name) else {
                throw CLIUsageError("error: unknown format \(name) (md|pdf|srt|vtt)")
            }
            return Options(
                meetingID: MeetingID(rawValue: uuid),
                format: format,
                out: out,
                gist: gist,
                isPublic: isPublic,
                includeCorrectionProvenance: includeCorrectionProvenance,
                dbPath: dbPath)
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
        let out = options.out
        let isPublic = options.isPublic
        let documentFormat = options.format

        do {
            let application = try CLIComposition.open(
                dbPath: options.dbPath,
                platform: platform)

            let workflow = application.exportMeetingDocument(
                publishGist: options.gist,
                isPublic: isPublic)
            let publishedVisibility = isPublic ? "PUBLIC" : "secret"
            let result = try await workflow.execute(.init(
                meetingID: options.meetingID,
                format: documentFormat,
                outputURL: out.map { URL(fileURLWithPath: $0) },
                options: MeetingDocumentOptions(
                    includeCorrectionProvenance: options.includeCorrectionProvenance)
            ) { progress in
                if case .publishing = progress {
                    print(
                        "⚠️ Publishing the transcript OUTSIDE the device as a "
                            + "\(publishedVisibility) gist…")
                }
            })
            switch result {
            case .markdown(let markdown):
                print(markdown)
            case .written(_, let bytes):
                if documentFormat == .pdf {
                    print("OK → \(out ?? "") (\(bytes / 1024) KB)")
                } else {
                    print("OK → \(out ?? "")")
                }
            case .published(let url):
                print(url.absoluteString)
            }
            return CLIExitStatus.success
        } catch {
            return CLIDiagnostics.failure("error: \(error.localizedDescription)")
        }
    }
}

/// `portavoz-cli secrets <set-github-token <token>|clear-github-token>`
enum SecretsCommand {
    static func run(
        _ arguments: [String],
        platform: CLIPlatformDependencies
    ) async -> Int32 {
        switch arguments.first {
        case "set-github-token":
            guard arguments.count > 1 else {
                return CLIDiagnostics.usage("Usage: portavoz-cli secrets set-github-token <token>")
            }
            do {
                try await platform.secrets.set(arguments[1], for: .gitHubToken)
                print("Token guardado en el Keychain (solo este dispositivo).")
                return CLIExitStatus.success
            } catch {
                return CLIDiagnostics.failure("error: \(error.localizedDescription)")
            }
        case "clear-github-token":
            do {
                try await platform.secrets.delete(.gitHubToken)
                print("Token eliminado del Keychain.")
                return CLIExitStatus.success
            } catch {
                return CLIDiagnostics.failure("error: \(error.localizedDescription)")
            }
        case "set-linear-token":
            guard arguments.count > 1 else {
                return CLIDiagnostics.usage("Usage: portavoz-cli secrets set-linear-token <token>")
            }
            do {
                try await platform.secrets.set(arguments[1], for: .linearToken)
                print("Token de Linear guardado en el Keychain (solo este dispositivo).")
                return CLIExitStatus.success
            } catch {
                return CLIDiagnostics.failure("error: \(error.localizedDescription)")
            }
        case "clear-linear-token":
            do {
                try await platform.secrets.delete(.linearToken)
                print("Token de Linear eliminado del Keychain.")
                return CLIExitStatus.success
            } catch {
                return CLIDiagnostics.failure("error: \(error.localizedDescription)")
            }
        default:
            return CLIDiagnostics.usage(
                "Usage: portavoz-cli secrets "
                    + "<set-github-token|clear-github-token|set-linear-token|clear-linear-token> [token]")
        }
    }
}
