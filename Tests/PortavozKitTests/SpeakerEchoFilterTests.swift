import PortavozCore
import TranscriptionKit
import XCTest

final class SpeakerEchoFilterTests: XCTestCase {
    private let meetingID = MeetingID()

    /// 0-10 s is all speaker echo; 10-20 s is the person at the microphone.
    private let profile = MicrophoneEchoProfile(
        frameDuration: 0.5,
        microphoneEnergy: Array(repeating: 1, count: 40),
        nearEndEnergy: (0..<40).map { $0 < 20 ? 0.01 : 0.9 })

    /// All speaker echo, measured only through 10 s.
    private let shortProfile = MicrophoneEchoProfile(
        frameDuration: 0.5,
        microphoneEnergy: Array(repeating: 1, count: 20),
        nearEndEnergy: Array(repeating: 0.01, count: 20))

    func testEchoAlreadyInTheSystemTranscriptIsDropped() {
        let system = [segment("Wir haben keine Site-ID", .system, 2, 6)]
        let microphone = [segment("We don't have a site ID", .microphone, 2.1, 6.1)]

        let resolution = SpeakerEchoFilter.resolve(
            microphone: microphone, system: system, profile: profile)

        XCTAssertTrue(resolution.microphone.isEmpty)
        XCTAssertTrue(resolution.recoveredSystem.isEmpty)
    }

    func testRecoveredEchoKeepsItsRawText() {
        var echo = segment("I can create it in GitHub", .microphone, 3, 8)
        echo.rawText = "I can create it in github"
        let resolution = SpeakerEchoFilter.resolve(
            microphone: [echo], system: [segment("Okay.", .system, 1, 3.5)], profile: profile)
        XCTAssertEqual(resolution.recoveredSystem.map(\.rawText), ["I can create it in github"])
    }

    func testEchoTheSystemTranscriptMissedMovesToTheRemoteSide() {
        let echo = segment("I can create it for staging", .microphone, 3, 8)
        let system = [segment("Okay.", .system, 1, 3.5)]

        let resolution = SpeakerEchoFilter.resolve(
            microphone: [echo], system: system, profile: profile)

        XCTAssertTrue(resolution.microphone.isEmpty)
        XCTAssertEqual(resolution.recoveredSystem.map(\.id), [echo.id])
        XCTAssertEqual(resolution.recoveredSystem.map(\.channel), [.system])
        XCTAssertEqual(resolution.recoveredSystem.first?.text, echo.text)
        XCTAssertNil(resolution.recoveredSystem.first?.speakerID)
    }

    func testTheUsersOwnSpeechStaysOnTheMicrophone() {
        let mine = segment("Let me know in the chat", .microphone, 12, 15)
        let system = [segment("Thanks, everyone", .system, 12, 15)]

        let resolution = SpeakerEchoFilter.resolve(
            microphone: [mine], system: system, profile: profile)

        XCTAssertEqual(resolution.microphone.map(\.id), [mine.id])
        XCTAssertTrue(resolution.recoveredSystem.isEmpty)
    }

    func testWithoutMeasuredEchoNothingChanges() {
        let microphone = [segment("Okay", .microphone, 2, 3)]

        let resolution = SpeakerEchoFilter.resolve(
            microphone: microphone, system: [], profile: nil)

        XCTAssertEqual(resolution.microphone.map(\.id), microphone.map(\.id))
        XCTAssertTrue(resolution.recoveredSystem.isEmpty)
    }

    func testSegmentsBeyondTheMeasurementStayWithTheUser() {
        let late = segment("Bye", .microphone, 25, 26)

        let resolution = SpeakerEchoFilter.resolve(
            microphone: [late], system: [], profile: profile)

        XCTAssertEqual(resolution.microphone.map(\.id), [late.id])
    }

    func testPartiallyMeasuredTailStaysOnTheMicrophoneWithOrWithoutSystemCoverage() {
        let tail = segment("I will follow up after the call", .microphone, 9, 12)

        XCTAssertNil(shortProfile.echoAttenuationDB(from: 9, to: 12))
        for system in [[], [segment("Other words", .system, 9, 12)]] {
            let resolution = SpeakerEchoFilter.resolve(
                microphone: [tail], system: system, profile: shortProfile)

            XCTAssertEqual(resolution.microphone.count, 1)
            XCTAssertEqual(resolution.microphone.first?.text, tail.text)
            XCTAssertEqual(resolution.microphone.first?.startTime, tail.startTime)
            XCTAssertEqual(resolution.microphone.first?.endTime, tail.endTime)
            XCTAssertEqual(resolution.microphone.first?.id, tail.id)
            XCTAssertEqual(resolution.microphone.first?.channel, .microphone)
            XCTAssertTrue(resolution.recoveredSystem.isEmpty)
        }
    }

    func testExactMeasurementEndCanStillResolveEcho() throws {
        let echo = segment("Please follow up", .microphone, 9, 10)
        let earlierSystem = [segment("Earlier remote speech", .system, 0, 1)]

        XCTAssertEqual(
            try XCTUnwrap(shortProfile.echoAttenuationDB(from: 9, to: 10)), 20, accuracy: 1e-6)
        XCTAssertNil(shortProfile.echoAttenuationDB(from: 9, to: Double(10).nextUp))
        let recovered = SpeakerEchoFilter.resolve(
            microphone: [echo], system: earlierSystem, profile: shortProfile)
        XCTAssertTrue(recovered.microphone.isEmpty)
        XCTAssertEqual(recovered.recoveredSystem.first?.id, echo.id)
        XCTAssertEqual(recovered.recoveredSystem.first?.channel, .system)

        let dropped = SpeakerEchoFilter.resolve(
            microphone: [echo], system: [segment("Other words", .system, 9, 10)],
            profile: shortProfile)
        XCTAssertTrue(dropped.microphone.isEmpty)
        XCTAssertTrue(dropped.recoveredSystem.isEmpty)
    }

    func testAnalysisWindowPastTheLastHopStillResolvesEcho() throws {
        let windowed = MicrophoneEchoProfile(
            frameDuration: 0.5,
            microphoneEnergy: Array(repeating: 1, count: 20),
            nearEndEnergy: Array(repeating: 0.01, count: 20),
            measuredDuration: 10.5)
        let echo = segment("Please follow up", .microphone, 9, 10.5)

        XCTAssertEqual(
            try XCTUnwrap(windowed.echoAttenuationDB(from: 9, to: 10.5)), 20, accuracy: 1e-6)
        XCTAssertNil(windowed.echoAttenuationDB(from: 9, to: Double(10.5).nextUp))
        XCTAssertEqual(
            MicrophoneEchoProfile(
                frameDuration: 0.5,
                microphoneEnergy: Array(repeating: 1, count: 20),
                nearEndEnergy: Array(repeating: 0.01, count: 20),
                measuredDuration: 9.9
            ).measuredDuration,
            10)
        let resolution = SpeakerEchoFilter.resolve(
            microphone: [echo],
            system: [segment("Earlier remote speech", .system, 0, 1)],
            profile: windowed)
        XCTAssertTrue(resolution.microphone.isEmpty)
        XCTAssertEqual(resolution.recoveredSystem.map(\.id), [echo.id])
    }

    func testMusicOnlyEmptySystemTranscriptKeepsMicrophoneSpeech() {
        let mine = segment("I will check that after lunch", .microphone, 2, 6)

        let resolution = SpeakerEchoFilter.resolve(
            microphone: [mine], system: [], profile: profile)

        XCTAssertEqual(resolution.microphone.map(\.id), [mine.id])
        XCTAssertTrue(resolution.recoveredSystem.isEmpty)
    }

    func testRecoveredEchoPreservesTimedWordsAndLiveUpdateMode() {
        let words = [
            TimedWord(text: "We", startTime: 3.0, endTime: 3.4, hasLeadingSpace: false),
            TimedWord(text: "can", startTime: 3.5, endTime: 3.9, hasLeadingSpace: true),
            TimedWord(text: "ship", startTime: 4.0, endTime: 4.5, hasLeadingSpace: true),
            TimedWord(text: "it", startTime: 4.6, endTime: 4.9, hasLeadingSpace: true),
            TimedWord(text: "tomorrow", startTime: 5.0, endTime: 5.8, hasLeadingSpace: true),
        ]
        let echo = TranscriptSegment(
            meetingID: meetingID,
            channel: .microphone,
            text: "We can ship it tomorrow",
            startTime: 3,
            endTime: 6,
            isFinal: true,
            liveUpdateMode: .tokenDelta,
            words: words)

        let resolution = SpeakerEchoFilter.resolve(
            microphone: [echo],
            system: [segment("Earlier.", .system, 0, 1)],
            profile: profile)

        XCTAssertTrue(resolution.microphone.isEmpty)
        XCTAssertEqual(resolution.recoveredSystem.count, 1)
        XCTAssertEqual(resolution.recoveredSystem[0].channel, .system)
        XCTAssertEqual(resolution.recoveredSystem[0].words, words)
        XCTAssertEqual(resolution.recoveredSystem[0].liveUpdateMode, .tokenDelta)
    }

    func testShortBorderlineSegmentRequiresLexicalCorroborationWhenCovered() throws {
        // ~12.0 dB predicted echo: inside the [10, 16) borderline band.
        let borderline = MicrophoneEchoProfile(
            frameDuration: 0.5,
            microphoneEnergy: Array(repeating: 1, count: 20),
            nearEndEnergy: Array(repeating: 0.063, count: 20))
        XCTAssertEqual(try XCTUnwrap(borderline.echoAttenuationDB(from: 2, to: 3)), 12.0, accuracy: 0.1)

        let originalReply = segment("Sounds good", .microphone, 2, 3)
        let system = [segment("Let us review the staging plan", .system, 1.5, 4)]
        let kept = SpeakerEchoFilter.resolve(
            microphone: [originalReply], system: system, profile: borderline)
        XCTAssertEqual(kept.microphone.map(\.id), [originalReply.id])
        XCTAssertTrue(kept.recoveredSystem.isEmpty)

        let echoedReply = segment("the staging plan", .microphone, 2, 3)
        let dropped = SpeakerEchoFilter.resolve(
            microphone: [echoedReply], system: system, profile: borderline)
        XCTAssertTrue(dropped.microphone.isEmpty)
        XCTAssertTrue(dropped.recoveredSystem.isEmpty)
    }

    func testShortBorderlineSegmentUncoveredStaysOnMicrophone() {
        let borderline = MicrophoneEchoProfile(
            frameDuration: 0.5,
            microphoneEnergy: Array(repeating: 1, count: 20),
            nearEndEnergy: Array(repeating: 0.063, count: 20))
        let shortReply = segment("Yes, agreed", .microphone, 4, 5)
        let earlierSystem = [segment("Earlier.", .system, 0, 1)]

        let resolution = SpeakerEchoFilter.resolve(
            microphone: [shortReply], system: earlierSystem, profile: borderline)

        XCTAssertEqual(resolution.microphone.map(\.id), [shortReply.id])
        XCTAssertTrue(resolution.recoveredSystem.isEmpty)
    }

    func testLongCrossLingualEchoAtElevenDecibelsStillDropsUnconditionally() {
        // ~11.0 dB predicted echo: D602 must hold for normal/long segments (> 4 words, > 1.5 s).
        let elevenDB = MicrophoneEchoProfile(
            frameDuration: 0.5,
            microphoneEnergy: Array(repeating: 1, count: 20),
            nearEndEnergy: Array(repeating: 0.079, count: 20))
        let system = [segment("Wir haben keine Site-ID für dieses Konto", .system, 2, 6)]
        let mic = [segment("We do not have a site ID for this account", .microphone, 2.1, 6.1)]

        let resolution = SpeakerEchoFilter.resolve(
            microphone: mic, system: system, profile: elevenDB)

        XCTAssertTrue(resolution.microphone.isEmpty)
        XCTAssertTrue(resolution.recoveredSystem.isEmpty)
    }

    func testShortStrongEchoAtSixteenDecibelsDropsWithoutLexicalMatch() {
        let sixteenDB = MicrophoneEchoProfile(
            frameDuration: 0.5,
            microphoneEnergy: Array(repeating: 1, count: 20),
            nearEndEnergy: Array(repeating: 0.025, count: 20))
        let system = [segment("Alles klar", .system, 2, 3)]
        let mic = [segment("All clear", .microphone, 2, 3)]

        let resolution = SpeakerEchoFilter.resolve(
            microphone: mic, system: system, profile: sixteenDB)

        XCTAssertTrue(resolution.microphone.isEmpty)
        XCTAssertTrue(resolution.recoveredSystem.isEmpty)
    }

    func testFourWordContractionOverOnePointFiveSecondsStillUsesShortBorderlineGuard() {
        let borderline = MicrophoneEchoProfile(
            frameDuration: 0.5,
            microphoneEnergy: Array(repeating: 1, count: 20),
            nearEndEnergy: Array(repeating: 0.063, count: 20))
        let mic = [segment("I don't think so", .microphone, 2.0, 3.8)]
        let system = [segment("Let us ship the staging build now", .system, 1.5, 4.5)]

        let resolution = SpeakerEchoFilter.resolve(
            microphone: mic, system: system, profile: borderline)

        XCTAssertEqual(resolution.microphone.map(\.id), mic.map(\.id))
        XCTAssertTrue(resolution.recoveredSystem.isEmpty)
    }

    func testAttenuationReadsTheEnergyShareInDecibels() throws {
        XCTAssertEqual(try XCTUnwrap(profile.echoAttenuationDB(from: 0, to: 10)), 20, accuracy: 1e-6)
        XCTAssertEqual(
            try XCTUnwrap(profile.echoAttenuationDB(from: 10, to: 20)), 0.4576, accuracy: 1e-3)
        XCTAssertNil(profile.echoAttenuationDB(from: 30, to: 31))
        XCTAssertNil(profile.echoAttenuationDB(from: 5, to: 5))
    }

    private func segment(
        _ text: String,
        _ channel: AudioChannel,
        _ start: TimeInterval,
        _ end: TimeInterval
    ) -> TranscriptSegment {
        TranscriptSegment(
            meetingID: meetingID, channel: channel, text: text,
            startTime: start, endTime: end, isFinal: true)
    }
}
