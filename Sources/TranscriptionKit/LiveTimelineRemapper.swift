import Foundation
import PortavozCore

/// Maps cumulative fed-audio timestamps emitted by streaming speech engines
/// back into exact CAF file time across late engine attachment or bounded-feed
/// evictions. Sub-sample continuity tolerance (`0.5 / sampleRate`) ensures even
/// a single evicted 512-frame (~10.7 ms) system callback creates a fresh anchor.
public struct LiveTimelineRemapper: Sendable {
    private struct Anchor: Sendable {
        let fed: TimeInterval
        let file: TimeInterval
    }

    private var anchors: [Anchor] = []
    private var fedSeconds: TimeInterval = 0
    private var expectedNextFileTime: TimeInterval?

    public init() {}

    public mutating func observe(_ chunk: AudioChunk) {
        guard !chunk.samples.isEmpty,
              chunk.sampleRate.isFinite, chunk.sampleRate > 0,
              chunk.timestamp.isFinite, chunk.timestamp >= 0
        else { return }
        let duration = chunk.duration
        guard duration.isFinite, duration > 0 else { return }
        let tolerance = 0.5 / chunk.sampleRate
        if let expected = expectedNextFileTime {
            if abs(chunk.timestamp - expected) > tolerance {
                anchors.append(Anchor(fed: fedSeconds, file: chunk.timestamp))
            }
        } else {
            anchors.append(Anchor(fed: fedSeconds, file: chunk.timestamp))
        }
        fedSeconds += duration
        expectedNextFileTime = chunk.timestamp + duration
    }

    public func fileTime(forFedTime fedTime: TimeInterval) -> TimeInterval {
        fileTime(forFedTime: fedTime, inclusiveOfAnchorStart: true)
    }

    private func fileTime(
        forFedTime fedTime: TimeInterval,
        inclusiveOfAnchorStart: Bool
    ) -> TimeInterval {
        guard !anchors.isEmpty, fedTime.isFinite else { return fedTime }
        var low = 0
        var high = anchors.count - 1
        var matched = 0
        while low <= high {
            let mid = (low + high) / 2
            let precedes = inclusiveOfAnchorStart
                ? anchors[mid].fed <= fedTime
                : anchors[mid].fed < fedTime
            if precedes {
                matched = mid
                low = mid + 1
            } else {
                high = mid - 1
            }
        }
        let anchor = anchors[matched]
        return max(0, anchor.file + (fedTime - anchor.fed))
    }

    public func remap(_ segment: TranscriptSegment) -> TranscriptSegment {
        guard !anchors.isEmpty else { return segment }
        if segment.text.isEmpty && !segment.isFinal && segment.liveUpdateMode == .tokenPreview {
            return segment
        }
        let start = fileTime(forFedTime: segment.startTime, inclusiveOfAnchorStart: true)
        // End timestamps landing on an eviction boundary belong to the span
        // before the gap, never across it.
        let end = segment.endTime > segment.startTime
            ? max(start, fileTime(forFedTime: segment.endTime, inclusiveOfAnchorStart: false))
            : start
        return TranscriptSegment(
            id: segment.id,
            meetingID: segment.meetingID,
            speakerID: segment.speakerID,
            channel: segment.channel,
            text: segment.text,
            rawText: segment.rawText,
            language: segment.language,
            startTime: start,
            endTime: end,
            confidence: segment.confidence,
            isFinal: segment.isFinal,
            liveUpdateMode: segment.liveUpdateMode)
    }
}
