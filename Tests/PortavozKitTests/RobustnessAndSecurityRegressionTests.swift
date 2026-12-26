import AudioCaptureKit
import AudioPlaybackKit
import Foundation
@testable import IntegrationsKit
@testable import ModelStoreKit
import PortavozCore
import XCTest

final class RobustnessAndSecurityRegressionTests: XCTestCase {
    func testDataEgressDestinationClassifiesAlternateIPv4AndIPv6LoopbackAsLocal() {
        let loopbackHosts = [
            "localhost",
            "api.localhost",
            "127.0.0.1",
            "127.1",
            "127.0.1",
            "0177.0.0.1",
            "0x7f.0.0.1",
            "2130706433",
            "0x7f000001",
            "::1",
            "[::1]",
            "0::1",
            "0:0:0:0:0:0:0:1",
            "::ffff:127.0.0.1",
            "::ffff:7f00:0001",
        ]
        for host in loopbackHosts {
            XCTAssertEqual(
                DataEgressDestination.scope(forHost: host),
                .localDevice,
                "expected loopback classification for \(host)")
        }
        let remoteHosts = [
            "api.openai.com",
            "8.8.8.8",
            "192.168.1.1",
            "2001:4860:4860::8888",
            "::ffff:192.168.1.1",
        ]
        for host in remoteHosts {
            XCTAssertEqual(
                DataEgressDestination.scope(forHost: host),
                .remote,
                "expected remote classification for \(host)")
        }
    }

    func testAskWebURLValidatorRejectsAlternateIPv4AndSingleLabelIntranetHosts() throws {
        let blocked = [
            "https://127.1/",
            "https://2130706433/",
            "https://0x7f000001/",
            "https://0300.0250.0.1/",
            "https://intranet/",
            "https://router/admin",
            "https://user:pass@example.com/page",
        ]
        for raw in blocked {
            let url = try XCTUnwrap(URL(string: raw))
            XCTAssertFalse(
                AskWebURLValidator.admits(url, policy: .publicHTTPS),
                "expected publicHTTPS policy to block \(raw)")
        }
        let allowed = try XCTUnwrap(URL(string: "https://docs.swift.org/swift-book/"))
        XCTAssertTrue(AskWebURLValidator.admits(allowed, policy: .publicHTTPS))
    }

    func testAskWebDocumentParserHandlesSelfClosingHiddenAndTitleTags() {
        let html = """
            <html><head><title/>ignored? No, title is self-closing</head>
            <body><svg/><script src="app.js"/><template/><p>Visible body content.</p></body></html>
            """
        let parsed = AskWebDocumentParser.parse(Data(html.utf8))
        XCTAssertNil(parsed.title)
        XCTAssertTrue(parsed.text.contains("Visible body content."))
    }

    func testGistPublisherRejectsNonGistOrHostileURLs() {
        let rejectedPayloads = [
            #"{"html_url":"javascript:alert(1)"}"#,
            #"{"html_url":"file:///etc/passwd"}"#,
            #"{"html_url":"http://gist.github.com/user/1234"}"#,
            #"{"html_url":"https://evil.example/user/1234"}"#,
            #"{"html_url":"https://user:secret@gist.github.com/user/1234"}"#,
            #"{"html_url":"https://gist.github.com/"}"#,
        ]
        for payload in rejectedPayloads {
            XCTAssertThrowsError(
                try GistPublisher.parseResponse(Data(payload.utf8)),
                "expected rejection for \(payload)")
        }
        let valid = #"{"html_url":"https://gist.github.com/alice/abcdef123456"}"#
        XCTAssertEqual(
            try? GistPublisher.parseResponse(Data(valid.utf8)).absoluteString,
            "https://gist.github.com/alice/abcdef123456")
    }

    func testSubtitleExportTimestampHandlesNonFiniteValuesSafely() {
        XCTAssertEqual(SubtitleExport.timestamp(.nan, separator: ","), "00:00:00,000")
        XCTAssertEqual(SubtitleExport.timestamp(.infinity, separator: "."), "00:00:00.000")
        XCTAssertEqual(SubtitleExport.timestamp(-.infinity, separator: ","), "00:00:00,000")
        XCTAssertEqual(SubtitleExport.timestamp(-5, separator: ","), "00:00:00,000")
    }

    func testAudioTailTrimmerRejectsNonFiniteAndNonPositiveCutoffs() async {
        for cutoff in [TimeInterval.nan, .infinity, -.infinity, 0, -2.5] {
            do {
                _ = try await AudioTailTrimmer.stage([], cutoff: cutoff)
                XCTFail("expected invalid cutoff \(cutoff) to throw")
            } catch let error as AudioTailTrimmerError {
                XCTAssertEqual(error, .verificationFailed("invalid cutoff"))
            } catch {
                XCTFail("unexpected error for cutoff \(cutoff): \(error)")
            }
        }
    }

    func testVerifiedModelLifecycleCoalescesConcurrentWaitersForMissingModel() async throws {
        let counter = InvocationCounter()
        let gate = AsyncGate()
        let descriptor = try XCTUnwrap(ModelCatalog.recommended(for: .liveTranscription))
        let lifecycle = VerifiedModelLifecycle(
            verifyInstallation: { _ in
                await counter.increment()
                await gate.wait()
                return nil
            },
            installModel: { _, _ in
                throw ModelStore.ModelStoreError.notInstalled(missing: [], corrupted: [])
            },
            removeModel: { _ in })

        async let first = lifecycle.installation(for: descriptor)
        async let second = lifecycle.installation(for: descriptor)
        async let third = lifecycle.installation(for: descriptor)
        await counter.waitUntilAtLeast(1)
        await gate.open()
        let results = await [first, second, third]
        XCTAssertTrue(results.allSatisfy { $0 == nil })
        let calls = await counter.count
        XCTAssertEqual(calls, 1)
    }

    func testMeetingBundleArchiveWriteV2AtomicallyReplacesExistingDestination() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("portavoz-archive-replace-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let destination = directory.appendingPathComponent("meeting.portavoz")
        try Data("prior-archive-bytes".utf8).write(to: destination)
        let audioURL = directory.appendingPathComponent("microphone.caf")
        try Data("audio-bytes".utf8).write(to: audioURL)

        let meeting = Meeting(title: "Atomic Replace Test", startedAt: Date())
        let bundle = MeetingBundle(
            meeting: meeting,
            speakers: [],
            segments: [],
            summary: nil,
            contextItems: [])
        try MeetingBundleArchive.writeV2(
            bundle: bundle,
            audioFiles: [
                MeetingBundleArchive.SourceAudioFile(
                    name: "microphone",
                    fileExtension: "caf",
                    sourceURL: audioURL)
            ],
            to: destination)

        let read = try MeetingBundleArchive.readBundle(from: destination)
        XCTAssertEqual(read.bundle.meeting.title, "Atomic Replace Test")
    }
}

private actor InvocationCounter {
    private(set) var count = 0
    private var waiters: [(Int, CheckedContinuation<Void, Never>)] = []

    func increment() {
        count += 1
        let ready = waiters.filter { count >= $0.0 }
        waiters.removeAll { count >= $0.0 }
        for (_, continuation) in ready {
            continuation.resume()
        }
    }

    func waitUntilAtLeast(_ target: Int) async {
        if count >= target { return }
        await withCheckedContinuation { continuation in
            waiters.append((target, continuation))
        }
    }
}

private actor AsyncGate {
    private var isOpen = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        if isOpen { return }
        await withCheckedContinuation { continuation in
            waiters.append(continuation)
        }
    }

    func open() {
        isOpen = true
        let pending = waiters
        waiters.removeAll()
        for continuation in pending {
            continuation.resume()
        }
    }
}
