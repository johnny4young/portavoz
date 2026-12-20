import ApplicationKit
import DiarizationKit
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

    func recordSpeakerAttribution(
        workflow: TranscriptProcessingWorkflow,
        metrics: SpeakerAttributor.AttributionMetrics
    ) {
        guard metrics.multiTurnSegmentCount > 0 else { return }
        let workflowName = workflow.rawValue
        Self.logger.info(
            """
            speaker attribution workflow=\(workflowName, privacy: .public) \
            multiTurn=\(metrics.multiTurnSegmentCount, privacy: .public) \
            wordTimed=\(metrics.wordTimedCount, privacy: .public) \
            fallbackNoWords=\(metrics.fallbackNoWordsCount, privacy: .public) \
            fallbackInterpolated=\(metrics.fallbackInterpolatedCount, privacy: .public) \
            fallbackRewritten=\(metrics.fallbackRewrittenCount, privacy: .public) \
            fallbackTextMismatch=\(metrics.fallbackTextMismatchCount, privacy: .public) \
            fallbackNonFinite=\(metrics.fallbackNonFiniteCount, privacy: .public)
            """
        )
    }
}
