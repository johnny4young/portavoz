import Foundation
import PortavozCore

/// Separates loudspeaker echo from the user's own microphone speech using
/// measured audio, not words, so it holds when the two channels were
/// transcribed in different languages or with different errors.
public enum SpeakerEchoFilter {
    /// At least 90% of a normal/long segment's microphone energy is predicted echo.
    static let echoAttenuationDB = 10.0
    /// Short segments need stronger acoustic coupling (~97.5% predicted echo) to
    /// drop or reassign without lexical corroboration (calibrated on BandEchoModel).
    static let shortSegmentStrongEchoAttenuationDB = 16.0
    static let shortSegmentMaxWords = 4
    static let shortSegmentMaxDuration: TimeInterval = 1.5
    /// Share of an echo segment the system transcript must already cover for
    /// the echo to be redundant.
    static let coveredFraction = 0.5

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
        let hasSystemTranscript = !system.isEmpty
        let finiteSystem = system.filter { $0.startTime.isFinite && $0.endTime.isFinite }
        var kept: [TranscriptSegment] = []
        var recovered: [TranscriptSegment] = []
        for segment in microphone {
            guard let attenuation = profile.echoAttenuationDB(
                    from: segment.startTime, to: segment.endTime),
                attenuation >= echoAttenuationDB
            else {
                kept.append(segment)
                continue
            }
            let isCovered = coverage(of: segment, by: finiteSystem) >= coveredFraction
            if isShortSegment(segment), attenuation < shortSegmentStrongEchoAttenuationDB {
                if isCovered {
                    let nearby = finiteSystem.filter {
                        $0.startTime < segment.endTime + MicBleedFilter.overlapSlackSeconds
                            && $0.endTime > segment.startTime - MicBleedFilter.overlapSlackSeconds
                    }
                    if MicBleedFilter.isBorderlineEchoCorroborated(segment, system: nearby) {
                        continue
                    }
                }
                kept.append(segment)
                continue
            }
            if isCovered {
                continue
            }
            // When the entire system transcript is empty (e.g. background music
            // with no remote speech), never steal mic speech onto `.system`.
            guard hasSystemTranscript else {
                kept.append(segment)
                continue
            }
            recovered.append(TranscriptSegment(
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
                words: segment.words))
        }
        return Resolution(microphone: kept, recoveredSystem: recovered)
    }

    private static func isShortSegment(_ segment: TranscriptSegment) -> Bool {
        let duration = segment.endTime - segment.startTime
        if !duration.isFinite || duration <= shortSegmentMaxDuration {
            return true
        }
        return MicBleedFilter.words(segment.text).count <= shortSegmentMaxWords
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
