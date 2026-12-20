import ApplicationKit
import Foundation
import PortavozCore
import os

/// App-layer `os.Logger` adapter for content-free transcript processing metrics.
struct AppTranscriptProcessingDiagnostics: TranscriptProcessingDiagnostics {
    private static let logger = Logger(
        subsystem: "app.portavoz.mac",
        category: "transcript-processing")

    func recordDiscontinuitySplit(
        workflow: TranscriptProcessingWorkflow,
        channel: AudioChannel?,
        hadDiscontinuities: Bool,
        droppedWordCount: Int,
        droppedSegmentCount: Int
    ) {
        guard hadDiscontinuities || droppedWordCount > 0 || droppedSegmentCount > 0 else { return }
        let workflowName = workflow.rawValue
        let channelName = channel?.rawValue ?? "all"
        Self.logger.info(
            """
            discontinuity split workflow=\(workflowName, privacy: .public) \
            channel=\(channelName, privacy: .public) \
            hadDiscontinuities=\(hadDiscontinuities, privacy: .public) \
            droppedWords=\(droppedWordCount, privacy: .public) \
            droppedSegments=\(droppedSegmentCount, privacy: .public)
            """
        )
    }
}
