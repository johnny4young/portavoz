import Foundation
import PortavozCore

struct RefinedTranscriptGenerationAttempt: Sendable {
    let id: GenerationRunID
    let meetingID: MeetingID
    let provider: RefineMeetingTranscriptionProvider
    let inputFingerprint: String
    let sourceTranscriptRevision: Int
    let channels: [AudioChannel]
    let languageHint: String?
    let vocabularyCount: Int
    let startedAt: Date

    func finish(
        outcome: GenerationRunOutcome,
        outputLanguage: String?,
        segments: [TranscriptSegment]?,
        discontinuityMetrics: DiscontinuitySplitMetrics = DiscontinuitySplitMetrics(),
        at finishedAt: Date
    ) -> GenerationRun {
        GenerationRun(
            id: id,
            meetingID: meetingID,
            kind: .transcript,
            providerID: provider.providerID,
            modelID: provider.modelID,
            modelRevision: provider.modelRevision,
            inputFingerprint: inputFingerprint,
            configJSON: Self.json(Configuration(
                channels: channels.map(\.rawValue),
                languageMode: languageHint == nil ? "automatic" : "fixed",
                operation: "transcribe",
                sourceTranscriptRevision: sourceTranscriptRevision,
                vocabularyCount: vocabularyCount,
                workflow: "meeting-refine")),
            outputLanguage: outputLanguage,
            startedAt: startedAt,
            finishedAt: finishedAt,
            outcome: outcome,
            metricsJSON: segments.map {
                Self.json(Metrics(
                    droppedGapSegments: discontinuityMetrics.hadDiscontinuities
                        ? discontinuityMetrics.droppedSegmentCount
                        : nil,
                    droppedGapWords: discontinuityMetrics.hadDiscontinuities
                        ? discontinuityMetrics.droppedWordCount
                        : nil,
                    outputUTF8Bytes: $0.reduce(0) { $0 + $1.text.utf8.count },
                    segmentCount: $0.count,
                    speechMilliseconds: Int(($0.reduce(0.0) {
                        $0 + max(0, $1.endTime - $1.startTime)
                    } * 1_000).rounded())))
            })
    }

    private static func json<Value: Encodable>(_ value: Value) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(value),
              let json = String(data: data, encoding: .utf8)
        else { return "{}" }
        return json
    }

    private struct Configuration: Encodable {
        let channels: [String]
        let languageMode: String
        let operation: String
        let sourceTranscriptRevision: Int
        let vocabularyCount: Int
        let workflow: String
    }

    private struct Metrics: Encodable {
        let droppedGapSegments: Int?
        let droppedGapWords: Int?
        let outputUTF8Bytes: Int
        let segmentCount: Int
        let speechMilliseconds: Int
    }
}

struct DiscontinuitySplitMetrics: Sendable {
    var hadDiscontinuities = false
    var droppedWordCount = 0
    var droppedSegmentCount = 0

    mutating func accumulate(_ result: TranscriptDiscontinuitySplitter.SplitResult) {
        hadDiscontinuities = hadDiscontinuities || result.hadDiscontinuities
        droppedWordCount += result.droppedWordCount
        droppedSegmentCount += result.droppedSegmentCount
    }
}
