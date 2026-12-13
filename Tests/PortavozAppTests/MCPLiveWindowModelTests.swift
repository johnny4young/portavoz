import ApplicationKit
import Foundation
import PortavozCore
import StorageKit
import XCTest

@testable import portavoz_app

@MainActor
final class MCPLiveWindowModelTests: XCTestCase {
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

private actor ControlledLiveWindowController: LiveMeetingWindowControlling {
    private var enabled = false
    private var setEnabledStarted = false
    private var startWaiter: CheckedContinuation<Void, Never>?
    private var releaseWaiter: CheckedContinuation<Void, Never>?

    func isMCPLiveWindowEnabled() async throws -> Bool {
        enabled
    }

    func setMCPLiveWindowEnabled(_ enabled: Bool) async throws {
        setEnabledStarted = true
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
        if setEnabledStarted { return }
        await withCheckedContinuation { continuation in
            startWaiter = continuation
        }
    }

    func releaseSetEnabled() {
        releaseWaiter?.resume()
        releaseWaiter = nil
    }
}
