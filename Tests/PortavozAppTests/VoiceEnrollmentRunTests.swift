import XCTest

@testable import portavoz_app
@testable import PortavozTestSupport

@MainActor
final class VoiceEnrollmentRunTests: XCTestCase {
    func testCancelledRunFinishingLateNeitherOverlapsNorClearsTheNewerRun() async {
        let run = VoiceEnrollmentRun()
        let probe = EnrollmentProbe()

        run.start {
            probe.log("first")
            await withCheckedContinuation { probe.releaseFirst = $0 }
            probe.log("first-stopped")
        }
        let firstStarted = await probe.events.waitUntil { probe.releaseFirst != nil }
        XCTAssertTrue(firstStarted)

        run.start {
            probe.log("second")
            await withCheckedContinuation { probe.releaseSecond = $0 }
        }
        await Task.yield()
        XCTAssertEqual(probe.entries, ["first"], "a new run waits until the cancelled one releases the microphone")

        probe.releaseFirst?.resume()
        let secondStarted = await probe.events.waitUntil { probe.releaseSecond != nil }
        XCTAssertTrue(secondStarted)
        XCTAssertEqual(probe.entries, ["first", "first-stopped", "second"])
        XCTAssertTrue(run.isRunning, "the cancelled run finishing late keeps the newer one running")

        probe.releaseSecond?.resume()
        for _ in 0..<1_000 where run.isRunning { await Task.yield() }
        XCTAssertFalse(run.isRunning)
    }

    func testCancelStopsTheRunImmediately() async {
        let run = VoiceEnrollmentRun()
        let probe = EnrollmentProbe()
        run.start {
            await withCheckedContinuation { probe.releaseFirst = $0 }
        }
        _ = await probe.events.waitUntil { probe.releaseFirst != nil }

        run.cancel()
        XCTAssertFalse(run.isRunning)
        probe.releaseFirst?.resume()
    }
}

@MainActor
private final class EnrollmentProbe {
    let events = MainActorTestEvents()
    private(set) var entries: [String] = []
    var releaseFirst: CheckedContinuation<Void, Never>? {
        didSet { events.signal() }
    }
    var releaseSecond: CheckedContinuation<Void, Never>? {
        didSet { events.signal() }
    }

    func log(_ entry: String) {
        entries.append(entry)
    }
}
