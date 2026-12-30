import ApplicationKit
import Foundation

/// Presentation-side localization for ApplicationKit use-case errors. The
/// application layer stays presentation-independent: its `errorDescription`
/// strings are English developer text shared with the English-only CLI, so
/// the app maps the cases its surfaces can receive to catalog strings here
/// and falls back to `localizedDescription` for everything unmapped.
enum UseCaseErrorMessages {
    static func describe(_ error: any Error) -> String {
        (error as? MergeMeetingsError).map(describeMergeError)
            ?? audioCompressionMessage(error)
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

    private static func describeMergeError(_ error: MergeMeetingsError) -> String {
        if let refusal = describeMergeRefusal(error) { return refusal }
        return switch error {
        case .identicalMeetings:
            L10n.text("Choose a different meeting to merge.")
        case .overlappingMeetings:
            L10n.text("Meetings that overlap in time cannot be merged.")
        case .audioInUse:
            L10n.text("Audio is currently in use. Stop playback or export and try again.")
        case .audioUnavailable:
            L10n.text(
                "The audio of one of these meetings cannot be found. Reconnect the recordings folder and try again.")
        case .notEnoughSpace:
            L10n.text("There is not enough free space to write the merged audio.")
        case .audioNotCombined:
            L10n.text("The audio could not be combined. Both meetings are unchanged.")
        case .sharedAudioDirectory:
            L10n.text("These meetings share the same audio folder and cannot be merged.")
        case .meetingNotFound:
            L10n.text("One of the selected meetings no longer exists.")
        default:
            L10n.text("Finish recording, recovery, and background processing before merging.")
        }
    }

    private static func describeMergeRefusal(_ error: MergeMeetingsError) -> String? {
        switch error {
        case .mayBeSynced:
            L10n.text(
                "Meetings that sync or have synced with iCloud cannot be merged: changes on another Mac could be lost.")
        case .audioMayBeElsewhere:
            L10n.text("The audio of one of these meetings may be on another Mac. Merge them there.")
        case .captureUnfinished:
            L10n.text("One of these recordings is not fully saved yet. Recover it before merging.")
        case .transcriptUnfinished:
            L10n.text(
                "One of these meetings still lacks its transcript or voices. Let it finish or retry it before merging.")
        case .transcriptWithoutAudio:
            L10n.text(
                "The audio of one of these meetings was removed. Improving the merged meeting would erase that text.")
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
