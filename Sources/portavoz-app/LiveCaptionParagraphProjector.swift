import ApplicationKit
import Foundation
import PortavozCore

/// Builds readable live paragraphs without changing captured evidence.
///
/// The coalescer and diarizer own raw caption identity because translation,
/// Companion, and the rolling summary consume those rows. This projector is
/// presentation-only: it groups consecutive rows only when Portavoz knows
/// they belong to the same voice, then keeps the first source id stable for
/// SwiftUI diffing. Generic `Them` rows are never grouped because two
/// back-to-back people may still be waiting for a live diarization label.
enum LiveCaptionParagraphProjector {
    /// Presentation stays bounded independently of the authoritative caption
    /// history retained by RecordingController for Stop and recovery.
    static let maximumSourceRows = 150

    static let maxBackchannelWords = 2

    struct Projection {
        let segments: [TranscriptSegment]
        let translations: [UUID: String]
        /// The row the latest caption grew; not always the last row once a
        /// remote sentence bridges a backchannel.
        let activeID: UUID?

        var activeEndTime: TimeInterval {
            segments.last { $0.id == activeID }?.endTime ?? 0
        }
    }

    private struct ProjectedRow {
        var segment: TranscriptSegment
        var sourceIDs: [UUID]
        let voiceKey: String?
        var isBridgedBackchannel = false
    }

    static func project(
        captions: [TranscriptSegment],
        liveSpeakerLabels: [UUID: String],
        translations: [UUID: String],
        volatilePreviews: [TranscriptSegment] = [],
        maxGapSeconds: TimeInterval = 4,
        maxCharacters: Int = 420
    ) -> Projection {
        var rows: [ProjectedRow] = []
        var activeIndex: Int?

        let visibleRows = Array(captions.suffix(Self.maximumSourceRows))
            + volatilePreviews.sorted { $0.channel.rawValue < $1.channel.rawValue }
        for caption in visibleRows {
            let voiceKey = voiceKey(for: caption, labels: liveSpeakerLabels)
            if let index = mergeTargetIndex(
                for: caption,
                voiceKey: voiceKey,
                rows: rows,
                maxGapSeconds: maxGapSeconds,
                maxCharacters: maxCharacters) {
                let previous = rows[index].segment
                rows[index].segment = TranscriptSegment(
                    id: previous.id,
                    meetingID: previous.meetingID,
                    speakerID: previous.speakerID ?? caption.speakerID,
                    channel: previous.channel,
                    text: join(previous.text, caption.text, mode: caption.liveUpdateMode),
                    language: previous.language == caption.language
                        ? previous.language : nil,
                    startTime: previous.startTime,
                    endTime: max(previous.endTime, caption.endTime),
                    confidence: previous.confidence,
                    isFinal: caption.isFinal)
                rows[index].sourceIDs.append(caption.id)
                activeIndex = index
                // Mark the intervening backchannel as closed once later remote
                // speech bridges across it so future mic turns start a new row.
                if index < rows.count - 1 {
                    rows[rows.count - 1].isBridgedBackchannel = true
                }
            } else {
                rows.append(ProjectedRow(segment: caption, sourceIDs: [caption.id], voiceKey: voiceKey))
                activeIndex = rows.count - 1
            }
        }

        var projectedTranslations: [UUID: String] = [:]
        for row in rows {
            let pieces = row.sourceIDs.compactMap { translations[$0] }
            if !pieces.isEmpty {
                projectedTranslations[row.segment.id] = pieces.joined(separator: " ")
            }
        }
        return Projection(
            segments: rows.map(\.segment),
            translations: projectedTranslations,
            activeID: activeIndex.map { rows[$0].segment.id })
    }

    private static func mergeTargetIndex(
        for caption: TranscriptSegment,
        voiceKey: String?,
        rows: [ProjectedRow],
        maxGapSeconds: TimeInterval,
        maxCharacters: Int
    ) -> Int? {
        guard let voiceKey, canGroup(caption.liveUpdateMode), !rows.isEmpty else {
            return nil
        }
        let lastIndex = rows.count - 1
        if !rows[lastIndex].isBridgedBackchannel,
           canMerge(
            caption, into: rows[lastIndex].segment, voiceKey: voiceKey,
            existingKey: rows[lastIndex].voiceKey, maxGapSeconds: maxGapSeconds,
            maxCharacters: maxCharacters) {
            return lastIndex
        }
        // Keep an ongoing labelled remote sentence whole across a single short
        // user mic backchannel without mutating CaptionCoalescer's closed rows.
        guard caption.channel != .microphone,
              rows.count >= 2,
              isShortBackchannel(rows[lastIndex].segment)
        else { return nil }
        let priorIndex = rows.count - 2
        let prior = rows[priorIndex]
        guard prior.segment.channel != .microphone,
              !endsSentence(prior.segment.text),
              caption.startTime >= prior.segment.startTime,
              canMerge(
                caption, into: prior.segment, voiceKey: voiceKey,
                existingKey: prior.voiceKey, maxGapSeconds: maxGapSeconds,
                maxCharacters: maxCharacters)
        else { return nil }
        return priorIndex
    }

    private static func canMerge(
        _ caption: TranscriptSegment,
        into previous: TranscriptSegment,
        voiceKey: String,
        existingKey: String?,
        maxGapSeconds: TimeInterval,
        maxCharacters: Int
    ) -> Bool {
        existingKey == voiceKey
            && canGroup(previous.liveUpdateMode)
            && caption.startTime - previous.endTime <= maxGapSeconds
            && (caption.liveUpdateMode == .tokenContinuation
                || previous.text.count + caption.text.count + 1 <= maxCharacters)
    }

    static func isShortBackchannel(_ segment: TranscriptSegment) -> Bool {
        guard segment.channel == .microphone else { return false }
        let duration = segment.endTime - segment.startTime
        guard duration.isFinite, duration >= 0, duration <= VoiceTurnRuns.maxBackchannelDuration else {
            return false
        }
        let lexicalWords = segment.text
            .split(whereSeparator: \.isWhitespace)
            .filter { $0.contains(where: { $0.isLetter || $0.isNumber }) }
        return (1...maxBackchannelWords).contains(lexicalWords.count)
    }

    private static func endsSentence(_ text: String) -> Bool {
        var trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        while let last = trimmed.last, "\"'”’)]}»」』".contains(last) {
            trimmed.removeLast()
        }
        guard let last = trimmed.last else { return false }
        return ".!?…。！？".contains(last)
    }

    private static func voiceKey(
        for segment: TranscriptSegment,
        labels: [UUID: String]
    ) -> String? {
        let key = LiveVoiceStage.key(for: segment, labels: labels)
        return key == LiveVoiceStage.unlabelledKey ? nil : key
    }

    private static func canGroup(_ mode: LiveTranscriptUpdateMode?) -> Bool {
        switch mode {
        case nil, .tokenDelta, .tokenContinuation: true
        case .rangeRevision, .tokenPreview: false
        }
    }

    private static func join(
        _ head: String, _ tail: String, mode: LiveTranscriptUpdateMode?
    ) -> String {
        if mode == .tokenContinuation { return head + tail }
        guard let first = tail.first else { return head }
        if ".,;:!?…)".contains(first) { return head + tail }
        return head + " " + tail
    }
}
