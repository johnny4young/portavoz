import Foundation
import PortavozCore

enum PostCaptureProcessingError: LocalizedError {
    case emptyTranscript
    case inputNotReady
    /// An attempt whose durable input no longer matches the fingerprint it was
    /// fenced against, carrying the request that does match it. The stale
    /// attempt is cancelled and this replacement is admitted in the same
    /// transaction, so a drifted prediction costs a retry instead of the
    /// meeting's transcript, diarization, or only automatic summary.
    ///
    /// Every lane states its replacement. A `nil` is a deliberate claim that no
    /// request can be built from durable rows — cancelling without one lets
    /// StorageKit see a job list with no failure and flip the meeting to
    /// `ready` while the work it owed was never done.
    case inputSuperseded(replacement: ProcessingJobRequest?)
    /// Post-capture naming settled names on the cast before the first summary ran.
    case initialSpeakersNamed(replacement: ProcessingJobRequest)
    /// Speakers were renamed while the summary ran; the current cast's summary
    /// replaces it even if an earlier job already saw that cast.
    case speakerNamesChanged(replacement: ProcessingJobRequest)
    /// Post-capture naming yielded to an active capture; the summary waits too.
    case speakerNamingDeferred
    case meetingUnavailable
    case summaryProviderUnavailable
    /// A row could not be translated in time; the job retries once.
    case translationInterrupted
    case unsupportedKind(String)

    var errorDescription: String? {
        switch self {
        case .emptyTranscript:
            "The captured meeting has no transcript to process."
        case .inputNotReady:
            "The processing input does not have final durable evidence."
        case .inputSuperseded:
            "The processing input changed before execution."
        case .initialSpeakersNamed:
            "Speakers were named before the summary ran."
        case .speakerNamesChanged:
            "Speakers were renamed while the summary was being written."
        case .speakerNamingDeferred:
            "Speaker naming yielded to an active capture."
        case .meetingUnavailable:
            "The meeting is no longer available."
        case .summaryProviderUnavailable:
            "No configured local summary provider is currently available."
        case .translationInterrupted:
            "The translator could not finish a line."
        case .unsupportedKind(let kind):
            "The process worker does not support \(kind)."
        }
    }
}
