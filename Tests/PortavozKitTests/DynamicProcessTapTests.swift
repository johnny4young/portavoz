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

    func testDiaArcCoreHelperIsAttributedToDiaWithoutAffectingArc() {
        let helper = "company.thebrowser.browser.helper"
        let renderer = "company.thebrowser.browser.helper.renderer"
        XCTAssertEqual(
            AudioProcessCatalog.owningBundleID(of: helper, responsible: { "company.thebrowser.dia" }),
            "company.thebrowser.dia.helper")
        XCTAssertEqual(
            AudioProcessCatalog.owningBundleID(of: renderer, responsible: { "company.thebrowser.dia" }),
            "company.thebrowser.dia.helper.renderer")
        XCTAssertEqual(
            AudioProcessCatalog.owningBundleID(of: helper, responsible: { "company.thebrowser.Browser" }),
            helper,
            "Arc's own helpers must remain Arc's")
        XCTAssertEqual(
            AudioProcessCatalog.owningBundleID(of: helper, responsible: { nil }),
            helper,
            "unknown owner keeps existing Arc fallback")
        XCTAssertEqual(
            AudioProcessCatalog.owningBundleID(
                of: "company.thebrowser.Browser", responsible: { "company.thebrowser.dia" }),
            "company.thebrowser.Browser")
    }

    func testRebuildDelayUsesLongerSettleWindowOnlyForProcessJoin() {
        XCTAssertEqual(
            ProcessTapSource.rebuildDelay(for: .processJoined),
            AudioRouteTransitionTiming.processJoinSettleDelay)
        for reason: CaptureDiscontinuityReason in [
            .routeChange, .globalSwitch, .recovery, .initialOffset, .clockJump, .unknown
        ] {
            XCTAssertEqual(
                ProcessTapSource.rebuildDelay(for: reason),
                AudioRouteTransitionTiming.settleDelay,
                "\(reason)")
        }
    }

    func testMergedRebuildReasonPreservesHigherPriorityAcrossAllPairs() {
        let ordered: [CaptureDiscontinuityReason] = [
            .recovery, .globalSwitch, .routeChange, .processJoined, .initialOffset, .clockJump, .unknown
        ]
        for reason in ordered {
            XCTAssertEqual(ProcessTapSource.mergedRebuildReason(current: nil, incoming: reason), reason)
            XCTAssertEqual(ProcessTapSource.mergedRebuildReason(current: reason, incoming: reason), reason)
        }
        let strictlyHigherPairs: [(CaptureDiscontinuityReason, CaptureDiscontinuityReason)] = [
            (.recovery, .globalSwitch),
            (.recovery, .routeChange),
            (.recovery, .processJoined),
            (.recovery, .initialOffset),
            (.globalSwitch, .routeChange),
            (.globalSwitch, .processJoined),
            (.globalSwitch, .clockJump),
            (.routeChange, .processJoined),
            (.routeChange, .unknown),
            (.processJoined, .initialOffset),
            (.processJoined, .clockJump),
            (.processJoined, .unknown)
        ]
        for (higher, lower) in strictlyHigherPairs {
            XCTAssertEqual(
                ProcessTapSource.mergedRebuildReason(current: higher, incoming: lower), higher,
                "\(higher) beats \(lower)")
            XCTAssertEqual(
                ProcessTapSource.mergedRebuildReason(current: lower, incoming: higher), higher,
                "\(higher) upgrades \(lower)")
        }
        // Equal-priority non-rebuild reasons resolve to incoming.
        XCTAssertEqual(
            ProcessTapSource.mergedRebuildReason(current: .initialOffset, incoming: .clockJump),
            .clockJump)
        XCTAssertEqual(
            ProcessTapSource.mergedRebuildReason(current: .clockJump, incoming: .unknown),
            .unknown)
    }

    func testShouldRescheduleRebuildSuppressesOnlyProcessJoinedBehindHigherPriority() {
        for higher: CaptureDiscontinuityReason in [.routeChange, .globalSwitch, .recovery] {
            XCTAssertFalse(
                ProcessTapSource.shouldRescheduleRebuild(current: higher, incoming: .processJoined),
                "processJoined must not cancel or reset retries for \(higher)")
        }
        XCTAssertTrue(ProcessTapSource.shouldRescheduleRebuild(current: .recovery, incoming: .routeChange))
        XCTAssertTrue(ProcessTapSource.shouldRescheduleRebuild(current: .recovery, incoming: .globalSwitch))
        XCTAssertTrue(ProcessTapSource.shouldRescheduleRebuild(current: .globalSwitch, incoming: .routeChange))
        for incoming: CaptureDiscontinuityReason in [
            .processJoined, .routeChange, .globalSwitch, .recovery
        ] {
            XCTAssertTrue(
                ProcessTapSource.shouldRescheduleRebuild(current: nil, incoming: incoming),
                "nil -> \(incoming)")
            XCTAssertTrue(
                ProcessTapSource.shouldRescheduleRebuild(current: .processJoined, incoming: incoming),
                "processJoined -> \(incoming)")
        }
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
