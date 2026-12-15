import ApplicationKit
import Foundation
import PortavozCore
import StorageKit
import XCTest

@testable import portavoz_app

@MainActor
final class MCPLiveWindowModelTests: XCTestCase {
    func testTheLiveWindowIsProWhenTurnedOnAndWhenLeftOnFromBefore() async {
        let controller = ControlledLiveWindowController()
        let model = MCPLiveWindowModel(manage: ManageMCPLiveWindow(controller: controller))
        let gate = RecordingProAccessGate()
        gate.allows = false
        model.proAccess = gate

        let refused = Task { await model.setEnabled(true) }
        for _ in 0..<50 { await Task.yield() }
        let reached = await controller.setEnabledCallCount
        XCTAssertEqual(reached, 0, "a refused enable must not reach the controller")
        if reached > 0 {
            await controller.waitForSetEnabledStart()
            await controller.releaseSetEnabled()
        }
        await refused.value
        XCTAssertFalse(model.isEnabled)

        gate.allows = true
        let enable = Task { await model.setEnabled(true) }
        await controller.waitForSetEnabledStart()
        await controller.releaseSetEnabled()
        await enable.value
        XCTAssertTrue(model.isEnabled)

        gate.allows = false
        let disable = Task { await model.enforcePro() }
        await controller.waitForSetEnabledStart()
        await controller.releaseSetEnabled()
        await disable.value
        XCTAssertFalse(model.isEnabled)

        gate.allows = true
        let again = Task { await model.setEnabled(true) }
        await controller.waitForSetEnabledStart()
        await controller.releaseSetEnabled()
        await again.value
        let asked = gate.requests.count
        gate.grantEndedSurfaces = [.mcpLiveWindow]
        let ended = Task { await model.enforcePro() }
        await controller.waitForSetEnabledStart()
        await controller.releaseSetEnabled()
        await ended.value
        XCTAssertFalse(model.isEnabled, "the early-user grant's end turns it off once")
        XCTAssertFalse(gate.requests.dropFirst(asked).contains { $0.spends }, "turning it off spends nothing")
    }

    func testTheGrantEndKeepsTurningTheWindowOffUntilItIsConfirmedOff() async {
        let controller = FlakyLiveWindowController()
        let model = MCPLiveWindowModel(manage: ManageMCPLiveWindow(controller: controller))
        let gate = RecordingProAccessGate()
        model.proAccess = gate
        gate.grantEndedSurfaces = [.mcpLiveWindow]

        await controller.fail(reads: true, writes: false)
        await model.enforcePro()
        XCTAssertTrue(gate.settledSurfaces.isEmpty, "an unreadable policy is not settled")

        await controller.fail(reads: false, writes: true)
        await model.enforcePro()
        XCTAssertTrue(model.isEnabled)
        XCTAssertTrue(gate.settledSurfaces.isEmpty, "a failed write is retried")

        await controller.fail(reads: false, writes: false)
        await model.enforcePro()
        XCTAssertFalse(model.isEnabled)
        XCTAssertEqual(gate.settledSurfaces, [.mcpLiveWindow])
        XCTAssertFalse(gate.requests.contains { $0.spends })
    }

    func testRefreshWhileSetEnabledIsInFlightDoesNotOverwritePersistedState() async {
        let controller = ControlledLiveWindowController()
        var callbacks: [Bool] = []
        let model = MCPLiveWindowModel(
            manage: ManageMCPLiveWindow(controller: controller),
            onPolicyChanged: { callbacks.append($0) })

        let enableTask = Task { await model.setEnabled(true) }
        await controller.waitForSetEnabledStart()

        // A concurrent refresh reading stale state must not clobber the in-flight toggle.
        await model.refresh()

        await controller.releaseSetEnabled()
        await enableTask.value

        XCTAssertTrue(model.isEnabled)
        XCTAssertNil(model.failure)
        XCTAssertEqual(callbacks, [true])
    }
}

private actor FlakyLiveWindowController: LiveMeetingWindowControlling {
    struct Failure: Error {}
    private var enabled = true
    private var failsReads = false
    private var failsWrites = false

    func fail(reads: Bool, writes: Bool) {
        failsReads = reads
        failsWrites = writes
    }

    func isMCPLiveWindowEnabled() async throws -> Bool {
        if failsReads { throw Failure() }
        return enabled
    }

    func setMCPLiveWindowEnabled(_ enabled: Bool) async throws {
        if failsWrites { throw Failure() }
        self.enabled = enabled
    }

    func syncLiveRecordingCaptions(
        _ turns: [LiveTimelineTurn],
        channels: [UUID: AudioChannel],
        for meetingID: MeetingID
    ) async throws {}

    func clearLiveRecordingCaptions(for meetingID: MeetingID?) async throws {}
}

private actor ControlledLiveWindowController: LiveMeetingWindowControlling {
    private var enabled = false
    private var setEnabledStarted = false
    private(set) var setEnabledCallCount = 0
    private var startWaiter: CheckedContinuation<Void, Never>?
    private var releaseWaiter: CheckedContinuation<Void, Never>?

    func isMCPLiveWindowEnabled() async throws -> Bool {
        enabled
    }

    func setMCPLiveWindowEnabled(_ enabled: Bool) async throws {
        setEnabledStarted = true
        setEnabledCallCount += 1
        startWaiter?.resume()
        startWaiter = nil
        await withCheckedContinuation { continuation in
            releaseWaiter = continuation
        }
        self.enabled = enabled
    }

    func syncLiveRecordingCaptions(
        _ turns: [LiveTimelineTurn],
        channels: [UUID: AudioChannel],
        for meetingID: MeetingID
    ) async throws {}

    func clearLiveRecordingCaptions(for meetingID: MeetingID?) async throws {}

    func waitForSetEnabledStart() async {
        if !setEnabledStarted {
            await withCheckedContinuation { continuation in
                startWaiter = continuation
            }
        }
        setEnabledStarted = false
    }

    func releaseSetEnabled() {
        releaseWaiter?.resume()
        releaseWaiter = nil
    }
}
