import Foundation
import PortavozCore

/// Closed workflow vocabulary for content-free transcript processing diagnostics.
public enum TranscriptProcessingWorkflow: String, Sendable {
    case stopRecording
    case postCapture
    case refine
}

/// Narrow, content-free diagnostics port owned by ApplicationKit. Only closed
/// enums and numeric counts cross this boundary — never transcript text or IDs.
public protocol TranscriptProcessingDiagnostics: Sendable {
    func recordDiscontinuitySplit(
        workflow: TranscriptProcessingWorkflow,
        channel: AudioChannel?,
        hadDiscontinuities: Bool,
        droppedWordCount: Int,
        droppedSegmentCount: Int
    )
}

/// Default inert recorder so tests, CLI, and non-app consumers emit no implicit logging.
public struct InertTranscriptProcessingDiagnostics: TranscriptProcessingDiagnostics {
    public init() {}

    public func recordDiscontinuitySplit(
        workflow: TranscriptProcessingWorkflow,
        channel: AudioChannel?,
        hadDiscontinuities: Bool,
        droppedWordCount: Int,
        droppedSegmentCount: Int
    ) {}
}
