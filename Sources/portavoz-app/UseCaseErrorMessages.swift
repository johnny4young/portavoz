import ApplicationKit
import Foundation

/// Presentation-side localization for ApplicationKit use-case errors. The
/// application layer stays presentation-independent: its `errorDescription`
/// strings are English developer text shared with the English-only CLI, so
/// the app maps the cases its surfaces can receive to catalog strings here
/// and falls back to `localizedDescription` for everything unmapped.
enum UseCaseErrorMessages {
    static func describe(_ error: any Error) -> String {
        audioCompressionMessage(error)
            ?? documentAndPublishingMessage(error)
            ?? describeOtherUseCase(error)
    }

    private static func documentAndPublishingMessage(_ error: any Error) -> String? {
        switch error {
        case PublishMeetingActionItemsError.meetingOrSummaryNotFound:
            L10n.text("The meeting does not exist or has no summary.")
        case ExportMeetingDocumentError.meetingNotFound:
            L10n.text("The meeting could not be found.")
        case AppMeetingDocumentError.missingGitHubToken:
            L10n.text("Configure your GitHub token in Settings (⌘,) first.")
        case AppMeetingDocumentError.missingLinearToken:
            L10n.text("Configure your Linear API key first.")
        case SecretGistPublishError.invalidDraft,
             SecretGistPublishError.missingMeeting:
            L10n.text(
                "The Gist preview could not be verified. Review a fresh proposal.")
        default: nil
        }
    }

    private static func audioCompressionMessage(_ error: any Error) -> String? {
        switch error {
        case MeetingAudioCompressionError.unavailable:
            L10n.text("Complete the audio import before compressing it.")
        case MeetingAudioCompressionError.inUse:
            L10n.text("This meeting's audio is currently open in another player.")
        case CompressMeetingLibraryBatchError.customRootUnavailable(let path):
            L10n.format(
                "Reconnect your custom recordings folder (%@) before compressing recordings.",
                path)
        case CompressMeetingLibraryBatchError.recordingInProgress:
            L10n.text("Finish the current recording before compressing recordings.")
        case CleanOrphanAudioError.customRootUnavailable(let path):
            L10n.format(
                "Reconnect your custom recordings folder (%@) before cleaning up leftover audio folders.",
                path)
        case CleanOrphanAudioError.recordingInProgress:
            L10n.text("Finish the current recording before cleaning up leftover audio folders.")
        case RecordingStorageOperationError.busy:
            L10n.text("Another recording storage operation is already running.")
        case TrimMeetingAudioTailError.nothingToTrim:
            L10n.text("There is no long silence at the end to remove.")
        case TrimMeetingAudioTailError.unavailable:
            L10n.text("Wait for processing to finish before removing silence.")
        default:
            storageMigrationMessage(error)
        }
    }

    private static func storageMigrationMessage(_ error: any Error) -> String? {
        switch error {
        case ManageRecordingStorageError.storageBusy:
            L10n.text(
                "Wait for the current recording storage operation to finish before moving the recordings folder.")
        case ManageRecordingStorageError.recordingInProgress:
            L10n.text("Finish the current recording before moving the recordings folder.")
        case ManageRecordingStorageError.customRootUnavailable(let path):
            L10n.format(
                "Reconnect your custom recordings folder (%@) before moving recordings to a new folder.",
                path)
        default: nil
        }
    }

    private static func describeOtherUseCase(_ error: any Error) -> String {
        switch error {
        case LocalVoiceCaptureError.microphonePermissionDenied:
            L10n.text(
                // swiftlint:disable:next line_length
                "Microphone access is off. Allow Portavoz in System Settings › Privacy & Security › Microphone, then try again.")
        case ManageLocalVoiceIdentityError.unsupportedEnrollmentSource:
            L10n.text("This voice enrollment source is unavailable.")
        case ManageLocalVoiceIdentityError.invalidCaptureDuration:
            L10n.text("Voice enrollment duration must be between 1 and 60 seconds.")
        case ManageLocalVoiceIdentityError.invalidSample:
            L10n.text("The voice sample is too short or invalid.")
        case ManageMeetingVoiceMemoryError.meetingNotFound:
            L10n.text("The meeting no longer exists.")
        case ManageMeetingVoiceMemoryError.namedSpeakerNotFound:
            L10n.text("Choose a named participant before remembering their voice.")
        case PostCaptureProcessingCapabilityError.audioUnavailable:
            L10n.text("The finalized capture audio is no longer available.")
        case RefineMeetingError.audioNotRetained, RefineMeetingError.audioUnavailable:
            L10n.text("This meeting has no stored audio.")
        default:
            error.localizedDescription
        }
    }
}
