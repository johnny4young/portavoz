import AVFoundation
import Foundation

/// Decoded length of an audio file, shared by every check that must prove a
/// derived file still holds the whole recording before an original is replaced.
enum AudioFileDuration {
    /// Seconds of audio, or nil when the file cannot be read as audio.
    static func seconds(of url: URL) -> TimeInterval? {
        guard let file = try? AVAudioFile(forReading: url) else { return nil }
        return Double(file.length) / file.processingFormat.sampleRate
    }
}
