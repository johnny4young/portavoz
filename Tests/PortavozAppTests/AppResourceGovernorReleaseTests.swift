import ApplicationKit
import Dispatch
import Foundation
import PortavozCore
import XCTest
@testable import portavoz_app

final class AppResourceGovernorReleaseTests: XCTestCase {
    func testWarningPressureRequestsOnlyIdleFamiliesInStableOrder() {
        let families = AppResourceGovernorReleasePlan.families(
            pressure: AppResourcePressureSnapshot(
                memory: .warning,
                thermal: .nominal),
            captureState: .active,
            residentModels: [
                resident(.semanticEmbedding),
                resident(.languageIntelligence),
                resident(.qualitySpeech, isIdle: false),
                resident(.liveSpeech),
                resident(.semanticEmbedding),
            ])

        XCTAssertEqual(
            families,
            [.liveSpeech, .languageIntelligence, .semanticEmbedding])
    }

    func testSeriousThermalPressureRequestsIdleRelease() {
        XCTAssertEqual(
            AppResourceGovernorReleasePlan.families(
                pressure: AppResourcePressureSnapshot(
                    memory: .nominal,
                    thermal: .serious),
                captureState: .inactive,
                residentModels: [resident(.speakerDiarization)]),
            [.speakerDiarization])
    }

    func testNominalAndFairHostRequestsNoRelease() {
        XCTAssertEqual(
            AppResourceGovernorReleasePlan.families(
                pressure: AppResourcePressureSnapshot(
                    memory: .nominal,
                    thermal: .fair),
                captureState: .inactive,
                residentModels: [resident(.semanticEmbedding)]),
            [])
    }

    func testProtectedCaptureReleasesIdleWhisperAndMLXWithoutHostPressure() {
        XCTAssertEqual(
            AppResourceGovernorReleasePlan.families(
                pressure: .nominal,
                captureState: .active,
                residentModels: [
                    resident(.qualitySpeech),
                    resident(.languageIntelligence)
                ]),
            [.qualitySpeech, .languageIntelligence])
    }

    func testMLXAdmissionEvictsIdleWhisperDuringProtectedCapture() {
        let decision = AppResourceGovernorModelLoadPlan.decision(
            target: .languageIntelligence,
            captureState: .active,
            residencyRecords: [record(.qualitySpeech)])

        XCTAssertEqual(
            decision,
            ResourceGovernorDecision(
                disposition: .admitWithReducedConcurrency,
                evictIdleModels: [.qualitySpeech]))
        XCTAssertTrue(
            AppResourceGovernorModelLoadPlan.blocks(
                decision: decision,
                target: .languageIntelligence))
    }

    func testWhisperAdmissionDefersWhenMLXIsBusyDuringProtectedCapture() {
        let decision = AppResourceGovernorModelLoadPlan.decision(
            target: .qualitySpeech,
            captureState: .stopping,
            residencyRecords: [
                record(.languageIntelligence, activeUseCount: 1)
            ])

        XCTAssertEqual(
            decision.disposition,
            .defer(until: .captureStops))
        XCTAssertTrue(
            AppResourceGovernorModelLoadPlan.blocks(
                decision: decision,
                target: .qualitySpeech))
    }

    func testHeavyPairAdmissionClearsAfterPeerRelease() {
        let decision = AppResourceGovernorModelLoadPlan.decision(
            target: .languageIntelligence,
            captureState: .active,
            residencyRecords: [])

        XCTAssertFalse(
            AppResourceGovernorModelLoadPlan.blocks(
                decision: decision,
                target: .languageIntelligence))
    }

    func testLoadingWhisperDefersMLXDuringProtectedCapture() {
        let decision = AppResourceGovernorModelLoadPlan.decision(
            target: .languageIntelligence,
            captureState: .active,
            residencyRecords: [
                record(.qualitySpeech, status: .loading)
            ])

        XCTAssertEqual(
            decision.disposition,
            .defer(until: .captureStops))
        XCTAssertTrue(
            AppResourceGovernorModelLoadPlan.blocks(
                decision: decision,
                target: .languageIntelligence))
    }

    func testAResidentCompactModelIsNotASecondLoadDuringCapture() {
        for (footprint, admitted) in [(3_000_000_000, true), (6_000_000_000, false)] as [(UInt64, Bool)] {
            let decision = AppResourceGovernorModelLoadPlan.decision(
                target: .languageIntelligence,
                operation: .execute,
                workloadClass: .liveInteractive,
                requestedFootprintBytes: footprint,
                captureState: .active,
                residencyRecords: [
                    record(.qualitySpeech, activeUseCount: 1), record(.languageIntelligence)
                ])
            XCTAssertEqual(
                AppResourceGovernorModelLoadPlan.blocks(decision: decision, target: .languageIntelligence),
                !admitted)
        }
    }

    func testCaptureStateMirrorIsContentFreeAndSynchronous() {
        let state = AppResourceCaptureState()

        XCTAssertEqual(state.current, .inactive)
        state.update(.starting)
        XCTAssertEqual(state.current, .starting)
        state.update(.active)
        XCTAssertEqual(state.current, .active)
        state.update(.stopping)
        XCTAssertEqual(state.current, .stopping)
        state.update(.inactive)
        XCTAssertEqual(state.current, .inactive)
    }

    func testSemanticMaintenanceYieldsAcrossEveryProtectedCapturePhase() {
        let descriptor = ResourceWorkloadDescriptor(
            workloadClass: .maintenance,
            kind: .searchIndex,
            operation: .execute)

        XCTAssertEqual(
            AppResourceGovernorMaintenanceGate.disposition(
                for: descriptor,
                phase: .admission,
                captureState: .inactive),
            .proceed)
        XCTAssertEqual(
            AppResourceGovernorMaintenanceGate.disposition(
                for: descriptor,
                phase: .checkpoint,
                captureState: .inactive),
            .proceed)

        for captureState in [
            ResourceCaptureState.starting,
            .active,
            .stopping,
        ] {
            XCTAssertEqual(
                AppResourceGovernorMaintenanceGate.disposition(
                    for: descriptor,
                    phase: .admission,
                    captureState: captureState),
                .pause)
            XCTAssertEqual(
                AppResourceGovernorMaintenanceGate.disposition(
                    for: descriptor,
                    phase: .checkpoint,
                    captureState: captureState),
                .pause)
        }
    }

    func testPlatformPressureMappingIsClosedAndDeterministic() {
        XCTAssertFalse(
            AppResourcePressureSnapshot(
                memory: .nominal,
                thermal: .fair
            ).requestsIdleModelRelease)
        XCTAssertTrue(
            AppResourcePressureSnapshot(
                memory: .warning,
                thermal: .nominal
            ).requestsIdleModelRelease)
        XCTAssertTrue(
            AppResourcePressureSnapshot(
                memory: .nominal,
                thermal: .serious
            ).requestsIdleModelRelease)
        XCTAssertEqual(
            AppResourcePressureMonitor.memoryPressure(.normal),
            .nominal)
        XCTAssertEqual(
            AppResourcePressureMonitor.memoryPressure(.warning),
            .warning)
        XCTAssertEqual(
            AppResourcePressureMonitor.memoryPressure([.warning, .critical]),
            .critical)
        XCTAssertEqual(
            AppResourcePressureMonitor.thermalState(.nominal),
            .nominal)
        XCTAssertEqual(
            AppResourcePressureMonitor.thermalState(.fair),
            .fair)
        XCTAssertEqual(
            AppResourcePressureMonitor.thermalState(.serious),
            .serious)
        XCTAssertEqual(
            AppResourcePressureMonitor.thermalState(.critical),
            .critical)
    }

    func testLastUseNotifiesCompositionOutsideLedgerLockExactlyOnce() throws {
        let ledger = AppModelResidencyLedger()
        let recorder = IdleObserverRecorder()
        ledger.installIdleObserver { family in
            recorder.append(
                family,
                activeUseCount: ledger.record(for: family).activeUseCount)
        }
        guard let load = ledger.beginLoad(.semanticEmbedding) else {
            return XCTFail("Expected semantic load")
        }
        XCTAssertTrue(ledger.finishLoad(load, measuredFootprintBytes: nil))
        let first = try XCTUnwrap(ledger.beginUse(.semanticEmbedding))
        let second = try XCTUnwrap(ledger.beginUse(.semanticEmbedding))

        XCTAssertTrue(ledger.finishUse(first))
        XCTAssertEqual(recorder.events, [])
        XCTAssertTrue(ledger.finishUse(second))
        XCTAssertFalse(ledger.finishUse(second))

        XCTAssertEqual(
            recorder.events,
            [IdleObserverEvent(
                family: .semanticEmbedding,
                activeUseCount: 0)])
    }

    func testCriticalPressureDefersPostCaptureMLXLoadAndConformsToDeferrableError() {
        let decision = AppResourceGovernorModelLoadPlan.decision(
            target: .languageIntelligence,
            workloadClass: .postCapture,
            requestedFootprintBytes: 20_418_621_150,
            captureState: .inactive,
            pressure: AppResourcePressureSnapshot(memory: .critical, thermal: .nominal),
            residencyRecords: [])

        XCTAssertEqual(decision.disposition, .defer(until: .hostRecovers))
        let error = AppResourceGovernorModelLoadPlan.blockingError(
            decision: decision,
            target: .languageIntelligence)
        XCTAssertEqual(error, .hostPressureDeferred)
        XCTAssertEqual(error?.postCaptureRetryDelay, 60)
    }

    func testModeratePressureNeverHoldsALanguageLoadBack() {
        for (memory, thermal) in [(ResourceMemoryPressure.warning, ResourceThermalState.nominal), (.nominal, .serious)] {
            for (workload, capture) in [(ResourceWorkloadClass.userInitiated, ResourceCaptureState.active),
                                        (.liveInteractive, .active), (.postCapture, .inactive)] {
                let decision = AppResourceGovernorModelLoadPlan.decision(
                    target: .languageIntelligence,
                    workloadClass: workload,
                    requestedFootprintBytes: 3_060_000_000,
                    captureState: capture,
                    pressure: AppResourcePressureSnapshot(memory: memory, thermal: thermal),
                    residencyRecords: [])
                XCTAssertNil(
                    AppResourceGovernorModelLoadPlan.blockingError(decision: decision, target: .languageIntelligence),
                    "\(workload) \(capture) \(memory) \(thermal)")
            }
        }
    }

    func testCriticalPressureNeverBlocksLoadsThatCannotRetry() {
        for family in ResourceModelFamily.allCases where family != .languageIntelligence {
            let decision = AppResourceGovernorModelLoadPlan.decision(
                target: family,
                captureState: .inactive,
                pressure: AppResourcePressureSnapshot(memory: .critical, thermal: .critical),
                residencyRecords: [])
            XCTAssertNil(AppResourceGovernorModelLoadPlan.blockingError(decision: decision, target: family))
        }
    }

    func testCaptureBlocksHeavyMLXLoadDuringCaptureAndAdmitsCompact() {
        let heavyDecision = AppResourceGovernorModelLoadPlan.decision(
            target: .languageIntelligence,
            workloadClass: .liveInteractive,
            requestedFootprintBytes: 20_418_621_150,
            captureState: .active,
            pressure: .nominal,
            residencyRecords: [])
        XCTAssertEqual(heavyDecision.disposition, .defer(until: .captureStops))
        XCTAssertEqual(
            AppResourceGovernorModelLoadPlan.blockingError(
                decision: heavyDecision,
                target: .languageIntelligence),
            .activeCaptureModelConflict)

        let compactDecision = AppResourceGovernorModelLoadPlan.decision(
            target: .languageIntelligence,
            workloadClass: .liveInteractive,
            requestedFootprintBytes: 3_030_000_000,
            captureState: .active,
            pressure: .nominal,
            residencyRecords: [])
        XCTAssertNil(
            AppResourceGovernorModelLoadPlan.blockingError(
                decision: compactDecision,
                target: .languageIntelligence))
    }

    func testReleasePlanEvictsIdleHeavyMLXOnStartingCapture() {
        let families = AppResourceGovernorReleasePlan.families(
            pressure: .nominal,
            captureState: .starting,
            residentModels: [
                ResourceResidentModel(
                    family: .languageIntelligence,
                    measuredFootprintBytes: 20_418_621_150,
                    isIdle: true)
            ])
        XCTAssertEqual(families, [.languageIntelligence])
    }

    private func resident(
        _ family: ResourceModelFamily,
        isIdle: Bool = true
    ) -> ResourceResidentModel {
        ResourceResidentModel(
            family: family,
            measuredFootprintBytes: nil,
            isIdle: isIdle)
    }

    private func record(
        _ family: ResourceModelFamily,
        status: ResourceModelResidencyStatus = .resident,
        activeUseCount: Int = 0
    ) -> ResourceModelResidencyRecord {
        ResourceModelResidencyRecord(
            family: family,
            status: status,
            activeUseCount: activeUseCount,
            measuredFootprintBytes: nil)
    }
}

private struct IdleObserverEvent: Equatable {
    let family: ResourceModelFamily
    let activeUseCount: Int
}

private final class IdleObserverRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [IdleObserverEvent] = []

    var events: [IdleObserverEvent] {
        lock.lock()
        defer { lock.unlock() }
        return storage
    }

    func append(
        _ family: ResourceModelFamily,
        activeUseCount: Int
    ) {
        lock.lock()
        storage.append(IdleObserverEvent(
            family: family,
            activeUseCount: activeUseCount))
        lock.unlock()
    }
}
