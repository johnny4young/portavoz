import AudioPlaybackKit
import AVFoundation
import Foundation
import XCTest

final class MeetingPlayerRuntimeTests: XCTestCase {
    private func makeSyntheticWAV(durationSeconds: Double = 2.0, sampleRate: Double = 16_000) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("portavoz-player-test-\(UUID().uuidString).wav")
        guard let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1) else {
            throw XCTSkip("unable to construct mono PCM format")
        }
        let frameCount = AVAudioFrameCount(durationSeconds * sampleRate)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frameCount) else {
            throw XCTSkip("unable to allocate PCM buffer")
        }
        buffer.frameLength = frameCount
        if let samples = buffer.floatChannelData?[0] {
            for index in 0..<Int(frameCount) {
                samples[index] = sinf(Float(index) * 0.05) * 0.25
            }
        }
        let file = try AVAudioFile(forWriting: url, settings: format.settings)
        try file.write(from: buffer)
        return url
    }

    @MainActor
    func testSeekClampingClipMarkingAndInvalidationOnRealAudio() async throws {
        let wavURL = try makeSyntheticWAV(durationSeconds: 2.0)
        defer { try? FileManager.default.removeItem(at: wavURL) }

        let madePlayer = await MeetingPlayer.make(
            systemFile: wavURL,
            microphoneFile: nil,
            microphoneAudibleRanges: [])
        let player = try XCTUnwrap(madePlayer)
        defer { player.invalidate() }

        XCTAssertEqual(player.duration, 2.0, accuracy: 0.05)
        XCTAssertFalse(player.isPlaying)
        XCTAssertNil(player.clipRange)

        // Seek clamps below 0 and above duration.
        player.seek(to: -5)
        XCTAssertEqual(player.currentTime, 0, accuracy: 0.001)
        player.seek(to: 99)
        XCTAssertEqual(player.currentTime, player.duration, accuracy: 0.001)

        // Clip start/end marking and inversion clearing.
        player.seek(to: 0.4)
        player.markClipStart()
        XCTAssertNil(player.clipRange)
        player.seek(to: 1.2)
        player.markClipEnd()
        XCTAssertEqual(player.clipRange?.lowerBound ?? -1, 0.4, accuracy: 0.001)
        XCTAssertEqual(player.clipRange?.upperBound ?? -1, 1.2, accuracy: 0.001)

        // Marking start past existing end clears clipEnd.
        player.seek(to: 1.5)
        player.markClipStart()
        XCTAssertNil(player.clipRange)

        player.clearClip()
        XCTAssertNil(player.clipRange)

        // Invalidating prevents subsequent playback.
        player.invalidate()
        player.play()
        XCTAssertFalse(player.isPlaying)
    }
}
