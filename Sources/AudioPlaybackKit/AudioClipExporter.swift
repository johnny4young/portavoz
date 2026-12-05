import AVFoundation
import Foundation

/// Exports a time range of a meeting as a shareable audio clip (M11/D27).
/// Mixes the per-channel files into one m4a (AAC) — the same mix the player
/// hears — so a clip carries both you and the other participants.
public enum AudioClipExporter {
    public enum ClipError: Error, LocalizedError {
        case invalidRange
        case noAudio
        case exportFailed(String)

        public var errorDescription: String? {
            switch self {
            case .invalidRange: return "The clip range is invalid."
            case .noAudio: return "The meeting has no audio to trim."
            case .exportFailed(let reason): return "Could not export the clip: \(reason)"
            }
        }
    }

    /// Clear-channel export matching the default player. The complete
    /// composition is built once, then AVFoundation trims the requested
    /// timeline range during export.
    public static func export(
        systemFile: URL?,
        microphoneFile: URL?,
        microphoneAudibleRanges: [ClosedRange<TimeInterval>],
        clearPlayback: Bool,
        range: ClosedRange<TimeInterval>,
        to output: URL
    ) async throws {
        guard range.upperBound > range.lowerBound, range.lowerBound >= 0 else {
            throw ClipError.invalidRange
        }
        guard let mixed = await MeetingAudioComposition.make(
            systemFile: systemFile,
            microphoneFile: microphoneFile,
            microphoneAudibleRanges: microphoneAudibleRanges)
        else { throw ClipError.noAudio }
        let start = CMTime(seconds: range.lowerBound, preferredTimescale: 600)
        let end = CMTimeMinimum(
            CMTime(seconds: range.upperBound, preferredTimescale: 600),
            mixed.duration)
        guard end > start else { throw ClipError.invalidRange }

        try? FileManager.default.removeItem(at: output)
        guard let session = AVAssetExportSession(
            asset: mixed.composition,
            presetName: AVAssetExportPresetAppleM4A)
        else { throw ClipError.exportFailed("no export session") }
        session.timeRange = CMTimeRange(start: start, end: end)
        if clearPlayback {
            session.audioMix = mixed.cleanAudioMix
        }

        try await session.export(to: output, as: .m4a)
    }
}
