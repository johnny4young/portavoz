@testable import AudioCaptureKit
import CoreAudio
import Foundation
import os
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

    func testUnknownArcCoreEmbedderDoesNotLeakIntoArc() {
        let helper = "company.thebrowser.browser.helper"
        let diaBeta = AudioProcessCatalog.owningBundleID(
            of: helper, responsible: { "company.thebrowser.dia.beta" })
        XCTAssertEqual(diaBeta, "company.thebrowser.dia.beta")
        XCTAssertFalse(
            AudioProcessCatalog.bundleID(
                diaBeta ?? "", belongsToAnyOf: ["company.thebrowser.browser"]),
            "another ArcCore embedder must not match Arc")

        let other = AudioProcessCatalog.owningBundleID(
            of: helper, responsible: { "com.example.OtherBrowser" })
        XCTAssertEqual(other, "com.example.OtherBrowser")
        XCTAssertFalse(
            AudioProcessCatalog.bundleID(
                other ?? "", belongsToAnyOf: ["company.thebrowser.Browser", "company.thebrowser.dia"]),
            "an unrelated ArcCore embedder must match neither Arc nor Dia")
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

    func testProcessJoinCoalescesImmediatelyWithDueHigherPriorityRebuild() {
        let tap = ProcessTapSource(processIDs: [101], processDiscovery: { [101, 202] })
        let scheduled = OSAllocatedUnfairLock<[@Sendable () -> Void]>(initialState: [])
        let rebuilds = OSAllocatedUnfairLock<[(CaptureDiscontinuityReason?, [pid_t])]>(initialState: [])

        tap.runOnRebuildQueueForTesting(
            scheduler: { work in scheduled.withLock { $0.append(work) } },
            onRebuild: { reason in
                let pids = tap.capturedProcessIDs
                rebuilds.withLock { $0.append((reason, pids)) }
            },
            body: {
                tap.requestRebuildOnRebuildQueue(reason: .routeChange)
                let dueRouteChange = scheduled.withLock { $0.removeFirst() }
                tap.enqueueOnRebuildQueueForTesting(dueRouteChange)

                tap.handleProcessListChanged(object: { AudioObjectID($0) })
            }
        )

        tap.drainRebuildQueueForTesting()
        while let next = scheduled.withLock({ $0.isEmpty ? nil : $0.removeFirst() }) {
            tap.enqueueOnRebuildQueueForTesting(next)
            tap.drainRebuildQueueForTesting()
        }

        let recorded = rebuilds.withLock { $0 }
        XCTAssertEqual(
            recorded.count, 1,
            "due routeChange must absorb late process adoption without a redundant rebuild")
        XCTAssertEqual(recorded.first?.0, .routeChange)
        XCTAssertEqual(recorded.first?.1, [101, 202])
    }

    func testSwitchToGlobalSupersedesDueRouteChangeWithoutDoubleRebuild() {
        let tap = ProcessTapSource(processIDs: [101])
        let scheduled = OSAllocatedUnfairLock<[@Sendable () -> Void]>(initialState: [])
        let rebuilds = OSAllocatedUnfairLock<[(CaptureDiscontinuityReason?, [pid_t])]>(initialState: [])

        tap.runOnRebuildQueueForTesting(
            scheduler: { work in scheduled.withLock { $0.append(work) } },
            onRebuild: { reason in
                let pids = tap.capturedProcessIDs
                rebuilds.withLock { $0.append((reason, pids)) }
            },
            body: {
                tap.requestRebuildOnRebuildQueue(reason: .routeChange)
                let dueRouteChange = scheduled.withLock { $0.removeFirst() }
                tap.enqueueOnRebuildQueueForTesting(dueRouteChange)

                tap.switchToGlobalCaptureOnRebuildQueue(excluding: [777])
            }
        )

        tap.drainRebuildQueueForTesting()
        while let next = scheduled.withLock({ $0.isEmpty ? nil : $0.removeFirst() }) {
            tap.enqueueOnRebuildQueueForTesting(next)
            tap.drainRebuildQueueForTesting()
        }

        let recorded = rebuilds.withLock { $0 }
        XCTAssertEqual(
            recorded.count, 1,
            "globalSwitch must invalidate the due routeChange immediately on rebuildQueue")
        XCTAssertEqual(recorded.first?.0, .globalSwitch)
        XCTAssertEqual(recorded.first?.1, [])
    }
}
