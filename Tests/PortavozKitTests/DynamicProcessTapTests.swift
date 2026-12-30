@testable import AudioCaptureKit
import CoreAudio
import Foundation
import PortavozCore
import XCTest

final class DynamicProcessTapTests: XCTestCase {
    func testOnlySafarisOwnWebKitProcessCountsAsSafari() {
        let gpu = "com.apple.WebKit.GPU"
        XCTAssertEqual(
            AudioProcessCatalog.owningBundleID(of: gpu, responsible: { "com.apple.Safari" }), "com.apple.Safari")
        XCTAssertNil(
            AudioProcessCatalog.owningBundleID(of: gpu, responsible: { "com.example.Launcher" }),
            "another app's web view must stay out of a Safari tap")
        XCTAssertNil(
            AudioProcessCatalog.owningBundleID(of: gpu, responsible: { nil }),
            "an unknown owner must stay out")
        XCTAssertEqual(
            AudioProcessCatalog.owningBundleID(of: "us.zoom.xos", responsible: { nil }), "us.zoom.xos")
        XCTAssertNil(
            AudioProcessCatalog.canonicalBundleID(for: gpu, in: ["com.apple.Safari"]),
            "the raw helper ID alone never proves Safari")
    }

    func testDiaHelpersNamedAfterArcCountAsDia() {
        let helper = "company.thebrowser.browser.helper"
        let owners: [(responsible: String?, app: String)] = [
            ("company.thebrowser.dia", "company.thebrowser.dia"),
            ("company.thebrowser.Browser", "company.thebrowser.Browser"),
            (nil, "company.thebrowser.Browser"),
            ("com.apple.Terminal", "company.thebrowser.Browser")
        ]
        for (responsible, app) in owners {
            let owner = AudioProcessCatalog.owningBundleID(of: helper, responsible: { responsible })
            XCTAssertEqual(
                owner.flatMap {
                    AudioProcessCatalog.canonicalBundleID(
                        for: $0, in: ["company.thebrowser.Browser", "company.thebrowser.dia"])
                },
                app, "responsible: \(responsible ?? "unknown")")
        }
    }

    func testAJoinedProcessWaitsForItsBurstButNeverDelaysAPendingRebuild() {
        let settle = AudioRouteTransitionTiming.settleDelay
        let join = AudioRouteTransitionTiming.processJoinSettleDelay
        XCTAssertGreaterThan(join, settle)
        XCTAssertEqual(ProcessTapSource.rebuildDelay(for: .processJoined, pending: nil), join)
        XCTAssertEqual(ProcessTapSource.rebuildDelay(for: .processJoined, pending: .processJoined), join)
        for reason: CaptureDiscontinuityReason in [.routeChange, .globalSwitch, .recovery] {
            XCTAssertNil(ProcessTapSource.rebuildDelay(for: .processJoined, pending: reason), "\(reason)")
            XCTAssertEqual(ProcessTapSource.rebuildDelay(for: reason, pending: .processJoined), settle)
        }
    }

    func testAJoinedProcessNeverPostponesTheRetryOfAFailedRebuild() throws {
        // No such process: the rebuild fails before it reaches the hardware.
        let tap = ProcessTapSource(processIDs: [.max])
        tap.beginAdmittingRebuilds()
        let routeChange = try XCTUnwrap(tap.admitRebuild(reason: .routeChange))
        tap.rebuild(ticket: routeChange.ticket)

        XCTAssertNil(
            tap.admitRebuild(reason: .processJoined),
            "a new ticket would cancel the scheduled retry and reset its budget")
    }

    func testAProcessJoinsOnceItIsRegisteredWithCoreAudio() {
        let tap = ProcessTapSource(processIDs: [101, 102])
        var registered: [pid_t: AudioObjectID] = [101: 1]
        XCTAssertEqual(tap.adoptDiscoveredProcesses([101], object: { registered[$0] }), [101])

        // 102 was open at Start but reached Core Audio only when its call began.
        registered[102] = 2
        XCTAssertEqual(tap.adoptDiscoveredProcesses([101, 102], object: { registered[$0] }), [102])
        XCTAssertEqual(
            tap.adoptDiscoveredProcesses([101, 102], object: { registered[$0] }), [],
            "each process triggers at most one rebuild")
        XCTAssertEqual(tap.captureReport.addedProcessIDs, [101, 102])
    }

    func testAReusedProcessIDIsForgottenWithItsProcess() {
        let tap = ProcessTapSource(processIDs: [101])
        XCTAssertEqual(tap.adoptDiscoveredProcesses([101, 205], object: { AudioObjectID($0) }), [101, 205])
        XCTAssertEqual(tap.adoptDiscoveredProcesses([101], object: { AudioObjectID($0) }), [])
        XCTAssertEqual(tap.capturedProcessIDs, [101])

        XCTAssertEqual(tap.adoptDiscoveredProcesses([], object: { AudioObjectID($0) }), [])
        XCTAssertEqual(tap.capturedProcessIDs, [101], "an empty set would widen into a global tap")
        XCTAssertEqual(tap.adoptDiscoveredProcesses([-1, 0], object: { AudioObjectID($0) }), [])
    }

    func testAGlobalTapAdoptsNothing() async {
        let tap = ProcessTapSource(processIDs: [101])
        await tap.switchToGlobalCapture(excluding: [777])
        XCTAssertEqual(tap.adoptDiscoveredProcesses([888], object: { AudioObjectID($0) }), [])
        XCTAssertEqual(tap.capturedProcessIDs, [])
        XCTAssertNil(tap.captureReport.addedProcessIDs)
    }

    func testAReportFromAPeerThatDropsProcessIDsIsTheSameEvidence() throws {
        func report(frames: Int64, added: [Int32]?) throws -> CaptureReport {
            try CaptureReport(channels: [CaptureChannelReport(
                channel: .system, acceptedFrames: frames, writtenFrames: frames, addedProcessIDs: added)])
        }
        let local = try report(frames: 10, added: [205])
        XCTAssertTrue(try report(frames: 10, added: nil).hasSameEvidence(as: local))
        XCTAssertFalse(try report(frames: 11, added: [205]).hasSameEvidence(as: local))
    }
}
