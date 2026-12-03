import ApplicationKit
import IntelligenceKit
import PortavozCore

/// Who waits on a naming read: a person (Suggest names, an open meeting) or
/// nobody (the pass after capture), which yields to a live capture.
enum SpeakerNamingWorkload: Sendable {
    case interactive
    case postCapture

    var priority: IntelligenceScheduler.Priority {
        self == .postCapture ? .background : .interactive
    }

    var workloadClass: ResourceWorkloadClass {
        self == .postCapture ? .postCapture : .userInitiated
    }

    /// The governor's admission for this class; post-capture work waits out a capture.
    func mayStart(_ kind: ResourceWorkloadKind, captureState: ResourceCaptureState) -> Bool {
        AppResourceGovernorMaintenanceGate.disposition(
            for: ResourceWorkloadDescriptor(workloadClass: workloadClass, kind: kind, operation: .execute),
            phase: .admission,
            captureState: captureState) == .proceed
    }

    /// True when a naming step that ran out of time was waiting on the
    /// governor, not on its own work. The calendar step is never held.
    func isDeferred(_ stage: AutomaticSpeakerNamingReport.Stage, captureState: ResourceCaptureState) -> Bool {
        switch stage {
        case .voice: !mayStart(.speakerDiarization, captureState: captureState)
        case .model: !mayStart(.languageInference, captureState: captureState)
        case .read, .calendar, .record: false
        }
    }
}

extension AppServices {
    /// Holds a naming step until the governor admits it; the pass's own time
    /// budget cancels the wait, so a long capture skips the step.
    func waitForSpeakerNamingAdmission(_ workload: SpeakerNamingWorkload, kind: ResourceWorkloadKind) async throws {
        // A person waiting keeps today's admission; only unattended work yields.
        guard workload == .postCapture else { return }
        while !workload.mayStart(kind, captureState: resourceCaptureState.current) {
            try await Task.sleep(for: .seconds(2))
        }
    }
}
