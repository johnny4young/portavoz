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

    func testAStrayFigureOnTheSystemSideDoesNotCoverAFullSentence() {
        let mine = segment("I can create it for staging", .microphone, 3, 8)
        let resolution = SpeakerEchoFilter.resolve(
            microphone: [mine], system: [segment("22.", .system, 2, 9)], profile: profile)
        XCTAssertEqual((resolution.microphone + resolution.recoveredSystem).map(\.id), [mine.id])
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
        let nearbySystem = [
            segment("Remote speech", .system, 7, 8.5),
            segment("More remote speech", .system, 10.5, 11),
        ]

        XCTAssertEqual(
            try XCTUnwrap(shortProfile.echoAttenuationDB(from: 9, to: 10)), 20, accuracy: 1e-6)
        XCTAssertNil(shortProfile.echoAttenuationDB(from: 9, to: Double(10).nextUp))
        let recovered = SpeakerEchoFilter.resolve(
            microphone: [echo], system: nearbySystem, profile: shortProfile)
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
            system: [
                segment("Remote speech", .system, 7, 8.5),
                segment("More remote speech", .system, 11, 11.5),
            ],
            profile: windowed)
        XCTAssertTrue(resolution.microphone.isEmpty)
        XCTAssertEqual(resolution.recoveredSystem.map(\.id), [echo.id])
    }

    func testEchoWithoutNearbyRemoteSpeechStaysOnTheMicrophone() {
        let mine = segment("I will check that after lunch", .microphone, 5, 9)
        let distantRemote = [segment("Welcome, everyone", .system, 0, 1.5)]

        for system in [[], distantRemote] {
            let resolution = SpeakerEchoFilter.resolve(
                microphone: [mine], system: system, profile: shortProfile)

            XCTAssertEqual(resolution.microphone.map(\.id), [mine.id])
            XCTAssertTrue(resolution.recoveredSystem.isEmpty)
        }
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
            system: [segment("Okay.", .system, 1, 2.5), segment("Great.", .system, 6.5, 7)],
            profile: profile)

        XCTAssertTrue(resolution.microphone.isEmpty)
        XCTAssertEqual(resolution.recoveredSystem.count, 1)
        XCTAssertEqual(resolution.recoveredSystem[0].channel, .system)
        XCTAssertEqual(resolution.recoveredSystem[0].words, words)
        XCTAssertEqual(resolution.recoveredSystem[0].liveUpdateMode, .tokenDelta)
    }

    func testShortCrossLanguageEchoJustAboveTheRuleIsDropped() throws {
        let twelveDB = MicrophoneEchoProfile(
            frameDuration: 0.5,
            microphoneEnergy: Array(repeating: 1, count: 20),
            nearEndEnergy: Array(repeating: 0.063, count: 20))
        XCTAssertEqual(try XCTUnwrap(twelveDB.echoAttenuationDB(from: 2, to: 3)), 12.0, accuracy: 0.1)
        let system = [segment("Alles klar", .system, 2, 3)]
        let mic = [segment("All clear", .microphone, 2.05, 3)]

        let resolution = SpeakerEchoFilter.resolve(
            microphone: mic, system: system, profile: twelveDB)

        XCTAssertTrue(resolution.microphone.isEmpty)
        XCTAssertTrue(resolution.recoveredSystem.isEmpty)
    }

    /// 12 dB of predicted echo for 30 s: just above the rule, like a quiet
    /// reply over loud music.
    private let quietOverMusic = MicrophoneEchoProfile(
        frameDuration: 0.5,
        microphoneEnergy: Array(repeating: 1, count: 60),
        nearEndEnergy: Array(repeating: 0.063, count: 60))

    func testSoundTagsAndNoiseOverMusicNeverClaimAReply() {
        let reply = segment("Sí", .microphone, 21, 22)
        let nonSpeech = [
            segment("[Music]", .system, 20.5, 22.5),
            segment("(música)", .system, 20.5, 22.5),
            segment("♪ la la la ♪", .system, 20.5, 22.5),
            segment("Mm.", .system, 20.5, 22.5, confidence: 0.05),
        ]

        for row in nonSpeech {
            let resolution = SpeakerEchoFilter.resolve(
                microphone: [reply], system: [row], profile: quietOverMusic)

            XCTAssertEqual(resolution.microphone.map(\.id), [reply.id], row.text)
            XCTAssertTrue(resolution.recoveredSystem.isEmpty, row.text)
        }
    }

    func testAReplyASecondAfterTheRemoteQuestionStaysMine() {
        let question = segment("¿Lo vemos el martes?", .system, 0, 2)
        let reply = segment("Sí, perfecto", .microphone, 3, 4)

        let resolution = SpeakerEchoFilter.resolve(
            microphone: [reply], system: [question], profile: quietOverMusic)

        XCTAssertEqual(resolution.microphone.map(\.id), [reply.id])
        XCTAssertTrue(resolution.recoveredSystem.isEmpty)
    }

    func testMissedEchoMovesOnlyInsideTheRecoveryWindow() {
        let remote = [
            segment("Let us review the plan", .system, 0, 2),
            segment("Any questions?", .system, 4.8, 6),
        ]
        let inside = segment("and ship it on Friday", .microphone, 2.9, 3.9)
        let outside = segment("and ship it on Friday", .microphone, 3.1, 4.1)

        let moved = SpeakerEchoFilter.resolve(
            microphone: [inside], system: remote, profile: quietOverMusic)
        XCTAssertTrue(moved.microphone.isEmpty)
        XCTAssertEqual(moved.recoveredSystem.map(\.id), [inside.id])

        let kept = SpeakerEchoFilter.resolve(
            microphone: [outside], system: remote, profile: quietOverMusic)
        XCTAssertEqual(kept.microphone.map(\.id), [outside.id])
        XCTAssertTrue(kept.recoveredSystem.isEmpty)
    }

    func testEchoIsDroppedOnlyWhereRemoteSpeechOverlapsIt() {
        let echo = segment("Sounds good", .microphone, 2, 3)

        let overlapped = SpeakerEchoFilter.resolve(
            microphone: [echo], system: [segment("Sounds good", .system, 1.5, 3.5)],
            profile: quietOverMusic)
        XCTAssertTrue(overlapped.microphone.isEmpty)
        XCTAssertTrue(overlapped.recoveredSystem.isEmpty)

        let near = SpeakerEchoFilter.resolve(
            microphone: [echo],
            system: [segment("Right before", .system, 1.0, 1.9), segment("Right after", .system, 3.1, 4)],
            profile: quietOverMusic)
        XCTAssertTrue(near.microphone.isEmpty)
        XCTAssertEqual(near.recoveredSystem.map(\.id), [echo.id])
    }

    func testAQuickReplyAfterARemoteQuestionStaysMine() {
        let question = segment("¿Lo vemos el martes?", .system, 0, 2)
        let reply = segment("Sí, perfecto", .microphone, 2.3, 3.2)

        let resolution = SpeakerEchoFilter.resolve(
            microphone: [reply], system: [question], profile: quietOverMusic)

        XCTAssertEqual(resolution.microphone.map(\.id), [reply.id])
        XCTAssertTrue(resolution.recoveredSystem.isEmpty)
    }

    func testRowsChainedAfterARemoteQuestionStayMine() {
        let question = segment("What do you think?", .system, 0, 5)
        let replies = [
            segment("I would wait a week", .microphone, 5.6, 8),
            segment("until the numbers are in", .microphone, 8.4, 11),
            segment("and then decide", .microphone, 11.5, 14),
            segment("with the whole team", .microphone, 14.2, 16),
        ]

        let resolution = SpeakerEchoFilter.resolve(
            microphone: replies, system: [question], profile: quietOverMusic)

        XCTAssertEqual(resolution.microphone.map(\.id), replies.map(\.id))
        XCTAssertTrue(resolution.recoveredSystem.isEmpty)
    }

    func testAPassageMissedBetweenRemoteSpeechMovesWholeInAnyOrder() {
        let remote = [
            segment("Here is the plan", .system, 0, 2),
            segment("and that is all", .system, 9, 11),
        ]
        let passage = [
            segment("first we migrate the tables", .microphone, 2.5, 5),
            segment("then we switch traffic", .microphone, 5.5, 8.5),
        ]

        let resolution = SpeakerEchoFilter.resolve(
            microphone: passage.reversed(), system: remote, profile: quietOverMusic)

        XCTAssertEqual(Set(resolution.recoveredSystem.map(\.id)), Set(passage.map(\.id)))
        XCTAssertTrue(resolution.microphone.isEmpty)
    }

    func testAPassageAfterRemoteSpeechAloneStaysMine() {
        let remote = [segment("Okay, next topic", .system, 4, 4.8)]
        let passage = [
            segment("We moved the launch", .microphone, 5.5, 6.5),
            segment("to the second week", .microphone, 7, 8),
            segment("because QA needs time", .microphone, 8.5, 9.5),
        ]
        let laterReply = segment("Makes sense", .microphone, 11.5, 12)

        let resolution = SpeakerEchoFilter.resolve(
            microphone: passage + [laterReply], system: remote, profile: quietOverMusic)

        XCTAssertTrue(resolution.recoveredSystem.isEmpty)
        XCTAssertEqual(resolution.microphone.map(\.id), (passage + [laterReply]).map(\.id))
    }

    func testAPassageBeforeRemoteSpeechAloneStaysMine() {
        let remote = [segment("and that is the plan", .system, 8, 10)]
        let passage = [
            segment("So first we migrate", .microphone, 0, 2),
            segment("the billing tables", .microphone, 2.5, 4.5),
            segment("then we switch traffic", .microphone, 5, 7.5),
        ]

        let resolution = SpeakerEchoFilter.resolve(
            microphone: passage, system: remote, profile: quietOverMusic)

        XCTAssertTrue(resolution.recoveredSystem.isEmpty)
        XCTAssertEqual(resolution.microphone.map(\.id), passage.map(\.id))
    }

    func testRemoteSpeechAroundSoundTagsStillCoversItsEcho() {
        for text in [
            "(laughs) yes, let's ship it Friday (laughs)",
            "[crosstalk] we agreed on Monday [inaudible]",
        ] {
            let resolution = SpeakerEchoFilter.resolve(
                microphone: [segment(text, .microphone, 2.1, 4)],
                system: [segment(text, .system, 2, 4)],
                profile: quietOverMusic)

            XCTAssertTrue(resolution.microphone.isEmpty, text)
            XCTAssertTrue(resolution.recoveredSystem.isEmpty, text)
        }
    }

    func testRepliesOverMusicAfterARemoteQuestionStayMine() {
        let system = [
            segment("What do you think?", .system, 0, 5),
            segment("[Music]", .system, 0, 14),
        ]
        let replies = [
            segment("I would wait a week", .microphone, 5.6, 8),
            segment("until the numbers are in", .microphone, 8.4, 11),
            segment("and then decide", .microphone, 11.5, 14),
        ]

        let resolution = SpeakerEchoFilter.resolve(
            microphone: replies, system: system, profile: quietOverMusic)

        XCTAssertEqual(resolution.microphone.map(\.id), replies.map(\.id))
        XCTAssertTrue(resolution.recoveredSystem.isEmpty)
    }

    func testALowConfidenceRemoteRowStillDropsTheEchoThatRepeatsIt() {
        let cases: [([TranscriptSegment], TranscriptSegment, MicrophoneEchoProfile)] = [
            ([segment("We should ship", .system, 0, 1.8, confidence: 0.9),
              segment("the beta Friday", .system, 2, 3.5, confidence: 0.3)],
             segment("the beta Friday", .microphone, 2, 3.5), profile),
            ([segment("Okay, sure.", .system, 2, 3, confidence: 0.3)],
             segment("Okay, sure.", .microphone, 2, 3), quietOverMusic),
        ]

        for (system, echo, profile) in cases {
            let resolution = SpeakerEchoFilter.resolve(
                microphone: [echo], system: system, profile: profile)

            XCTAssertTrue(resolution.microphone.isEmpty, echo.text)
            XCTAssertTrue(resolution.recoveredSystem.isEmpty, echo.text)
        }
    }

    func testALeadingNoteBeforeWordsIsStillRemoteSpeech() {
        XCTAssertTrue(TranscriptContentPolicy.isSoundAnnotation("♪"))
        let resolution = SpeakerEchoFilter.resolve(
            microphone: [segment("Yes, I agree", .microphone, 2.1, 4)],
            system: [segment("♪ Yes, I agree", .system, 2, 4)],
            profile: quietOverMusic)

        XCTAssertTrue(resolution.microphone.isEmpty)
        XCTAssertTrue(resolution.recoveredSystem.isEmpty)
    }

    func testAnEchoedSoundTagNeverBecomesALine() {
        let resolution = SpeakerEchoFilter.resolve(
            microphone: [segment("[Music]", .microphone, 0, 30)],
            system: [segment("[Music]", .system, 0, 30)],
            profile: quietOverMusic)

        XCTAssertTrue(resolution.microphone.isEmpty)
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
        _ end: TimeInterval,
        confidence: Double? = nil
    ) -> TranscriptSegment {
        TranscriptSegment(
            meetingID: meetingID, channel: channel, text: text,
            startTime: start, endTime: end, confidence: confidence, isFinal: true)
    }
}
