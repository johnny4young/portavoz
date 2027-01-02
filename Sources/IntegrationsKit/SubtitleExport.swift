import Foundation
import PortavozCore

/// Renders a diarized transcript as SRT or WebVTT. Cue discipline over raw
/// dumping: oversized rows split, consecutive same-speaker rows merge only
/// while the cue stays caption-sized, the arrow separator can never appear
/// inside cue text, and timestamps carry millisecond precision in each format's
/// exact notation — SRT uses a comma, VTT a period, and players reject the
/// wrong one.
public enum SubtitleExport {
    public enum Format: String, Sendable {
        case srt
        case vtt
    }

    /// A merged cue longer than this many seconds stops absorbing rows —
    /// subtitle guidelines cap display time well below long paragraphs.
    static let maximumCueSeconds: TimeInterval = 6
    /// Two caption lines of ~42 characters; beyond it a cue reads as a wall.
    static let maximumCueCharacters = 84
    static let maximumLineCharacters = 42
    static let minimumCueSeconds: TimeInterval = 1

    public static func render(
        _ format: Format,
        segments: [TranscriptSegment],
        speakers: [Speaker],
        correctionProvenance: TranscriptCorrectionExportProvenance? = nil,
        translationLanguage: String? = nil,
        language: String? = nil
    ) -> String {
        let labels = MeetingExportLabels.forLanguage(language)
        let correctedSegmentIDs = correctionProvenance.map {
            Set($0.sourceSegmentIDsByExportedSegmentID.keys)
        } ?? []
        let cues = cues(
            segments: segments,
            speakers: speakers,
            correctedSegmentIDs: correctedSegmentIDs,
            correctedTag: labels.subtitleCorrectedTag)
        let correctionNote = correctionProvenance.map { provenanceNote($0, labels: labels) }
        switch format {
        case .srt:
            return cues.enumerated().map { index, cue in
                "\(index + 1)\n"
                    + "\(timestamp(cue.start, separator: ",")) --> "
                    + "\(timestamp(cue.end, separator: ","))\n"
                    + cue.displayText
            }.joined(separator: "\n\n") + "\n"
        case .vtt:
            let body = cues.map { cue in
                "\(timestamp(cue.start, separator: ".")) --> "
                    + "\(timestamp(cue.end, separator: "."))\n"
                    + escapeWebVTT(cue.displayText)
            }.joined(separator: "\n\n")
            let translationNote = translationLanguage.map {
                "NOTE Portavoz \(labels.translationNote($0))\n\n"
            } ?? ""
            let note = translationNote + (correctionNote.map { $0 + "\n\n" } ?? "")
            return "WEBVTT\n\n" + note + body + "\n"
        }
    }

    private static func provenanceNote(
        _ provenance: TranscriptCorrectionExportProvenance,
        labels: MeetingExportLabels
    ) -> String {
        "\(labels.vttProvenanceTitle)\n"
            + "\(labels.acceptedTranscriptRevision): \(provenance.baseTranscriptRevision)\n"
            + "\(labels.correctionRevision): \(provenance.correctionRevision.rawValue)\n"
            + "\(labels.appliedCorrections): \(provenance.activeCorrectionIDs.count)\n"
            + labels.provenanceDisclosure
    }

    struct Cue: Equatable {
        var start: TimeInterval
        var end: TimeInterval
        var speakerID: SpeakerID?
        var speaker: String?
        var text: String
        /// Marks a corrected row in the export's language; nil for accepted text.
        var correctedTag: String?
        /// A later piece of a split row, which repeats the speaker only after another voice.
        var isContinuation = false

        var prefix: String {
            (correctedTag.map { "\($0) " } ?? "") + (speaker.map { "\($0): " } ?? "")
        }

        var displayText: String {
            SubtitleCueSplitter.wrap(text, prefix: prefix)
        }
    }

    /// Lexical rows only (the transcript-wide minimum bar). Oversized rows
    /// split; the rest merge while the same speaker keeps talking AND the cue
    /// stays caption-sized in both duration and characters.
    static func cues(
        segments: [TranscriptSegment],
        speakers: [Speaker],
        correctedSegmentIDs: Set<UUID> = [],
        correctedTag: String = MeetingExportLabels.english.subtitleCorrectedTag
    ) -> [Cue] {
        let names = Dictionary(uniqueKeysWithValues: speakers.map {
            ($0.id, speakerName($0))
        })
        var cues: [Cue] = []
        for segment in segments {
            let text = inlineText(segment.text)
            guard TranscriptContentPolicy.hasLexicalContent(text) else { continue }
            let row = Cue(
                start: segment.startTime,
                end: max(segment.endTime, segment.startTime),
                speakerID: segment.speakerID,
                speaker: segment.speakerID.flatMap { names[$0] },
                text: text,
                correctedTag: correctedSegmentIDs.contains(segment.id) ? correctedTag : nil)
            if row.end - row.start > maximumCueSeconds
                || row.prefix.count + text.count > maximumCueCharacters {
                cues += SubtitleCueSplitter.split(row, words: segment.alignedWords)
            } else if var last = cues.last,
                last.speakerID == row.speakerID,
                last.correctedTag == row.correctedTag,
                row.start >= last.start,
                row.end - last.start <= maximumCueSeconds,
                last.prefix.count + last.text.count + text.count + 1 <= maximumCueCharacters {
                last.end = max(last.end, row.end)
                last.text += " " + text
                cues[cues.count - 1] = last
            } else {
                cues.append(row)
            }
        }
        return inPlaybackOrder(cues)
    }

    /// WebVTT requires ascending starts, and a split row can straddle someone
    /// who spoke over it. A continuation keeps its speaker only after that voice.
    private static func inPlaybackOrder(_ cues: [Cue]) -> [Cue] {
        var ordered = cues.enumerated()
            .sorted { ($0.element.start, $0.offset) < ($1.element.start, $1.offset) }
            .map(\.element)
        for index in ordered.indices.dropFirst()
        where ordered[index].isContinuation
            && ordered[index].speakerID == ordered[index - 1].speakerID {
            ordered[index].speaker = nil
        }
        return ordered
    }

    /// Subtitle payload is line-oriented. Collapse every whitespace run so a
    /// transcript or user-assigned speaker name cannot inject a second line or
    /// cue, and neutralize the timestamp arrow in both fields.
    static func inlineText(_ value: String) -> String {
        // One pass: shortening the arrow dash by dash is quadratic on a long run.
        value
            .replacingOccurrences(of: "(?<!-)-{2,}+>", with: "->", options: .regularExpression)
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
    }

    /// Escapes WebVTT cue text entities so speaker names or utterances like
    /// `R&D <sales>` are rendered literally instead of parsed as WebVTT tags.
    static func escapeWebVTT(_ value: String) -> String {
        value
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }

    private static func speakerName(_ speaker: Speaker) -> String {
        let preferred = speaker.isMe
            ? (speaker.displayName ?? "Me")
            : (speaker.displayName ?? speaker.label)
        let normalized = inlineText(preferred)
        if !normalized.isEmpty { return normalized }
        return speaker.isMe ? "Me" : inlineText(speaker.label)
    }

    /// Milliseconds from seconds without float drift at the boundary: the
    /// classic subtitle bug class is unit slippage (centiseconds read as
    /// milliseconds), so the math stays in integer milliseconds throughout.
    static func timestamp(_ seconds: TimeInterval, separator: String) -> String {
        let totalMilliseconds = Int((max(0, seconds) * 1000).rounded())
        let milliseconds = totalMilliseconds % 1000
        let totalSeconds = totalMilliseconds / 1000
        return String(
            format: "%02d:%02d:%02d%@%03d",
            totalSeconds / 3600, (totalSeconds / 60) % 60, totalSeconds % 60,
            separator, milliseconds)
    }
}
