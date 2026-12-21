import AVFoundation
import PortavozCore
import XCTest

@testable import AudioCaptureKit

final class MicrophoneEchoAnalysisTests: XCTestCase {
    private static let sampleRate = 48_000
    private static let seconds = 40
    /// Remote speech plays in 3 s spurts; the user speaks alone at 12-14 s
    /// (a remote pause) and over the remote side at 21-23 s.
    private static let remotePauses: [Range<Double>] = [11.5..<15, 27..<29]
    private static let userTurns: [Range<Double>] = [12..<14, 21..<23]

    func testSpeakerEchoIsSeparatedFromTheUsersOwnVoice() throws {
        let remote = Self.speech(seed: 1, active: { t in
            !Self.remotePauses.contains { $0.contains(t) } && t < 36
        })
        let user = Self.speech(seed: 2, active: { t in Self.userTurns.contains { $0.contains(t) } })
        let delay = Self.sampleRate * 80 / 1_000
        let reflection = Self.sampleRate * 20 / 1_000
        let microphone = remote.indices.map { index -> Float in
            let direct = index >= delay ? remote[index - delay] : 0
            let late = index >= delay + reflection ? remote[index - delay - reflection] : 0
            // Small speakers compress loud passages: the echo is not linear.
            return 0.2 * tanh(3 * direct) + 0.05 * late + 1.5 * user[index]
        }
        let urls = try write(microphone: microphone, system: remote)
        defer { urls.forEach { try? FileManager.default.removeItem(at: $0) } }

        let profile = try XCTUnwrap(
            MicrophoneEchoAnalysis.profile(microphone: urls[0], system: urls[1]))

        XCTAssertGreaterThanOrEqual(try XCTUnwrap(profile.echoAttenuationDB(from: 4, to: 10)), 10)
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(profile.echoAttenuationDB(from: 30, to: 35)), 10)
        XCTAssertLessThan(try XCTUnwrap(profile.echoAttenuationDB(from: 12.2, to: 13.8)), 3)
        XCTAssertLessThan(try XCTUnwrap(profile.echoAttenuationDB(from: 21.2, to: 22.8)), 6)
    }

    func testHeadphonesProduceNoProfile() throws {
        let remote = Self.speech(seed: 1, active: { $0 < 36 })
        let user = Self.speech(seed: 2, active: { t in Self.userTurns.contains { $0.contains(t) } })
        let urls = try write(microphone: user, system: remote)
        defer { urls.forEach { try? FileManager.default.removeItem(at: $0) } }

        XCTAssertNil(try MicrophoneEchoAnalysis.profile(microphone: urls[0], system: urls[1]))
    }

    func testShorterSystemFileDoesNotClassifyTheUnmeasuredMicrophoneTail() throws {
        let remote = Self.speech(seed: 1, active: { _ in true })
        let microphone = remote.map { 0.2 * tanh(3 * $0) }
        let urls = try write(
            microphone: microphone, system: Array(remote.prefix(Self.sampleRate * 30)))
        defer { urls.forEach { try? FileManager.default.removeItem(at: $0) } }

        let profile = try XCTUnwrap(
            MicrophoneEchoAnalysis.profile(microphone: urls[0], system: urls[1]))
        let measuredEnd = profile.measuredDuration

        XCTAssertLessThanOrEqual(measuredEnd, 30)
        XCTAssertGreaterThan(measuredEnd, 29)
        XCTAssertNotNil(profile.echoAttenuationDB(from: 29, to: measuredEnd))
        XCTAssertNil(profile.echoAttenuationDB(from: 29, to: 32))
    }

    func testEchoEndingWithEqualLengthFilesIsStillMeasured() throws {
        let remote = Self.speech(seed: 1, active: { _ in true })
        let urls = try write(microphone: remote.map { 0.2 * tanh(3 * $0) }, system: remote)
        defer { urls.forEach { try? FileManager.default.removeItem(at: $0) } }

        let profile = try XCTUnwrap(
            MicrophoneEchoAnalysis.profile(microphone: urls[0], system: urls[1]))
        let end = Double(Self.seconds)

        XCTAssertGreaterThanOrEqual(
            try XCTUnwrap(profile.echoAttenuationDB(from: end - 2, to: end)), 10)
        XCTAssertNil(profile.echoAttenuationDB(from: end - 2, to: end + 0.1))
    }

    func testSilentRemoteSideProducesNoProfile() throws {
        let user = Self.speech(seed: 2, active: { _ in true })
        let urls = try write(
            microphone: user,
            system: Array(repeating: 0, count: user.count))
        defer { urls.forEach { try? FileManager.default.removeItem(at: $0) } }

        XCTAssertNil(try MicrophoneEchoAnalysis.profile(microphone: urls[0], system: urls[1]))
    }

    /// Calibrates `BandEchoModel` attenuation across pure speaker echo,
    /// cross-lingual echo, and short near-end speech over continuous music at
    /// descending near-end gains so `SpeakerEchoFilter`'s short-segment
    /// borderline threshold rests on measured dB values.
    func testCalibrationAttenuationBandsForEchoAndShortNearEndOverMusic() throws {
        let continuousMusic = Self.music(seed: 7)
        let delay = Self.sampleRate * 80 / 1_000
        let reflection = Self.sampleRate * 20 / 1_000
        // 1.0 s short user reply at 21.0–22.0 s over continuous background music.
        let shortReply = Self.speech(seed: 11, active: { $0 >= 21.0 && $0 < 22.0 })
        let echoOnly = continuousMusic.indices.map { index -> Float in
            let direct = index >= delay ? continuousMusic[index - delay] : 0
            let late = index >= delay + reflection ? continuousMusic[index - delay - reflection] : 0
            return 0.2 * tanh(3 * direct) + 0.05 * late
        }

        let echoUrls = try write(microphone: echoOnly, system: continuousMusic)
        defer { echoUrls.forEach { try? FileManager.default.removeItem(at: $0) } }
        let echoProfile = try XCTUnwrap(
            MicrophoneEchoAnalysis.profile(microphone: echoUrls[0], system: echoUrls[1]))
        let pureEchoLong = try XCTUnwrap(echoProfile.echoAttenuationDB(from: 6, to: 12))
        let pureEchoShort = try XCTUnwrap(echoProfile.echoAttenuationDB(from: 21, to: 22))

        var measuredByGain: [Float: Double] = [:]
        for gain in [Float(0.25), 0.4, 0.6, 0.8, 1.0, 1.5] {
            let mixed = echoOnly.indices.map { echoOnly[$0] + gain * shortReply[$0] }
            let urls = try write(microphone: mixed, system: continuousMusic)
            defer { urls.forEach { try? FileManager.default.removeItem(at: $0) } }
            let profile = try XCTUnwrap(
                MicrophoneEchoAnalysis.profile(microphone: urls[0], system: urls[1]))
            measuredByGain[gain] = try XCTUnwrap(profile.echoAttenuationDB(from: 21, to: 22))
        }

        XCTAssertGreaterThanOrEqual(pureEchoLong, 16)
        XCTAssertGreaterThanOrEqual(pureEchoShort, 16)
        let borderlineReply = try XCTUnwrap(measuredByGain[0.8])
        XCTAssertGreaterThanOrEqual(borderlineReply, 10)
        XCTAssertLessThan(borderlineReply, 16)
        XCTAssertLessThan(try XCTUnwrap(measuredByGain[1.5]), 10)
    }

    /// Continuous broadband music-like bed (no speech pauses) to exercise
    /// quiet near-end speech over background system audio.
    private static func music(seed: UInt64) -> [Float] {
        var generator = SplitMix(state: seed)
        var lowPassed: Float = 0
        return (0..<(sampleRate * seconds)).map { index in
            let time = Double(index) / Double(sampleRate)
            let noise = Float(generator.unit())
            lowPassed = 0.85 * lowPassed + 0.15 * noise
            let envelope = Float(0.75 + 0.25 * sin(2 * Double.pi * 0.5 * time))
            let tone = Float(0.15 * sin(2 * Double.pi * 220 * time)
                + 0.10 * sin(2 * Double.pi * 440 * time))
            return envelope * (0.35 * lowPassed + tone)
        }
    }

    /// Noise shaped into 200 ms syllables, with a quiet noise floor between.
    private static func speech(seed: UInt64, active: (Double) -> Bool) -> [Float] {
        var generator = SplitMix(state: seed)
        var lowPassed: Float = 0
        return (0..<(sampleRate * seconds)).map { index in
            let time = Double(index) / Double(sampleRate)
            let noise = Float(generator.unit())
            lowPassed = 0.7 * lowPassed + 0.3 * noise
            guard active(time) else { return 0.0005 * noise }
            let syllable = Float(max(0, sin(Double.pi * time / 0.2)))
            return 0.3 * syllable * lowPassed
        }
    }

    private func write(microphone: [Float], system: [Float]) throws -> [URL] {
        try [microphone, system].map { samples in
            let url = FileManager.default.temporaryDirectory
                .appendingPathComponent("echo-\(UUID().uuidString).caf")
            let format = try XCTUnwrap(AVAudioFormat(
                commonFormat: .pcmFormatFloat32,
                sampleRate: Double(Self.sampleRate),
                channels: 1,
                interleaved: false))
            let buffer = try XCTUnwrap(AVAudioPCMBuffer(
                pcmFormat: format,
                frameCapacity: AVAudioFrameCount(samples.count)))
            buffer.frameLength = AVAudioFrameCount(samples.count)
            samples.withUnsafeBufferPointer {
                buffer.floatChannelData?[0].update(from: $0.baseAddress!, count: samples.count)
            }
            let file = try AVAudioFile(forWriting: url, settings: format.settings)
            try file.write(from: buffer)
            return url
        }
    }
}

private struct SplitMix {
    var state: UInt64

    mutating func unit() -> Double {
        state &+= 0x9E37_79B9_7F4A_7C15
        var value = state
        value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
        value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
        value ^= value >> 31
        return Double(value >> 11) / Double(1 << 53) * 2 - 1
    }
}
