import Foundation
import PortavozCore

/// Renders a diarized transcript as SRT or WebVTT. Cue discipline over raw
/// dumping: consecutive same-speaker rows merge only while the cue stays
/// caption-sized, the arrow separator can never appear inside cue text, and
/// timestamps carry millisecond precision in each format's exact notation —
/// SRT uses a comma, VTT a period, and players reject the wrong one.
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

    public static func render(
        _ format: Format,
        segments: [TranscriptSegment],
        speakers: [Speaker],
        correctionProvenance: TranscriptCorrectionExportProvenance? = nil,
        translationLanguage: String? = nil
    ) -> String {
        let correctedSegmentIDs = correctionProvenance.map {
            Set($0.sourceSegmentIDsByExportedSegmentID.keys)
        } ?? []
        let cues = cues(
            segments: segments,
            speakers: speakers,
            correctedSegmentIDs: correctedSegmentIDs)
        let provenanceNote = correctionProvenance.map(provenanceNote)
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
            let translationNote = translationLanguage.flatMap { code -> String? in
                let name = MeetingExporter.languageName(code)
                return name.isEmpty ? nil : "NOTE Portavoz \(name) translation, made on this Mac\n\n"
            } ?? ""
            let note = translationNote + (provenanceNote.map { $0 + "\n\n" } ?? "")
            return "WEBVTT\n\n" + note + body + "\n"
        }
    }

    private static func provenanceNote(
        _ provenance: TranscriptCorrectionExportProvenance
    ) -> String {
        "NOTE Portavoz transcript correction provenance\n"
            + "Accepted transcript revision: \(provenance.baseTranscriptRevision)\n"
            + "Correction revision: \(provenance.correctionRevision.rawValue)\n"
            + "Applied corrections: \(provenance.activeCorrectionIDs.count)\n"
            + "Corrected text is an overlay; original transcript and audio are unchanged."
    }

    struct Cue: Equatable {
        var start: TimeInterval
        var end: TimeInterval
        var speakerID: SpeakerID?
        var speaker: String?
        var text: String
        var isCorrected: Bool

        var displayText: String {
            let spokenText = speaker.map { "\($0): \(text)" } ?? text
            return isCorrected ? "[Corrected] \(spokenText)" : spokenText
        }
    }

    /// Lexical rows only (the transcript-wide minimum bar), merged while the
    /// same speaker keeps talking AND the cue stays caption-sized in both
    /// duration and characters.
    static func cues(
        segments: [TranscriptSegment],
        speakers: [Speaker],
        correctedSegmentIDs: Set<UUID> = []
    ) -> [Cue] {
        let names = Dictionary(uniqueKeysWithValues: speakers.map {
            ($0.id, speakerName($0))
        })
        var cues: [Cue] = []
        for segment in segments {
            let text = inlineText(segment.text)
            guard TranscriptContentPolicy.hasLexicalContent(text) else { continue }
            let start = segment.startTime.isFinite ? segment.startTime : 0
            let end = segment.endTime.isFinite ? max(segment.endTime, start) : start
            let speaker = segment.speakerID.flatMap { names[$0] }
            let isCorrected = correctedSegmentIDs.contains(segment.id)
            if var last = cues.last,
                last.speakerID == segment.speakerID,
                last.isCorrected == isCorrected,
                end - last.start <= maximumCueSeconds,
                last.displayText.count + text.count + 1 <= maximumCueCharacters {
                last.end = max(last.end, end)
                last.text += " " + text
                cues[cues.count - 1] = last
            } else {
                cues.append(Cue(
                    start: start,
                    end: end,
                    speakerID: segment.speakerID,
                    speaker: speaker,
                    text: text,
                    isCorrected: isCorrected))
            }
        }
        return cues
    }

    /// Subtitle payload is line-oriented. Collapse every whitespace run so a
    /// transcript or user-assigned speaker name cannot inject a second line or
    /// cue, and neutralize the timestamp arrow in both fields.
    static func inlineText(_ value: String) -> String {
        var sanitized = ""
        sanitized.reserveCapacity(value.utf8.count)
        var dashCount = 0
        for scalar in value.unicodeScalars {
            if scalar == "-" {
                dashCount += 1
            } else if scalar == ">", dashCount > 0 {
                sanitized.append("->")
                dashCount = 0
            } else {
                if dashCount > 0 {
                    sanitized.append(String(repeating: "-", count: dashCount))
                    dashCount = 0
                }
                sanitized.unicodeScalars.append(scalar)
            }
        }
        if dashCount > 0 {
            sanitized.append(String(repeating: "-", count: dashCount))
        }
        return sanitized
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
        guard seconds.isFinite, seconds > 0 else {
            return "00:00:00\(separator)000"
        }
        // Double(Int.max) rounds up to 2^63, which traps in Int(...); nextDown is safe.
        let maxMilliseconds = Double(Int.max).nextDown
        let scaled = (seconds * 1000).rounded()
        let totalMilliseconds = Int64(
            scaled.isFinite && scaled <= maxMilliseconds ? scaled : maxMilliseconds)
        let milliseconds = totalMilliseconds % 1000
        let totalSeconds = totalMilliseconds / 1000
        return String(
            format: "%02lld:%02lld:%02lld%@%03lld",
            totalSeconds / 3600, (totalSeconds / 60) % 60, totalSeconds % 60,
            separator, milliseconds)
    }
}
