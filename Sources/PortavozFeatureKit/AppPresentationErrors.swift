import Foundation

public enum AppMeetingDocumentError: Error, LocalizedError, Equatable, Sendable {
    case missingGitHubToken
    case missingLinearToken
    case unexpectedResult

    public var errorDescription: String? {
        switch self {
        case .missingGitHubToken:
            "Configure your GitHub token in Settings (⌘,) first."
        case .missingLinearToken:
            "Configure your Linear API key first."
        case .unexpectedResult:
            "The meeting document could not be prepared."
        }
    }
}

public enum LocalVoiceCaptureError: Error, Equatable, Sendable {
    case microphonePermissionDenied
}
