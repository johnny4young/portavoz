import Foundation
import PortavozCore
import XCTest

@testable import IntelligenceKit
@testable import PortavozTestSupport

/// The scheduler is pure concurrency (no FM dependency), so every property
/// that makes the companion's latency budget attainable is testable here.
final class IntelligenceSchedulerTests: XCTestCase {
    /// Records completion order across concurrent jobs.
    private actor Log {
        var entries: [String] = []
        func append(_ entry: String) { entries.append(entry) }
    }

    /// A gate the test opens to let a running job finish.
    private actor Gate {
        private var opened = false
        private var waiters: [CheckedContinuation<Void, Never>] = []
        func open() {
            opened = true
            for waiter in waiters { waiter.resume() }
            waiters.removeAll()
        }
        func wait() async {
            if opened { return }
            await withCheckedContinuation { waiters.append($0) }
        }
    }

    private struct ConditionNeverHeld: Error {}

    /// The scheduler exposes no event to await, so this polls; a timeout fails
    /// the test, because the steps after it assume the queue reached that state.
    private func waitUntil(
        _ timeout: TimeInterval = 10,
        file: StaticString = #filePath,
        line: UInt = #line,
        _ condition: @escaping () async -> Bool
    ) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if await condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("the scheduler never reached the awaited state", file: file, line: line)
        throw ConditionNeverHeld()
    }

    func testSingleFlightSerializesJobs() async throws {
        let scheduler = IntelligenceScheduler()
        let log = Log()
        let gate = Gate()

        let first = Task {
            try await scheduler.run(.background) {
                await gate.wait()
                await log.append("first")
            }
        }
        try await waitUntil { await scheduler.pendingCount == 1 }

        let second = Task {
            try await scheduler.run(.background) {
                await log.append("second")
            }
        }
        try await waitUntil { await scheduler.pendingCount == 2 }

        // Second cannot run while first holds the slot.
        let entriesBefore = await log.entries
        XCTAssertTrue(entriesBefore.isEmpty)

        await gate.open()
        _ = try await first.value
        _ = try await second.value
        let entries = await log.entries
        XCTAssertEqual(entries, ["first", "second"])
    }

    func testInteractiveJumpsQueuedBackground() async throws {
        let scheduler = IntelligenceScheduler()
        let log = Log()
        let gate = Gate()

        let running = Task {
            try await scheduler.run(.background) { await gate.wait() }
        }
        try await waitUntil { await scheduler.pendingCount == 1 }

        let queuedBackground = Task {
            try await scheduler.run(.background) { await log.append("background") }
        }
        try await waitUntil { await scheduler.pendingCount == 2 }
        let interactive = Task {
            try await scheduler.run(.interactive) { await log.append("interactive") }
        }
        try await waitUntil { await scheduler.pendingCount == 3 }

        await gate.open()
        _ = try await running.value
        _ = try await interactive.value
        _ = try await queuedBackground.value
        let entries = await log.entries
        XCTAssertEqual(entries, ["interactive", "background"])
    }

    func testFIFOWithinSamePriority() async throws {
        let scheduler = IntelligenceScheduler()
        let log = Log()
        let gate = Gate()

        let running = Task {
            try await scheduler.run(.background) { await gate.wait() }
        }
        try await waitUntil { await scheduler.pendingCount == 1 }

        var queued: [Task<Void, Error>] = []
        for index in 0..<3 {
            queued.append(
                Task {
                    try await scheduler.run(.live) { await log.append("job\(index)") }
                })
            try await waitUntil { await scheduler.pendingCount == 2 + index }
        }

        await gate.open()
        _ = try await running.value
        for task in queued { _ = try await task.value }
        let entries = await log.entries
        XCTAssertEqual(entries, ["job0", "job1", "job2"])
    }

    func testLatestWinsKeyReplacesQueuedJob() async throws {
        let scheduler = IntelligenceScheduler()
        let log = Log()
        let gate = Gate()

        let running = Task {
            try await scheduler.run(.background) { await gate.wait() }
        }
        try await waitUntil { await scheduler.pendingCount == 1 }

        let stale = Task {
            try await scheduler.run(.live, key: "detect") { await log.append("stale") }
        }
        try await waitUntil { await scheduler.pendingCount == 2 }
        let fresh = Task {
            try await scheduler.run(.live, key: "detect") { await log.append("fresh") }
        }
        try await waitUntil { await scheduler.pendingCount == 2 }  // replaced, not added

        do {
            _ = try await stale.value
            XCTFail("stale job should have been replaced")
        } catch is CancellationError {
            // expected
        }

        await gate.open()
        _ = try await running.value
        _ = try await fresh.value
        let entries = await log.entries
        XCTAssertEqual(entries, ["fresh"])
    }

    func testCallerCancellationDequeues() async throws {
        let scheduler = IntelligenceScheduler()
        let gate = Gate()

        let running = Task {
            try await scheduler.run(.background) { await gate.wait() }
        }
        try await waitUntil { await scheduler.pendingCount == 1 }

        let cancelled = Task {
            try await scheduler.run(.interactive) { XCTFail("must never run") }
        }
        try await waitUntil { await scheduler.pendingCount == 2 }
        cancelled.cancel()

        do {
            _ = try await cancelled.value
            XCTFail("expected CancellationError")
        } catch is CancellationError {}

        try await waitUntil { await scheduler.pendingCount == 1 }
        await gate.open()
        _ = try await running.value
        let pending = await scheduler.pendingCount
        XCTAssertEqual(pending, 0)
    }

    func testCancellationAfterOperationStartsRejectsItsLateValue() async throws {
        let scheduler = IntelligenceScheduler()
        let gate = Gate()
        let task = Task {
            try await scheduler.run(.interactive) {
                await gate.wait()
                return "late value"
            }
        }
        try await waitUntil { await scheduler.pendingCount == 1 }

        task.cancel()
        await gate.open()

        do {
            _ = try await task.value
            XCTFail("a cancelled in-flight operation must not return a late value")
        } catch is CancellationError {
            // Expected even when the opaque operation ignores cancellation.
        }
        let next = try await scheduler.run(.interactive) { "next" }
        XCTAssertEqual(next, "next")
        let pending = await scheduler.pendingCount
        XCTAssertEqual(pending, 0)
    }

    func testThrowingJobReleasesSlot() async throws {
        struct Boom: Error {}
        let scheduler = IntelligenceScheduler()

        do {
            _ = try await scheduler.run(.interactive) { throw Boom() }
            XCTFail("expected Boom")
        } catch is Boom {}

        // The slot must be free for the next job.
        let result = try await scheduler.run(.background) { "ok" }
        XCTAssertEqual(result, "ok")
        let pending = await scheduler.pendingCount
        XCTAssertEqual(pending, 0)
    }

    func testInteractiveInterleavesBetweenChainSteps() async throws {
        let scheduler = IntelligenceScheduler()
        let log = Log()
        let stepGate = Gate()

        // A background "map-reduce chain": one scheduler.run per step —
        // the slot is released between steps.
        let chain = Task {
            try await scheduler.run(.background) {
                await log.append("step1")
                await stepGate.wait()
            }
            try await scheduler.run(.background) { await log.append("step2") }
        }
        try await waitUntil { await scheduler.pendingCount >= 1 }

        let interactive = Task {
            try await scheduler.run(.interactive) { await log.append("answer") }
        }
        try await waitUntil { await scheduler.pendingCount == 2 }

        await stepGate.open()
        _ = try await interactive.value
        _ = try await chain.value
        let entries = await log.entries
        // The interactive answer lands BETWEEN the chain's steps.
        XCTAssertEqual(entries, ["step1", "answer", "step2"])
    }

    func testTelemetrySeparatesQueueWaitFromInferenceWithoutPayloads() async throws {
        let recorder = ResourceWorkloadEventRecorder()
        let scheduler = IntelligenceScheduler(telemetry: ResourceWorkloadTelemetry(
            receiver: recorder.receive))

        let result = try await scheduler.run(.interactive) { "answer" }

        XCTAssertEqual(result, "answer")
        XCTAssertEqual(
            recorder.events.compactMap(\.startedDescriptor),
            [
                ResourceWorkloadDescriptor(
                    workloadClass: .userInitiated,
                    kind: .languageInference,
                    operation: .queueWait),
                ResourceWorkloadDescriptor(
                    workloadClass: .userInitiated,
                    kind: .languageInference,
                    operation: .execute),
            ])
        XCTAssertEqual(
            recorder.events.compactMap(\.finishedOutcome),
            [.completed, .completed])
    }

    func testBackgroundTelemetryUsesPostCaptureClass() async throws {
        let recorder = ResourceWorkloadEventRecorder()
        let scheduler = IntelligenceScheduler(telemetry: ResourceWorkloadTelemetry(
            receiver: recorder.receive))

        _ = try await scheduler.run(.background) { "summary" }

        XCTAssertEqual(
            recorder.events.compactMap(\.startedDescriptor),
            [
                ResourceWorkloadDescriptor(
                    workloadClass: .postCapture,
                    kind: .languageInference,
                    operation: .queueWait),
                ResourceWorkloadDescriptor(
                    workloadClass: .postCapture,
                    kind: .languageInference,
                    operation: .execute),
            ])
    }
}

private extension ResourceWorkloadEvent {
    var startedDescriptor: ResourceWorkloadDescriptor? {
        guard case .started(let span) = self else { return nil }
        return span.descriptor
    }

    var finishedOutcome: ResourceWorkloadOutcome? {
        guard case .finished(_, let outcome) = self else { return nil }
        return outcome
    }
}
