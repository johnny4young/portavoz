import Foundation
import PortavozCore

/// Separates loudspeaker echo from the user's own microphone speech using
/// measured audio, not words, so it holds when the two channels were
/// transcribed in different languages or with different errors.
public enum SpeakerEchoFilter {
    /// At least 90% of the segment's microphone energy is predicted echo.
    static let echoAttenuationDB = 10.0
    /// Share of an echo segment the system transcript must already cover for
    /// the echo to be redundant.
    static let coveredFraction = 0.5
    /// Longest step in a chain of missed echo rows between remote speech.
    static let recoveryWindowSeconds: TimeInterval = 1.0

    public struct Resolution: Sendable {
        /// The user's own microphone segments.
        public let microphone: [TranscriptSegment]
        /// Remote speech heard only through the microphone, moved to the
        /// system channel so the remote speaker owns it.
        public let recoveredSystem: [TranscriptSegment]
    }

    public static func resolve(
        microphone: [TranscriptSegment],
        system: [TranscriptSegment],
        profile: MicrophoneEchoProfile?
    ) -> Resolution {
        guard let profile else {
            return Resolution(microphone: microphone, recoveredSystem: [])
        }
        // Sound tags and rows the noise rules reject are not remote speech.
        let timed = system.filter { $0.startTime.isFinite && $0.endTime.isFinite }
        let tags = timed.filter { TranscriptContentPolicy.isSoundAnnotation($0.text) }
        let heard = timed.filter { !TranscriptContentPolicy.isSoundAnnotation($0.text) }
        let speech = heard.filter { !isLikelyNoise($0) }
        let unsure = heard.filter(isLikelyNoise)
        var echoes: [Int] = []
        var dropped = Set<Int>()
        for (index, segment) in microphone.enumerated() {
            guard let attenuation = profile.echoAttenuationDB(
                    from: segment.startTime, to: segment.endTime),
                attenuation >= echoAttenuationDB
            else { continue }
            // A rejected row still covers the echo that repeats it, since it stays in the transcript.
            let covering = speech + unsure.filter {
                overlaps(segment, [$0]) && MicBleedFilter.isBleed(segment, system: [$0])
            }
            // An echoed sound tag is never anyone's line.
            if TranscriptContentPolicy.isSoundAnnotation(segment.text)
                || coverage(of: segment, by: covering) >= coveredFraction {
                dropped.insert(index)
            } else if !overlaps(segment, tags) || overlaps(segment, speech) {
                // Over sound tags alone the row stays the user's, however near remote speech is.
                echoes.append(index)
            }
        }
        let moved = movedIndices(echoes, of: microphone, speech: speech)
        let kept = microphone.indices
            .filter { !dropped.contains($0) && !moved.contains($0) }
            .map { microphone[$0] }
        let recovered = microphone.indices.filter(moved.contains).map { index in
            let segment = microphone[index]
            return TranscriptSegment(
                id: segment.id,
                meetingID: segment.meetingID,
                channel: .system,
                text: segment.text,
                rawText: segment.rawText,
                language: segment.language,
                startTime: segment.startTime,
                endTime: segment.endTime,
                confidence: segment.confidence,
                isFinal: segment.isFinal,
                liveUpdateMode: segment.liveUpdateMode,
                words: segment.words)
        }
        return Resolution(microphone: kept, recoveredSystem: recovered)
    }

    private static func isLikelyNoise(_ segment: TranscriptSegment) -> Bool {
        TranscriptNoiseFilter.isLikelyNoise(text: segment.text, confidence: segment.confidence)
    }

    private static func overlaps(_ segment: TranscriptSegment, _ others: [TranscriptSegment]) -> Bool {
        others.contains { $0.startTime < segment.endTime && $0.endTime > segment.startTime }
    }

    /// Echo rows that overlap remote speech, or fill a gap with remote speech
    /// on both sides where every step is under the recovery window. A chain
    /// leading away from speech on one side only stays the user's.
    private static func movedIndices(
        _ echoes: [Int],
        of microphone: [TranscriptSegment],
        speech: [TranscriptSegment]
    ) -> Set<Int> {
        var moved = Set(echoes.filter { overlaps(microphone[$0], speech) })
        let spans = (echoes.map { (microphone[$0].startTime, microphone[$0].endTime, Optional($0)) }
            + speech.map { ($0.startTime, $0.endTime, Int?.none) })
            .sorted { $0.0 < $1.0 }
        var sinceSpeech: [Int] = []
        var followsSpeech = false
        var reach = -TimeInterval.infinity
        for (start, end, index) in spans {
            if start >= reach + recoveryWindowSeconds {
                sinceSpeech = []
                followsSpeech = false
            }
            if let index {
                sinceSpeech.append(index)
            } else {
                if followsSpeech { moved.formUnion(sinceSpeech) }
                sinceSpeech = []
                followsSpeech = true
            }
            reach = max(reach, end)
        }
        return moved
    }

    private static func coverage(
        of segment: TranscriptSegment,
        by system: [TranscriptSegment]
    ) -> Double {
        let duration = segment.endTime - segment.startTime
        guard duration > 0 else { return 1 }
        let overlaps = system.compactMap { other -> ClosedRange<TimeInterval>? in
            let start = max(segment.startTime, other.startTime)
            let end = min(segment.endTime, other.endTime)
            return start < end ? start...end : nil
        }.sorted { $0.lowerBound < $1.lowerBound }
        var covered = 0.0
        var cursor = segment.startTime
        for overlap in overlaps where overlap.upperBound > cursor {
            covered += overlap.upperBound - max(cursor, overlap.lowerBound)
            cursor = overlap.upperBound
        }
        return covered / duration
    }
}
