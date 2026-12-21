import ApplicationKit
import IntegrationsKit
import PortavozCore
import PortavozDesignKit

// Each domain state names its PVStatus once, so it looks the same on every
// screen that shows it.

extension SkillExecutionState {
    var status: PVStatus {
        switch self {
        case .succeeded: .success
        case .failed: .error
        // A durable receipt still executing was interrupted and needs review.
        case .executing: .attention("hourglass")
        case .dismissed: .quiet("xmark.circle")
        case .confirmed, .proposed, .previewed: .quiet("clock")
        }
    }
}

extension SkillControlCenterReceiptEventKind {
    var status: PVStatus {
        switch self {
        case .confirmed: .quiet("person.crop.circle.badge.checkmark")
        case .started: .quiet("play.circle.fill")
        case .succeeded: .success
        case .failed: .error
        case .cancelled: .quiet("xmark.circle")
        }
    }
}

extension PrivacyReceiptStatus {
    var status: PVStatus {
        switch self {
        case .allContentStayedOnDevice: .done(PVSymbol.privacy)
        case .noRemoteTransferRecorded: .attention("clock.badge.questionmark")
        case .remoteTransferAttempted: .attention("arrow.up.right.square.fill")
        }
    }
}

extension SemanticSearchPreparationModel.Phase {
    var status: PVStatus {
        switch self {
        case .checking, .preparing: .working
        case .needsPreparation: .quiet(PVSymbol.generate)
        case .ready: .success
        case .unsupported: .quiet("minus.circle")
        case .blockedByCapture: .attention("waveform.circle")
        case .failed: .error
        }
    }
}

extension CloudMeetingSyncPhase {
    var status: PVStatus {
        switch self {
        case .localOnly: .active("externaldrive")
        case .pending: .active("icloud.and.arrow.up")
        case .synchronized: .done("checkmark.icloud")
        case .paused: .active("pause.circle")
        case .retrying: .active(PVSymbol.history)
        case .failed: .attention("exclamationmark.icloud")
        }
    }
}

extension BackgroundWorkSnapshot {
    var status: PVStatus {
        switch phase {
        case .failed: .error
        case .retryScheduled: .attention(PVSymbol.history)
        case .waitingForRecording: .quiet("mic.fill")
        case .running: .working
        case .idle: .quiet(lastOutcome == nil ? "circle" : PVSymbol.success)
        }
    }
}

extension RecordingSystemCaptureHealth {
    var status: PVStatus {
        switch self {
        case .recovered: .success
        case .failed, .diskFull: .error
        case .healthy, .stalled, .recovering: .warning
        }
    }
}

extension RecordingNotice.Severity {
    var status: PVStatus {
        switch self {
        case .info: .quiet("info.circle")
        case .success: .success
        case .warning: .warning
        case .error: .error
        }
    }
}

extension CommitmentRadarActivity {
    var tone: PVStatus.Tone {
        switch self {
        case .new: .active
        case .unchanged: .quiet
        case .completed: .done
        case .reopened: .attention
        }
    }
}
